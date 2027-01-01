//! The plane section of a solid (docs/architecture.md §7.3; Stroud p.187–192): KupCAD's
//! `slice`, the solid cut by the plane `z = height`, returned as a sketch (a sheet on
//! `z = 0`). Each vertex's side of the plane is decided once, each edge's crossings once from
//! its vertices' sides and its curve's turns, and every face of the edge reads that answer. A
//! face's section is the chain between the crossings of its boundary: it starts where the
//! boundary goes under the plane and ends where it comes over it. Along each loop the
//! two alternate, and the face across an edge has the same crossing as the other kind, so the
//! outline closes by construction. Each piece runs along `n_plane × n_face`, the material on
//! its left. No seam is asked anything (D7): the faces of one curved surface joined across
//! edges of it are one patch, and the arcs of one circle joined at vertices where nothing
//! else ends one strand, so a vertex or an edge the parameterization put there is no station
//! of the solid's. The pieces are one input of the overlay (§7.3), and the faces it winds about
//! once are the section's faces.
//!
//! On the plane itself the section is the solid just above it, as the mesh engine slices
//! (a triangle counts when its lowest corner is at or below the height and its highest
//! above): a face lying in the plane gives nothing, and an edge lying in it bounds the
//! section from each face that rises from it, so a cube cut at its bottom is its bottom
//! square and at its top is nothing, and the two faces of a groove's floor cancel. A face
//! only touching the plane (a sphere's pole, a lying cylinder's side, a torus's crown)
//! gives nothing either: just above, it is a sliver of no area.
//!
//! A trace that is neither a line nor a circle (a tilted cylinder's ellipse) has no edge
//! in a sketch yet, and the cases `planeSurface` refuses wait for M5: both are
//! `NotImplemented` naming the face.

const std = @import("std");
const vec = @import("../math/vec.zig");
const trig = @import("../math/trig.zig");
const trace = @import("../io/trace.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const check = @import("../topology/check.zig");
const smooth_mod = @import("../topology/smooth.zig");
const Smooth = smooth_mod.Smooth;
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const planar_faces = @import("../intersect/planar_faces.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const work = @import("../work.zig");
const bbox = @import("../topology/bbox.zig");
const in_face = @import("../query/in_face.zig");
const curve_surface = @import("../intersect/curve_surface.zig");
const surface_surface = @import("../intersect/surface_surface.zig");
const overlay_mod = @import("../sketch/overlay.zig");
const sketch_boolean = @import("../sketch/boolean.zig");
const canonical = @import("../geometry/canonical.zig");
const incidence = @import("../geometry/incidence.zig");
const Body = body_mod.Body;
const Overlay = overlay_mod.Overlay;
const InputEdge = overlay_mod.InputEdge;
const Plane = curve_surface.Plane;
const Curve = curves.Curve;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;
const TWO_PI = geometry.TWO_PI;

/// The milestone of sketches whose edges are other curves than lines and arcs: none is
/// planned yet, so a refusal names no milestone.
const NO_MILESTONE = 0;
/// How far beyond the zone a face's box may reach and the face still be passed by
/// without a look, in zones: a pruning, which decides nothing near the zone itself.
const PRUNE_ZONES = 2;
/// The most crossings an edge's cut holds: one between each two of its stations, its two
/// ends and its curve's turns.
const MAX_CUTS = 1 + curve_surface.MAX_TURNS;
/// How far apart the distances of a circle's marks from its axis may lie, in zones, and one
/// circle be run through them all: under the half zone an arc's end may lie off its circle.
const SAME_RADIUS: f64 = 0.5;
/// The most loops a patch whole round a torus's axis has: its two rims.
const MAX_RIMS = 2;
/// How far a piece may stand off the circle it runs round, in minimum feature sizes, and
/// still be bent to its ends (`Section.bent`): what a crossing moves by to its vertex
/// (`Section.exactCut`), and the half zone an arc's end may lie off its circle.
const BENT: f64 = 1.25;

/// The sine of the angle from a crown under which a patch lies along it, on neither side: a rim runs
/// along the crown, the patch square to it, and an end of a part turned across it.
const ALONG_CROWN: f64 = 0.5;

/// The section of `body` (a solid) by the plane `z = height`, as a sheet on `z = 0`: the
/// solid just above the plane (see the file's comment). A plane that misses the solid gives
/// the empty sheet.
pub fn slice(allocator: std.mem.Allocator, body: *const Body, height: f64, options: diagnostics.Options, diag: *Diagnostics) Error!Body {
    try diagnostics.input.finite(diag, "height", height);
    try options.checkCancel();
    try trace.arguments(allocator, &options, "slice", .{ .height = height });
    if (body.kind != .solid) return diag.fail(error.InvalidInput, .{ .code = .empty_input, .label = "the body: a solid" });
    const tol = options.tolerance orelse body.tol;
    var o = Overlay.init(allocator, tol);
    defer o.deinit();
    _ = o.addInput() catch |e| return overlayError(diag, e);
    var section: Section = .{ .allocator = allocator, .body = body, .tol = tol, .plane = Plane.level(height), .o = &o, .diag = diag };
    defer section.deinit();
    section.seams = try smooth_mod.seamsOf(allocator, body);
    section.cuts = try allocator.alloc(?Cut, body.edges.items.len);
    @memset(section.cuts, null);
    section.exact_cuts = try allocator.alloc(?Cut, body.edges.items.len);
    @memset(section.exact_cuts, null);
    section.sides = try allocator.alloc(?Side, body.vertices.items.len);
    @memset(section.sides, null);
    section.gathered = try allocator.alloc(bool, body.faces.items.len);
    @memset(section.gathered, false);
    section.seen = try allocator.alloc(bool, body.coedges.items.len);
    @memset(section.seen, false);
    section.smooth = try Smooth.without(allocator, body, section.seams);
    // The solid's farthest point from the origin, not its box's corners, which a turn moves
    // (find lj), nor its farthest vertex, which the seams move (`Section.farthest`)
    section.scale = @max(try section.farthest(), @abs(height));
    // The pieces' points are the solid's, computed among its coordinates, the height
    // included, and flattened by dropping z: their rounding is that size, which their
    // (x, y) understate for a solid far up the z axis, so the overlay's bands are taken at
    // it (`Overlay.source_size`, as a face flattened into its frame, find fj). At (x, y)
    // alone a keel's two crossings the zone and 1e-12 apart, 3.6e6 up, were welded (the
    // section empty) where in place they were kept (`edge_too_short`), and 1e-12 under
    // the zone apart, 3e5 up, kept where in place they were welded
    o.source_size = section.scale;
    // Each patch sliced on its own, in its first face's storage order: a set no measure orders,
    // its refusals gathered and the first by `Code.outranks` reported
    // (`diagnostics.Refusals`, architecture §4.1)
    var refusals: diagnostics.Refusals = .{};
    var faces = traverse.BodyFaces.init(body);
    while (faces.next() catch return corrupt(diag)) |f| {
        if (section.gathered[@backingInt(f)]) continue;
        try options.checkCancel();
        const mark = diagnostics.Refusals.mark(diag);
        try section.gather(f);
        section.face(f) catch |err| try refusals.caught(diag, mark, err);
    }
    try refusals.settle(diag);
    o.run() catch |e| return overlayError(diag, e);
    try closedOutline(allocator, &o, diag);
    const keep = try allocator.alloc(bool, o.faces.items.len);
    defer allocator.free(keep);
    for (keep, 0..) |*k, f| k.* = o.windingOf(@intCast(f), 0) > 0;
    const at = diag.findings.items.len;
    var sheet = sketch_boolean.build(allocator, tol, &o, keep, diag) catch |err| return tooNarrow(tol, diag, at, err);
    errdefer sheet.deinit();
    try trace.phase(allocator, &options, &sheet, "slice", "section");
    return sheet;
}

/// Where a vertex lies against the plane, decided once (`Section.sideOf`).
const Side = enum { below, on, above };

/// Whether some station of a face or an edge (a vertex of it, a turn of an edge, a sphere's or
/// a torus's own highest or lowest point) lies under the plane beyond the
/// zone, and some over it.
const Sides = struct {
    below: bool = false,
    above: bool = false,

    fn add(self: *Sides, side: Side) void {
        switch (side) {
            .below => self.below = true,
            .above => self.above = true,
            .on => {},
        }
    }

    fn merge(self: *Sides, other: Sides) void {
        self.below = self.below or other.below;
        self.above = self.above or other.above;
    }
};

/// How an edge's stations are read against the plane (`Section.cutBy`): by the zone, the
/// reading every face of the edge shares, or by the sign of their heights, the edge's exact
/// crossings, which a face cut along its surface's exact trace starts from (`exactly`).
const Reading = enum { shared, exact };

/// A place on an edge its crossings are read from: an end, on its vertex's side, or a turn
/// of its curve's height.
const Station = struct { t: f64, p: Vec3, side: Side, height: f64, vertex: bool };

/// An end of a piece of the section: its point, and what that was computed at
/// (`types.Vertex.computed_at`), which the section's corner there keeps.
const End = struct { p: Vec3, computed_at: f64 };

/// An edge as the section reads it: the arcs of one circle joined at smooth vertices together,
/// any other edge alone.
const Strand = struct {
    /// The first of its edges, or of a closed one's the first stored, by which its cuts are
    /// kept.
    first: types.EdgeIndex,
    curve: Curve,
    /// Its range, at whose ends its points `p` are; a closed one's from its highest point.
    t: [2]f64,
    p: [2]Vec3,
    /// What the points `p` were computed at (`types.Vertex.computed_at`).
    computed_at: [2]f64,
    /// Its corners, null where it is closed: a whole circle no corner is on.
    ends: ?[2]types.VertexIndex,
    /// A point of the surface (a pole, an apex).
    degenerate: bool,

    /// Its first end (0) or its last (1).
    fn end(self: *const Strand, i: usize) End {
        return .{ .p = self.p[i], .computed_at = self.computed_at[i] };
    }

    /// What the point it crosses a level plane at is computed at, seen from over the plane as the
    /// section draws it: a curve's own reach; on a line how far its ends lie from the axis up, or
    /// what they were computed at, and as much of their heights as the line leans, which moves the
    /// point aside. At their whole reach a prism 1e4 tall drew sections as doubtful as a corner cut
    /// 1e4 off (find lp).
    fn crossedAt(self: *const Strand) f64 {
        if (self.curve != .line) return self.curve.computedAt();
        const p = self.p;
        const rise = @abs(p[1][2] - p[0][2]);
        const lean = vec.distance2(flat(p[0]), flat(p[1])) / rise;
        return @max(self.computed_at[0], self.computed_at[1], vec.length2(flat(p[0])), vec.length2(flat(p[1])), lean * @max(@abs(p[0][2]), @abs(p[1][2])));
    }
};

/// A strand as a loop of the patch runs it: its way or back, bounding face `f` (of a strand's
/// several the first the loop comes to), and whether the patch has drawn it whole (`runs`).
const Bound = struct {
    strand: types.EdgeIndex,
    ahead: bool,
    f: types.FaceIndex,
    risen: bool = false,

    /// The way into the face from a point of the bound, where the face's normal is `n` and the
    /// curve runs `d1`: the face is on the bound's left.
    fn left(self: Bound, n: Vec3, d1: Vec3) Vec3 {
        return vec.cross(n, if (self.ahead) d1 else vec.neg(d1));
    }
};

/// A place round a torus's tube the patch's section turns on (`tubeWhole`): a rim or a crown.
const TubeStation = struct {
    v: f64,
    over: bool,

    fn before(_: void, a: TubeStation, b: TubeStation) bool {
        return a.v < b.v;
    }
};

/// A station on the plane that is no crossing of its edge, `height` over the plane by its own
/// numbers, whether the edge's cut reads it as over the plane (`Section.strays`), and whether it is a
/// turn of the edge and no corner.
const Passed = struct { t: f64, p: Vec3, height: f64, over: bool, turn: bool };

/// Where an edge crosses the plane: from a station not over it to one over it (`up`), or
/// back, as its parameter grows. `within` is a parameter inside the stretch that crosses,
/// off the curve's turns, where the face's normal tells which of its traces it is on.
const Crossing = struct {
    t: f64,
    at: End,
    up: bool,
    within: f64,
    /// No crossing after all (`Section.exactCut`).
    dropped: bool = false,

    fn before(_: void, a: Crossing, b: Crossing) bool {
        return a.t < b.t;
    }

    fn moveTo(self: *Crossing, place: Place) void {
        self.t = place.t;
        self.at = place.at;
    }
};

/// A place on an edge: an end of it, or a crossing of one of its two cuts, the exact one's
/// number `exact`.
const Place = struct { t: f64, at: End, exact: ?usize = null };

/// Where an edge meets the plane, one answer for every face that has the edge.
const Cut = struct {
    /// The edge lies in the plane: its ends on it, and no turn of it beyond the zone. A pole on it
    /// does.
    lies_in: bool = false,
    /// Its first end is over the plane: with the crossings, which stretches of it are.
    starts_above: bool = false,
    sides: Sides = .{},
    count: u8 = 0,
    items: [MAX_CUTS]Crossing = undefined,
    /// The stations on the plane, which the shared reading passes over within the zone of it.
    passed_count: u8 = 0,
    passed: [2 + curve_surface.MAX_TURNS]Passed = undefined,

    fn crossings(self: *const Cut) []const Crossing {
        return self.items[0..self.count];
    }

    /// Whether the cut has the edge over the plane at parameter `t`, no crossing's.
    fn overAt(self: *const Cut, t: f64) bool {
        var over = self.starts_above;
        for (self.crossings()) |x| over = over != (x.t < t);
        return over;
    }
};

/// An edge walked along its two cuts (`Reading`) together: its stretches between
/// neighbouring crossings of either, and whether each is over the plane by the shared cut
/// and by the exact one. A closed strand is walked round from its first crossing to it again:
/// its start is no place of the solid's, and the stretch it lies in is one. That alone keeps a
/// crossing from being moved past the start: a circle is over the plane in one bump, crossed twice
/// or not at all, by the same two roots in both cuts where both its turns are past the zone, and
/// by none in the shared one where a turn is not. So a stretch the two differ on is the whole bump
/// or all the rest of the circle, and its crossings go together or stay (`Section.exactCut`).
const Walk = struct {
    from: Place,
    /// Where the walk ends.
    until: Place,
    over: [2]bool,
    shared: usize = 0,
    exact: usize = 0,
    /// Of a closed strand, walked round.
    round: bool = false,
    done: bool = false,

    /// `round`: a closed strand's stretch its start lies in.
    const Stretch = struct { from: Place, to: Place, over: [2]bool, round: bool = false };

    fn of(shared: *const Cut, exact: *const Cut, s: Strand) Walk {
        var walk: Walk = .{ .from = .{ .t = s.t[0], .at = s.end(0) }, .until = .{ .t = s.t[1], .at = s.end(1) }, .over = .{ shared.starts_above, exact.starts_above } };
        if (s.ends != null or shared.count + exact.count == 0) return walk;
        walk.until = walk.next(shared, exact).?.to;
        walk.until.t += TWO_PI;
        walk.round = true;
        return walk;
    }

    /// The next stretch. Of two crossings at one place the shared comes first.
    fn next(self: *Walk, shared: *const Cut, exact: *const Cut) ?Stretch {
        if (self.done) return null;
        const over = self.over;
        const from = self.from;
        const ti = if (self.shared < shared.count) shared.items[self.shared].t else std.math.inf(f64);
        const tj = if (self.exact < exact.count) exact.items[self.exact].t else std.math.inf(f64);
        if (self.shared == shared.count and self.exact == exact.count) {
            self.done = true;
            return .{ .from = from, .to = self.until, .over = over, .round = self.round };
        } else if (ti <= tj) {
            self.from = .{ .t = ti, .at = shared.items[self.shared].at };
            self.shared += 1;
            self.over[0] = !self.over[0];
        } else {
            self.from = .{ .t = tj, .at = exact.items[self.exact].at, .exact = self.exact };
            self.exact += 1;
            self.over[1] = !self.over[1];
        }
        return .{ .from = from, .to = self.from, .over = over };
    }
};

/// A crossing of a face's boundary with the plane as the face's section has it: the
/// section's piece starts there where the boundary goes under the plane and ends where it
/// comes over it (the piece runs with the material on its left, `n_plane × n_face`, the
/// boundary with the face on its left).
const Mark = struct {
    p: Vec3,
    /// What `p` was computed at (`types.Vertex.computed_at`).
    computed_at: f64,
    start: bool,
    /// A point of the face's boundary beside `p` and the way the section runs there.
    at: Vec3,
    way: Vec3,
    /// The way into the face from its boundary there (`Section.inward`).
    into: Vec3,
    /// Whether the edge is straight: on a lying cylinder a generator, which either of the
    /// trace's two lines may end on (`Section.settleRulings`).
    ruling: bool,
    /// Taken by a run of the face's edges in the plane (`Section.runs`).
    taken: bool = false,
    /// Along the trace it lies on, in the section's way (`chain`, `circleChain`), and how many
    /// starts more than ends come before it there (`inOrder`).
    s: f64 = 0,
    open: i32 = 0,

    fn end(self: Mark) End {
        return .{ .p = self.p, .computed_at = self.computed_at };
    }

    fn before(_: void, a: Mark, b: Mark) bool {
        return a.s < b.s;
    }
};

/// A strand of a loop as the runs in the plane walk it: whether it lies in the plane, and its
/// first and last marks where they stand at its two ends.
const Step = struct { bound: usize, lies_in: bool, first: ?usize = null, last: ?usize = null };

/// A circle of the plane's trace on a face, the way the section runs round it, and how far
/// the surface's own trace lies from it (`surface_surface.Trace.aside`).
const Round = struct { c: Vec3, r: f64, ccw: bool, aside: f64 = 0 };

/// The trace a face's pieces between its marks run along, as `Section.strays` asks of it: a
/// circle, the `k`th of the face's (`takeRound`), in it `whole` where no mark says otherwise,
/// or a line running `dir`, a plane's or one of the two of a lying cylinder of radius
/// `of_two`.
const Along = union(enum) {
    round: OnRound,
    line: OnLine,

    const OnRound = struct { along: Round, axis: Axis, k: usize, whole: bool };
    const OnLine = struct { dir: Vec3, of_two: ?f64 };
};

/// The axis the circles of a face's trace run about, the surface's own: through `c` along the
/// unit `z`. Never a trace circle's centre, which leans off it: a ring with a hole 1e-4 wide,
/// leaning a tenth of the zone over its radius of 17.6, had its trace's centre 1e-3 from its
/// axis, further than the hole's rim is, and its marks there told the wrong way round: the rest
/// of the turn was the section (the review of 2026-12-26). A sphere's is the plane's normal.
const Axis = struct {
    c: Vec3,
    z: Vec3,
    /// Of a torus, the radius of its two crowns, between its trace's outer circle and its inner.
    crown: ?f64 = null,

    /// `surface`'s, its trace circles; null where it has none.
    fn of(surface: surfaces.Surface, plane: Plane) ?Axis {
        return switch (surface) {
            .sphere => |s| .{ .c = s.frame.origin, .z = plane.n },
            .torus => |t| .{ .c = t.frame.origin, .z = t.frame.z, .crown = t.major },
            inline .cylinder, .cone => |s| .{ .c = s.frame.origin, .z = s.frame.z },
            .plane, .extrusion, .revolution, .nurbs => null,
        };
    }

    /// From the axis straight to `p`.
    fn out(self: Axis, p: Vec3) Vec3 {
        const d = vec.sub(p, self.c);
        return vec.addScaled(d, self.z, -vec.dot(d, self.z));
    }

    /// Whether point `p` of a bound of the surface's patch, which lies `into` from it, is on circle
    /// `k` of its trace, or would be were it in the plane: of a torus's two, 0 the outer and 1 the
    /// inner, by its side of the crowns; of any other surface the one. At a crown to rounding, as all
    /// along a tube rounded up to it, by the side the patch is on: told by rounding, a leaning ring's
    /// rim there crossed the plane once on each circle or both times on the one the patch has not,
    /// and the slice was refused (the conditions' audit of 2027-01-01). Where the patch lies along
    /// the crown, on neither side of it (`alongCrown`), the point is on both.
    fn holds(self: Axis, tol: Tolerance, k: usize, p: Vec3, into: Vec3) bool {
        const crown = self.crown orelse return true;
        const off = self.out(p);
        const from = vec.length(off);
        if (!canonical.tieToRounding(tol, from, crown)) return (from < crown) == (k == 1);
        return self.alongCrown(p, into) or (vec.dot(off, into) < 0) == (k == 1);
    }

    /// Whether the patch lies along the surface's crown from `p`, a point of a bound of it `into` from
    /// which it lies: `p` is on an end of a part turned about the axis, not on a rim.
    fn alongCrown(self: Axis, p: Vec3, into: Vec3) bool {
        const off = self.out(p);
        return self.crown != null and @abs(vec.dot(off, into)) < vec.length(off) * vec.length(into) * ALONG_CROWN;
    }

    /// Whether `way` at `p` turns counter-clockwise about it, seen from over `plane`.
    fn runsCcw(self: Axis, plane: Plane, p: Vec3, way: Vec3) bool {
        return vec.dot(vec.cross(plane.n, self.out(p)), way) > 0;
    }
};

const Section = struct {
    allocator: std.mem.Allocator,
    body: *const Body,
    tol: Tolerance,
    plane: Plane,
    o: *Overlay,
    diag: *Diagnostics,
    /// The edges that bound nothing: one curved surface on both sides (`smooth.seamsOf`).
    seams: []bool = &.{},
    /// Whether each face is in a patch already, and each coedge in a patch's loop (`gather`).
    gathered: []bool = &.{},
    seen: []bool = &.{},
    /// Each strand's cut, once computed, by its first edge.
    cuts: []?Cut = &.{},
    /// Each strand's exact cut, once a face is cut by it (`exactCut`).
    exact_cuts: []?Cut = &.{},
    /// Each vertex's side of the plane, once decided.
    sides: []?Side = &.{},
    /// The size of the coordinates the heights are taken among, for D27's band.
    scale: f64 = 0,
    /// The solid's vertices where two arcs of one circle meet and nothing else but seams ends.
    smooth: Smooth = .{ .arriving = &.{}, .leaving = &.{} },
    /// The current patch: its faces, its bounds loop by loop, and where each loop's end; and a
    /// loop of coedges as it is walked. A vertex that is a loop of its own is a point of its face
    /// as any other, no higher than its bounds or its crowns are.
    faces: std.ArrayList(types.FaceIndex) = .empty,
    bounds: std.ArrayList(Bound) = .empty,
    loops: std.ArrayList(usize) = .empty,
    ring: std.ArrayList(types.CoedgeIndex) = .empty,
    /// The current patch's marks, those of one trace of it, and a loop's strands.
    marks: std.ArrayList(Mark) = .empty,
    traced: std.ArrayList(Mark) = .empty,
    steps: std.ArrayList(Step) = .empty,
    /// The current patch's bounds in the plane its runs take (`runs`).
    risen: std.ArrayList(usize) = .empty,

    fn deinit(self: *Section) void {
        self.allocator.free(self.seams);
        self.allocator.free(self.gathered);
        self.allocator.free(self.seen);
        self.faces.deinit(self.allocator);
        self.bounds.deinit(self.allocator);
        self.loops.deinit(self.allocator);
        self.ring.deinit(self.allocator);
        self.allocator.free(self.cuts);
        self.allocator.free(self.exact_cuts);
        self.allocator.free(self.sides);
        self.smooth.deinit(self.allocator);
        self.marks.deinit(self.allocator);
        self.traced.deinit(self.allocator);
        self.steps.deinit(self.allocator);
        self.risen.deinit(self.allocator);
    }

    /// How far from the origin the solid reaches: its farthest point, a length of the shape
    /// alone, which neither a turn about the origin nor the seams' places change (D7: a seam
    /// decides nothing). It is a vertex, or a point of an edge or a face curved outward from
    /// the origin: along a plane, a cylinder and a cone the farthest is on the boundary.
    ///
    /// At the vertices alone, a disc's extrusion had the size its seams gave it, which lie at
    /// ±x of the centre however the disc is turned about the origin: a radius of 19 about a
    /// point 20 out, sliced the zone and half a band at 39 under its top, was made in 18 turns
    /// of 40 and refused `at_tolerance` in 22. At every circle's reach (`check.extentOf`), an
    /// arc of radius 1e4 a unit long read its corners' heights at 1e4 (find le); nor does only
    /// a circle with a seam vertex count whole, for an arc between two corners has one in
    /// the frames that put its seam between them and none in the others. No less than where its
    /// lines and planes are computed: the end cut from a long bar keeps the bar's (find pb).
    fn farthest(self: *Section) Error!f64 {
        const body = self.body;
        const g = &body.geometry;
        var size: f64 = 0;
        for (body.vertices.items) |v| {
            if (!v.tombstone) size = @max(size, vec.length(g.point(v.point)));
        }
        for (body.edges.items) |e| {
            if (e.flags.tombstone) continue;
            switch (g.curve(e.curve)) {
                .circle => |circle| {
                    // The end of the diameter through the origin's foot, the far one
                    const t = circle.project(vec.ZERO3) + std.math.pi;
                    if (geometry.atOrAfter(t, e.t0) <= e.t1) size = @max(size, vec.length(circle.eval(t)));
                },
                // No solid has one yet (M5): its curve's reach, which holds every point of it
                .ellipse => |ellipse| size = @max(size, check.curveReach(.{ .ellipse = ellipse }, vec.ZERO3)),
                // Where a line a cut kept is computed, as the booleans read it (`check.computedAt`)
                .line => if (!e.flags.seam) {
                    size = @max(size, g.curve(e.curve).computedAt());
                },
                .nurbs => {},
            }
        }
        var faces = traverse.BodyFaces.init(body);
        while (faces.next() catch return corrupt(self.diag)) |f| {
            if (g.surface(body.face(f).surface) == .plane) size = @max(size, g.surface(body.face(f).surface).computedAt());
            const p = farthestOf(g.surface(body.face(f).surface)) orelse continue;
            const far = vec.length(p);
            if (far > size and try in_face.byLoops(body, f, p, null, self.diag) != .outside) size = far;
        }
        return size;
    }

    /// The patch face `f` is in: every face joined to it across seams (`smooth.seamsOf`), and its bounds,
    /// each loop's strands in their order, a seam in the way stepped across.
    fn gather(self: *Section, f: types.FaceIndex) Error!void {
        const body = self.body;
        self.faces.clearRetainingCapacity();
        self.bounds.clearRetainingCapacity();
        self.loops.clearRetainingCapacity();
        self.gathered[@backingInt(f)] = true;
        try self.faces.append(self.allocator, f);
        var i: usize = 0;
        while (i < self.faces.items.len) : (i += 1) {
            var loops = traverse.Loops.init(body, self.faces.items[i]);
            while (loops.next() catch return corrupt(self.diag)) |l| {
                var it = traverse.Coedges.init(body, l);
                while (it.next() catch return corrupt(self.diag)) |c| {
                    if (!self.seams[@backingInt(body.coedge(c).edge)]) continue;
                    const g = body.loop(body.coedge(body.coedge(c).partner).loop).face;
                    if (self.gathered[@backingInt(g)]) continue;
                    self.gathered[@backingInt(g)] = true;
                    try self.faces.append(self.allocator, g);
                }
            }
        }
        for (self.faces.items) |g| {
            var loops = traverse.Loops.init(body, g);
            while (loops.next() catch return corrupt(self.diag)) |l| {
                var it = traverse.Coedges.init(body, l);
                while (it.next() catch return corrupt(self.diag)) |c| {
                    if (self.seen[@backingInt(c)] or self.seams[@backingInt(body.coedge(c).edge)]) continue;
                    try self.bindLoop(c);
                }
            }
        }
    }

    /// The patch's loop through coedge `c`, its strands into `bounds`.
    fn bindLoop(self: *Section, c: types.CoedgeIndex) Error!void {
        const body = self.body;
        self.ring.clearRetainingCapacity();
        var next = c;
        while (true) {
            self.seen[@backingInt(next)] = true;
            try self.ring.append(self.allocator, next);
            next = body.coedge(next).next;
            var stepped: usize = 0;
            while (self.seams[@backingInt(body.coedge(next).edge)]) : (stepped += 1) {
                if (stepped > body.coedges.items.len) return corrupt(self.diag);
                next = body.coedge(body.coedge(next).partner).next;
            }
            if (next == c) break;
            if (self.seen[@backingInt(next)]) return corrupt(self.diag);
        }
        const ring = self.ring.items;
        // From a strand's first coedge, one no smooth vertex starts; none on a closed strand
        const from = for (ring, 0..) |x, i| {
            if (!self.smooth.at(body.coedgeStart(x))) break i;
        } else null;
        for (0..if (from == null) 1 else ring.len) |i| {
            const x = ring[((from orelse 0) + i) % ring.len];
            if (from != null and self.smooth.at(body.coedgeStart(x))) continue;
            const coedge = body.coedge(x);
            const edge = body.edge(coedge.edge);
            const f = body.loop(coedge.loop).face;
            // A ball's pole is a point of it as any other, and where a real edge ends at it that
            // edge's end; an apex is a corner of the solid
            if (edge.flags.degenerate and body.face(f).surface.kind == .sphere) continue;
            try self.bounds.append(self.allocator, .{ .strand = self.firstOf(coedge.edge), .ahead = coedge.same_sense, .f = f });
        }
        try self.loops.append(self.allocator, self.bounds.items.len);
    }

    /// The first edge of the strand edge `e` is in (`Strand.first`).
    fn firstOf(self: *const Section, e: types.EdgeIndex) types.EdgeIndex {
        return types.EdgeIndex.of(self.smooth.firstOf(self.body, @backingInt(e)));
    }

    /// The strand whose first edge is `first`.
    fn strandOf(self: *const Section, first: types.EdgeIndex) Error!Strand {
        const body = self.body;
        const edges = body.edges.items;
        const i: u32 = @backingInt(first);
        const edge = edges[i];
        const curve = body.geometry.curve(edge.curve);
        var last = i;
        var t1 = edge.t1;
        while (self.smooth.arrivingAt(edges[last].end) == last) {
            last = self.smooth.leavingAt(edges[last].end);
            if (last == i) break;
            t1 += edges[last].t1 - edges[last].t0;
        }
        // Of several edges its first starts at a corner, unless they close
        if (!self.smooth.at(edge.start)) return .{
            .first = first,
            .curve = curve,
            .t = .{ edge.t0, t1 },
            .p = .{ body.point(edge.start), body.point(edges[last].end) },
            .computed_at = .{ body.vertex(edge.start).computed_at, body.vertex(edges[last].end).computed_at },
            .ends = .{ edge.start, edges[last].end },
            .degenerate = edge.flags.degenerate,
        };
        // From the highest point; a level circle, which has none, from its vertex
        const turns = try curve_surface.turns(curve, edge.t0, edge.t0 + 1.5 * TWO_PI, self.plane, self.diag);
        const from = for (turns.slice()) |turn| {
            if (turn.highest) break turn.t;
        } else edge.t0;
        const p = curve.eval(from);
        return .{ .first = first, .curve = curve, .t = .{ from, from + TWO_PI }, .p = .{ p, p }, .computed_at = .{ 0, 0 }, .ends = null, .degenerate = false };
    }

    /// The patch's share of the section, `f` its first face, by its stations (`Sides`):
    /// nothing where none is over the plane; where none is under it, its edges lying in the
    /// plane, each run as its coedge runs (the face, on the coedge's left, rises from it); and
    /// where it crosses the plane, the pieces between its marks (`crossing`). On the plane is
    /// decided once per vertex and per turn, so a face within the zone of the plane, and a
    /// planar one nearly parallel to it, is read by where its stations are, never by its slope
    /// or by the distance of a trace: a sliver's bottom 1e-6 rad off the plane, its back edge
    /// under it and its front and a hole's floor on it, has no piece (find it).
    ///
    /// Its box only prunes, `PRUNE_ZONES` from the plane. Its trace is asked for only where it
    /// crosses, but on a free-form surface, whose extremes nothing here tells (`planeSurface`
    /// refuses it): a cone across the plane, only touching it, has no trace to refuse.
    fn face(self: *Section, f: types.FaceIndex) Error!void {
        const body = self.body;
        var box = geometry.Box3.empty;
        for (self.faces.items) |g| box = box.merge(bbox.faceBounds(body, g) catch return corrupt(self.diag));
        if (box.isEmpty()) return;
        const prune = PRUNE_ZONES * self.tol.zone;
        if (box.max[2] < self.plane.d - prune or box.min[2] > self.plane.d + prune) return;
        var sides = try self.boundarySides();
        const surface = body.geometry.surface(body.face(f).surface);
        // The size of the patch in its surface's own frame, the same however the body is turned
        // and wherever its seams are (`joinedBox`), else its box's in the world's axes
        const own = self.joinedBox(surface);
        const extent = surface_surface.ownExtent(surface, own) orelse vec.distance(box.min, box.max);
        const region: surface_surface.Region = .{ .near = vec.scale(vec.add(box.min, box.max), 0.5), .extent = extent, .scale = self.scale, .along = surface_surface.ownLength(surface, own), .round = self.roundOf(surface) };
        var traced: ?surface_surface.Trace = null;
        switch (surface) {
            .plane => try self.steepEnough(f, sides),
            .sphere => |sphere| try self.crownSides(sphere.frame, 0, sphere.r, &sides),
            .torus => |torus| try self.crownSides(torus.frame, torus.major, torus.minor, &sides),
            .cylinder, .cone => {},
            .extrusion, .revolution, .nurbs => traced = surface_surface.planeSurface(self.plane, surface, region, self.tol, self.diag) catch |e| return self.refused(e, f),
        }
        if (!sides.above) return;
        if (!sides.below) return self.risingEdges();
        if (surface != .plane and traced == null) traced = surface_surface.planeSurface(self.plane, surface, region, self.tol, self.diag) catch |e| return self.refused(e, f);
        return self.crossing(f, if (traced) |*t| t else null, surface);
    }

    /// The angles about its axis the patch, of `surface`, goes from and to; null where it
    /// goes all the way. Nobody reads it of a surface without an axis.
    fn roundOf(self: *const Section, surface: surfaces.Surface) ?[2]f64 {
        const joined = self.joinedBox(surface);
        if (joined.isEmpty()) return null;
        const span = joined.max[0] - joined.min[0];
        return if ((TWO_PI - span) * self.scale <= canonical.largestBand(self.tol)) null else .{ joined.min[0], joined.max[0] };
    }

    /// The UV box of the patch, of `surface`: its faces' boxes joined across the seams between
    /// them, each turned to lie beside those so far. Each face is a neighbour of one before it
    /// (`gather`), so the turn is told.
    fn joinedBox(self: *const Section, surface: surfaces.Surface) geometry.Box2 {
        // How many of its two parameters are angles: none, the turn about the axis, the tube's too
        const angles: usize = switch (surface) {
            .plane, .extrusion, .revolution, .nurbs => 0,
            .cylinder, .cone, .sphere => 1,
            .torus => 2,
        };
        var out = geometry.Box2.empty;
        for (self.faces.items) |f| {
            var box = self.body.face(f).uv_box;
            if (box.isEmpty()) return .empty;
            if (!out.isEmpty()) for (0..angles) |k| {
                const by = @round((out.min[k] + out.max[k] - box.min[k] - box.max[k]) / (2 * TWO_PI)) * TWO_PI;
                box.min[k] += by;
                box.max[k] += by;
            };
            out = out.merge(box);
        }
        return out;
    }

    /// The sides of the plane the patch's boundary has stations on.
    fn boundarySides(self: *Section) Error!Sides {
        var sides: Sides = .{};
        for (self.bounds.items) |b| sides.merge((try self.cutOf(b.strand)).sides);
        return sides;
    }

    /// Adds the highest and lowest points of a torus to its patch's sides, where the patch holds
    /// them, `major` and `minor` its radii about its axis `frame.z` and of its tube; a sphere is the
    /// one whose tube is centred on the axis (`major` 0). They are the only heights that turn inside
    /// a patch: along a plane, a cylinder or a cone the height is linear on each ruling and turns
    /// only on the boundary. Asked only where the boundary leaves it open, and on the boundary the
    /// strand there has the point's own turn or corner.
    ///
    /// They stand `minor` over and under the tube's centre, on the half plane of the axis the
    /// surface leans over the plane to and the one it leans from, where that centre is `major` times
    /// the lean over or under the axis's. Of a level torus every point of two circles is as high:
    /// one is read, and where a part turned about the axis has it not, its end arcs have others.
    /// Read at the axis, the crown of a ring leaning within the zone was a touch where one side of it
    /// stood 1.35 zones over the plane, and its trace had to be asked for first, to refuse a
    /// ring that leans past it, crossing the plane or not.
    fn crownSides(self: *Section, frame: geometry.Frame, major: f64, minor: f64, sides: *Sides) Error!void {
        const n = self.plane.n;
        // Across the axis by its frame: `n` less its part along the axis is, of an axis along `n` to
        // rounding, a rounding any way, along the axis too
        const off = vec.add(vec.scale(frame.x, vec.dot(n, frame.x)), vec.scale(frame.y, vec.dot(n, frame.y)));
        const lean = vec.length(off);
        const to = if (lean > 0) vec.scale(off, 1 / lean) else frame.x;
        // How far from the axis they are; past it is no point of a lens, whose tube is centred there
        if (major + minor * lean < 0) return;
        // The points are the crowns of a circle about the centre through or round them
        const scale = self.crownScale(.{ .circle = curves.Circle.inPlane(frame.origin, frame.z, @abs(major) + minor) });
        for ([_]f64{ 1, -1 }) |way| {
            if (if (way > 0) sides.above else sides.below) continue;
            const height = self.plane.height(frame.origin) + way * (major * lean + minor);
            if (way * height <= 0) continue;
            const p = vec.addScaled(vec.addScaled(frame.origin, to, way * major), n, way * minor);
            if (try self.onBounds(p)) continue;
            const inside = try self.holding(p) orelse continue;
            sides.add(try self.sideAt(height, scale, .of(.face, @backingInt(inside)), "a sphere's or a torus's highest or lowest point the zone from the slicing plane to within rounding: a touch or a crossing, either could be computed"));
        }
    }

    /// The face of the patch that holds `p`, a point of its surface and none of its bounds'
    /// (`onBounds`); null where the patch does not hold it. A face holds what is within the zone of
    /// an edge of it: past `onBounds` that edge is none of the patch's bounds but one it joins two
    /// faces across, or a pole, and there `p` may lie between the faces, in the loops of neither. By
    /// the loops alone a ball turned from an arc about a centre 1e-13 past its axis, whose faces
    /// end as far short of the pole, had no highest point, and its slices were empty.
    fn holding(self: *Section, p: Vec3) Error!?types.FaceIndex {
        for (self.faces.items) |f| {
            if (try in_face.classify(self.body, f, p, in_face.uvOf(self.body, f, p), self.tol.zone, self.diag) != .outside) return f;
        }
        return null;
    }

    /// Whether point `p` of a sphere or a torus is a point of the patch's bounds.
    fn onBounds(self: *Section, p: Vec3) Error!bool {
        for (self.bounds.items) |b| {
            const s = try self.strandOf(b.strand);
            if (self.tol.samePoint(s.p[0], p) or self.tol.samePoint(s.p[1], p)) return true;
            if (s.curve != .circle) continue;
            const t = s.curve.circle.project(p);
            const on = t + @ceil((s.t[0] - t) / TWO_PI) * TWO_PI;
            if (on <= s.t[1] and self.tol.samePoint(s.curve.eval(on), p)) return true;
        }
        return false;
    }

    /// Whether every bound of the patch, of a torus about `axis`, is a rim: an arc about the axis,
    /// or a pole, where the tube meets the axis (a lens's, an apple's), a rim of no radius with
    /// no circle to ask. A part turned about the axis has its end arcs, about the tube, too.
    fn rimsOnly(self: *Section, axis: Vec3) Error!bool {
        for (self.bounds.items) |b| {
            const s = try self.strandOf(b.strand);
            if (s.degenerate) continue;
            if (s.curve != .circle or @abs(vec.dot(s.curve.circle.normal(), axis)) < 0.5) return false;
        }
        return true;
    }

    /// Whether the patch, of `torus`, has points at angle `v` about its tube.
    fn holdsTubeAngle(self: *const Section, torus: surfaces.Torus, v: f64) bool {
        // Between two faces of the patch their boxes' rounding leaves no gap
        const slack = canonical.largestBand(self.tol) / torus.minor;
        for (self.faces.items) |f| {
            const box = self.body.face(f).uv_box;
            const turns = @ceil((box.min[1] - slack - v) / TWO_PI);
            if (v + turns * TWO_PI <= box.max[1] + slack) return true;
        }
        return false;
    }

    /// Whether each of the two circles a plane along its axis cuts from a torus, the outer and
    /// the inner, is whole in the patch where no strand crosses it. Neither is in a patch part
    /// turned about the axis, whose ends cross both. In one whole round it, bounded by its rims
    /// alone, a circle is where the plane passes between two neighbours of the rims and the
    /// crowns, in their order round the tube, on that side of the crowns; a crown the patch has
    /// not only parts a stretch outside it in two. By the heights' signs,
    /// as the exact crossings are read (`exactly`), which draws a rim standing on the other side
    /// of the plane by them. Seams crossed the circles once for it, each at a height of its own.
    /// A hole's bounds have no place in that order, and a patch with one is refused: taken for a
    /// part turned, it had neither circle, and its share of the section was left out unsaid.
    fn tubeWhole(self: *Section, torus: surfaces.Torus) Error![2]bool {
        var whole = [2]bool{ false, false };
        // The ends of a part turned cross both circles
        if (self.roundOf(.{ .torus = torus }) != null) return whole;
        if (self.loops.items.len > MAX_RIMS or !try self.rimsOnly(torus.frame.z)) return self.diag.fail(error.NotImplemented, .{ .code = .not_implemented, .entity = .of(.face, @backingInt(self.faces.items[0])), .label = "a section of a torus's face with a hole in it", .threshold = NO_MILESTONE });
        const up = std.math.sign(vec.dot(self.plane.n, torus.frame.z));
        var list: [MAX_RIMS + 2]TubeStation = undefined;
        var count: usize = 0;
        for ([_]f64{ 1, -1 }) |way| {
            list[count] = .{ .v = @mod(way * std.math.pi / 2.0, TWO_PI), .over = self.plane.height(torus.frame.origin) + way * up * torus.minor > 0 };
            count += 1;
        }
        var begin: usize = 0;
        for (self.loops.items) |end| {
            const b = self.bounds.items[begin];
            begin = end;
            const s = try self.strandOf(b.strand);
            list[count] = .{ .v = @mod(tubeAngle(torus, s.p[0]), TWO_PI), .over = (try self.exactCut(b.strand)).starts_above };
            count += 1;
        }
        const stations = list[0..count];
        std.mem.sort(TubeStation, stations, {}, TubeStation.before);
        for (stations, 0..) |a, i| {
            const b = stations[(i + 1) % count];
            const middle = a.v + @mod(b.v - a.v, TWO_PI) / 2;
            if (a.over == b.over or !self.holdsTubeAngle(torus, middle)) continue;
            const k = @intFromBool(@cos(middle) < 0);
            whole[k] = !whole[k];
        }
        return whole;
    }

    /// Refuses planar face `f` when it crosses the plane, a station of it beyond the zone on
    /// each side, parallel to it within the angular tolerance: the faces about a vertex on
    /// the plane within the zone, as far as `2 zone / sin θ` from the face's trace, put the
    /// section's boundary there while the face puts it on its trace, and no outline holds
    /// both (`planar_faces.refuseCrossingParallel`, as the boolean refuses two such faces
    /// crossing along where they meet; the slicing plane, unbounded, meets the face over
    /// all of it). A wedge 6e-5 thick, its bottom 6.3e-5
    /// rad off the plane, a vertex 6.5e-6 under the plane and 0.12 from the bottom's trace:
    /// the section was left open, no area, where the solid holds material (the solids
    /// oracle's slice on 9015ab26, ea). A curved edge's turns are stations as its vertices
    /// are: a sphere's wedge's half disc tilted 1e-3 rad, its corners under the plane and
    /// its bulge over it, crosses the plane too (the audit of curved edges, 2026-12-11).
    fn steepEnough(self: *Section, f: types.FaceIndex, sides: Sides) Error!void {
        const n = planar_faces.frameOf(self.body, f).?.z;
        const parallel = planar_faces.parallelPlanes(n, self.plane.n, self.tol);
        const crosses: canonical.Verdict = if (sides.below and sides.above) .same else .apart;
        return planar_faces.refuseCrossingParallel(parallel, crosses, n, self.plane.n, self.tol, .of(.face, @backingInt(f)), self.diag);
    }

    /// A refusal of `planeSurface`'s, its finding naming face `f`.
    fn refused(self: *Section, err: Error, f: types.FaceIndex) Error {
        if (self.diag.findings.items.len > 0) self.diag.findings.items[self.diag.findings.items.len - 1].entity = .of(.face, @backingInt(f));
        return err;
    }

    /// The size the height of a crown of `curve` is rounded at, an edge's own turn, or, `curve` a
    /// circle through them, a sphere's or a torus's highest or lowest points: the curve's reach,
    /// from which it is computed (`curve_surface.curveScale`), and the solid's.
    fn crownScale(self: *const Section, curve: Curve) f64 {
        return @max(self.scale, curve_surface.curveScale(curve, self.plane));
    }

    /// Corner `v`'s side of the plane, decided once: on it within the zone, D27's band
    /// about the zone refused (`at_tolerance`), else below or above. A corner is read at the
    /// solid's own size however far its arcs' centres are (find le), or at what it was computed
    /// from where that is larger (`types.Vertex.computed_at`): crossed with a far circle it is off
    /// by that circle's rounding, and one the zone from the plane was on it in some turns of the
    /// solid and over it in others (find lp). A vertex where only arcs of
    /// one circle and seams end is no corner and has no side: it is a point of its strand.
    fn sideOf(self: *Section, v: types.VertexIndex) Error!Side {
        const i = @backingInt(v);
        if (self.sides[i]) |side| return side;
        const side = try self.sideAt(self.plane.height(self.body.point(v)), @max(self.scale, self.body.vertex(v).computed_at), .of(.vertex, i), "a vertex the zone from the slicing plane to within rounding: on it or not, either could be computed");
        self.sides[i] = side;
        return side;
    }

    /// The side of a corner in `ends` as high as a crown `height` over the plane to rounding, its
    /// `band`, as its vertex was decided: a crown the zone from the plane to rounding is on it.
    /// Null where no end is so high. Of two, one on the plane and one not, either's: between a
    /// corner on the plane and one over it the strand crosses at the corner on it, and between one
    /// on it and one under it not at all, whichever of the two sides the turn between them has.
    fn cornerSide(self: *Section, height: f64, band: f64, ends: [2]types.VertexIndex) Error!?Side {
        for (ends) |v| {
            if (@abs(self.plane.height(self.body.point(v)) - height) <= band) return try self.sideOf(v);
        }
        return null;
    }

    /// The side of the plane a point `height` over it lies on, its height rounded at
    /// `scale`: on it within the zone, D27's band about the zone refused (`at_tolerance`,
    /// naming `entity` with `label`), else below or above: a vertex's (`sideOf`), a
    /// sphere's or a torus's highest or lowest point's (`crownSides`). A curve's turn is read by
    /// the same comparison, its band asked only where it decides (`turnSide`).
    fn sideAt(self: *Section, height: f64, scale: f64, entity: diagnostics.EntityRef, label: []const u8) Error!Side {
        return switch (canonical.verdict(&.{canonical.Comparison.distance(@abs(height), self.tol.zone, scale)})) {
            .same => .on,
            .apart => signOf(height),
            .at_tolerance => |c| self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = entity, .label = label, .measured = c.measured, .threshold = c.limit }),
        };
    }

    /// The cut by the zone of the strand whose first edge is `first`, computed on the first ask
    /// and read by the patch either side of it.
    fn cutOf(self: *Section, first: types.EdgeIndex) Error!Cut {
        const i = @backingInt(first);
        if (self.cuts[i]) |cut| return cut;
        const cut = try self.cutBy(try self.strandOf(first), .shared);
        self.cuts[i] = cut;
        return cut;
    }

    /// Strand `s`'s cut, read by `reading`. Its stations are its corners, each on its vertex's
    /// side (`sideOf`: never the curve's own end, which lies off the vertex by up to the
    /// tolerance), and its curve's turns, each on the side of its own height; a closed one's its
    /// turns alone. A turn at a corner is that corner's point and has no side of its own; a turn
    /// on the plane decides nothing, the strip between it and the plane within the zone, and is
    /// passed over. The stations left are read as over the plane or not, a corner on it not (the
    /// section is the solid just above): between two that differ the strand crosses once, at
    /// the corner where the one not over the plane is a corner on it, else at the curve's
    /// root between them.
    ///
    /// So a corner on the plane is one crossing however shallow the curve leaves it, the
    /// curve's own root beside it the same crossing until it turns past the zone; past it,
    /// the turn is a station and the far crossing the strand's second. OCCT's pave filler does
    /// the same with a vertex it put on the face: a common point of the edge and the face
    /// beside it makes no new vertex, the vertex's tolerance grown to cover it
    /// (`BOPAlgo_PaveFiller::PerformEF`), and the pair is intersected once for both faces.
    ///
    /// A vertex where a seam alone ends is no station. Read as a corner, one 0.99 zones over the
    /// plane beside a crown 1.01 zones over it was the crossing, and a lying cylinder's slice
    /// ended at its seam, 0.57 of its width (find ma).
    fn cutBy(self: *Section, s: Strand, reading: Reading) Error!Cut {
        var stations: [2 + curve_surface.MAX_TURNS]Station = undefined;
        var count: usize = 0;
        if (s.ends) |ends| {
            for (ends, s.p, s.t, [_]usize{ 0, 1 }) |v, p, t, i| {
                const height = self.plane.height(p);
                stations[i] = .{ .t = t, .p = p, .height = height, .vertex = true, .side = switch (reading) {
                    .shared => try self.sideOf(v),
                    .exact => signOf(height),
                } };
            }
            const last = stations[1];
            const turns = try curve_surface.turns(s.curve, s.t[0], s.t[1], self.plane, self.diag);
            count = 1;
            for (turns.slice()) |turn| {
                const p = s.curve.eval(turn.t);
                if (self.tol.samePoint(p, s.p[0]) or self.tol.samePoint(p, s.p[1])) continue;
                stations[count] = .{ .t = turn.t, .p = p, .height = turn.height, .vertex = false, .side = signOf(turn.height) };
                count += 1;
            }
            stations[count] = last;
            count += 1;
        } else {
            // From its highest point round to it again; all of a level circle is as high
            const turns = try curve_surface.turns(s.curve, s.t[0] - 1, s.t[1] + 1, self.plane, self.diag);
            for (turns.slice()) |turn| {
                stations[count] = .{ .t = turn.t, .p = s.curve.eval(turn.t), .height = turn.height, .vertex = false, .side = signOf(turn.height) };
                count += 1;
            }
            if (count == 0) for (s.t) |t| {
                const p = s.curve.eval(t);
                const height = self.plane.height(p);
                stations[count] = .{ .t = t, .p = p, .height = height, .vertex = false, .side = signOf(height) };
                count += 1;
            };
        }
        if (reading == .shared) for (0..count) |i| {
            if (!stations[i].vertex) stations[i].side = try self.turnSide(s, stations[0..count], i);
        };
        var cut: Cut = .{ .starts_above = stations[0].side == .above };
        for (stations[0..count]) |x| cut.sides.add(x.side);
        cut.lies_in = !cut.sides.below and !cut.sides.above;
        var from = stations[0];
        for (stations[1..count]) |to| {
            if (!to.vertex and to.side == .on) continue;
            defer from = to;
            if ((from.side == .above) == (to.side == .above)) continue;
            cut.items[cut.count] = try self.crossingOf(s, from, to);
            cut.count += 1;
        }
        for (stations[0..count]) |x| {
            if (x.side != .on) continue;
            cut.passed[cut.passed_count] = .{ .t = x.t, .p = x.p, .height = x.height, .over = !x.vertex and cut.overAt(x.t), .turn = !x.vertex };
            cut.passed_count += 1;
        }
        return cut;
    }

    /// The side of turn `i` of `stations`, a point inside strand `s`: its own height's, rounded at
    /// its circle's reach (`crownScale`). At the zone to rounding it is asked only
    /// where it decides: a highest point beside a station over the plane adds no crossing
    /// whichever side it is on, nor does a lowest one between two not over it, and one as
    /// high as a corner to rounding is on that corner's side (`cornerSide`; find le: a crown at a
    /// corner on the plane, the zone from it, refused at the scale of a circle's centre 1e4 off).
    /// A level circle has no such neighbour, its other turn the zone away as well.
    fn turnSide(self: *Section, s: Strand, stations: []const Station, i: usize) Error!Side {
        const turn = stations[i];
        const near = canonical.Comparison.distance(@abs(turn.height), self.tol.zone, self.crownScale(s.curve));
        switch (canonical.verdict(&.{near})) {
            .same => return .on,
            .apart => return signOf(turn.height),
            .at_tolerance => {},
        }
        if (s.ends) |ends| if (try self.cornerSide(turn.height, near.band, ends)) |side| return side;
        var beside = false;
        const side = for ([_]?usize{ if (i > 0) i - 1 else null, if (i + 1 < stations.len) i + 1 else null }) |at| {
            const next = stations[at orelse continue];
            // No corner is as high (`cornerSide`), and one over the plane is past the zone of it
            if (@abs(next.height - turn.height) <= near.band) break null;
            beside = beside or next.height > self.tol.zone;
        } else crownDecided(turn.height, beside);
        if (side) |decided| return decided;
        return self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.edge, @backingInt(s.first)), .measured = near.measured, .threshold = near.limit, .label = "a curved edge turning the zone from the slicing plane to within rounding: a touch or a crossing, either could be computed" });
    }

    /// The crossing of strand `s` between neighbouring stations `from` and `to` on either side
    /// of the plane.
    fn crossingOf(self: *Section, s: Strand, from: Station, to: Station) Error!Crossing {
        const curve = s.curve;
        const up = to.side == .above;
        const under = if (up) from else to;
        // The stretch the curve crosses on, between two of its turns: of those that run the
        // crossing's way, the longest
        var stretch = [2]f64{ from.t, to.t };
        const turns = try curve_surface.turns(curve, from.t, to.t, self.plane, self.diag);
        if (turns.count > 0) {
            var a = from.t;
            var longest: f64 = 0;
            for (0..turns.count + 1) |i| {
                const b = if (i < turns.count) turns.items[i].t else to.t;
                const rises = if (i < turns.count) turns.items[i].highest else !turns.items[i - 1].highest;
                if (rises == up and b - a > longest) {
                    longest = b - a;
                    stretch = .{ a, b };
                }
                a = b;
            }
        }
        var out: Crossing = .{ .t = under.t, .at = .{ .p = undefined, .computed_at = s.crossedAt() }, .up = up, .within = (stretch[0] + stretch[1]) / 2 };
        if (under.side == .on) {
            out.at = s.end(if (under.t == s.t[0]) 0 else 1);
            return out;
        }
        if (curve == .line) {
            // From the end nearer the plane, whichever end the edge starts at: an outline's
            // vertex, the same however the body numbers or runs its edges
            // (`incidence.planeCrossing`; find kr's class)
            out.at.p = incidence.planeCrossing(s.p[0], from.height, s.p[1], to.height);
            out.t = from.t + (to.t - from.t) * from.height / (from.height - to.height);
            return out;
        }
        // The root, or where the curve's end lies off its vertex and has none, the end of
        // the stretch the curve comes nearest the plane at
        out.t = try curve_surface.crossingBetween(curve, from.t, to.t, self.plane, up, self.diag) orelse
            if (@abs(self.plane.height(curve.eval(from.t))) <= @abs(self.plane.height(curve.eval(to.t)))) from.t else to.t;
        out.at.p = curve.eval(out.t);
        for (0..2) |i| if (self.tol.samePoint(out.at.p, s.p[i])) {
            out.at = s.end(i);
        };
        return out;
    }

    /// Every bound of the patch lying in the plane, the patch rising from it: a bound of the
    /// section, running as the coedge does, the face and so the material on its left. The
    /// two faces rising from one edge give two bounds that cancel (a groove's floor, a
    /// ridge's underside: the solid just above the plane is a sliver there), and a face
    /// falling from it gives none. By the coedge, never by the face's slope: the slope
    /// of a face within the angular tolerance of the plane, or of a cylinder beside its
    /// lowest generator, is noise (finds ee, ez, it).
    fn risingEdges(self: *Section) Error!void {
        for (self.bounds.items) |b| if ((try self.cutOf(b.strand)).lies_in) try self.wholeEdge(b);
    }

    /// Face `f`'s pieces where it crosses the plane: what its marks bound along its trace.
    /// Along a loop the crossings alternate, over the plane and back, so the starts and the
    /// ends are as many; the pieces are the chain from the starts to the ends, and the face
    /// across each edge has the same point the other way: every end of every piece is met,
    /// by construction and not by measuring.
    ///
    /// Along a line (a planar face's trace, a lying cylinder's two) the marks fix the chain
    /// (`chain`). Round a circle they fix it but for whole turns (`circleChain`). The
    /// trace runs through the marks, which lie off the surface's exact one where they are
    /// vertices on the plane within the zone; where a circle's marks are not all as far from
    /// the trace's centre (`sharedRound`), or a trace leaves the face between them (`strays`),
    /// none through them is the face's, and it is cut along its exact one (`exactly`,
    /// `straightTrace`).
    fn crossing(self: *Section, f: types.FaceIndex, traced: ?*const surface_surface.Trace, surface: surfaces.Surface) Error!void {
        self.marks.clearRetainingCapacity();
        self.risen.clearRetainingCapacity();
        const lines = if (traced) |t| t.curves[0] == .line else true;
        var begin: usize = 0;
        for (self.loops.items) |end| {
            try self.loopMarks(begin, end, .shared);
            try self.runs(lines);
            begin = end;
        }
        try self.traced.ensureTotalCapacity(self.allocator, self.marks.items.len);
        const trace_of = traced orelse {
            const n = in_face.outwardNormal(self.body, f, .{ 0, 0 });
            return self.straightTrace(f, vec.normalized(vec.cross(self.plane.n, n)).?, null);
        };
        switch (trace_of.curves[0]) {
            .line => |line| return self.straightTrace(f, line.d, surface.cylinder),
            .circle => {
                const axis = Axis.of(surface, self.plane).?;
                // The one circle between the patch's sides is in it; of a tube's two, as its
                // rims and crowns say
                const whole = if (surface == .torus) try self.tubeWhole(surface.torus) else [2]bool{ true, true };
                // Over the plane and under it, with no mark left to end a piece: a part of a ring
                // leaning within the zone, its crown past the zone over the plane between its two
                // ends and within it at both. Left out, a ring of radii 8.2 and 10 had no section
                // 1.17 zones under its crown, for 1.36 (the conditions' audit of 2027-01-01)
                const marked = for (self.marks.items) |m| {
                    if (!m.taken) break true;
                } else false;
                if (!marked and !whole[0] and !whole[1]) return self.exactly(f, trace_of, axis, whole);
                var rounds: [2]Round = undefined;
                const circles = trace_of.slice();
                for (circles, 0..) |curve, k| {
                    self.takeRound(axis, k);
                    if (self.traced.items.len == 0 and whole[k] and !try self.risenOn(axis, k)) return self.exactly(f, trace_of, axis, whole);
                    rounds[k] = self.sharedRound(curve.circle, axis) orelse return self.exactly(f, trace_of, axis, whole);
                    rounds[k].aside = trace_of.aside[k];
                    if (try self.strays(.{ .round = .{ .along = rounds[k], .axis = axis, .k = k, .whole = whole[k] } })) return self.exactly(f, trace_of, axis, whole);
                }
                try self.riseEdges();
                for (0..circles.len) |k| {
                    self.takeRound(axis, k);
                    if (self.traced.items.len > 0) try self.circleChain(f, rounds[k], whole[k]);
                }
            },
            .ellipse, .nurbs => return self.diag.fail(error.NotImplemented, .{ .code = .not_implemented, .entity = .of(.face, @backingInt(f)), .label = "a section whose trace on a face is an ellipse (a sketch's edges are lines and arcs)", .threshold = NO_MILESTONE }),
        }
    }

    /// The loop of `bounds` from `begin` to `end`: its strands' shared crossings appended to
    /// `marks`, or their exact ones (`reading`), and the strands to `steps`.
    fn loopMarks(self: *Section, begin: usize, end: usize, reading: Reading) Error!void {
        const body = self.body;
        self.steps.clearRetainingCapacity();
        for (self.bounds.items[begin..end], begin..) |b, at_bound| {
            const s = try self.strandOf(b.strand);
            const cut = if (reading == .exact) try self.exactCut(b.strand) else try self.cutOf(b.strand);
            var step: Step = .{ .bound = at_bound, .lies_in = cut.lies_in };
            for (cut.items[0..cut.count]) |x| {
                const sample = s.curve.sample(x.within);
                const n = in_face.outwardNormal(body, b.f, in_face.uvOf(body, b.f, sample.p));
                if (x.t == s.t[if (b.ahead) 0 else 1]) step.first = self.marks.items.len;
                if (x.t == s.t[if (b.ahead) 1 else 0]) step.last = self.marks.items.len;
                try self.marks.append(self.allocator, .{ .p = x.at.p, .computed_at = x.at.computed_at, .start = x.up != b.ahead, .at = sample.p, .way = vec.cross(self.plane.n, n), .into = b.left(n, sample.d1), .ruling = s.curve == .line });
            }
            try self.steps.append(self.allocator, step);
        }
    }

    /// The runs of the loop's edges (`steps`) lying in the plane that the face, crossing the
    /// plane elsewhere, rises from: reached from over the plane and left to over it, and
    /// running the section's way. Each is the face's piece between its two marks, edge by
    /// edge as the coedges run, and takes them: the faces across those edges have the same
    /// edges. Run against the section's way it is a notch's floor, the face under it, and
    /// its marks end the pieces either side. The edges go to `risen`, drawn (`riseEdges`) once
    /// the face is known to be cut through its marks, not `exactly`, which draws them itself.
    /// OCCT's section likewise takes an edge on the plane as the common block it is, never a
    /// curve near it. A plate's bottom, four of its corners on the plane along three edges,
    /// was given a trace between the run's two ends 50 long (find hp).
    fn runs(self: *Section, lines: bool) Error!void {
        const steps = self.steps.items;
        const n = steps.len;
        for (steps, 0..) |step, i| {
            if (!step.lies_in) continue;
            // The edge before comes down to the plane at its end, and the one after the run goes up
            // from it: neither lies in it
            const start = steps[(i + n - 1) % n].last orelse continue;
            var k: usize = 0;
            while (steps[(i + k) % n].lies_in) k += 1;
            const end = steps[(i + k) % n].first orelse continue;
            const marks = self.marks.items;
            var along = vec.sub(marks[end].p, marks[start].p);
            // A pole leaves its place no way, the edge after it does
            if (!lines) for (0..k) |j| {
                along = try self.leaving(self.bounds.items[steps[(i + j) % n].bound]);
                if (vec.dot(along, along) > 0) break;
            };
            if (vec.dot(along, marks[start].way) <= 0) continue;
            for (0..k) |j| {
                const at = steps[(i + j) % n].bound;
                self.bounds.items[at].risen = true;
                try self.risen.append(self.allocator, at);
            }
            marks[start].taken = true;
            marks[end].taken = true;
        }
    }

    /// Draws the edges of the face's runs in the plane (`runs`).
    fn riseEdges(self: *Section) Error!void {
        for (self.risen.items) |i| try self.wholeEdge(self.bounds.items[i]);
    }

    /// The direction bound `b` leaves its start by.
    fn leaving(self: *const Section, b: Bound) Error!Vec3 {
        const s = try self.strandOf(b.strand);
        return if (b.ahead) s.curve.sample(s.t[0]).d1 else vec.neg(s.curve.sample(s.t[1]).d1);
    }

    /// Gives a lying cylinder's marks on its generators to the line of its trace, running
    /// `dir` or back, that they balance. A generator crosses the plane only where the
    /// cylinder is tilted within the zone, one end of it on the plane and one over it, and
    /// beside the crown neither side of it is told from its normal: the line from there ends
    /// where the end arc comes down on either side. Only where the crown there is on the plane
    /// too: one past the zone over it parts the two lines, and a generator 1.6 zones down the side
    /// of it, given to the other's line, had the slice of a leaning roof empty (the conditions'
    /// audit of 2027-01-01). A plane's one line is balanced as it is.
    fn settleRulings(self: *Section, dir: Vec3, axis: Axis, radius: f64) void {
        var open: i32 = 0;
        for (self.marks.items) |m| {
            if (!m.taken and vec.dot(m.way, dir) > 0) open += if (m.start) 1 else -1;
        }
        for (self.marks.items) |*m| {
            if (open == 0) return;
            if (m.taken or !m.ruling or !self.crownOn(axis, radius, m.p)) continue;
            // What moving it to the other line adds to this one's
            const ahead = vec.dot(m.way, dir) > 0;
            const change: i32 = if (ahead == m.start) -1 else 1;
            if ((open > 0) != (change < 0)) continue;
            m.way = vec.neg(m.way);
            open += change;
        }
    }

    /// Whether the crown of the lying cylinder of `radius` about `axis`, along the axis where its
    /// point `p` is and on `p`'s side of it, is on the plane.
    fn crownOn(self: *const Section, axis: Axis, radius: f64, p: Vec3) bool {
        const up = vec.dot(axis.out(p), self.plane.n);
        return @abs(self.plane.height(p) - up + std.math.copysign(radius, up)) <= self.tol.zone;
    }

    /// Face `f`'s pieces along its straight trace: a plane's line, running `dir`, or the two of
    /// a lying `cylinder`, one running `dir` and the other back. They run between the
    /// marks the faces share (`chain`), or, where such a piece would leave the face
    /// (`strays`), between its edges' exact crossings, and along its edges from those to the
    /// shared ones (`exactMarks`).
    fn straightTrace(self: *Section, f: types.FaceIndex, dir: Vec3, cylinder: ?surfaces.Cylinder) Error!void {
        const both = [2]Vec3{ dir, vec.neg(dir) };
        const ways = both[0..if (cylinder != null) 2 else 1];
        if (cylinder) |c| self.settleRulings(dir, Axis.of(.{ .cylinder = c }, self.plane).?, c.r);
        const leaves = for (ways) |way| {
            self.takeLine(way);
            if (try self.strays(.{ .line = .{ .dir = way, .of_two = if (cylinder) |c| c.r else null } })) break true;
        } else false;
        if (leaves) {
            try self.exactMarks();
            if (cylinder) |c| self.settleRulings(dir, Axis.of(.{ .cylinder = c }, self.plane).?, c.r);
        } else try self.riseEdges();
        for (ways) |way| {
            self.takeLine(way);
            try self.chain(f);
        }
    }

    /// The marks on a face's straight trace into `traced`, in order along `dir`: every mark,
    /// or of a lying cylinder's two lines those the section runs that way at.
    fn takeLine(self: *Section, dir: Vec3) void {
        self.traced.clearRetainingCapacity();
        for (self.marks.items) |mark| {
            if (mark.taken or vec.dot(mark.way, dir) <= 0) continue;
            var m = mark;
            m.s = vec.dot(dir, mark.p);
            self.traced.appendAssumeCapacity(m);
        }
        inOrder(self.traced.items);
    }

    /// The pieces of face `f` along the straight trace `traced`'s marks are on (`takeLine`):
    /// each stretch between neighbours as many times as the starts before it outnumber the
    /// ends (once in the face, not at all outside it; the other way round where two marks
    /// within the zone stand in the other order, so their ends still meet). Starts and ends
    /// not as many on one of a lying cylinder's two lines, the plane passes over the crown at one
    /// end of the cylinder and under it at the other, crossing it along part of its length:
    /// refused, as a planar face crossing the plane parallel to it is.
    fn chain(self: *Section, f: types.FaceIndex) Error!void {
        const marks = self.traced.items;
        if (openAt(marks) != 0) return self.unbalanced(f);
        for (marks, 0..) |m, i| if (m.open != 0) try self.straight(marks[i - 1].end(), m.end(), m.open);
    }

    /// The refusal of face `f`, a trace of which has not as many starts as ends (`chain`).
    fn unbalanced(self: *Section, f: types.FaceIndex) Error {
        return self.diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, @backingInt(f)), .label = "a round face lying in the plane within the zone, crossing it past the zone of its crown along part of its length and not along the rest,", .measured = 0, .threshold = self.tol.zone });
    }

    /// The marks on circle `k` of a face's trace about `axis` into `traced`: those whose
    /// crossing's stretch is on it (`Axis.holds`).
    fn takeRound(self: *Section, axis: Axis, k: usize) void {
        self.traced.clearRetainingCapacity();
        for (self.marks.items) |mark| {
            if (!mark.taken and axis.holds(self.tol, k, mark.at, mark.into)) self.traced.appendAssumeCapacity(mark);
        }
    }

    /// Whether an edge the patch's runs in the plane take (`runs`) is of circle `k` of its trace
    /// about `axis`: the circle bounds the patch there, and with no mark is not whole in it.
    /// Asked of the patch, not of the circle, a ring whose rim was half in the plane and half
    /// over it, a corner of it touched by another ring, lost its other circle: its hole was
    /// filled, or nothing was left (the review of 2026-12-26).
    fn risenOn(self: *Section, axis: Axis, k: usize) Error!bool {
        for (self.risen.items) |i| {
            const b = self.bounds.items[i];
            const s = try self.strandOf(b.strand);
            const middle = (s.t[0] + s.t[1]) / 2;
            if (axis.holds(self.tol, k, s.curve.eval(middle), self.inward(b, s.curve, middle))) return true;
        }
        return false;
    }

    /// The way into its face from bound `b`, of `curve`, at parameter `t` (`Bound.left`).
    fn inward(self: *const Section, b: Bound, curve: Curve, t: f64) Vec3 {
        const at = curve.sample(t);
        const n = in_face.outwardNormal(self.body, b.f, in_face.uvOf(self.body, b.f, at.p));
        return b.left(n, at.d1);
    }

    /// How far `p` lies from the plane's normal through `c`.
    fn fromAxis(self: *const Section, c: Vec3, p: Vec3) f64 {
        const d = vec.sub(p, c);
        return vec.length(vec.addScaled(d, self.plane.n, -vec.dot(d, self.plane.n)));
    }

    /// The circle through `traced`'s marks about `circle`'s centre, where they are all as
    /// far from it (their radii within `SAME_RADIUS` zones), run the way they say about `axis`;
    /// `circle` with no mark; null where they are not, and no circle about it holds them.
    fn sharedRound(self: *const Section, circle: curves.Circle, axis: Axis) ?Round {
        const marks = self.traced.items;
        if (marks.len == 0) return .{ .c = circle.c, .r = circle.r, .ccw = true };
        var least = std.math.inf(f64);
        var most: f64 = 0;
        for (marks) |m| {
            const r = self.fromAxis(circle.c, m.p);
            least = @min(least, r);
            most = @max(most, r);
        }
        if (most - least > SAME_RADIUS * self.tol.zone) return null;
        const r = (least + most) / 2;
        // A circle the marks are on to rounding is the surface's own
        const own = @abs(r - circle.r) <= canonical.largestBand(self.tol);
        return .{ .c = circle.c, .r = if (own) circle.r else r, .ccw = axis.runsCcw(self.plane, marks[0].at, marks[0].way) };
    }

    /// Whether the trace `along` of face `f`, run between `traced`'s marks, leaves the
    /// face where the edges' shared cuts say it does not: some station of an edge, passed over
    /// as on the plane, lies on the trace's other side than its cut has it, by more than the
    /// zone, beside a stretch of the trace that is run. The trace runs through the marks,
    /// at one height or, where they are vertices beside the plane, near it, and there the edges
    /// cross it at more places than the marks: a station within the zone of the plane in height
    /// is up to `√(2 r zone)` from the trace beside a sphere's lowest point or a cylinder's
    /// crown, and 7e-4 on a plane just past the angular tolerance. What the trace bounds
    /// past the edge is no strip within the zone of the solid: the solid ends at the face
    /// across the edge. A ball's wedge of radius 40, sliced 1.1 zones over its lowest point
    /// and a corner of it 0.8 zones over the plane, had the whole circle through that
    /// corner, 4.78e-3 for 2.22e-3, 2e-2 past its flat side; where a ball's flat side
    /// ended under the plane by less than the zone, the circle passed it from one of the
    /// seam's marks to the other (find lr); and a plate's line ran straight over a notch whose
    /// tip was over the plane by less than the zone, the tip's bite lost (find ly). Beside a
    /// stretch that is not run the face rises over the plane, or falls under it, by less than
    /// the zone: a strip left out. The edges `runs` took are drawn themselves.
    fn strays(self: *Section, along: Along) Error!bool {
        if (self.traced.items.len == 0) return false;
        // How often a circle is run before its first mark, the marks put in order round it
        const before: ?i32 = switch (along) {
            .round => |r| self.wound(curves.Circle.inPlane(r.along.c, self.plane.n, r.along.r), r.along.ccw, r.whole),
            // Not as many starts as ends, the trace is refused (`chain`)
            .line => if (openAt(self.traced.items) != 0) return false else 0,
        };
        if (before) |first| if (self.tangled(along, first)) return true;
        // The height the trace runs at, its marks' mean
        var level: f64 = 0;
        for (self.traced.items) |m| level += self.plane.height(m.p) / @as(f64, @floatFromInt(self.traced.items.len));
        for (self.bounds.items) |b| {
            if (b.risen) continue;
            const cut = try self.cutOf(b.strand);
            for (cut.passed[0..cut.passed_count]) |s| {
                const outside = switch (along) {
                    .round => |r| try self.outsideRound(b, r, before, level, s),
                    .line => |line| self.outsideLine(b.f, line, s),
                };
                if (outside) return true;
            }
        }
        return false;
    }

    /// Whether the trace through `traced`'s marks is no trace of the face: a stretch longer than
    /// the zone run twice or backwards, `first` the times it is before the first mark, or a line
    /// that bends by more than the zone from one piece on into the next (`bends`). A corner on the plane
    /// lies up to the zone over the face's slope from where the plane cuts the face beside it,
    /// 7e-4 just past the angular tolerance: past the other wall of a slot as narrow, its mark
    /// comes in the wrong order, and where the face only touches the plane at it, both its edges
    /// over the plane, the line ran aside to it. A slot 5e-4 wide was filled so, a point of it
    /// 3.9e-4 from the solid (the audit of 2026-12-25).
    fn tangled(self: *const Section, along: Along, first: i32) bool {
        const marks = self.traced.items;
        for (marks, 0..) |m, i| {
            const times = first + m.open;
            if (times == 0) continue;
            const long = switch (along) {
                .round => |r| gapBefore(marks, i) * r.along.r,
                // Before the first mark no line is run
                .line => m.s - marks[i - 1].s,
            };
            if (times != 1 and long > self.tol.zone) return true;
        }
        return along == .line and self.bends();
    }

    /// Whether the line through `traced`'s marks, where one piece ends at the place the next starts,
    /// leaves the straight line between the two ends of such a run by more than the zone. Asked of
    /// each mark against its two neighbours alone, a run that went out to a row of teeth 50 zones
    /// aside, along their tips and back bent by less than the zone at each of them.
    fn bends(self: *const Section) bool {
        const marks = self.traced.items;
        var i: usize = 1;
        while (i < marks.len) : (i += 1) {
            if (marks[i].open == 0) continue;
            const from = marks[i - 1].p;
            var end = i + 1;
            while (end < marks.len and (marks[end].open != 0 or vec.distance(marks[end].p, marks[end - 1].p) == 0)) end += 1;
            const way = vec.normalized(vec.sub(marks[end - 1].p, from)) orelse vec.ZERO3;
            for (marks[i .. end - 1]) |m| {
                const off = vec.sub(m.p, from);
                if (vec.length(vec.addScaled(off, way, -vec.dot(off, way))) > self.tol.zone) return true;
            }
            i = end - 1;
        }
        return false;
    }

    /// Whether passed station `s` of bound `b` lies on the wrong side of `traced`'s circle beside a stretch
    /// of it that is run, `first` the times it is before the first mark, `level` the circle's
    /// height over the plane (`strays`). The crown of an end of a part turned parts the two circles and
    /// is asked of both. It lies off the crown circle by what the ring leans, and asked of the one
    /// that puts it on, a part with its crown past the zone at one end alone was refused, or made by
    /// the frame it was asked in (the review of the conditions' audit).
    fn outsideRound(self: *const Section, b: Bound, on: Along.OnRound, first: ?i32, level: f64, s: Passed) Error!bool {
        const curve = (try self.strandOf(b.strand)).curve;
        const into = self.inward(b, curve, s.t);
        if (!(s.turn and on.axis.alongCrown(s.p, into)) and !on.axis.holds(self.tol, on.k, s.p, into)) return false;
        const along = on.along;
        if ((s.height > level) == s.over or @abs(self.fromAxis(along.c, s.p) - along.r) <= self.tol.zone) return false;
        // Starts and ends not as many, no stretch is known to be run or not: the face is cut by
        // its exact crossings, which are as many. No solid is known to come here, a corner's two
        // marks at one place not telling a start from an end among them
        const before = first orelse return true;
        const t = curves.Circle.inPlane(along.c, self.plane.n, along.r).project(s.p);
        return runBeside(self.traced.items, before, if (along.ccw) t else TWO_PI - t, self.tol.zone / along.r);
    }

    /// Whether passed station `s` of face `f` lies on the wrong side of a piece between two of
    /// `traced`'s marks along a line (`strays`), past it by more than the zone: on the side
    /// where the face is over the plane, its edge's cut having it not over it, or the other
    /// way. That side is the piece's left, the material's, on a face looking up, and its right
    /// on one looking down. Of a lying cylinder's two lines the one the section runs the way
    /// of at `s` is asked, and both within the zone of the crown, where rounding would say which.
    fn outsideLine(self: *const Section, f: types.FaceIndex, on: Along.OnLine, s: Passed) bool {
        const n = in_face.outwardNormal(self.body, f, in_face.uvOf(self.body, f, s.p));
        if (on.of_two) |r| if (r * vec.dot(vec.cross(self.plane.n, n), on.dir) < -self.tol.zone) return false;
        const over_left = vec.dot(n, self.plane.n) > 0;
        const at = vec.dot(on.dir, s.p);
        const marks = self.traced.items;
        // The pieces `s` is within the zone of along the line, few of a comb's many: asked of
        // every piece, 1600 teeth took 120 times what the rest of their slice does
        for (@max(firstPast(marks, at, self.tol.zone), 1)..marks.len) |i| {
            work.add(.section_steps, 1);
            if (at < marks[i - 1].s - self.tol.zone) break;
            if (marks[i].open == 0) continue;
            const left = vec.normalized(vec.cross(self.plane.n, vec.sub(marks[i].p, marks[i - 1].p))) orelse continue;
            const aside = vec.dot(left, vec.sub(s.p, marks[i - 1].p));
            if ((if (s.over == over_left) -aside else aside) > self.tol.zone) return true;
        }
        return false;
    }

    /// The pieces of face `f` round `round`, between `traced`'s marks, as `chain` along a
    /// line. The starts and the ends say how often each stretch is run but for whole turns:
    /// the turns that leave each stretch in the face or out of it. Where no stretch is told
    /// from another (no mark, or each start at an end), the circle is in the patch `whole`, or
    /// a point the patch touches the plane at, nothing.
    fn circleChain(self: *Section, f: types.FaceIndex, along: Round, whole: bool) Error!void {
        const circle = curves.Circle.inPlane(along.c, self.plane.n, along.r);
        const before = self.wound(circle, along.ccw, whole) orelse return self.unbalanced(f);
        const marks = self.traced.items;
        if (marks.len == 0) return if (before != 0) self.round(circle, along.aside, null, null, along.ccw, 0, TWO_PI, 1);
        for (marks, 0..) |m, i| {
            const times = before + m.open;
            const from = marks[if (i == 0) marks.len - 1 else i - 1];
            try self.round(circle, along.aside, from.end(), m.end(), along.ccw, m.s - gapBefore(marks, i), m.s, times);
        }
    }

    /// Puts `traced`'s marks in their order round `circle`, run counter-clockwise or not, and
    /// how many times the stretch before the first of them is run (`circleChain`); null
    /// where there are not as many starts as ends.
    fn wound(self: *Section, circle: curves.Circle, ccw: bool, whole: bool) ?i32 {
        const marks = self.traced.items;
        for (marks) |*m| {
            const t = circle.project(m.p);
            m.s = if (ccw) t else TWO_PI - t;
        }
        inOrder(marks);
        if (openAt(marks) != 0) return null;
        // The times a stretch before the first mark is run: the fewest out of step
        var before: i32 = @intFromBool(whole);
        if (!alike(marks)) {
            var least = std.math.inf(f64);
            // From one mark to the next the count changes by one, so those tried are all
            // between the lowest and the highest of them: two or three, however many marks
            var tried: ?[2]i32 = null;
            for (marks) |m| for ([_]i32{ 0, 1 }) |in| {
                const candidate = in - m.open;
                if (tried) |t| if (candidate >= t[0] and candidate <= t[1]) continue;
                tried = if (tried) |t| .{ @min(t[0], candidate), @max(t[1], candidate) } else .{ candidate, candidate };
                var off: f64 = 0;
                work.add(.section_steps, marks.len);
                for (marks, 0..) |n, j| {
                    const times = candidate + n.open;
                    const out: f64 = @floatFromInt(@max(-times, times - 1, 0));
                    off += out * gapBefore(marks, j);
                }
                if (off < least) {
                    least = off;
                    before = candidate;
                }
            };
        }
        return before;
    }

    /// Whether every stretch between `marks` round their circle is run as often as every
    /// other, one between two marks at the same place aside (a corner's). Not
    /// one within the zone aside: a wedge of a sphere 5e-6 across at the plane was given the
    /// whole circle, its other face the half beside it, and the section came out twice what it
    /// is.
    fn alike(marks: []const Mark) bool {
        var times: ?i32 = null;
        for (marks, 0..) |m, i| {
            if (gapBefore(marks, i) == 0) continue;
            if (times) |t| if (t != m.open) return false;
            times = m.open;
        }
        return true;
    }

    /// Face `f`, its trace circles about `axis`, cut along them exactly: between its edges' exact
    /// crossings (`Reading.exact`), and along each edge between its exact crossing and the
    /// one its faces share, where the edge is over the plane by one reading and not by the
    /// other. That stretch lies within the zone of the plane; the face runs it as its coedge
    /// does where it is over the plane by its height (the face rises from it, as from an
    /// edge in the plane), and back where it is not. So its marks are still the shared ones,
    /// and the plane's circle its own. For a face no circle holds the marks of: a sphere's
    /// wedge with its pole on the plane beside its crown, whose half discs' chords end at
    /// the pole and at the circle; and for a sphere whose crown is over the plane and
    /// whose edges' turns are within the zone of it, no mark at all, the circle passing over
    /// them, where the whole of it would reach past the wedge's walls.
    fn exactly(self: *Section, f: types.FaceIndex, traced: *const surface_surface.Trace, axis: Axis, whole: [2]bool) Error!void {
        const body = self.body;
        try self.exactMarks();
        for (traced.slice(), 0..) |curve, k| {
            self.takeRound(axis, k);
            const circle = curve.circle;
            const marks = self.traced.items;
            const at = if (marks.len > 0) marks[0].at else circle.eval(0);
            const way = if (marks.len > 0) marks[0].way else vec.cross(self.plane.n, in_face.outwardNormal(body, f, in_face.uvOf(body, f, at)));
            const ccw = axis.runsCcw(self.plane, at, way);
            try self.circleChain(f, .{ .c = circle.c, .r = circle.r, .ccw = ccw, .aside = traced.aside[k] }, whole[k]);
        }
    }

    /// The patch's exact marks (`Reading.exact`) into `marks`, the stretches of its strands between
    /// them and the marks the patches share drawn (`between`).
    fn exactMarks(self: *Section) Error!void {
        self.marks.clearRetainingCapacity();
        var begin: usize = 0;
        for (self.loops.items) |end| {
            try self.loopMarks(begin, end, .exact);
            begin = end;
        }
        for (self.bounds.items) |b| try self.between(b);
        try self.traced.ensureTotalCapacity(self.allocator, self.marks.items.len);
    }

    /// The exact cut (`Reading.exact`) of the strand whose first edge is `first`, computed on
    /// the first ask, and where it parts from the shared one by a stretch no longer than the
    /// minimum feature size, seen from over the plane (`tooShort`), the shared one there: the
    /// crossing at the shared crossing or the vertex the stretch ends at, and both crossings
    /// gone where it lies between two of them (a bump as short over the plane, or a dip under
    /// it). What a crossing is moved by and what `between` draws are so one measure: a stretch
    /// is drawn, over the minimum feature size, or its crossing is moved by no more than that.
    /// Moved only where the vertex lay within the zone of the face's circle too, a capped ball
    /// sliced 7.35e-6 under its rim's vertex had the rim's 1.6e-5 from the vertex to the
    /// circle drawn, an edge too short (find lo). By the edge alone, so its two faces read one
    /// answer.
    fn exactCut(self: *Section, first: types.EdgeIndex) Error!Cut {
        const i = @backingInt(first);
        if (self.exact_cuts[i]) |cut| return cut;
        const strand = try self.strandOf(first);
        const shared = try self.cutOf(first);
        var exact = try self.cutBy(strand, .exact);
        var walk: Walk = .of(&shared, &exact, strand);
        var settled: Cut = exact;
        settled.count = 0;
        while (walk.next(&shared, &exact)) |s| {
            if (s.over[0] != s.over[1] and s.to.t - s.from.t < std.math.pi and self.tooShort(s.from.at.p, s.to.at.p)) {
                // A closed strand's start is read with the stretch it lies in
                if (s.round) settled.starts_above = s.over[0];
                if (s.from.exact) |j| {
                    if (s.to.exact) |k| {
                        exact.items[j].dropped = true;
                        exact.items[k].dropped = true;
                    } else exact.items[j].moveTo(s.to);
                } else if (s.to.exact) |k| exact.items[k].moveTo(s.from);
            }
        }
        for (exact.crossings()) |x| {
            if (x.dropped) continue;
            settled.items[settled.count] = x;
            settled.count += 1;
        }
        std.mem.sort(Crossing, settled.items[0..settled.count], {}, Crossing.before);
        self.exact_cuts[i] = settled;
        return settled;
    }

    /// Whether a piece from `a` to `b` is no longer than the minimum feature size, seen from
    /// over the plane as the section draws it, or past it by the largest rounding: no edge a
    /// sheet can hold in every placement (`check.lengthVerdict`).
    fn tooShort(self: *const Section, a: Vec3, b: Vec3) bool {
        return vec.distance2(flat(a), flat(b)) <= check.shortest(self.tol) + canonical.largestBand(self.tol);
    }

    /// The stretches of bound `b` over the plane by one reading and not by the other
    /// (`exactly`).
    fn between(self: *Section, b: Bound) Error!void {
        const strand = try self.strandOf(b.strand);
        const shared = try self.cutOf(b.strand);
        const exact = try self.exactCut(b.strand);
        var walk: Walk = .of(&shared, &exact, strand);
        while (walk.next(&shared, &exact)) |s| {
            if (s.over[0] != s.over[1]) try self.edgePiece(b.strand, .{ s.from.t, s.to.t }, .{ s.from.at, s.to.at }, s.over[1] == b.ahead);
        }
    }

    /// The whole strand of bound `b`, in the plane, run as the bound runs; a closed one from its
    /// first edge's start, where the solid has a vertex.
    fn wholeEdge(self: *Section, b: Bound) Error!void {
        const s = try self.strandOf(b.strand);
        if (s.ends != null) return self.edgePiece(b.strand, s.t, .{ s.end(0), s.end(1) }, b.ahead);
        const edge = self.body.edge(b.strand);
        // Inside the circle's run, where nothing is decided
        const p: End = .{ .p = self.body.point(edge.start), .computed_at = 0 };
        return self.edgePiece(b.strand, .{ edge.t0, edge.t0 + TWO_PI }, .{ p, p }, b.ahead);
    }

    /// The stretch of edge `e` between parameters `t`, at points `p`, all of it within the
    /// zone of the plane, run its way (`ahead`) or back: a circle's own arc where the circle
    /// lies in the plane within the zone, else straight, where it bends no more than that
    /// seen from over the plane, else the arc it is seen as (`Circle.seenArc`). An arc standing on the
    /// plane, short enough to lie within the zone of it, is no arc of the plane: drawn as
    /// one, 0.3 wide at the crown of a circle of radius 1e4, it gave a section of 3.14e8 for 0.3
    /// (find lk's review).
    fn edgePiece(self: *Section, e: types.EdgeIndex, t: [2]f64, p: [2]End, ahead: bool) Error!void {
        const curve = self.body.geometry.curve(self.body.edge(e).curve);
        const times: i32 = if (ahead) 1 else -1;
        switch (curve) {
            .line => return self.straight(p[0], p[1], times),
            .circle => |circle| if (circle.r * vec.length(vec.cross(circle.normal(), self.plane.n)) <= self.tol.zone) {
                const ccw = circle.ccwAbout(self.plane.n, true);
                const level = curves.Circle.inPlane(circle.c, self.plane.n, circle.r);
                return self.round(level, 0, p[0], p[1], ccw, t[0], t[1], times);
            },
            .ellipse, .nurbs => {},
        }
        const middle = (t[0] + t[1]) / 2;
        const bow = vec.sub(curve.eval(middle), vec.lerp(p[0].p, p[1].p, 0.5));
        const chord = vec.sub(p[1].p, p[0].p);
        const across = vec.cross(chord, self.plane.n);
        const length = vec.length(across);
        // No comparison for ends that meet over the plane, which bound nothing straight. At the
        // zone to rounding neither (D27): the two are drawn alike to the zone, but not an ellipse
        // or a free-form edge, which only straight is drawn at all, nor a strip as narrow as the
        // feature size, made by the one and refused by the other (find nw)
        if (length == 0) return self.straight(p[0], p[1], times);
        switch (canonical.verdict(&.{canonical.Comparison.distance(@abs(vec.dot(bow, across)) / length, self.tol.zone, self.scale)})) {
            .same => return self.straight(p[0], p[1], times),
            .at_tolerance => |c| return self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.edge, @backingInt(e)), .label = "how far an edge lying in the slicing plane bows from its chord, seen from over the plane, the zone: drawn straight or bent, either could be computed; the bow", .measured = c.measured, .threshold = c.limit }),
            .apart => {},
        }
        if (curve == .circle) {
            // Past half a turn, in halves, as an arc is drawn (`round`)
            if (t[1] - t[0] > std.math.pi) {
                const m: End = .{ .p = curve.eval(middle), .computed_at = 0 };
                try self.edgePiece(e, .{ t[0], middle }, .{ p[0], m }, ahead);
                return self.edgePiece(e, .{ middle, t[1] }, .{ m, p[1] }, ahead);
            }
            // Half a zone, for the arc's ends may lie half a zone off it too (`bent`): together a
            // piece stays within the zone of its edge, as a straight one does
            if (curve.circle.seenArc(t, SAME_RADIUS * self.tol.zone)) |arc| return self.round(curves.Circle.inPlane(.{ arc.c[0], arc.c[1], self.plane.d }, self.plane.n, arc.r), 0, p[0], p[1], arc.ccw, 0, arc.span, times);
        }
        return self.diag.fail(error.NotImplemented, .{ .code = .not_implemented, .entity = .of(.edge, @backingInt(e)), .label = "a section along an edge that is neither a line nor an arc", .threshold = NO_MILESTONE });
    }

    /// The straight piece from `a` to `b` as overlay edges on `z = 0`, `times` over, the
    /// other way where it is negative. Points at the same bits bound nothing.
    fn straight(self: *Section, a: End, b: End, times: i32) Error!void {
        const e: InputEdge = .{ .a = flat(a.p), .b = flat(b.p), .computed_at = .{ a.computed_at, b.computed_at } };
        if (std.meta.eql(e.a, e.b)) return;
        for (0..@abs(times)) |_| try self.emit(if (times > 0) e else e.reversed());
    }

    /// The arc of `circle`, level, from `a` to `b` (null: a whole turn from its parameter
    /// 0), through the angles `from` to `to` of its run, counter-clockwise or not (`ccw`), as
    /// overlay edges on `z = 0`, `times` over, the other way where it is negative: in two
    /// halves where it is more than half a turn (an arc from a point to itself has no
    /// direction), straight where it is no longer than the zone (its ends weld). Half a turn
    /// to rounding is one: between two seams it was in halves at some turns of the solid and
    /// whole at others, and each bent to its own centre (`bent`).
    fn round(self: *Section, circle: curves.Circle, aside: f64, a: ?End, b: ?End, ccw: bool, from: f64, to: f64, times: i32) Error!void {
        const p = a orelse End{ .p = circle.eval(0), .computed_at = 0 };
        const q = b orelse p;
        const span = to - from;
        if (span > std.math.pi and !canonical.tieToRounding(self.tol, span * circle.r, std.math.pi * circle.r)) {
            // Half way round from `p`
            const turned = circle.project(p.p) + (if (ccw) span else -span) / 2;
            const m: End = .{ .p = circle.eval(turned), .computed_at = 0 };
            try self.round(circle, aside, p, m, ccw, 0, span / 2, times);
            return self.round(circle, aside, m, q, ccw, 0, span / 2, times);
        }
        if (vec.distance(p.p, q.p) <= self.tol.zone) return self.straight(p, q, times);
        const run = self.bent(circle, aside, p.p, q.p) orelse return self.straight(p, q, times);
        const e: InputEdge = .{ .a = flat(p.p), .b = flat(q.p), .arc = .{ .c = flat(run.c), .r = run.r, .ccw = ccw }, .computed_at = .{ p.computed_at, q.computed_at } };
        for (0..@abs(times)) |_| try self.emit(if (times > 0) e else e.reversed());
    }

    /// The circle an arc of `circle`, of half a turn or less, from `p` to `q` runs on: its
    /// own where they lie on it within the half zone an arc's end may; else the one through
    /// both the arc is carried to by the turn and scaling of the plane that take the circle's
    /// points beside them to them, null (straight) where it bends by no more than the half
    /// zone. A crossing moved to its vertex (`exactCut`) lies off the circle by up to the
    /// minimum feature size. The arc's point at `λ` between the ends, a complex number, moves
    /// by `(1 - λ) dp + λ dq`, and `|λ|² + |1 - λ|²` is no more than 1 along half a turn or
    /// less: by no more than √2 times the farther end's distance off the circle. An end lies off
    /// it by what a crossing is moved (`BENT`) and by what the surface's own trace, where its
    /// crossings are, lies `aside`: a leaning cone's or torus's, which is no circle, within the
    /// zone of it in height. A shallow cone with vertices of its rim on the plane had an
    /// end 2.7e-5 off, 7e-6 of it by that, and was refused `vertex_off_curve` (find lr's
    /// leaning slices). Ends farther off are no arc's of this circle: left, for the sheet to
    /// refuse.
    fn bent(self: *const Section, circle: curves.Circle, aside: f64, p: Vec3, q: Vec3) ?curves.Circle {
        const c = flat(circle.c);
        const out = [2]Vec2{ vec.sub2(flat(p), c), vec.sub2(flat(q), c) };
        const off = @max(@abs(vec.length2(out[0]) - circle.r), @abs(vec.length2(out[1]) - circle.r));
        if (off <= SAME_RADIUS * self.tol.zone or off > BENT * check.shortest(self.tol) + aside) return circle;
        const from = vec.scale2(out[0], circle.r / vec.length2(out[0]));
        const to = vec.scale2(out[1], circle.r / vec.length2(out[1]));
        const chord = vec.sub2(to, from);
        const along = vec.dot2(chord, chord);
        // The bow, `r - √(r² - |chord|²/4)`, by its larger bound `|chord|²/4r`
        if (along <= 4 * circle.r * SAME_RADIUS * self.tol.zone) return null;
        const moved = vec.sub2(out[1], out[0]);
        const k = Vec2{ vec.dot2(moved, chord) / along, vec.cross2(chord, moved) / along };
        const at = Vec2{ out[0][0] - (k[0] * from[0] - k[1] * from[1]), out[0][1] - (k[1] * from[0] + k[0] * from[1]) };
        return curves.Circle.inPlane(.{ c[0] + at[0], c[1] + at[1], circle.c[2] }, self.plane.n, circle.r * vec.length2(k));
    }

    fn emit(self: *Section, e: InputEdge) Error!void {
        self.o.addEdge(e) catch |err| return overlayError(self.diag, err);
    }
};

/// The point of a sphere or a torus farthest from the origin; null for a surface no point
/// inside a face of which is farthest (the farthest is on the face's edges), and where many
/// points are as far, one of which the face's edges hold.
fn farthestOf(surface: surfaces.Surface) ?Vec3 {
    switch (surface) {
        .sphere => |sphere| {
            const away = vec.normalized(sphere.frame.origin) orelse return null;
            return vec.addScaled(sphere.frame.origin, away, sphere.r);
        },
        .torus => |torus| {
            const c = torus.frame.origin;
            const out = vec.normalized(vec.addScaled(c, torus.frame.z, -vec.dot(c, torus.frame.z))) orelse return null;
            const tube = vec.addScaled(c, out, torus.major);
            return vec.addScaled(tube, vec.normalized(tube) orelse out, torus.minor);
        },
        // Free-form surfaces are M5's: no section takes one yet
        .plane, .cylinder, .cone, .extrusion, .revolution, .nurbs => return null,
    }
}

/// The side of a crown `height` over the plane, the zone from it to rounding, where either
/// answer adds no crossing (`Section.turnSide`), `beside`: a station next to it over the plane;
/// null where it decides.
fn crownDecided(height: f64, beside: bool) ?Side {
    if (height > 0 and beside) return .above;
    if (height < 0 and !beside) return .below;
    return null;
}

/// The angle about `torus`'s tube, from its outermost circle, of point `p` of it, within half a
/// turn.
fn tubeAngle(torus: surfaces.Torus, p: Vec3) f64 {
    const d = vec.sub(p, torus.frame.origin);
    const up = vec.dot(d, torus.frame.z);
    return trig.atan2(up, vec.length(vec.addScaled(d, torus.frame.z, -up)) - torus.major);
}

/// The side of the plane a height's sign says: on it at 0 alone.
fn signOf(height: f64) Side {
    return if (height > 0) .above else if (height < 0) .below else .on;
}

/// Sorts `marks` by their places along their trace, and counts the starts and ends before each.
fn inOrder(marks: []Mark) void {
    std.mem.sort(Mark, marks, {}, Mark.before);
    var open: i32 = 0;
    for (marks) |*m| {
        m.open = open;
        open += if (m.start) 1 else -1;
    }
}

/// How many starts more than ends `marks`, in order (`inOrder`), have.
fn openAt(marks: []const Mark) i32 {
    if (marks.len == 0) return 0;
    const last = marks[marks.len - 1];
    return last.open + @as(i32, if (last.start) 1 else -1);
}

/// The first of `marks`, in order, that `s` is not past by more than `slack`.
fn firstPast(marks: []const Mark, s: f64, slack: f64) usize {
    var low: usize = 0;
    var high = marks.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (s > marks[middle].s + slack) low = middle + 1 else high = middle;
    }
    return low;
}

/// Whether the circle `marks` are ordered on is run at `s`, or within `aside` of it, `first` the
/// times it is before the first mark (`Section.wound`).
fn runBeside(marks: []const Mark, first: i32, s: f64, aside: f64) bool {
    if (stretchRunAt(marks, 0, first, s, aside)) return true;
    // The stretches beside `s`, and beside it a turn on and a turn back, where the one through
    // the circle's own start is near; to twice `aside`, that rounding leaves none out
    for ([_]f64{ s, s + TWO_PI, s - TWO_PI }) |at| {
        for (@max(firstPast(marks, at, 2 * aside), 1)..marks.len) |i| {
            if (at < marks[i - 1].s - 2 * aside) break;
            if (stretchRunAt(marks, i, first, s, aside)) return true;
        }
    }
    return false;
}

/// Whether the stretch before mark `i` is run, and holds `s` or has it within `aside`
/// (`runBeside`).
fn stretchRunAt(marks: []const Mark, i: usize, first: i32, s: f64, aside: f64) bool {
    work.add(.section_steps, 1);
    if (first + marks[i].open == 0) return false;
    // How far past the stretch's start `s` is, and how far the stretch goes
    const gap = gapBefore(marks, i);
    return @mod(s - (marks[i].s - gap) + aside, TWO_PI) <= gap + 2 * aside;
}

/// The angle from the mark before mark `i` to it, round the circle the marks are ordered
/// on.
fn gapBefore(marks: []const Mark, i: usize) f64 {
    return if (i == 0) marks[0].s + TWO_PI - marks[marks.len - 1].s else marks[i].s - marks[i - 1].s;
}

/// Checks the section's outline closed: at every vertex of the arrangement as much of the
/// pieces arrives as leaves (each edge's contributions summed, along less against). The faces'
/// chains promise it (`Section.crossing`) and the overlay's welds keep it; were an end left
/// open, the section would come out empty or short where the solid holds material, with
/// nothing said (finds cc, ea, ff and hm, before the chains), so it fails here instead.
fn closedOutline(allocator: std.mem.Allocator, o: *const Overlay, diag: *Diagnostics) Error!void {
    const balance = try allocator.alloc(i32, o.points.items.len);
    defer allocator.free(balance);
    @memset(balance, 0);
    for (o.edges.items) |e| {
        var net: i32 = 0;
        for (o.contributions.items[e.first_contribution..][0..e.contributions]) |c| net += if (c.along) 1 else -1;
        balance[e.a] -= net;
        balance[e.b] += net;
    }
    if (std.mem.allEqual(i32, balance, 0)) return;
    return diag.fail(error.IntersectionFailed, .{ .code = .loop_not_closed, .label = "the section's outline, left open," });
}

/// `err`, the outline's sheet refused with the findings from `at` on: for a size, the section's own
/// refusal. A strip of it no wider than two zones has no edge at its end, or is no face, by the
/// sheet's rules, whose entities are none the caller has: it is the solid's features there that are
/// too near.
fn tooNarrow(tol: Tolerance, diag: *Diagnostics, at: usize, err: Error) Error {
    if (err != error.Degenerate) return err;
    for (diag.findings.items[at..]) |*f| {
        if (f.severity != .failure) continue;
        // At one of those rules' limits to rounding it is refused at the tolerance still (D27),
        // without the sheet's entity: a sliver a hair wider is a face, and made
        if (f.code == .at_tolerance) {
            f.* = .{ .code = .at_tolerance, .label = "a strip of the section, seen from over the plane, as wide as a face or as long as an edge must be to rounding,", .measured = f.measured, .threshold = f.threshold };
            continue;
        }
        // How wide the strip is: a sliver's area over half its perimeter, its limit over the zone
        const width = switch (f.code) {
            .edge_too_short, .vertices_too_close, .below_feature_size => f.measured,
            .sliver_face => f.measured / f.threshold * tol.zone,
            else => continue,
        };
        f.* = .{ .code = .below_feature_size, .label = "the sides or the ends of a strip of the section, seen from over the plane,", .measured = width, .threshold = check.shortest(tol) };
    }
    return err;
}

fn flat(p: Vec3) Vec2 {
    return .{ p[0], p[1] };
}

fn overlayError(diag: *Diagnostics, err: overlay_mod.Error) Error {
    return overlay_mod.refusal(diag, err, .{ .edges = "a section's edges", .at_tolerance = "two curves of a section the zone apart to within rounding, touching or not," });
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
