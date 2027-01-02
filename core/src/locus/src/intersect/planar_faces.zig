//! Where two planar faces meet (docs/architecture.md §7.2, §9.1): the closed set the two
//! faces share, as points and segments of the line their planes meet in, or the word that
//! they lie in one plane (whose overlap is the overlay's to find, §7.3). The faces may be
//! of one body (the checker's overlap rules, `query/overlap.zig`) or of two.
//!
//! On the line `L` the planes meet in, each face's share is bounded where its boundary
//! crosses the other face's plane, so those crossings (each edge's, by
//! `curve_surface.curvePlane`, an edge lying in the plane giving its ends) are every
//! point where "in both faces" can change along `L`. Sorted along `L`, each crossing and
//! the middle of each gap between two is classified against both faces
//! (`query/in_face.zig`); a run of crossings in both, each gap between them in both by its
//! middle, is a segment, and a crossing in both next to no such gap is a point. Where the
//! crossings in both lie off one line, two not next to each other are asked too
//! (`acrossPlaces`). Tolerant
//! classification of 3D points (§6's second tier), never an angle: two faces are coplanar
//! when every edge of one lies in the other's plane, each of its ends within the
//! intersection tolerance and its vertex's gap of it (`crossings`).

const std = @import("std");
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const in_face = @import("../query/in_face.zig");
const beside = @import("../query/beside.zig");
const face_edges = @import("../query/face_edges.zig");
const curve_surface = @import("curve_surface.zig");
const incidence = @import("../geometry/incidence.zig");
const canonical = @import("../geometry/canonical.zig");
const overlay_mod = @import("../sketch/overlay.zig");
const curves = @import("../geometry/curves.zig");
const Smooth = @import("../topology/smooth.zig").Smooth;
const work = @import("../work.zig");
const scan = @import("../spatial/scan.zig");
const bvh_mod = @import("../spatial/bvh.zig");
const collect = @import("../spatial/collect.zig");
const bbox = @import("../topology/bbox.zig");
const Body = body_mod.Body;
const Frame = geometry.Frame;
const Plane = curve_surface.Plane;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// How far, in zones, the arcs and lines a circle at an angle to a plane is drawn as there may
/// leave it (`addSeen`): the rounding a maker leaves unsaid of an edge off its face, about, so
/// that what is drawn so decides nothing the circle would not.
const SEEN_OFF: f64 = 0.01;
/// The most pieces they are.
const MAX_SEEN = 256;
/// Of no more marks than this each is asked whether it is in a face without its box (`meet`).
const FEW_MARKS = 8;
/// How far, in tolerances, the points two faces share lie off one line before segments between any
/// two of them are asked (`acrossPlaces`): half, as a chain may pass either side of it
/// (`query/overlap.zig`'s `FOLD_REACH`).
const BEND = 0.5;

/// A point where a face's boundary meets the other's plane, and its reach beyond the
/// tolerance: the gap of the vertex it is, 0 for an edge's crossing; the vertices it is,
/// one of each face's boundary (`Vertices`); whether it lies in both faces (`inBoth`, once
/// the marks are kept).
pub const Mark = struct { p: Vec3, gap: f64, vertex: Vertices = .{}, in_both: bool = false };

/// The vertices a point is, at most one of each of the two faces' boundaries (`of[0]`
/// for the first face's, `of[1]` for the second's, by which face's boundary the mark came
/// from: the faces may be of one body, the overlap rules'). Where `meet` keeps one mark of
/// several within the zone of each other, the kept one has the vertices of all, each
/// face's in its slot, so no order along the line picks which vertex is read by record:
/// keeping the first mark's alone, a mirror, which turns the order along the line over,
/// kept the other face's vertex (the audit of 2026-12-06/07, C7). Two different vertices
/// of one face's boundary within the zone of each other (an edge shorter than it, which
/// the checker refuses) put that slot in conflict, which no later mark undoes (`merged`
/// is associative and commutative, so the marks' order decides nothing): that slot is
/// read as none. The point is still read by record through the other slot's vertex where
/// it has one (with one body, that vertex bounds every face whose loops pass through it,
/// whatever the order), else measured, as one that is no vertex.
pub const Vertices = struct {
    of: [2]Slot = .{ .none, .none },

    /// A face's slot: no vertex, one, or two that differ (`conflict`, read as none).
    pub const Slot = union(enum) {
        none,
        vertex: VertexOf,
        conflict,

        /// The vertex read by record, null for none and for a conflict.
        pub fn read(self: Slot) ?VertexOf {
            return switch (self) {
                .vertex => |v| v,
                .none, .conflict => null,
            };
        }

        /// This slot and `other` as one: none gives the other; a conflict stays one; two
        /// vertices the same are that vertex, two that differ a conflict.
        fn merged(self: Slot, other: Slot) Slot {
            return switch (self) {
                .none => other,
                .conflict => .conflict,
                .vertex => |x| switch (other) {
                    .none => self,
                    .conflict => .conflict,
                    .vertex => |y| if (x.body == y.body and x.v == y.v) self else .conflict,
                },
            };
        }
    };

    /// Vertex `v` of the boundary of face `side` (0 the first, 1 the second); none where
    /// `v` is none.
    pub fn one(side: u1, v: VertexOf) Vertices {
        var self: Vertices = .{};
        if (v.body != null and v.v != .none) self.of[side] = .{ .vertex = v };
        return self;
    }

    /// The vertices of both, slot by slot (`Slot.merged`).
    pub fn merged(self: Vertices, other: Vertices) Vertices {
        return .{ .of = .{ self.of[0].merged(other.of[0]), self.of[1].merged(other.of[1]) } };
    }

    /// Whether one of them is a vertex of face `f` of `body` (`VertexOf.bounds`).
    pub fn bounds(self: Vertices, body: *const Body, f: types.FaceIndex, known: ?*const Known, diag: *Diagnostics) Error!bool {
        for (self.of) |slot| if (slot.read()) |v| if (try v.boundsIn(body, f, known, diag)) return true;
        return false;
    }

    /// Whether one of them is a vertex of `body`.
    pub fn isOf(self: Vertices, body: *const Body) bool {
        for (self.of) |slot| if (slot.read()) |v| if (v.body == body) return true;
        return false;
    }

    /// Whether one of these and one of `other` are the two ends of one straight edge of
    /// face `f` of `body` (`VertexOf.endsAnEdgeOf`).
    pub fn endsAnEdgeOf(self: Vertices, other: Vertices, body: *const Body, f: types.FaceIndex, known: ?*const Known, diag: *Diagnostics) Error!bool {
        for (self.of) |xs| for (other.of) |ys| {
            const x = xs.read() orelse continue;
            const y = ys.read() orelse continue;
            if (try x.endsAnEdgeOf(y, body, f, known, diag)) return true;
        };
        return false;
    }
};

/// The vertex of a body a point is, when it is one (`body` null when it is none): on every
/// face its loops pass through by record (`bounds`), never measured against such a face,
/// as a pave block of a face's own edge is on that face (`boolean/pave.zig`'s `ownBlock`;
/// OCCT's `BOPDS_FaceInfo::VerticesOn`, a face's vertices by its topology). Measured, a
/// result's vertex whose gap covers its edges' lines to D27's band (`cover.coverLine`, the
/// tolerance and its gap from them less the band) lies on its own face's boundary at its
/// reach to rounding by construction: the overlap rules refused a union the boolean made
/// (`at_tolerance`, a hull's vertex 2.031e-5 from its face's two edges at a reach of
/// 2.031e-5; the locus_solids session on 4e969adf, eh).
pub const VertexOf = struct {
    body: ?*const Body = null,
    v: types.VertexIndex = .none,

    /// Whether this is a vertex of face `f` of `body`: one its loops pass through.
    pub fn bounds(self: VertexOf, body: *const Body, f: types.FaceIndex, diag: *Diagnostics) Error!bool {
        if (self.body != body or self.v == .none) return false;
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            if (body.loop(l).vertex == self.v) return true;
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(diag)) |c| {
                work.add(.boundary_edges, 1);
                if (body.coedgeStart(c) == self.v) return true;
            }
        }
        return false;
    }

    /// `bounds`, by the face's corners when the caller keeps them (`known`).
    fn boundsIn(self: VertexOf, body: *const Body, f: types.FaceIndex, known: ?*const Known, diag: *Diagnostics) Error!bool {
        const k = known orelse return self.bounds(body, f, diag);
        return self.body == body and self.v != .none and k.corners.contains(self.v);
    }

    /// Whether this and `other` are the two ends of one straight edge of face `f` of
    /// `body`: a segment between their points is that edge's chord, on the face's boundary
    /// by record, as a vertex of the face is (`bounds`; eh) and a section's trace between
    /// the ends of the face's own edge is that edge (`boolean/section.zig`'s
    /// `runs`; ed). Measured, the middle of a copy of the face's edge (two
    /// solids of a body touching along it, one edge for each) stood from the edge's line
    /// as its ends do, the tolerance and their gaps less a band by construction, and the
    /// overlap rules refused it at the tolerance to rounding (the locus session's find es on
    /// 621b9ee0, the chain moved whole).
    fn endsAnEdgeOf(self: VertexOf, other: VertexOf, body: *const Body, f: types.FaceIndex, known: ?*const Known, diag: *Diagnostics) Error!bool {
        if (self.body != body or other.body != body or self.v == .none or other.v == .none) return false;
        if (known) |k| return k.joins(body, self.v, other.v);
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(diag)) |c| {
                work.add(.boundary_edges, 1);
                if (straightBetween(body, body.coedge(c).edge, self.v, other.v)) return true;
            }
        }
        return false;
    }
};

/// Whether edge `e` is straight, from one of `u` and `v` to the other.
fn straightBetween(body: *const Body, e: types.EdgeIndex, u: types.VertexIndex, v: types.VertexIndex) bool {
    const edge = body.edge(e);
    return edge.curve.kind == .line and ((edge.start == u and edge.end == v) or (edge.start == v and edge.end == u));
}

/// A point placed in a face by record where one holds (`placeAt`): `p`, reaching `gap`
/// beyond the tolerance; the vertex it is, when it is one; for the middle of a segment, the
/// vertices its ends are (`VertexOf.endsAnEdgeOf`).
pub const At = struct { p: Vec3, gap: f64, vertex: Vertices = .{}, ends: [2]Vertices = .{ .{}, .{} } };

/// How a reading of two faces (`meet` and the overlap rules' pieces, `query/overlap.zig`)
/// takes what is at a limit to rounding (D27), each question in one of two worlds: a point at a
/// face's boundary on the boundary, or on the side the face's loops put it (`in_face.byLoops`),
/// every such point alike; two faces at the angular tolerance parallel, or not. The reader
/// reads the pair in the first worlds and, where it met such a point (`met_point`) or angle
/// (`met_angle`), in the others, each question's apart from the other's, and refuses
/// (`at_tolerance`, naming the face) only where two findings differ (`query/overlap.zig`'s
/// `pairFinding`); where they agree they decide nothing. Refused at its
/// first reading, a box's edge crossing a union's face the tolerance to rounding from the
/// face's bottom edge, outside it by its loops and on the edge's own face's boundary, was
/// refused though on both boundaries it is where the faces touch (as an edge they share
/// is) and outside the face it is no piece: the result was refused one way round and made
/// the other, where a join had kept the face's bottom edge on the other operand's line
/// 1.4e-5 away (`boolean/simplify.zig`'s `hold`; the locus_solids session on 59ce02d1,
/// ge). A reading that met no such point or angle read the same in either world. A reading may
/// be refused where the first was not: faces taken as parallel have one place along their line,
/// every pair of points in it asked (`meet`), and faces taken as not have the places
/// `Along.places` cuts, which refuses two points whose place hangs on the angle to rounding;
/// the reader counts that a finding that differs.
pub const Band = struct {
    points: Points = .boundary,
    angle: Angle = .parallel,
    /// The first point read at a face's boundary to rounding, and the two faces' angle at the
    /// angular tolerance to rounding (`parallel`): the face, what was compared and how.
    met_point: ?Met = null,
    met_angle: ?Met = null,

    pub const Points = enum { boundary, loops };
    pub const Angle = enum { parallel, apart };
    pub const Met = struct { face: types.FaceIndex, label: []const u8 = "a point on a face's boundary or not", comparison: canonical.Comparison };

    /// Whether planes of unit normals `n_a` and `n_b`, the second face `f`'s, are parallel
    /// within the angular tolerance: at it to rounding, in the world of that name alone. Taken by
    /// the plain comparison, a bottom at that angle under a top it met off one line lay on
    /// it in one frame and not in another (nt).
    fn parallel(self: *Band, n_a: Vec3, n_b: Vec3, f: types.FaceIndex, tol: Tolerance) bool {
        return switch (parallelPlanes(n_a, n_b, tol)) {
            .same => true,
            .apart => false,
            .at_tolerance => |c| {
                if (self.met_angle == null) self.met_angle = .{ .face = f, .label = "two faces parallel within the angular tolerance or not", .comparison = c };
                return self.angle == .parallel;
            },
        };
    }

    /// `p`'s place in face `f` of `body` as `placedAt` read it (`placed_at`), taken in this
    /// world.
    fn take(self: *Band, body: *const Body, f: types.FaceIndex, p: Vec3, placed_at: in_face.Placed, diag: *Diagnostics) Error!in_face.Place {
        return switch (placed_at) {
            .inside => .inside,
            .outside => .outside,
            .boundary => .boundary,
            .at_tolerance => |c| {
                if (self.met_point == null) self.met_point = .{ .face = f, .comparison = c };
                return switch (self.points) {
                    .boundary => .boundary,
                    .loops => try in_face.byLoops(body, f, p, null, diag),
                };
            },
        };
    }

    /// Whether what shows only with a point past the limit `met` compares it to is so in this world:
    /// in the loops' alone.
    fn onlyByLoops(self: *Band, met: Met) bool {
        if (self.met_point == null) self.met_point = met;
        return self.points == .loops;
    }
};

pub const Relation = union(enum) {
    /// The faces share no point.
    apart,
    /// Their planes cross; what they share is in the pieces (maybe none).
    crossing,
    /// One lies in the other's plane: what they share is a region, a segment or a point of
    /// that plane, the one named, for the overlay to find there.
    coplanar: Holder,
};

/// Which of two faces' planes holds both, one face lying in the other's (its every edge
/// within the tolerance of it, `crossings`): the first's when the second lies in it, the
/// second's when the first lies in it, both for two faces of one plane. A face narrower than
/// the tolerance over the sine of its angle to a plane lies in that plane at any angle,
/// and the plane holds it; its own plane does not hold the other face. What the two share
/// is a region of the holding plane only: flattened into the narrow face's own plane, a
/// face 64.7° off it covered it, where the narrow face, flattened into the other's, is a
/// strip 9e-6 wide along their shared edge, within the zone of it (the overlap rules on
/// the nightly's extruded sheet, 2026-11-21, bu: the narrow face first, the faces
/// overlapped; the other way round, they did not).
pub const Holder = struct {
    /// The first face's plane holds the second face.
    first: bool,
    /// The second face's plane holds the first face.
    second: bool,
};

/// A piece of what two faces share: the segment from `a` to `b` along their planes'
/// line, or the point `a` when `b` is `a`; each end with the gap of the vertex it is (0
/// for a crossing, which is none), by which it reaches (`incidence.reach`).
pub const Piece = struct {
    a: Vec3,
    b: Vec3,
    gap_a: f64 = 0,
    gap_b: f64 = 0,
    /// The vertices the ends are, when they are vertices (`Vertices`).
    vertex_a: Vertices = .{},
    vertex_b: Vertices = .{},

    /// The reach beyond the tolerance of a point between the ends: the larger end's, the
    /// segment between two vertices lying within it of whatever both lie on.
    pub fn gapBetween(self: Piece) f64 {
        return @max(self.gap_a, self.gap_b);
    }

    pub fn isPoint(self: Piece) bool {
        return self.a[0] == self.b[0] and self.a[1] == self.b[1] and self.a[2] == self.b[2];
    }
};

/// The frame of planar face `f`'s plane, or null when its surface is not a plane.
pub fn frameOf(body: *const Body, f: types.FaceIndex) ?Frame {
    const surface = body.face(f).surface;
    if (surface.kind != .plane) return null;
    return body.geometry.planes.items[surface.index].frame;
}

/// The plane of a frame's `xy`.
pub fn planeOf(frame: Frame) Plane {
    return .{ .n = frame.z, .d = vec.dot(frame.z, frame.origin) };
}

/// The direction `d` of a line given its sign by the line alone, its largest component
/// positive: two planes' normals crossed the other way round give the exact negation (each
/// component's products subtracted the other way), so a pair of faces taken in either order
/// orders its points along one direction (`alongBefore`).
pub fn lineDirection(d: Vec3) Vec3 {
    return if (d[vec.maxAxis(d)] < 0) vec.scale(d, -1) else d;
}

/// Whether two planes of unit normals `n_a` and `n_b` are parallel within the angular
/// tolerance (`1 − |cos|` against it, either facing): the same, apart, or at it to rounding.
pub fn parallelPlanes(n_a: Vec3, n_b: Vec3, tol: Tolerance) canonical.Verdict {
    return canonical.verdict(&.{canonical.Comparison.angle(1.0 - @abs(vec.dot(n_a, n_b)), tol.angle)});
}

/// The one decision on two planar faces crossing each other where they meet, parallel within
/// the angular tolerance (`parallel`, `parallelPlanes`' verdict; `crossing`, whether they
/// cross there): refused, `below_feature_size` naming `entity`; the angle at that tolerance
/// to rounding, or the crossing hanging on a measure at the tolerance to rounding,
/// `at_tolerance` (D27). Planes parallel within the angular tolerance have no line of their
/// own, and where such faces cross they lie within the tolerance of each other over a strip
/// `2 tol / sin θ` wide, along which one is over the other on one side and under it on the
/// other: whatever meets them there takes one side of the two for both. Where they meet
/// is each caller's own: the slicing plane, which has no boundary, meets a face over all of
/// it, which crosses it with a corner beyond the zone either side (`boolean/section.zig`:
/// the section had no area where the solid held material, a wedge's bottom 6.3e-5 rad off
/// the plane, ea); two faces of the boolean's operands meet along the line of the merged
/// vertices both hold (`boolean/pave.zig`'s `hingedWithin`), which they cross along where
/// their planes' heights differ either way at its vertices (a hull's base and a box's top,
/// the top's slit hinged on the base's edge, four coedges, du). Two such faces whose planes
/// cross along that line or away from it hinge on it, one face on one side of the other
/// there, and are classified by their corners and turns (`boolean/classify.zig`).
pub fn refuseCrossingParallel(parallel: canonical.Verdict, crossing: canonical.Verdict, n_a: Vec3, n_b: Vec3, tol: Tolerance, entity: diagnostics.EntityRef, diag: *Diagnostics) Error!void {
    if (parallel == .apart) return;
    switch (crossing) {
        .apart => return,
        .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = entity, .label = "two planar faces parallel within the angular tolerance, crossing each other or not by a corner the tolerance from a plane to rounding", .measured = c.measured, .threshold = c.limit }),
        .same => {},
    }
    return switch (parallel) {
        .at_tolerance => |c| diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = entity, .label = "two planar faces crossing each other, parallel or not, the angle between them the angular tolerance to rounding", .measured = c.measured, .threshold = c.limit }),
        else => diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = entity, .label = "two planar faces crossing each other parallel within the angular tolerance, within the tolerance of each other over a strip wider than it,", .measured = 1.0 - @abs(vec.dot(n_a, n_b)), .threshold = tol.angle }),
    };
}

/// Whether point `p` comes before `q` along a line of direction `line` (`lineDirection`'s):
/// by their positions along it, two at one position by the points themselves
/// (`vec.pointBefore`). The exact pass of `Along.places`, which then cuts the points into
/// places along the line, unordered within each.
pub fn alongBefore(line: Vec3, p: Vec3, q: Vec3) bool {
    const sp = vec.dot(p, line);
    const sq = vec.dot(q, line);
    if (sp != sq) return sp < sq;
    return vec.pointBefore(p, q);
}

/// Points two planar faces share, along their line (D28's ties): points on two faces lie
/// within the tolerance of the faces' line, not on it, so two can be at one place along it
/// and apart across it, and which gaps between them are pieces then hangs on no order
/// (`places`). The line's direction is the line's own (`lineDirection`), so a pair of faces
/// taken in either order sorts its points alike. Faces facing opposite ways have no across
/// either way round would agree on, and two of their points at one position along the line
/// to rounding are refused (`at_tolerance`). Points within `one` of each other are one
/// point, in any order, and tie with nothing.
pub const Along = struct {
    line: Vec3,
    /// Whether the faces face opposite ways, parallel within the angular tolerance.
    opposite: bool,
    /// How near two points are one point.
    one: f64,
    /// The size the points round at, where it is more than their own.
    size: f64 = 0,

    pub fn init(line: Vec3, out_a: Vec3, out_b: Vec3, one: f64, tol: Tolerance) Along {
        return .{ .line = line, .opposite = vec.dot(out_a, out_b) < 0 and tol.parallel(out_a, out_b), .one = one };
    }

    /// What `places` refuses: two points at one place along the line with no across
    /// (`at`); or two whose place hangs on the angle between them to rounding while the
    /// pieces asked hang on it (`steep`, with its comparison).
    pub fn Refusal(comptime T: type) type {
        return union(enum) { at: [2]T, steep: struct { pair: [2]T, comparison: canonical.Comparison } };
    }

    /// What `places` finds: how many groups (each the items from `starts[k]` to
    /// `starts[k + 1]`), or what it refuses.
    pub fn Places(comptime T: type) type {
        return union(enum) { groups: usize, refused: Refusal(T) };
    }

    /// Whether `p` and `q` are at one place along the line by the angle whose sine is
    /// `ratio`: along it at most `ratio` times across it, across being the whole of their
    /// separation square to the line; at that to rounding, the comparison. Across measured
    /// along `line × (n_a + n_b)` alone, two corners of a gap between two walls,
    /// apart along the normals' sum only, were 0 along and 0 across to rounding, refused
    /// as at the angle, where they are at one position along the line exactly (the
    /// overlap rules' marks, which take their places since fo).
    fn steepPair(self: Along, ratio: f64, p: Vec3, q: Vec3, scale: f64) union(enum) { yes, no, at: canonical.Comparison } {
        const d = vec.sub(q, p);
        const s = vec.dot(d, self.line);
        const along = @abs(s);
        const limit = ratio * vec.length(vec.addScaled(d, self.line, -s));
        const c = canonical.Comparison.distance(along, limit, scale);
        if (@abs(along - limit) <= c.band) return .{ .at = c };
        return if (along < limit) .yes else .no;
    }

    /// Whether `x` and `y` are two points, more than `one` apart.
    fn two(self: Along, x: Vec3, y: Vec3) bool {
        return vec.distance(x, y) > self.one;
    }

    /// Sorts `items` in the exact order along the line (`alongBefore`), each a point by
    /// `pointOf(context, item)`, and the scale of their coordinates.
    fn exact(self: Along, comptime T: type, items: []T, context: anytype, comptime pointOf: fn (@TypeOf(context), T) Vec3) f64 {
        const Exact = struct {
            ctx: @TypeOf(context),
            line: Vec3,
            fn lessThan(o: @This(), x: T, y: T) bool {
                return alongBefore(o.line, pointOf(o.ctx, x), pointOf(o.ctx, y));
            }
        };
        std.mem.sort(T, items, Exact{ .ctx = context, .line = self.line }, Exact.lessThan);
        var scale = self.size;
        for (items) |item| scale = @max(scale, canonical.magnitude(&.{pointOf(context, item)}));
        return scale;
    }

    /// The places along the line of `items` (the paves' merged vertices on two faces, the
    /// overlap rules' marks),
    /// each a point by `pointOf(context, item)`: `items` sorted in the exact order along
    /// it, and cut into groups, `starts` given more than twice as many slots as there are
    /// items. Two points whose separation lies across the line within the angle whose sine
    /// is `ratio` (along it at most `ratio` times across it) are at one place along it,
    /// whatever their positions round to; a group is every point from one such pair's first
    /// to its last, along the line, and groups of them that overlap along it are one (a
    /// lone point a group of its own). With no across (faces facing opposite ways), points
    /// at one position to rounding are one place, and two of them refused (`at`).
    ///
    /// A pair at that angle to rounding (D27) is refused (`steep`) where the pieces asked
    /// hang on it: where taking it at one place asks a pair of two points that can end a
    /// piece (`candidateOf(context, item)`: every merged vertex the paves have on both
    /// faces; a mark in both faces for the overlap rules) that taking it apart does not.
    /// Taken at one place, a pair only joins groups next to each other along the line,
    /// which asks every pair it asked apart and more, so with several such pairs every
    /// way of taking them asks pairs between the two, and where those two ask the same
    /// pairs of such points every way gives the same pieces. The places asked together are next to
    /// each other among those with such a point, as the readers take them (`sharedBy`,
    /// `acrossPlaces`): a mark in one face alone is a place that ends no gap. Counted among all of
    /// them, a corner 9.4 zones off the end of an edge two faces share, on the plane of one and
    /// outside it, was read as parting the edge's two ends or not, and refused a sound solid cut
    /// from a wedge 3e5 out, which the boolean had made.
    ///
    /// Refused whatever it changed, a
    /// plate's vertical corner edge on a hull's face at 45°, its ends 4.2e-5 apart across
    /// the line of that face with another plate's side turned by the angular tolerance's
    /// own angle, stood at the plate's turn from square to the line, and the overlap rules
    /// refused the union the boolean made, every mark of the two faces outside the side, in
    /// every frame and either way round (the locus session on 42ba0dd6, fz).
    ///
    /// A group is not ordered: each of its pairs, and each of its points with each of the
    /// groups' either side, is a piece the faces may share (`boolean/pave.zig`'s face–face),
    /// so no order across the line decides which of them is. Ordered across by
    /// `line × (n_a + n_b)`, the faces' outward normals summed, the order turned over with a
    /// mirror while the line, its largest component positive, need not: a box's corner and
    /// two merged vertices at one place along a hull's face's line with the box's bottom,
    /// 5.5e-5 apart across it, the corner joined in place to the farther of the two, the
    /// three a sliver triangle (`sliver_face`), and mirrored to the nearer, made (the solids
    /// oracle's mirrored replay on 9015ab26, dv). No sign of the line and the normals is the
    /// same with the faces swapped and turned over with a mirror (a mirror in the plane of
    /// the two normals swaps them), and a choice by the points' distances lies below
    /// rounding far out. Every pair taken, the shape between them is the paves' sections'
    /// and the result's rules': a sliver they span is refused as one, and pieces crossing
    /// each other are refused where the sections are measured (`sectionsApart`).
    ///
    /// One place to rounding alone is a window that moves with the points: rounding at a
    /// point's coordinates, 64 ulps of them, is 1e-13 in place and 4e-9 at 3e5, and a
    /// hull's corner and a plate's merged vertex 2.7e-5 apart across the faces' line and
    /// 7e-10 along it were two places in place and one moved whole, so the gaps differed
    /// and a sliver 2.7e-5 wide was made in place only (the ReleaseSafe session on
    /// ff515852, cx). The angle between two points is the solids' own, the same wherever
    /// they are; a fixed distance along the line would chain (a notch's apex 1.9e-5 along
    /// from each of the points either side, those two 3.8e-5 apart, all three taken for one
    /// place). Every pair is asked, not only neighbours in the exact order: two points at
    /// one position exactly are in that order by their coordinates, which a move changes.
    pub fn places(self: Along, comptime T: type, items: []T, context: anytype, comptime pointOf: fn (@TypeOf(context), T) Vec3, comptime candidateOf: fn (@TypeOf(context), T) bool, ratio: f64, starts: []usize) Places(T) {
        const n = items.len;
        std.debug.assert(starts.len > 2 * n);
        const scale = self.exact(T, items, context, pointOf);
        // No two are farther apart across the line than twice the farthest from the first, so none
        // farther along it than that allows are at one place
        var widest: f64 = 0;
        for (items) |item| {
            const d = vec.sub(pointOf(context, item), pointOf(context, items[0]));
            widest = @max(widest, vec.length(vec.addScaled(d, self.line, -vec.dot(d, self.line))));
        }
        const longest = 2 * (ratio * 2 * widest + canonical.roundingAt(scale));
        // Each item's last partner along the line, itself for none: a pair at the angle to
        // rounding taken apart, and taken at one place; each then its group's number
        const apart = starts[0..n];
        const joined = starts[n .. 2 * n];
        var steep: ?Refusal(T) = null;
        for (items, 0..) |x, i| {
            apart[i] = i;
            joined[i] = i;
            const px = pointOf(context, x);
            for (items[i + 1 ..], i + 1..) |y, j| {
                const py = pointOf(context, y);
                work.add(.face_marks, 1);
                if (vec.dot(vec.sub(py, px), self.line) > longest and !scan.scanning()) break;
                const one_place = if (self.opposite) canonical.sameToRounding(vec.dot(px, self.line), vec.dot(py, self.line), scale) else switch (self.steepPair(ratio, px, py, scale)) {
                    .yes => true,
                    .no => false,
                    .at => |c| {
                        joined[i] = j;
                        if (steep == null) steep = .{ .steep = .{ .pair = .{ x, y }, .comparison = c } };
                        continue;
                    },
                };
                if (one_place) {
                    apart[i] = j;
                    joined[i] = j;
                }
            }
        }
        const groups = groupNumbers(apart);
        if (steep) |refusal| {
            _ = groupNumbers(joined);
            for (items, 0..) |x, i| {
                if (!candidateOf(context, x)) continue;
                // How many places with a candidate lie past `x`'s, taken either way
                var past_apart: usize = 0;
                var past_joined: usize = 0;
                var last = i;
                for (items[i + 1 ..], i + 1..) |y, j| {
                    if (!candidateOf(context, y)) continue;
                    past_apart += @intFromBool(apart[j] != apart[last]);
                    past_joined += @intFromBool(joined[j] != joined[last]);
                    last = j;
                    if (past_joined > 1) break;
                    if (past_apart > 1) return .{ .refused = refusal };
                }
            }
        }
        // Each group's first item (written behind the numbers read)
        var filled: usize = 0;
        for (0..n) |i| {
            if (i > 0 and apart[i] == filled - 1) continue;
            starts[filled] = i;
            filled += 1;
        }
        starts[groups] = n;
        if (self.opposite) for (starts[0..groups], starts[1 .. groups + 1]) |from, to| {
            const group = items[from..to];
            for (group, 0..) |x, k| for (group[k + 1 ..]) |y| {
                if (self.two(pointOf(context, x), pointOf(context, y))) return .{ .refused = .{ .at = .{ x, y } } };
            };
        };
        return .{ .groups = groups };
    }

    /// Turns each item's last partner along the line (`last`, itself for none) into the
    /// number of its group, every item from a pair's first to its last one group, groups
    /// that overlap one; how many groups.
    fn groupNumbers(last: []usize) usize {
        var groups: usize = 0;
        var i: usize = 0;
        while (i < last.len) {
            var end = last[i];
            var j = i + 1;
            while (j <= end) : (j += 1) end = @max(end, last[j]);
            @memset(last[i..j], groups);
            groups += 1;
            i = j;
        }
        return groups;
    }
};

/// What planar faces `fa` of `a` and `fb` of `b` share, the pieces appended to `pieces`
/// in order along the line, a point at a face's boundary to rounding, and the faces' angle at
/// the angular tolerance to rounding, taken in `band`'s worlds; `smooth_a` and `smooth_b` the bodies' smooth vertices (`crossings`); `known` the faces'
/// boundaries in trees, where the caller keeps them. Both faces must be planar.
pub fn meet(allocator: std.mem.Allocator, a: *const Body, smooth_a: *const Smooth, fa: types.FaceIndex, b: *const Body, smooth_b: *const Smooth, fb: types.FaceIndex, known: [2]?*const Known, tol: Tolerance, band: *Band, pieces: *std.ArrayList(Piece), diag: *Diagnostics) Error!Relation {
    const frame_a = frameOf(a, fa) orelse return notPlanar(diag, fa);
    const frame_b = frameOf(b, fb) orelse return notPlanar(diag, fb);
    var marks: std.ArrayList(Mark) = .empty;
    defer marks.deinit(allocator);
    if (try Stretch.of(a, fa, b, fb, known, tol, diag)) |stretch| {
        if (try meetAlong(allocator, a, smooth_a, fa, b, smooth_b, fb, known, stretch, tol, band, &marks, pieces, diag)) |relation| return relation;
        marks.clearRetainingCapacity();
    }
    // Each face's boundary on the other's plane
    const in_b = try crossings(allocator, a, smooth_a, fa, 0, b, fb, frame_b, known, null, tol, &marks, diag);
    const in_a = try crossings(allocator, b, smooth_b, fb, 1, a, fa, frame_a, .{ known[1], known[0] }, null, tol, &marks, diag);
    if (in_b or in_a) return .{ .coplanar = .{ .first = in_a, .second = in_b } };
    if (marks.items.len == 0) return .apart;
    // And where an edge of each, lying over the other within reach, passes over its boundary
    try passings(allocator, a, fa, 0, b, fb, frame_b, known, tol, &marks, diag);
    try passings(allocator, b, fb, 1, a, fa, frame_a, .{ known[1], known[0] }, tol, &marks, diag);
    const along = lineDirection(vec.normalized(vec.cross(frame_a.z, frame_b.z)) orelse return .apart);
    return (try sharedBy(allocator, a, fa, b, fb, known, along, null, tol, band, &marks, pieces, diag)).?;
}

/// `meet` of two planes that cross by the marks near both faces alone, `stretch` of the planes' line: null
/// where one further along might be one point or one place with one of them, or there is none, and all
/// are asked. A comb's end crosses the plane of each gap's floor at every other floor's corners, and a
/// star's that of each tip at a tenth of its teeth: 1e7 marks found and put in order for the 1,600 floors
/// of 800 teeth, four of each near.
fn meetAlong(allocator: std.mem.Allocator, a: *const Body, smooth_a: *const Smooth, fa: types.FaceIndex, b: *const Body, smooth_b: *const Smooth, fb: types.FaceIndex, known: [2]?*const Known, stretch: Stretch, tol: Tolerance, band: *Band, marks: *std.ArrayList(Mark), pieces: *std.ArrayList(Piece), diag: *Diagnostics) Error!?Relation {
    const frame_a = frameOf(a, fa).?;
    const frame_b = frameOf(b, fb).?;
    // A face in trees does not lie in the other's plane (`Stretch.of`), one of few edges may
    const in_b = try crossings(allocator, a, smooth_a, fa, 0, b, fb, frame_b, known, stretch, tol, marks, diag);
    const in_a = try crossings(allocator, b, smooth_b, fb, 1, a, fa, frame_a, .{ known[1], known[0] }, stretch, tol, marks, diag);
    if (in_b or in_a or marks.items.len == 0) return null;
    try passings(allocator, a, fa, 0, b, fb, frame_b, known, tol, marks, diag);
    try passings(allocator, b, fb, 1, a, fa, frame_a, .{ known[1], known[0] }, tol, marks, diag);
    if (!stretch.standsAlone(marks, tol)) return null;
    return sharedBy(allocator, a, fa, b, fb, known, stretch.line, stretch.size, tol, band, marks, pieces, diag);
}

/// What the faces share by `marks` (`meet`), their planes crossing along `along`. Where the marks are not
/// all there are, `most` is no less than the size of any: null where a size between theirs and it says
/// another thing of their places.
fn sharedBy(allocator: std.mem.Allocator, a: *const Body, fa: types.FaceIndex, b: *const Body, fb: types.FaceIndex, known: [2]?*const Known, along: Vec3, most: ?f64, tol: Tolerance, band: *Band, marks: *std.ArrayList(Mark), pieces: *std.ArrayList(Piece), diag: *Diagnostics) Error!?Relation {
    const frame_a = frameOf(a, fa).?;
    const frame_b = frameOf(b, fb).?;
    work.add(.marks_sorted, marks.items.len);
    // In the exact order along the line, a mark within the zone of the one before it being
    // that one, the vertices of both kept (`Vertices`): each face's corner on the other's
    // plane comes once from each face
    const Exact = struct {
        fn lessThan(line: Vec3, p: Mark, q: Mark) bool {
            return alongBefore(line, p.p, q.p);
        }
    };
    std.mem.sort(Mark, marks.items, along, Exact.lessThan);
    var kept: usize = 0;
    for (marks.items) |m| {
        if (kept > 0 and tol.samePoint(m.p, marks.items[kept - 1].p)) {
            marks.items[kept - 1].gap = @max(marks.items[kept - 1].gap, m.gap);
            marks.items[kept - 1].vertex = marks.items[kept - 1].vertex.merged(m.vertex);
            continue;
        }
        marks.items[kept] = m;
        kept += 1;
    }
    const points = marks.items[0..kept];
    // Each in both faces or not, which only a piece's ends need and no place changes. One off either
    // face's box is not, and is not asked of the face's every edge: a comb's top crosses each tip's
    // plane at all the tips (find nf)
    const boxes: ?[2]geometry.Box3 = if (points.len > FEW_MARKS and !scan.scanning()) .{ if (known[0]) |k| k.box else try boxOf(a, fa, tol, diag), if (known[1]) |k| k.box else try boxOf(b, fb, tol, diag) } else null;
    for (points) |*m| {
        if (boxes) |both| {
            const about = (geometry.Box3{ .min = m.p, .max = m.p }).inflated(m.gap);
            if (!about.overlaps(both[0]) or !about.overlaps(both[1])) {
                m.in_both = false;
                continue;
            }
        }
        work.add(.face_marks, 1);
        m.in_both = try inBoth(a, fa, b, fb, known, .{ .p = m.p, .gap = m.gap, .vertex = m.vertex }, tol, band, diag);
    }

    // The places along the line, as the paves cut the merged vertices both faces hold
    // (`Along.places`, `boolean/pave.zig`'s face–face): two marks whose separation lies
    // across the line within the angular tolerance are at one place, and a place is not
    // ordered, so no order across the line decides which gaps are pieces. Ordered across by
    // `line × (n_a + n_b)`, which a mirror turns over while the line, its largest component
    // positive, need not turn, a hull's corner 2e-5 off a box's side by its edge and the
    // side's corner beside it, 8.7e-5 apart across the line of the hull's face with the side,
    // were joined in place along the hull's edge and mirrored straight to the side's far
    // corner, a gap whose middle lay inside both faces 4.3e-5 from their boundaries: a
    // difference made in place and refused mirrored (the solids oracle's mirrored replay on
    // cf0456b6, fo). Planes parallel within the angular tolerance have no line of their own
    // (their normals' cross product is noise), and what the rules find of such faces is
    // their distance (`nearest`), so their marks are one place: every pair of them is
    // asked, as the paves ask a place's (`Along.places`), whatever order the noise of the
    // line puts them in, the same in every frame and either way round. Paired with their
    // neighbours along that noise, marks at one position along it were ordered by the
    // points themselves (`vec.pointBefore`), which a mirror turns over (two faces 2e-5 apart at
    // 1e-9 rad, folded on their shared edges and lying on each other, two corners at one
    // height along the line, the one put second paired with the corner above, a gap across
    // both faces in place and along the shared edge mirrored: a union refused in place and
    // made mirrored, the locus_solids session on 89c84233, kp); at one position to
    // rounding one place (`canonical.tieToRounding`, the audit of kp's fix, B1), a shared
    // corner a hair under another corner's height was the next place's alone and the gap
    // from it across both faces to the corner past that was never asked, in every frame
    // (kp's family, a silent miss), and below about 1e-8 rad between the planes the noise
    // of the line's direction outweighs any band. A pair at the angle to rounding is
    // refused only where the pieces hang on it, a pair of marks in both faces asked one way
    // and not the other (`Along.places`, fz)
    var starts: std.ArrayList(usize) = .empty;
    defer starts.deinit(allocator);
    try starts.resize(allocator, 2 * points.len + 1);
    const places: usize = if (band.parallel(frame_a.z, frame_b.z, fb, tol)) one: {
        starts.items[0] = 0;
        starts.items[1] = points.len;
        break :one 1;
    } else places: {
        const order: Along = .{ .line = along, .opposite = false, .one = tol.zone };
        if (most) |size| {
            // A band widens with the size: the same places at either end of it are those at any between
            const wider = try allocator.alloc(usize, 2 * points.len + 1);
            defer allocator.free(wider);
            var at_most = order;
            at_most.size = size;
            const far = at_most.places(Mark, points, {}, markPoint, markInBoth, tol.angleSine(), wider);
            const near = order.places(Mark, points, {}, markPoint, markInBoth, tol.angleSine(), starts.items);
            if (far != .groups or near != .groups or far.groups != near.groups or !std.mem.eql(usize, wider[0 .. far.groups + 1], starts.items[0 .. near.groups + 1])) return null;
            break :places near.groups;
        }
        break :places switch (order.places(Mark, points, {}, markPoint, markInBoth, tol.angleSine(), starts.items)) {
            .groups => |n| n,
            .refused => |refusal| return switch (refusal) {
                // Of faces with no across alone (`opposite`), which these were not taken for
                .at => unreachable,
                .steep => |at| diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, @backingInt(fb)), .label = "two points of two faces whose place along the faces' line hangs on the angular tolerance to rounding", .measured = at.comparison.measured, .threshold = at.comparison.limit }),
            },
        };
    };

    // A piece is a gap between crossings, each end in both faces and the gap in both by its
    // middle, or along a face's boundary where it keeps within reach of it all along
    // (`gapIn`), as the paves cut a section (`boolean/pave.zig`'s face–face): a gap's middle
    // can be within the zone of a face whose end of it is twice that outside, and a piece
    // reaching that end put a point of one face's boundary on the other face (the overlap
    // rules' find in the solids fuzzer, 2026-11-13: a box's corner the intersection tolerance
    // and a rounding from a triangle's corner); a crossing in both with no such gap is a piece
    // of its own, a point. The gaps are each pair of a place's marks and each of its marks
    // with each of the next's that has one in both faces, as the paves ask them. A mark in one
    // face alone ends no gap: where the gap leaves a face it crosses that face's boundary, a
    // mark in both (`passings` for an edge over the face), while a mark of the two planes' own
    // line need not be on the gap, which lies within the tolerance of both faces and off that
    // line. A leaning wall's edge 1.5 zones over a floor crossed the floor's plane 1.5 zones
    // and more beside the floor's edge, the mark there outside the wall, and hid the gap: one
    // leaning by less was refused and by more made (the audit of thin features of 2026-12-27,
    // D1). A run of gaps was one piece, judged by its ends and its middle as one straight
    // segment, while a crossing in the band where planes at a shallow angle stay within the
    // tolerance of each other lies off their line: a notch's apex 6e-5 under a plate's edge,
    // the plate turned 0.3 rad, in both faces, the run's middle over the notch in neither (the
    // edge-case matrix, 2026-11-16). A gap's middle is a point that is no vertex, placed with
    // no gap, as the paves place it: the ends' gaps reach the curve both lie on, not another
    // edge one of them ends (a slit's mouth 9e-5 along the line, its sides at 26.6° to it, its
    // middle 2.01e-5 from them, was on the slit's face by the ends' gaps of 2.5e-6 and in the
    // other face: the faces "touched", a pinch; the 10K session on b1053969). A gap between the
    // two ends of one of a face's own straight edges is that edge, on the face's boundary by
    // record (`placeAt`), as the paves' own block of a face is (`boolean/pave.zig`'s
    // `ownBlock`; OCCT's `BOPDS_FaceInfo::PaveBlocksOn`): measured, the edge's line the
    // tolerance off the chord, it was at the boundary to rounding moved far (fw)
    const first = pieces.items.len;
    const joined = try allocator.alloc(bool, points.len);
    defer allocator.free(joined);
    @memset(joined, false);
    for (0..places) |k| {
        const own_end = starts.items[k + 1];
        if (!anyInBoth(points[starts.items[k]..own_end])) continue;
        const next: usize = for (k + 1..places) |l| {
            if (anyInBoth(points[starts.items[l]..starts.items[l + 1]])) break l;
        } else k;
        const next_end = starts.items[next + 1];
        for (starts.items[k]..own_end) |i| {
            if (!points[i].in_both) continue;
            for (i + 1..next_end) |j| {
                if (!points[j].in_both) continue;
                const m = points[i];
                const n = points[j];
                if (!try gapInBoth(a, fa, b, fb, known, m, n, tol, band, diag)) continue;
                try pieces.append(allocator, .{ .a = m.p, .b = n.p, .gap_a = m.gap, .gap_b = n.gap, .vertex_a = m.vertex, .vertex_b = n.vertex });
                joined[i] = true;
                joined[j] = true;
            }
        }
    }
    // And across places, where the boundary the faces share bends between them (`acrossPlaces`)
    if (places > 2) {
        var across: std.ArrayList(Across) = .empty;
        defer across.deinit(allocator);
        try acrossPlaces(allocator, .{ .{ .body = a, .f = fa, .index = edgesOf(known[0]) }, .{ .body = b, .f = fb, .index = edgesOf(known[1]) } }, along, points, starts.items[0 .. places + 1], .shared, tol, &across, diag);
        for (across.items) |found| {
            if (found.at) |met| if (!band.onlyByLoops(met)) continue;
            const m = points[found.ends[0]];
            const n = points[found.ends[1]];
            try pieces.append(allocator, .{ .a = m.p, .b = n.p, .gap_a = m.gap, .gap_b = n.gap, .vertex_a = m.vertex, .vertex_b = n.vertex });
            for (found.ends) |i| joined[i] = true;
        }
    }
    for (points, joined) |m, piece| {
        if (m.in_both and !piece) try pieces.append(allocator, .{ .a = m.p, .b = m.p, .gap_a = m.gap, .gap_b = m.gap, .vertex_a = m.vertex, .vertex_b = m.vertex });
    }
    return if (pieces.items.len > first) .crossing else .apart;
}

/// The stretch of two planes' line that both faces' boxes reach, where every mark in both faces is, and how
/// much past either end of it the marks are still asked.
const Stretch = struct {
    line: Vec3,
    from: f64,
    to: f64,
    /// No two marks farther apart than this along the line are one point or at one place.
    beyond: f64,
    /// How far off either plane a mark may be, its gap too (`Known.of`).
    reach: f64,
    /// No less than the size of any mark of the two faces.
    size: f64,

    /// Of two faces whose planes cross at more than the angular tolerance, one of them in trees and none
    /// in trees in the other's plane; null of any others, all whose marks are asked.
    fn of(a: *const Body, fa: types.FaceIndex, b: *const Body, fb: types.FaceIndex, known: [2]?*const Known, tol: Tolerance, diag: *Diagnostics) Error!?Stretch {
        if ((known[0] == null and known[1] == null) or scan.scanning()) return null;
        const frames = [2]Frame{ frameOf(a, fa).?, frameOf(b, fb).? };
        if (parallelPlanes(frames[0].z, frames[1].z, tol) != .apart) return null;
        for (known, [2]Frame{ frames[1], frames[0] }) |one, frame| if (one) |k| if (!k.leaves(frame)) return null;
        const across = vec.cross(frames[0].z, frames[1].z);
        const line = lineDirection(vec.normalized(across) orelse return null);
        const boxes = [2]geometry.Box3{ if (known[0]) |k| k.box else try boxOf(a, fa, tol, diag), if (known[1]) |k| k.box else try boxOf(b, fb, tol, diag) };
        const both = boxes[0].merge(boxes[1]);
        var farthest: Vec3 = undefined;
        for (&farthest, both.min, both.max) |*x, lo, hi| x.* = @max(@abs(lo), @abs(hi));
        const size = vec.length(farthest);
        const rounding = canonical.roundingAt(size);
        const reach = @max(if (known[0]) |k| k.edges.reach else 0, if (known[1]) |k| k.edges.reach else 0);
        var self: Stretch = .{
            .line = line,
            .from = -std.math.inf(f64),
            .to = std.math.inf(f64),
            // Marks lie within reach of both planes, so this far from each other across the line
            .beyond = @max(tol.zone, tol.angleSine() * 4 * reach / vec.length(across)) + 4 * rounding,
            .reach = reach,
            .size = size,
        };
        for (boxes) |box| {
            // A mark reaches a box by its gap too
            const span = self.spanOf(box.inflated(reach));
            self.from = @max(self.from, span[0] - rounding);
            self.to = @min(self.to, span[1] + rounding);
        }
        return self;
    }

    fn spanOf(self: Stretch, box: geometry.Box3) [2]f64 {
        var span: [2]f64 = .{ 0, 0 };
        for (self.line, box.min, box.max) |x, lo, hi| {
            span[0] += @min(x * lo, x * hi);
            span[1] += @max(x * lo, x * hi);
        }
        return span;
    }

    /// Whether `box` comes to the stretch or as far past it as marks are asked.
    fn reaches(self: Stretch, box: geometry.Box3) bool {
        const span = self.spanOf(box);
        return span[0] <= self.to + 2 * self.beyond and span[1] >= self.from - 2 * self.beyond;
    }

    /// Leaves `marks` those on the stretch, in order: whether none left out is so near one of them that the
    /// two might be one.
    fn standsAlone(self: Stretch, marks: *std.ArrayList(Mark), tol: Tolerance) bool {
        var out: [2]f64 = .{ self.from - 2 * self.beyond, self.to + 2 * self.beyond };
        var in: [2]f64 = .{ std.math.inf(f64), -std.math.inf(f64) };
        var kept: usize = 0;
        for (marks.items) |m| {
            // Of a body whose gaps the trees were not built for
            if (4 * (tol.xsect + m.gap) > self.reach) return false;
            const at = vec.dot(m.p, self.line);
            if (at < self.from) out[0] = @max(out[0], at) else if (at > self.to) out[1] = @min(out[1], at) else {
                in = .{ @min(in[0], at), @max(in[1], at) };
                marks.items[kept] = m;
                kept += 1;
            }
        }
        marks.shrinkRetainingCapacity(kept);
        return in[0] - out[0] > self.beyond and out[1] - in[1] > self.beyond;
    }
};

/// The boundary of a planar face of many edges in trees, for the pairs of faces of one body a caller
/// asks (`meet`, `placeAt`): the answers of the scans of every edge, from those near the plane, the
/// box or the point asked about. A gear's end, its 4 edges a tooth gone over several times for each
/// of its 4 sides a tooth, took 5.3 s of a check of 6,402 faces.
pub const Known = struct {
    edges: face_edges.FaceEdges,
    /// The coedges `edgeCrossings` answers for, in the face's order, and a tree of what each is asked
    /// for, a run of arcs as one.
    runs: []types.CoedgeIndex,
    tree: bvh_mod.Bvh,
    corners: std.AutoHashMapUnmanaged(types.VertexIndex, void),
    /// `boxOf` the face.
    box: geometry.Box3,
    /// Whether every edge is a line.
    straight: bool,

    /// Face `f`'s, `gap` the largest of the body's (`largestGap`), or null where a scan of its edges is as quick (`face_edges.INDEXED_AT_LEAST`), or
    /// it has a free-form edge, or is none of a plane.
    pub fn of(allocator: std.mem.Allocator, body: *const Body, smooth: *const Smooth, f: types.FaceIndex, gap: f64, tol: Tolerance, diag: *Diagnostics) Error!?Known {
        if (scan.scanning() or frameOf(body, f) == null or !try hasMany(body, f, diag)) return null;
        var runs: std.ArrayList(types.CoedgeIndex) = .empty;
        defer runs.deinit(allocator);
        var boxes: std.ArrayList(geometry.Box3) = .empty;
        defer boxes.deinit(allocator);
        var corners: std.AutoHashMapUnmanaged(types.VertexIndex, void) = .empty;
        errdefer corners.deinit(allocator);
        // A vertex of the body on a face lies off its plane by what the checker lets an edge's end
        // off its curve and the edge off the plane, the tolerance and the gaps each, and a little
        // more at the edge's ends (`bbox.Held`); what is read as on a boundary is no farther off it
        const reach = 4 * (tol.xsect + gap);
        var straight = true;
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            if (body.loop(l).vertex != .none) try corners.put(allocator, body.loop(l).vertex, {});
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(diag)) |c| {
                const index = body.coedge(c).edge;
                const edge = body.edge(index);
                const curve = body.geometry.curve(edge.curve);
                if (curve == .nurbs) {
                    corners.deinit(allocator);
                    return null;
                }
                straight = straight and curve == .line;
                try corners.put(allocator, body.coedgeStart(c), {});
                if (edge.flags.degenerate) continue;
                var box = bbox.edgeBounds(body, index);
                if (runOn(body, smooth, f, @backingInt(index))) |run| switch (run) {
                    .open => |span| {
                        if (span.start != edge.start) continue;
                        box = curve.bounds(span.from, span.to);
                        box.grow(body.point(span.start));
                        box.grow(body.point(span.end));
                    },
                    .whole => |whole| {
                        if (whole.first != @backingInt(index)) continue;
                        box = curve.bounds(whole.from, whole.to);
                    },
                };
                try runs.append(allocator, c);
                try boxes.append(allocator, box.inflated(reach));
            }
        }
        var edges = try face_edges.FaceEdges.build(allocator, body, f, reach, diag);
        errdefer edges.deinit(allocator);
        var tree = try bvh_mod.Bvh.build(allocator, boxes.items);
        errdefer tree.deinit(allocator);
        const box = try boxOf(body, f, tol, diag);
        return .{ .edges = edges, .runs = try runs.toOwnedSlice(allocator), .tree = tree, .corners = corners, .box = box, .straight = straight };
    }

    pub fn deinit(self: *Known, allocator: std.mem.Allocator) void {
        self.edges.deinit(allocator);
        allocator.free(self.runs);
        self.tree.deinit(allocator);
        self.corners.deinit(allocator);
        self.* = undefined;
    }

    /// Whether a face's trees are worth it.
    fn hasMany(body: *const Body, f: types.FaceIndex, diag: *Diagnostics) Error!bool {
        var count: usize = 0;
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(diag)) |_| {
                count += 1;
                if (count == face_edges.INDEXED_AT_LEAST) return true;
            }
        }
        return false;
    }

    /// The largest gap of a vertex or an edge of `body`.
    pub fn largestGap(body: *const Body) f64 {
        var gap: f64 = 0;
        for (body.vertices.items) |v| {
            if (!v.tombstone) gap = @max(gap, v.gap);
        }
        for (body.edges.items) |e| {
            if (!e.flags.tombstone) gap = @max(gap, e.gap);
        }
        return gap;
    }

    /// Which of `runs` come within reach of the plane of `frame`, in order, in `out`.
    fn runsNearPlane(self: *const Known, allocator: std.mem.Allocator, frame: Frame, stretch: ?Stretch, out: *std.ArrayList(u32)) Error!void {
        const Near = struct {
            tree: *const bvh_mod.Bvh,
            stretch: ?Stretch,
            gathered: collect.Items,
            fn past(s: *@This(), node: u32) bool {
                return if (s.stretch) |x| !x.reaches(s.tree.nodes[node].box) else false;
            }
            fn visit(s: *@This(), item: u32) bool {
                if (s.stretch) |x| if (!x.reaches(s.tree.boxes[item])) return true;
                return s.gathered.visit(item);
            }
        };
        var near: Near = .{ .tree = &self.tree, .stretch = stretch, .gathered = .{ .allocator = allocator, .out = out } };
        self.tree.queryPlanePast(frame.origin, frame.z, 0, &near, Near.visit, Near.past);
        try near.gathered.done();
        std.sort.pdq(u32, out.items, {}, std.sort.asc(u32));
    }

    /// Whether one of the face's edges is clear of the plane of `frame`, which then does not hold the face.
    fn leaves(self: *const Known, frame: Frame) bool {
        for (self.tree.boxes) |box| {
            work.add(.bvh_visits, 1);
            if (!bvh_mod.planeMeetsBox(box, frame.origin, frame.z)) return true;
        }
        return false;
    }

    /// Which of the face's coedges come within reach of `box`, in order, in `out`.
    fn edgesNearBox(self: *const Known, allocator: std.mem.Allocator, box: geometry.Box3, out: *std.ArrayList(u32)) Error!void {
        var gathered: collect.Items = .{ .allocator = allocator, .out = out };
        self.edges.near.query(box, &gathered, collect.Items.visit);
        try gathered.done();
        std.sort.pdq(u32, out.items, {}, std.sort.asc(u32));
    }

    /// Whether `u` and `v` are the two ends of one straight edge of the face
    /// (`VertexOf.endsAnEdgeOf`): one whose box holds `u`.
    fn joins(self: *const Known, body: *const Body, u: types.VertexIndex, v: types.VertexIndex) bool {
        if (!self.corners.contains(u) or !self.corners.contains(v)) return false;
        const Search = struct {
            known: *const Known,
            body: *const Body,
            ends: [2]types.VertexIndex,
            found: bool = false,
            fn visit(s: *@This(), item: u32) bool {
                work.add(.boundary_edges, 1);
                s.found = straightBetween(s.body, s.known.edges.edges[item], s.ends[0], s.ends[1]);
                return !s.found;
            }
        };
        var search: Search = .{ .known = self, .body = body, .ends = .{ u, v } };
        self.edges.near.query(geometry.Box3.ofPoint(body.point(u)), &search, Search.visit);
        return search.found;
    }

    /// `in_face.onLoopsToRounding`'s answer for `p`.
    fn onLoopsToRounding(self: *const Known, p: Vec3, tol: Tolerance) bool {
        if (!self.straight) return false;
        const drawn = self.edges.flat orelse return false;
        const at = drawn.frame.toLocal(p);
        const Search = struct {
            segments: []const in_face.Piece,
            tol: Tolerance,
            at: Vec2,
            tied: bool = false,
            fn visit(s: *@This(), item: u32) bool {
                const piece = s.segments[item];
                s.tied = canonical.tieToRounding(s.tol, incidence.segmentDistance2(piece.a, piece.b, s.at), 0);
                return !s.tied;
            }
        };
        var search: Search = .{ .segments = drawn.segments, .tol = tol, .at = .{ at[0], at[1] } };
        drawn.tree.query(geometry.Box3.ofPoint(.{ at[0], at[1], 0 }).inflated(tol.zone), &search, Search.visit);
        return search.tied;
    }
};

/// A face's edges in trees, of what the caller keeps.
fn edgesOf(known: ?*const Known) ?*const face_edges.FaceEdges {
    return if (known) |k| &k.edges else null;
}

/// The coedges of a face a question goes over: all, or of those in a list the ones a tree found.
const Asked = struct {
    body: *const Body,
    loops: traverse.Loops,
    coedges: ?traverse.Coedges = null,
    of: ?struct { coedges: []const types.CoedgeIndex, near: []const u32 },
    k: usize = 0,

    fn next(self: *Asked, diag: *Diagnostics) Error!?types.CoedgeIndex {
        if (self.of) |found| {
            if (self.k == found.near.len) return null;
            work.add(.boundary_edges, 1);
            self.k += 1;
            return found.coedges[found.near[self.k - 1]];
        }
        while (true) {
            if (self.coedges) |*it| if (it.next() catch return corrupt(diag)) |c| {
                work.add(.boundary_edges, 1);
                return c;
            };
            self.coedges = .init(self.body, (self.loops.next() catch return corrupt(diag)) orelse return null);
        }
    }
};

/// A planar face two hold points in common with (`acrossPlaces`): how its boundary is read, and its
/// edges in trees where the caller keeps them. Or several faces on one plane as the one they would
/// be joined (`joined`), the edges between them no boundary: whether they may be is asked before
/// they are (`liesOver`).
pub const Side = struct {
    body: *const Body,
    f: types.FaceIndex,
    read: in_face.Boundary = .own,
    index: ?*const face_edges.FaceEdges = null,
    joined: ?Joined = null,

    /// The faces read as one, `f` among them, on its plane's record: listed, and the set of them.
    pub const Joined = struct { faces: []const types.FaceIndex, set: *const std.DynamicBitSetUnmanaged };

    /// What a face's boundary is made of: an edge, by a coedge of it, or a loop's lone vertex.
    const Part = union(enum) { coedge: types.CoedgeIndex, vertex: types.VertexIndex };

    /// The parts of the boundary, a joined face's without the edges between its own.
    const Parts = struct {
        side: *const Side,
        next_face: usize = 0,
        loops: ?traverse.Loops = null,
        coedges: ?traverse.Coedges = null,

        fn next(self: *Parts, diag: *Diagnostics) Error!?Part {
            const body = self.side.body;
            while (true) {
                if (self.coedges) |*it| {
                    while (it.next() catch return corrupt(diag)) |c| if (!self.side.isWithin(c)) return .{ .coedge = c };
                    self.coedges = null;
                }
                if (self.loops) |*loops| {
                    if (loops.next() catch return corrupt(diag)) |l| {
                        self.coedges = traverse.Coedges.init(body, l);
                        if (body.loop(l).vertex != .none) return .{ .vertex = body.loop(l).vertex };
                        continue;
                    }
                }
                const faces = if (self.side.joined) |j| j.faces else (&self.side.f)[0..1];
                if (self.next_face == faces.len) return null;
                self.loops = traverse.Loops.init(body, faces[self.next_face]);
                self.next_face += 1;
            }
        }
    };

    fn parts(self: *const Side) Parts {
        return .{ .side = self };
    }

    /// Whether coedge `c`'s edge is between two of the faces read as one.
    fn isWithin(self: *const Side, c: types.CoedgeIndex) bool {
        return if (self.joined) |j| face_edges.FaceEdges.isBetween(self.body, c, j.set) else false;
    }

    /// Where `p`, no vertex, lies in the face by the loops alone.
    fn byLoops(self: *const Side, p: Vec3, diag: *Diagnostics) Error!in_face.Place {
        const j = self.joined orelse return in_face.byLoops(self.body, self.f, p, self.index, diag);
        if (self.index) |i| if (i.flat != null) return in_face.byLoops(self.body, self.f, p, i, diag);
        const body = self.body;
        const frame = frameOf(body, self.f) orelse return notPlanar(diag, self.f);
        const at = frame.toLocal(p);
        // One count of them all: a point on an edge between two is on the boundary of either
        var count: in_face.Crossings = .{ .at = .{ at[0], at[1] }, .read_on = .exact };
        var it = self.parts();
        while (try it.next(diag)) |part| switch (part) {
            .vertex => {},
            .coedge => |c| {
                // A curve the count does not take leaves each face to its winding
                count.add(in_face.pieceOf(body, frame, c) orelse {
                    for (j.faces) |f| if (try in_face.byLoops(body, f, p, null, diag) != .outside) return .inside;
                    return .outside;
                });
                if (count.on) return .boundary;
            },
        };
        return if (count.holds()) .inside else .outside;
    }

    /// Where `p`, reaching `gap`, lies in the face (`in_face.placeWithin`).
    pub fn placeWithin(self: *const Side, decide: incidence.Decider, p: Vec3, gap: f64, diag: *Diagnostics) Error!in_face.Placed {
        if (self.joined == null) return in_face.placeWithin(decide, self.read, self.body, self.f, p, gap, self.index, diag);
        var on: canonical.Verdict = .apart;
        if (self.index) |i| on = i.boundaryVerdict(decide, self.read, self.body, p, gap) else {
            var it = self.parts();
            while (try it.next(diag)) |part| on = in_face.onEither(on, switch (part) {
                .coedge => |c| self.read.onEdge(decide, self.body, self.body.coedge(c).edge, p, gap),
                .vertex => |v| decide.onCurve(vec.distance(self.read.point(self.body, v), p), gap),
            });
        }
        return switch (on) {
            .same => .boundary,
            .at_tolerance => |c| .{ .at_tolerance = c },
            .apart => if (try self.byLoops(p, diag) == .outside) .outside else .inside,
        };
    }

    /// The distance from `p` to the face's boundary (`in_face.boundaryDistance`).
    pub fn fromBoundary(self: *const Side, p: Vec3, diag: *Diagnostics) Error!f64 {
        if (self.joined == null) return in_face.boundaryDistance(self.body, self.f, p, diag);
        var nearest = std.math.inf(f64);
        var it = self.parts();
        while (try it.next(diag)) |part| nearest = @min(nearest, switch (part) {
            .coedge => |c| in_face.boundaryEdgeDistance(self.body, self.body.coedge(c).edge, p),
            .vertex => |v| vec.distance(self.body.point(v), p),
        });
        return nearest;
    }

    /// The size a distance from the face's boundary is rounded at (`in_face.boundarySize`).
    fn boundarySize(self: *const Side, diag: *Diagnostics) Error!f64 {
        const j = self.joined orelse return in_face.boundarySize(self.body, self.f, diag);
        var size: f64 = 0;
        for (j.faces) |f| size = @max(size, try in_face.boundarySize(self.body, f, diag));
        return size;
    }

    /// The largest gap of the vertices on the face's boundary.
    fn largestGap(self: *const Side, diag: *Diagnostics) Error!f64 {
        var gap: f64 = 0;
        var it = self.parts();
        while (try it.next(diag)) |part| gap = @max(gap, self.body.vertex(switch (part) {
            .coedge => |c| self.body.coedgeStart(c),
            .vertex => |v| v,
        }).gap);
        return gap;
    }

    /// Whether the face's boundary comes within `within` of `p`.
    fn comesWithin(self: *const Side, p: Vec3, within: f64, diag: *Diagnostics) Error!bool {
        if (self.index) |i| return i.comesWithin(self.body, p, within);
        return if (self.joined != null) try self.fromBoundary(p, diag) <= within else in_face.nearEdge(self.body, self.f, p, within, diag);
    }
};

/// What a segment between two shared points is asked for: to cut the faces along it (`cut`, the
/// paves), which another shared point near it leaves no room for, or whether they lie on each other
/// (`shared`, the overlap rules), or whether they do anywhere (`any`, `liesOver`: one found clear of
/// every limit ends the search).
pub const Room = enum { cut, shared, any };

/// A segment two faces lie on each other along, between two of the points they share: which two,
/// and what it hangs on where that is at its limit to rounding.
pub const Across = struct { ends: [2]usize, at: ?Band.Met };

/// The segments two faces lie on each other along that no neighbouring points of theirs give,
/// appended to `found`: between two of `points` (those in both faces), in the places along the
/// faces' line that `starts` begins, with a place between them that has one, all along in both faces
/// and clear of their boundaries at the middle (`liesInBoth`), and none of the others near it
/// (`passesNear`), or, for the rules, one near it and the two still wide between them (`narrow`).
/// The longest alone: one between two
/// others' ends, or theirs, is left out. The one owner of which points two faces share are asked
/// beyond their neighbours (`Along.places`), for the overlap rules (`meet`) and the paves
/// (`boolean/pave.zig`'s face–face).
///
/// Points two faces share lie within the tolerance of both planes, and so does all between them,
/// over a strip the tolerance over the sine of the faces' angle wide: a hundred zones and more a
/// little past the angular tolerance. Where the boundary they share bends in it, the gaps between
/// neighbours are that boundary, and the segment past the bend alone runs over both faces: a roof
/// whose front met its floor along two edges, 5 zones off one line, lay on the floor between them,
/// and passed the rules (find vc).
///
/// All along, not by the middle alone: a comb's tips a few zones off one line, sharpened to an edge,
/// are points two faces share, and the segment from tip to tip over the gaps is in neither. None
/// passes a place where all between the points is outside a face (`closedBetween`), and points on
/// one line to `BEND` tolerances have their gaps alone. So a comb costs its points, and a run with
/// no such place between its points, off one line, every two of its own.
pub fn acrossPlaces(allocator: std.mem.Allocator, sides: [2]Side, line: Vec3, points: []const Mark, starts: []const usize, room: Room, tol: Tolerance, found: *std.ArrayList(Across), diag: *Diagnostics) Error!void {
    // Those in both faces, each with its place, counted among the places that have one
    var held: std.ArrayList(Held) = .empty;
    defer held.deinit(allocator);
    var count: usize = 0;
    for (starts[0 .. starts.len - 1], starts[1..]) |from, to| {
        if (!anyInBoth(points[from..to])) continue;
        for (points[from..to], from..) |m, i| if (m.in_both) try held.append(allocator, .{ .point = i, .place = count, .at = vec.dot(m.p, line) });
        count += 1;
    }
    if (count < 3 or !bends(points, held.items, tol)) return;
    const planes = [2]Plane{
        planeOf(frameOf(sides[0].body, sides[0].f) orelse return notPlanar(diag, sides[0].f)),
        planeOf(frameOf(sides[1].body, sides[1].f) orelse return notPlanar(diag, sides[1].f)),
    };
    // What they lie in square to the line
    var box: geometry.Box3 = .empty;
    var gap: f64 = 0;
    for (held.items) |h| {
        box.grow(vec.addScaled(points[h.point].p, line, -h.at));
        gap = @max(gap, points[h.point].gap);
    }
    // Many gaps and segments are asked of the faces' edges in trees
    var asked = sides;
    var trees: [2]?face_edges.FaceEdges = .{ null, null };
    defer for (&trees) |*tree| if (tree.*) |*t| t.deinit(allocator);
    if (held.items.len >= face_edges.INDEXED_AT_LEAST and !scan.scanning()) for (&asked, &trees) |*side, *tree| {
        if (side.index != null) continue;
        const reach = incidence.reach(tol, gap) + try side.largestGap(diag) + tol.zone + canonical.widestBand(tol);
        tree.* = if (side.joined) |j| try .buildJoined(allocator, side.body, j.faces, j.set, reach, diag) else try .build(allocator, side.body, side.f, reach, diag);
        side.index = &tree.*.?;
    };
    var from: usize = 0;
    for (1..held.items.len + 1) |k| {
        if (k < held.items.len) {
            const x = held.items[k - 1];
            const y = held.items[k];
            if (x.place == y.place or scan.scanning() or !try closedBetween(asked, line, .{ x.at, y.at }, box, incidence.reach(tol, gap) + tol.zone, diag)) continue;
        }
        const run = held.items[from..k];
        from = k;
        if (run[run.len - 1].place - run[0].place < 2 or !bends(points, run, tol)) continue;
        // Each point's longest: to a place past every one found before it
        var past: usize = 0;
        var farthest: usize = 0;
        for (run, 0..) |x, i| {
            var j = run.len;
            var reached: ?usize = null;
            while (j > i + 1) {
                j -= 1;
                const y = run[j];
                if (y.place < x.place + 2 or y.place <= past or (reached != null and y.place < reached.?)) break;
                work.add(.shared_pairs, 1);
                // To cut along, one near another is none, and most of a saw's: asked first
                const near = passesNear(planes, points, run, i, j, tol);
                if (near == .same and room == .cut) continue;
                const lies = try liesInBoth(allocator, asked, points[x.point], points[y.point], tol, diag) orelse continue;
                const at = lies.at orelse switch (if (near == .same) try narrow(asked, points[x.point], points[y.point], tol, diag) else near) {
                    .same => continue,
                    .apart => null,
                    .at_tolerance => |c| Band.Met{ .face = sides[0].f, .comparison = c },
                };
                try found.append(allocator, .{ .ends = .{ x.point, y.point }, .at = at });
                // One at its limit hides none shorter
                if (at == null) reached = y.place;
                if (at == null and room == .any) return;
            }
            farthest = @max(farthest, reached orelse 0);
            // Another of its own place may reach as far
            if (i + 1 == run.len or run[i + 1].place != x.place) past = farthest;
        }
    }
}

/// Whether the two faces of `sides`, facing opposite ways, lie on each other somewhere between
/// `points`, corners both have: along the segment between two next to each other along the faces'
/// line, or past others where the corners bend (`acrossPlaces`), clear of both boundaries
/// (`liesInBoth`). What `meet` finds of the two once they are faces of a body, asked before some are
/// joined into one (`Side.joined`) of what each joining makes, and of nothing else: two faces that
/// lie on each other neither joined are found by the rules. Between two next to each other by the
/// middle alone, as `meet` reads a gap (`gapInBoth`): asked of the whole segment too, one from a corner
/// beside a face's cut-out left the face joined, and the rules refused it. `points` are put in order.
///
/// In every order (`Along.places`), planes parallel within the angular tolerance having no line. At
/// a limit to rounding, the comparison it hangs on.
pub fn liesOver(allocator: std.mem.Allocator, sides: [2]Side, points: []Mark, tol: Tolerance, diag: *Diagnostics) Error!canonical.Verdict {
    if (points.len < 2) return .apart;
    const a = (frameOf(sides[0].body, sides[0].f) orelse return notPlanar(diag, sides[0].f)).z;
    const b = (frameOf(sides[1].body, sides[1].f) orelse return notPlanar(diag, sides[1].f)).z;
    const parallel = parallelPlanes(a, b, tol);
    const line = lineDirection(vec.normalized(vec.cross(a, b)) orelse vec.X3);
    const starts = try allocator.alloc(usize, 2 * points.len + 1);
    defer allocator.free(starts);
    var places: usize = 1;
    starts[0] = 0;
    starts[1] = points.len;
    if (parallel != .same) {
        const order: Along = .{ .line = line, .opposite = false, .one = tol.zone };
        switch (order.places(Mark, points, {}, markPoint, markInBoth, tol.angleSine(), starts)) {
            .groups => |n| places = n,
            .refused => |refusal| return .{ .at_tolerance = refusal.steep.comparison },
        }
    }
    var lies: canonical.Verdict = .apart;
    for (0..places) |k| {
        const next_end = starts[@min(k + 2, places)];
        for (starts[k]..starts[k + 1]) |i| for (i + 1..next_end) |j| {
            const found = try middleInBoth(sides, points[i], points[j], tol, diag) orelse continue;
            lies = canonical.either(lies, if (found.at) |met| .{ .at_tolerance = met.comparison } else .same);
            if (lies == .same) return .same;
        };
    }
    if (places > 2) {
        var across: std.ArrayList(Across) = .empty;
        defer across.deinit(allocator);
        try acrossPlaces(allocator, sides, line, points, starts[0 .. places + 1], .any, tol, &across, diag);
        for (across.items) |found| lies = canonical.either(lies, if (found.at) |met| .{ .at_tolerance = met.comparison } else .same);
    }
    return lies;
}

/// A point two faces share: its number, its place along their line, and where on it.
const Held = struct { point: usize, place: usize, at: f64 };

/// Whether the points `held`, in the order of their places, lie off the line of the first and the
/// last by `BEND` tolerances or more, or that to rounding.
fn bends(points: []const Mark, held: []const Held, tol: Tolerance) bool {
    const p = points[held[0].point].p;
    const way = vec.normalized(vec.sub(points[held[held.len - 1].point].p, p)) orelse return true;
    for (held) |h| {
        const q = points[h.point].p;
        const decide: incidence.Decider = .{ .tol = tol, .scale = canonical.magnitude(&.{ p, q }) };
        if (decide.within(vec.length(vec.cross(vec.sub(q, p), way)), BEND * tol.xsect) != .same) return true;
    }
    return false;
}

/// Whether the segment between the points of `run`'s `i`-th and `j`-th comes within the tolerance of
/// another of `run`'s in either face's plane, where what the two leave between them is no wider than
/// the tolerance and nothing of the faces lies on each other: the segments from that point to the two
/// are asked themselves. Not so where those have others near them in turn, which the rules ask
/// (`narrow`). In the planes, as the paves' pieces are held apart in them (`sectionsApart`): a
/// corner on two faces at 76° was the tolerance and a rounding off the segment past it, and a
/// quarter of that in the plane of one.
fn passesNear(planes: [2]Plane, points: []const Mark, run: []const Held, i: usize, j: usize, tol: Tolerance) canonical.Verdict {
    const m = points[run[i].point].p;
    const n = points[run[j].point].p;
    // The line runs in both planes, so one near the segment is no farther along it from its ends
    const past = if (scan.scanning()) std.math.inf(f64) else tol.xsect + tol.zone;
    var near: canonical.Verdict = .apart;
    var back = i;
    while (back > 0 and run[back - 1].at >= run[i].at - past) back -= 1;
    // From the first end on: a corner next to it is the one near most of a saw's segments
    for ([2][]const Held{ run[i..], run[back..i] }) |part| for (part) |h| {
        if (h.at > run[j].at + past) break;
        if (h.point == run[i].point or h.point == run[j].point) continue;
        work.add(.shared_near, 1);
        const v = points[h.point].p;
        const decide: incidence.Decider = .{ .tol = tol, .scale = canonical.magnitude(&.{ v, m, n }) };
        for (planes) |plane| {
            const a = vec.sub(m, v);
            const b = vec.sub(n, v);
            const from = vec.addScaled(a, plane.n, -vec.dot(a, plane.n));
            const to = vec.addScaled(b, plane.n, -vec.dot(b, plane.n));
            near = canonical.either(near, decide.within(incidence.segmentDistance(from, to, vec.ZERO3), tol.xsect));
            if (near == .same) return near;
        }
    };
    return near;
}

/// Whether the middle of the segment between points `m` and `n` is within reach of the boundary of
/// either face in that face's plane: then what the segment and the points near it leave between them
/// is no wider than the tolerance. One shared point near a segment does not make it so: the segments
/// from it to the two may have others near them in turn, each a little farther out, and a front whose
/// corners crowd towards one end so was passed 3.9 tolerances over the floor. In the planes, as
/// `passesNear` measures. A face with an edge that is no line is taken for narrow.
fn narrow(sides: [2]Side, m: Mark, n: Mark, tol: Tolerance, diag: *Diagnostics) Error!canonical.Verdict {
    const middle = vec.lerp(m.p, n.p, 0.5);
    const limit = incidence.reach(tol, @max(m.gap, n.gap));
    var near: canonical.Verdict = .apart;
    for (&sides) |*side| {
        const plane = planeOf(frameOf(side.body, side.f) orelse return notPlanar(diag, side.f));
        var parts = side.parts();
        while (try parts.next(diag)) |part| {
            const edge = side.body.edge(side.body.coedge(switch (part) {
                .coedge => |c| c,
                .vertex => continue,
            }).edge);
            if (edge.curve.kind != .line) return .same;
            var ends = [2]Vec3{ vec.sub(side.body.point(edge.start), middle), vec.sub(side.body.point(edge.end), middle) };
            const decide: incidence.Decider = .{ .tol = tol, .scale = canonical.magnitude(&.{ middle, side.body.point(edge.start), side.body.point(edge.end) }) };
            for (&ends) |*e| e.* = vec.addScaled(e.*, plane.n, -vec.dot(e.*, plane.n));
            near = canonical.either(near, decide.within(incidence.segmentDistance(ends[0], ends[1], vec.ZERO3), limit));
            if (near == .same) return near;
        }
    }
    return near;
}

/// Whether no segment between two shared points passes from one side of a gap between two places
/// to the other in both faces: half way along it (`ends` its places on `line`), all they may pass
/// through, `box` the points' own square to the line, is outside one face, past `reach` of its
/// boundary and of the points.
fn closedBetween(sides: [2]Side, line: Vec3, ends: [2]f64, box: geometry.Box3, reach: f64, diag: *Diagnostics) Error!bool {
    if ((ends[1] - ends[0]) / 2 <= reach) return false;
    const middle = vec.addScaled(vec.lerp(box.min, box.max, 0.5), line, (ends[0] + ends[1]) / 2);
    const around = vec.distance(box.min, box.max) / 2 + reach;
    for (&sides) |*side| {
        if (try side.byLoops(middle, diag) != .outside) continue;
        if (!try side.comesWithin(middle, around, diag)) return true;
    }
    return false;
}

/// The box of planar face `f` with whatever is read as on it or on its boundary: its reach, and as
/// much again for the foot of a point off its plane.
fn boxOf(body: *const Body, f: types.FaceIndex, tol: Tolerance, diag: *Diagnostics) Error!geometry.Box3 {
    const box = bbox.faceBounds(body, f) catch return corrupt(diag);
    const held = bbox.Held.of(body, f, box) catch return corrupt(diag);
    return held.box.inflated(2 * held.offSurface(tol.xsect));
}

fn anyInBoth(marks: []const Mark) bool {
    for (marks) |m| if (m.in_both) return true;
    return false;
}

fn markPoint(_: void, m: Mark) Vec3 {
    return m.p;
}

fn markInBoth(_: void, m: Mark) bool {
    return m.in_both;
}

/// Planar face `f`'s outward normal: its plane's, turned by the face's sense; the one
/// definition (`in_face.outwardNormal`), the plane's normal its frame's z turned by the
/// frame's handedness. The frame's z alone, turned by the sense, pointed every face of a
/// mirrored body inward (a mirror leaves the frames left-handed and flips the senses), and
/// the tie rule took the outer of two planes a hair apart mirrored, the inner in place
/// (the solids oracle's mirrored replay, 2026-11-26).
pub fn outward(body: *const Body, f: types.FaceIndex) Vec3 {
    return in_face.outwardNormal(body, f, .{ 0, 0 });
}

/// Appends to `marks` where face `f`'s edges meet the plane of `frame`, face `g` of
/// `other`'s (an edge lying in it gives those of its ends on it), a mark at a vertex of `f`
/// that vertex in slot `side` (`Vertices`); true when every edge lies in it, the face then
/// lying in the plane. An end on the plane is within the intersection tolerance and its
/// vertex's gap (`onPlaneOf`), as a boolean takes a vertex to lie on a face
/// (`boolean/pave.zig`'s vertex–face): an edge leaving such a vertex at a shallow angle
/// crosses the plane's exact line far from it, inside the other face, where the boolean,
/// rightly, made no edge (the solids fuzzer, 2026-11-13). A run of arcs across smooth
/// vertices (`smooth`, `body`'s) bounding `f` is one edge between its real vertices
/// (`runOn`, from its first edge; a whole circle, which has no real vertex, one closed
/// curve, `closedCrossings`), as the nearest features take it (`query/overlap.zig`'s
/// `arcItem`): a smooth vertex inside it is no feature and is never asked onto the plane
/// (seams decide nothing). Asked, the seam a sweep split a cap's arc at, the arc's end 2e-5
/// along it on a side's plane and the arc leaving that plane square there, was the
/// tolerance off the plane to rounding and refused `at_tolerance`, which the arc turned to
/// put its seam elsewhere was not (find kk).
///
/// Given a `stretch` of the two planes' line, of a face in trees those along it alone.
fn crossings(allocator: std.mem.Allocator, body: *const Body, smooth: *const Smooth, f: types.FaceIndex, side: u1, other: *const Body, g: types.FaceIndex, frame: Frame, known: [2]?*const Known, stretch: ?Stretch, tol: Tolerance, marks: *std.ArrayList(Mark), diag: *Diagnostics) Error!bool {
    var near: std.ArrayList(u32) = .empty;
    defer near.deinit(allocator);
    // Of a boundary in trees those the plane comes near: any other is clear of it, with no mark
    if (known[0]) |k| try k.runsNearPlane(allocator, frame, stretch, &near);
    var every_in = true;
    var any = false;
    var it: Asked = .{ .body = body, .loops = .init(body, f), .of = if (known[0]) |k| .{ .coedges = k.runs, .near = near.items } else null };
    while (try it.next(diag)) |c| {
        const lies = try edgeCrossings(allocator, body, smooth, f, side, c, other, g, frame, known[1], tol, marks, diag) orelse continue;
        any = true;
        every_in = every_in and lies;
    }
    if (known[0]) |k| if (near.items.len < k.runs.len) return false;
    return any and every_in;
}

/// `crossings` of coedge `c`'s edge, the plane face `g`'s, whose boundary `known` has where the caller
/// keeps it: whether the edge lies in the plane; null for one that is not asked, a point or a piece of
/// a run that its first edge is asked for.
fn edgeCrossings(allocator: std.mem.Allocator, body: *const Body, smooth: *const Smooth, f: types.FaceIndex, side: u1, c: types.CoedgeIndex, other: *const Body, g: types.FaceIndex, frame: Frame, known: ?*const Known, tol: Tolerance, marks: *std.ArrayList(Mark), diag: *Diagnostics) Error!?bool {
    const plane = planeOf(frame);
    const index = body.coedge(c).edge;
    const own = body.edge(index);
    if (own.flags.degenerate) return null;
    const span: Smooth.Span = if (runOn(body, smooth, f, @backingInt(index))) |run| switch (run) {
        // The run this edge is a piece of, asked once, from its first edge
        .open => |span| span,
        // A whole circle is one closed curve with no real end, asked once, from its
        // least piece
        .whole => |whole| {
            if (whole.first != @backingInt(index)) return null;
            return try closedCrossings(allocator, body, own.curve, whole, plane, tol, marks, diag);
        },
    } else .{ .from = own.t0, .to = own.t1, .start = own.start, .end = own.end };
    if (span.start != own.start) return null;
    const edge: types.Edge = run: {
        var whole = own.*;
        whole.t0 = span.from;
        whole.t1 = span.to;
        whole.end = span.end;
        break :run whole;
    };
    const curve = body.geometry.curve(edge.curve);
    // Its ends on the plane by their own reach, as the paves put a vertex on a face:
    // the edge's reach is its larger end gap's, measured at its curve's ends, which
    // lie off the vertices by their gaps. A section along a wall 1.25 tolerances
    // thick, its other end merged with a gap, put its end with none on the wall's
    // far side 2.5e-5 off (the 10K fuzz session, 2026-11-14: a union's outer shell
    // touching its void); a hull's edge ending 3.1e-5 over a slot's bottom, its
    // curve 2.4e-5, at a vertex with a gap of 6.8e-6, touched it (the nightly,
    // 2026-11-15: the slot's bottom and the hull's top "touching", pinched)
    var on: [2]bool = undefined;
    for ([_]types.VertexIndex{ edge.start, edge.end }, &on) |v, *end_on| {
        const p = body.point(v);
        const vertex: VertexOf = .{ .body = body, .v = v };
        end_on.* = try vertex.boundsIn(other, g, known, diag) or try onPlaneOf(other, g, frame, p, body.vertex(v).gap, tol, diag);
        if (end_on.*) try marks.append(allocator, .{ .p = p, .gap = body.vertex(v).gap, .vertex = .one(side, vertex) });
    }
    // The edge lies in the plane when both its ends do, as a section takes a line
    // to (`boolean/section.zig`), a curved one's curve between them within its
    // reach too. By the edge's reach at both ends, a needle's end with no gap
    // 2.6e-5 off its other face's plane lay in it by its far end's gap of 7.4e-6,
    // and its two faces lay in one plane (the nightly, 2026-11-15: a hull's
    // ridge and a flat tetrahedron's intersection "lying on" its own face)
    if (curve == .line) {
        if (on[0] and on[1]) return true;
        // An end on the plane is where the line meets it (once); else its crossing
        if (on[0] or on[1]) return false;
    }
    // A curve with an end on the plane meets it there and may meet it again inside
    // its range (a circle twice): its crossings by its reach, a root within the
    // reach's step of an end on the plane that end's (`curvePlane`); with none on,
    // its exact roots. An end on the plane said once, by its vertex. Left at the end,
    // an arc over a half turn starting on a side's plane and crossing it again
    // inside the side was read as meeting it at its start alone, and the seam the
    // run is read across no longer split it there (the review of find kk)
    const any_on = on[0] or on[1];
    const crossed = try curve_surface.curvePlane(curve, edge.t0, edge.t1, plane, if (any_on) edgeReach(body, &edge, tol) else 0, on, diag);
    if (crossed.lies_in) return on[0] and on[1];
    for (crossed.params()) |t| {
        if ((on[0] and t == edge.t0) or (on[1] and t == edge.t1)) continue;
        // A crossing within the zone of an end is that vertex, exactly
        var mark: Mark = .{ .p = curve.eval(t), .gap = 0 };
        for ([_]types.VertexIndex{ edge.start, edge.end }) |v| {
            if (tol.samePoint(mark.p, body.point(v))) mark = .{ .p = body.point(v), .gap = body.vertex(v).gap, .vertex = .one(side, .{ .body = body, .v = v }) };
        }
        try marks.append(allocator, mark);
    }
    return false;
}

/// Appends to `marks` where face `f`'s straight edges, lying over face `g` of `other` (whose
/// plane is `frame`'s) within the intersection tolerance of its plane (`onPlaneOf`), pass over
/// `g`'s boundary: the edge's own point there, a vertex of the edge within the zone of it that
/// vertex in slot `side`. `crossings` marks such an edge at its ends alone, and its line is not
/// the two planes' own: a ridge 1.99 zones over a flat of two triangles, its ends over one each,
/// had no mark where it passes from one to the other, so neither held a gap of it and the two
/// solids were made, where the same ridge over one triangle was refused (audit F's row 22).
///
/// An edge of `g` is none, nor one that leaves a corner of `g`: its reach about the corner is the
/// corner's own narrowing, and the faces of two solids of a union that touch at a corner or along
/// an edge a hair open were refused for it. `g`'s edges are read by the wall
/// the edge stands in, square to `g`; only those whose boxes the lying edges' box meets.
fn passings(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, side: u1, other: *const Body, g: types.FaceIndex, frame: Frame, known: [2]?*const Known, tol: Tolerance, marks: *std.ArrayList(Mark), diag: *Diagnostics) Error!void {
    const plane = planeOf(frame);
    var over: std.ArrayList(types.EdgeIndex) = .empty;
    defer over.deinit(allocator);
    var box: geometry.Box3 = .empty;
    var near: std.ArrayList(u32) = .empty;
    defer near.deinit(allocator);
    // A mark lies within reach of `g`'s boundary, straight over it: an edge off its box gives none
    if (known[0]) |k| try k.edgesNearBox(allocator, if (known[1]) |of_g| of_g.box else try boxOf(other, g, tol, diag), &near);
    var it: Asked = .{ .body = body, .loops = .init(body, f), .of = if (known[0]) |k| .{ .coedges = k.edges.coedges, .near = near.items } else null };
    while (try it.next(diag)) |c| {
        const index = body.coedge(c).edge;
        const edge = body.edge(index);
        if (edge.flags.degenerate or edge.curve.kind != .line or (body == other and edgeBounds(body, edge, g))) continue;
        const p0 = body.point(edge.start);
        const p1 = body.point(edge.end);
        const h0 = plane.height(p0);
        const h1 = plane.height(p1);
        // Its nearest place to the plane: past reach by twice the limit, no place of it is asked
        const low = if ((h0 < 0) != (h1 < 0)) 0 else @min(@abs(h0), @abs(h1));
        if (low > 2 * tol.xsect) continue;
        if (vec.length(vec.sub(vec.sub(p1, p0), vec.scale(plane.n, h1 - h0))) <= tol.xsect) continue;
        if (try (VertexOf{ .body = body, .v = edge.start }).boundsIn(other, g, known[1], diag) or try (VertexOf{ .body = body, .v = edge.end }).boundsIn(other, g, known[1], diag)) continue;
        try over.append(allocator, index);
        box.grow(p0);
        box.grow(p1);
    }
    if (over.items.len == 0) return;
    box = box.inflated(2 * tol.xsect);
    near.clearRetainingCapacity();
    if (known[1]) |k| try k.edgesNearBox(allocator, box, &near);
    it = .{ .body = other, .loops = .init(other, g), .of = if (known[1]) |k| .{ .coedges = k.edges.coedges, .near = near.items } else null };
    while (try it.next(diag)) |c| {
        const index = other.coedge(c).edge;
        const bound = other.edge(index);
        if (bound.flags.degenerate or !bbox.edgeBounds(other, index).overlaps(box)) continue;
        for (over.items) |e| {
            const edge = body.edge(e);
            const p0 = body.point(edge.start);
            const dir = vec.sub(body.point(edge.end), p0);
            const n = vec.normalized(vec.cross(dir, plane.n)) orelse continue;
            const wall: Plane = .{ .n = n, .d = vec.dot(n, p0) };
            const q0 = other.point(bound.start);
            const q1 = other.point(bound.end);
            var crossed: [2]Vec3 = undefined;
            var count: usize = 0;
            if (bound.curve.kind == .line) {
                const s0 = wall.height(q0);
                const s1 = wall.height(q1);
                // Straight over a corner to rounding it passes there, whichever side of the wall
                // each of the two edges about the corner puts it: read by the signs, over neither
                const at0 = canonical.tieToRounding(tol, s0, 0);
                const at1 = canonical.tieToRounding(tol, s1, 0);
                if (at0 and at1) continue;
                if (!at0 and !at1 and (s0 <= 0) == (s1 <= 0)) continue;
                crossed[0] = if (at0) q0 else if (at1) q1 else incidence.planeCrossing(q0, s0, q1, s1);
                count = 1;
            } else {
                const curve = other.geometry.curve(bound.curve);
                const roots = try curve_surface.curvePlane(curve, bound.t0, bound.t1, wall, 0, .{ false, false }, diag);
                if (roots.lies_in) continue;
                for (roots.params()) |t| {
                    crossed[count] = curve.eval(t);
                    count += 1;
                }
            }
            for (crossed[0..count]) |q| {
                // The place of the edge straight over it
                const level = vec.sub(dir, vec.scale(plane.n, vec.dot(dir, plane.n)));
                const t = vec.dot(vec.sub(q, p0), level) / vec.dot(level, level);
                if (!(t >= 0 and t <= 1)) continue;
                var mark: Mark = .{ .p = vec.lerp(p0, body.point(edge.end), t), .gap = 0 };
                if (!try onPlaneOf(other, g, frame, mark.p, 0, tol, diag)) continue;
                for ([_]types.VertexIndex{ edge.start, edge.end }) |v| {
                    if (tol.samePoint(mark.p, body.point(v))) mark = .{ .p = body.point(v), .gap = body.vertex(v).gap, .vertex = .one(side, .{ .body = body, .v = v }) };
                }
                try marks.append(allocator, mark);
            }
        }
    }
}

/// The run of arcs across smooth vertices edge `i` is a piece of (`Smooth.run`) where
/// every edge of it bounds face `f`, else null. A face split at a smooth vertex (the
/// seam edge between its halves) turns there onto the split: that vertex is a corner of
/// each half, and each half's arc its own. No producer makes such a face since a
/// revolution's planes are whole across its splits (finds kk and kx).
fn runOn(body: *const Body, smooth: *const Smooth, f: types.FaceIndex, i: u32) ?Smooth.Run {
    const run = smooth.run(body, i) orelse return null;
    const first = smooth.firstOf(body, i);
    var e = first;
    while (true) {
        const edge = body.edges.items[e];
        if (!edgeBounds(body, &edge, f)) return null;
        e = smooth.leavingAt(edge.end);
        if (e == Smooth.NONE or e == first) return run;
    }
}

/// Appends to `marks` where the whole circle `whole` of record `ref` meets `plane`: true
/// when it lies in the plane within its reach (its smooth vertices' largest gap,
/// `curve_surface.liesIn`, at the reach to rounding refused, D27), else its exact crossings
/// around the turn from its least piece's start, none of them a vertex. Read piece by
/// piece, a seam the intersection tolerance from the plane to rounding was refused onto it
/// in the frame that put it there alone (the review of find kk).
fn closedCrossings(allocator: std.mem.Allocator, body: *const Body, ref: geometry.CurveRef, whole: Smooth.Whole, plane: Plane, tol: Tolerance, marks: *std.ArrayList(Mark), diag: *Diagnostics) Error!bool {
    const curve = body.geometry.curve(ref);
    switch (try curve_surface.liesIn(curve, whole.from, whole.to, plane, incidence.reach(tol, whole.gap), diag)) {
        .same => return true,
        .apart => {},
        .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "a whole circle whose farthest point from a face's plane is the reach from it to within rounding: lying in it or crossing it, either could be computed", .measured = c.measured, .threshold = c.limit }),
    }
    const crossed = try curve_surface.curvePlane(curve, whole.from, whole.to, plane, 0, .{ false, false }, diag);
    for (crossed.params()) |t| try marks.append(allocator, .{ .p = curve.eval(t), .gap = 0 });
    return false;
}

/// Whether edge `edge` of `body` bounds face `f`: one of its coedges lies on a loop of it.
fn edgeBounds(body: *const Body, edge: *const types.Edge, f: types.FaceIndex) bool {
    if (edge.coedge == .none) return false;
    const first = body.coedge(edge.coedge);
    return body.loop(first.loop).face == f or (first.partner != .none and body.loop(body.coedge(first.partner).loop).face == f);
}

/// How near an edge a plane or a point with no gap must come to be on it: the
/// intersection tolerance and the edge's gap (`incidence.edgeGap`, the larger of its ends'),
/// as a boolean puts a vertex on an edge (`incidence.Decider.onEdge`). For a curved edge
/// between its ends lying in a plane (`crossings`, its ends by their own) and an edge kept
/// apart from a plane (`boolean/pipeline.zig`'s `keepsApart`).
pub fn edgeReach(body: *const Body, edge: *const types.Edge, tol: Tolerance) f64 {
    return incidence.reach(tol, incidence.edgeGap(body.vertex(edge.start).gap, body.vertex(edge.end).gap));
}

/// Whether `at` lies in both faces, their boundaries included: placed in both before either
/// decides (as the paves' `placeInBoth`), outside either settling it, else each at its
/// boundary to rounding taken in `band`'s world. Placed in the first face alone first, a
/// gap's middle the tolerance to rounding from the first face's boundary was refused while
/// it lay clearly outside the second, and the faces the other way round shared their
/// pieces (the audit of order and frame, 2026-11-27: the overlap rules take two faces of a
/// body in their index order, which the operands' order sets for a boolean's result).
fn inBoth(a: *const Body, fa: types.FaceIndex, b: *const Body, fb: types.FaceIndex, known: [2]?*const Known, at: At, tol: Tolerance, band: *Band, diag: *Diagnostics) Error!bool {
    const in_a = try tiedInside(a, fa, known[0], at, try placedAt(a, fa, known[0], at, tol, diag), tol, diag);
    const in_b = try tiedInside(b, fb, known[1], at, try placedAt(b, fb, known[1], at, tol, diag), tol, diag);
    if (in_a == .outside or in_b == .outside) return false;
    if (in_a == .inside) try refuseFootAtBoundary(a, fa, known[0], at, tol, diag);
    if (in_b == .inside) try refuseFootAtBoundary(b, fb, known[1], at, tol, diag);
    const taken_a = try band.take(a, fa, at.p, in_a, diag);
    const taken_b = try band.take(b, fb, at.p, in_b, diag);
    return taken_a != .outside and taken_b != .outside;
}

/// `placed`, a point `at` outside face `f` of `body` by its loops with its foot on their
/// image to rounding (`in_face.onLoopsToRounding`) read inside, as the paves read an
/// operand's vertex (`boolean/pave.zig`'s `clearOnFace`; Leo, 2026-12-19): the loops' parity
/// there is a tie a rigid move reads either way (find ku). Any point, not only a vertex of the
/// body: where an edge of the other face passes straight over this one's edge (`passings`), the
/// mark's foot is on the loops by construction, and beyond reach of the edge itself where a
/// boolean keeps that edge the other side of this face's plane (D28). Read by the parity, a
/// wedge's bottom under its top, split by a box's edge 1.8 zones off it, met the top in place at
/// two points alone, in the mirror nowhere and far out along the whole edge: `faces_intersect`
/// there of a union made here (find qm).
fn tiedInside(body: *const Body, f: types.FaceIndex, known: ?*const Known, at: At, placed_at: in_face.Placed, tol: Tolerance, diag: *Diagnostics) Error!in_face.Placed {
    if (placed_at != .outside) return placed_at;
    const tied = if (known) |k| k.onLoopsToRounding(at.p, tol) else try in_face.onLoopsToRounding(tol, body, f, at.p, diag);
    return if (tied) .inside else .outside;
}

/// A vertex `at` inside face `f` of `body` by its distance from the face's boundary
/// (`placedAt`), refused where its foot on the face's plane lies within its reach of that
/// boundary (`footVerdict`): the vertex and the boundary are features within the
/// intersection tolerance of each other away from where they meet, closer than twice it,
/// and no reading of the tolerance holds them consistently (`below_feature_size`), as the
/// paves refuse such a vertex of either operand (`boolean/pave.zig`'s `featureSize`; the
/// one measure). Its place by the face's loops then hangs on where the foot falls: a
/// vertex of a face 1.75e-5 under the plane of another face of the body, 2.75e-5 from that
/// face's corner straight over it (the corner itself 1e-5 off its own plane the other
/// way), its foot on the corner's to rounding, was outside the face by the loops in place
/// and inside once the body was moved whole, where the two faces then read as passing
/// into each other along the line from their shared edge's end to the vertex
/// (`faces_intersect`; the locus_solids session on b2ca647d, ie). A point that is no
/// vertex (a crossing, a gap's middle) is no feature of the body, and a vertex outside the
/// face is none of the face's.
fn refuseFootAtBoundary(body: *const Body, f: types.FaceIndex, known: ?*const Known, at: At, tol: Tolerance, diag: *Diagnostics) Error!void {
    if (!at.vertex.isOf(body)) return;
    const reach = incidence.reach(tol, at.gap);
    const decide: incidence.Decider = .{ .tol = tol, .scale = canonical.magnitude(&.{at.p}) };
    switch (try footVerdict(decide, .own, body, f, at.p, at.gap, edgesOf(known), diag)) {
        .apart => {},
        .same => return diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, @backingInt(f)), .label = "a vertex inside a face of the body, and the face's boundary by the vertex's foot on its plane,", .measured = try footDistance(body, f, at.p, null, diag), .threshold = reach }),
        .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, @backingInt(f)), .label = "a vertex inside a face of the body, its foot on the face's plane at the face's boundary or not", .measured = c.measured, .threshold = c.limit }),
    }
}

/// Whether the foot of `p`, reaching `gap`, on planar face `f`'s plane lies on the face's
/// boundary, as the face's boundary is read for any point (`in_face.boundaryVerdict`: a
/// straight edge as the paves read it, the segment with the edge's gap or the line). The
/// one reading of a vertex inside a face against the face's boundary by its foot (the
/// paves' `featureSize`, the overlap rules' `refuseFootAtBoundary`). By the edges' curves
/// alone, with no edge gap, a foot the paves would put on a gapped edge was clear of the
/// boundary here (the audit of 2026-12-14, O3-a's question for the foot). `index`: the
/// face's edges in trees, when the caller keeps them. `read`: how the boundary is read
/// (`in_face.Boundary`: a boolean's operand through its merged vertices, as its paves).
pub fn footVerdict(decide: incidence.Decider, read: in_face.Boundary, body: *const Body, f: types.FaceIndex, p: Vec3, gap: f64, index: ?*const face_edges.FaceEdges, diag: *Diagnostics) Error!canonical.Verdict {
    const plane = planeOf(frameOf(body, f) orelse return notPlanar(diag, f));
    const foot = vec.addScaled(p, plane.n, -plane.height(p));
    return if (index) |i| i.boundaryVerdict(decide, read, body, foot, gap) else in_face.boundaryVerdict(decide, read, body, f, foot, gap, diag);
}

/// How far the foot of `p` on planar face `f`'s plane lies from the face's boundary's
/// curves: what a refusal by `footVerdict` reports. `index`: the face's edges in trees,
/// when the caller keeps them, the distance then infinite past their reach.
pub fn footDistance(body: *const Body, f: types.FaceIndex, p: Vec3, index: ?*const face_edges.FaceEdges, diag: *Diagnostics) Error!f64 {
    const plane = planeOf(frameOf(body, f) orelse return notPlanar(diag, f));
    const foot = vec.addScaled(p, plane.n, -plane.height(p));
    return if (index) |i| i.boundaryDistance(body, foot, i.reach) else in_face.boundaryDistance(body, f, foot, diag);
}

/// Whether the gap between marks `m` and `n` lies in both faces, their boundaries
/// included: its middle placed in both before either decides, outside either settling it
/// (as `inBoth`), and taken in each (`gapIn`).
fn gapInBoth(a: *const Body, fa: types.FaceIndex, b: *const Body, fb: types.FaceIndex, known: [2]?*const Known, m: Mark, n: Mark, tol: Tolerance, band: *Band, diag: *Diagnostics) Error!bool {
    const mid: At = .{ .p = vec.lerp(m.p, n.p, 0.5), .gap = 0, .ends = .{ m.vertex, n.vertex } };
    const in_a = try tiedInside(a, fa, known[0], mid, try placedAt(a, fa, known[0], mid, tol, diag), tol, diag);
    const in_b = try tiedInside(b, fb, known[1], mid, try placedAt(b, fb, known[1], mid, tol, diag), tol, diag);
    if (in_a == .outside or in_b == .outside) return false;
    const taken_a = try gapIn(a, fa, known[0], m, n, mid, in_a, tol, band, diag);
    const taken_b = try gapIn(b, fb, known[1], m, n, mid, in_b, tol, band, diag);
    return taken_a and taken_b;
}

/// Two faces on each other along a segment; at a limit to rounding, `at` says which.
const Lies = struct { at: ?Band.Met };

/// Whether two faces lie on each other along the segment between points `m` and `n` they share, with
/// others between them along their line: by its middle (`middleInBoth`), and all of it in both
/// (`keepsIn`). Null when they do not.
fn liesInBoth(allocator: std.mem.Allocator, sides: [2]Side, m: Mark, n: Mark, tol: Tolerance, diag: *Diagnostics) Error!?Lies {
    var lies = try middleInBoth(sides, m, n, tol, diag) orelse return null;
    for (&sides) |*side| switch (try keepsIn(allocator, side, m, n, tol, diag)) {
        .apart => return null,
        .same => {},
        .at_tolerance => |c| lies.at = lies.at orelse .{ .face = side.f, .comparison = c },
    };
    return lies;
}

/// Whether the middle of points `m` and `n` two faces share, reaching the larger of their gaps as a
/// piece's does, is inside both and beyond reach of their boundaries. Null when it is not.
fn middleInBoth(sides: [2]Side, m: Mark, n: Mark, tol: Tolerance, diag: *Diagnostics) Error!?Lies {
    const middle = vec.lerp(m.p, n.p, 0.5);
    const decide: incidence.Decider = .{ .tol = tol, .scale = canonical.magnitude(&.{middle}) };
    var at: ?Band.Met = null;
    for (&sides) |*side| switch (try side.placeWithin(decide, middle, @max(m.gap, n.gap), diag)) {
        .outside, .boundary => return null,
        .inside => {},
        .at_tolerance => |c| {
            if (try side.byLoops(middle, diag) == .outside) return null;
            at = at orelse .{ .face = side.f, .comparison = c };
        },
    };
    return .{ .at = at };
}

/// Whether the segment between marks `m` and `n` lies in the face of `side` all along, its boundary
/// included: each part of it between two places where it passes over the boundary inside by the
/// face's loops, or within reach of the boundary all along (`keepsWithin`).
fn keepsIn(allocator: std.mem.Allocator, side: *const Side, m: Mark, n: Mark, tol: Tolerance, diag: *Diagnostics) Error!canonical.Verdict {
    const body = side.body;
    const f = side.f;
    const plane = planeOf(frameOf(body, f) orelse return notPlanar(diag, f));
    const dir = vec.sub(n.p, m.p);
    // The wall the segment stands in, square to the face, and the places its edges pass through it
    const normal = vec.normalized(vec.cross(dir, plane.n)) orelse return .apart;
    const wall: Plane = .{ .n = normal, .d = vec.dot(normal, m.p) };
    const level = vec.addScaled(dir, plane.n, -vec.dot(dir, plane.n));
    var at: std.ArrayList(f64) = .empty;
    defer at.deinit(allocator);
    try at.append(allocator, 0);
    var parts = side.parts();
    while (try parts.next(diag)) |part| {
        const edge = body.edge(body.coedge(switch (part) {
            .coedge => |c| c,
            .vertex => continue,
        }).edge);
        if (edge.flags.degenerate) continue;
        var crossed: [2]Vec3 = undefined;
        var count: usize = 0;
        if (edge.curve.kind == .line) {
            const q0 = body.point(edge.start);
            const q1 = body.point(edge.end);
            const s0 = wall.height(q0);
            const s1 = wall.height(q1);
            if ((s0 <= 0) == (s1 <= 0)) continue;
            crossed[0] = incidence.planeCrossing(q0, s0, q1, s1);
            count = 1;
        } else {
            const curve = body.geometry.curve(edge.curve);
            const roots = try curve_surface.curvePlane(curve, edge.t0, edge.t1, wall, 0, .{ false, false }, diag);
            for (roots.params()) |t| {
                crossed[count] = curve.eval(t);
                count += 1;
            }
        }
        for (crossed[0..count]) |q| {
            const t = vec.dot(vec.sub(q, m.p), level) / vec.dot(level, level);
            if (t > 0 and t < 1) try at.append(allocator, t);
        }
    }
    try at.append(allocator, 1);
    std.mem.sort(f64, at.items, {}, std.sort.asc(f64));
    var kept: canonical.Verdict = .same;
    for (at.items[0 .. at.items.len - 1], at.items[1..]) |t0, t1| {
        if (t0 == t1) continue;
        if (try side.byLoops(vec.lerp(m.p, n.p, (t0 + t1) / 2), diag) != .outside) continue;
        const from: Mark = if (t0 == 0) m else .{ .p = vec.lerp(m.p, n.p, t0), .gap = 0 };
        const to: Mark = if (t1 == 1) n else .{ .p = vec.lerp(m.p, n.p, t1), .gap = 0 };
        kept = canonical.both(kept, try keepsWithin(side, from, to, tol, diag));
        if (kept == .apart) return .apart;
    }
    return kept;
}

/// Whether the gap between marks `m` and `n`, its middle `mid` at `placed_at` against face
/// `f` of `body` (`placedAt`, not outside), lies in the face, its boundary included. Inside
/// by its middle, or on the boundary by record (a face's own edge), it does; within reach
/// of the boundary by its middle and inside by the face's loops, it does too, the gap
/// crossing no boundary between its ends (the marks are every crossing). Within reach by its
/// middle and outside by the loops, it lies on the boundary only where it keeps within reach
/// of it all along (`keepsWithin`): one point of it in reach is no run of it, as one point
/// of a segment out of reach is not (the slit's mouth in `meet`). Judged by its middle alone, a
/// hull's face passing the mouth between a thin wall's slot and a pocket, 6e-5 across
/// between two of the face's vertices, lay within reach of the face's boundary at its middle
/// only, by an edge whose line a merge had left 1.5e-5 off its end vertex toward the mouth
/// (D28), and beyond reach of every edge for 5e-6 of the gap: the overlap rules read the two
/// faces of one shell touching across the mouth (`pinched`) where they meet at the two
/// vertices alone, and the boolean that made the union had cut no section there (the
/// locus_solids session on 35e1aa5e, gz). Within reach all along, the gap is a pinch's: a
/// notch as wide as the tolerance, its sides at 26.6° to the faces' line, kept within reach
/// of the other face across its whole mouth (`boolean/degeneracy_test.zig`'s spike thinner
/// than the tolerance at its root). At the reach to rounding (D27), the whole gap's measure
/// is taken in `band`'s world; the middle's own decides nothing more.
fn gapIn(body: *const Body, f: types.FaceIndex, known: ?*const Known, m: Mark, n: Mark, mid: At, placed_at: in_face.Placed, tol: Tolerance, band: *Band, diag: *Diagnostics) Error!bool {
    if (placed_at == .inside or try mid.ends[0].endsAnEdgeOf(mid.ends[1], body, f, known, diag)) return true;
    if (try in_face.byLoops(body, f, mid.p, edgesOf(known), diag) != .outside) return true;
    return switch (try keepsWithin(&.{ .body = body, .f = f }, m, n, tol, diag)) {
        .same => true,
        .apart => false,
        .at_tolerance => |c| try band.take(body, f, mid.p, .{ .at_tolerance = c }, diag) == .boundary,
    };
}

/// Whether the segment between marks `m` and `n` keeps within reach of the boundary of `side`'s face
/// all along: every point of it within the intersection tolerance of the boundary
/// (`in_face.boundaryDistance`, as `placed` puts a point with no gap on it) or within its
/// reach of an end (each end on the boundary by its own decision, its gap its own): `beside.keeps`,
/// asked of the two ends and of every part of the boundary.
fn keepsWithin(side: *const Side, m: Mark, n: Mark, tol: Tolerance, diag: *Diagnostics) Error!canonical.Verdict {
    const decide: incidence.Decider = .{ .tol = tol, .scale = @max(canonical.magnitude(&.{ m.p, n.p }), try side.boundarySize(diag)) };
    return beside.keeps(decide, .{ .segment = .{ m.p, n.p } }, Edging{ .side = side, .ends = .{ m, n } }, incidence.reach(tol, 0), diag);
}

/// What `keepsWithin` measures from: the two ends, and the parts of the face's boundary.
const Edging = struct {
    side: *const Side,
    ends: [2]Mark,

    /// How far `p` lies beyond what reaches it: the face's boundary, or an end less that end's gap.
    pub fn from(self: Edging, p: Vec3, diag: *Diagnostics) Error!f64 {
        return @min(self.end(0).from(p), self.end(1).from(p), try self.side.fromBoundary(p, diag));
    }

    fn end(self: Edging, k: usize) beside.Feature {
        return .{ .point = .{ .p = self.ends[k].p, .gap = self.ends[k].gap } };
    }

    pub fn each(self: Edging) Each {
        return .{ .edging = self, .parts = self.side.parts() };
    }

    const Each = struct {
        edging: Edging,
        parts: Side.Parts,
        ended: usize = 0,

        pub fn next(self: *Each, diag: *Diagnostics) Error!?beside.Feature {
            if (self.ended < self.edging.ends.len) {
                self.ended += 1;
                return self.edging.end(self.ended - 1);
            }
            const body = self.edging.side.body;
            return switch (try self.parts.next(diag) orelse return null) {
                .vertex => |v| .{ .point = .{ .p = body.point(v) } },
                .coedge => |c| .{ .edge = .{ .body = body, .e = body.coedge(c).edge } },
            };
        }
    };
};

/// `place`, by record where one holds: a vertex of the face (`VertexOf.bounds`; eh), or
/// the middle of a segment between the two ends of one of its straight edges, which is
/// that edge (`VertexOf.endsAnEdgeOf`; es), on its boundary. The one decision for the
/// overlap rules' pieces (`query/overlap.zig`'s `onBoundary`) and for the gaps `meet` cuts
/// them from: measured, the middle of a face's own edge between two merged vertices, the
/// edge kept on its source's line (D28) the tolerance and a hair off the chord its ends
/// span, was on the boundary in place (2e-5 less 2.8e-14) and at it to rounding once the
/// chain was moved whole to 2.2e3 (2e-5 and 2e-13 against a band of 3e-11), refused
/// `at_tolerance` where the boolean had made the result (the locus_solids session on
/// e40838c9, fw: the gap's middle, which the pieces' rule took by record, had none). At
/// the boundary to rounding, taken in `band`'s world.
///
/// `known`: the face's boundary in trees, where the caller keeps it.
pub fn placeAt(body: *const Body, f: types.FaceIndex, known: ?*const Known, at: At, tol: Tolerance, band: *Band, diag: *Diagnostics) Error!in_face.Place {
    return band.take(body, f, at.p, try placedAt(body, f, known, at, tol, diag), diag);
}

/// `placeAt`'s decision, at the boundary to rounding answered, not refused (`placed`).
fn placedAt(body: *const Body, f: types.FaceIndex, known: ?*const Known, at: At, tol: Tolerance, diag: *Diagnostics) Error!in_face.Placed {
    if (try at.vertex.bounds(body, f, known, diag)) return .boundary;
    if (try at.ends[0].endsAnEdgeOf(at.ends[1], body, f, known, diag)) return .boundary;
    const decide: incidence.Decider = .{ .tol = tol, .scale = canonical.magnitude(&.{at.p}) };
    return in_face.placeWithin(decide, .own, body, f, at.p, at.gap, edgesOf(known), diag);
}

/// A place in face `f` (`placed`'s), at its boundary to rounding refused (`at_tolerance`,
/// naming the face; D27).
fn settled(at: in_face.Placed, f: types.FaceIndex, diag: *Diagnostics) Error!in_face.Place {
    return switch (at) {
        .inside => .inside,
        .outside => .outside,
        .boundary => .boundary,
        .at_tolerance => |c| diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, @backingInt(f)), .label = "a point on a face's boundary or not", .measured = c.measured, .threshold = c.limit }),
    };
}

/// Where `p` (near face `f`'s plane), reaching `gap` beyond the tolerance (a vertex's gap,
/// 0 for a point that is none), lies against the face: the paves' decision
/// (`in_face.placeWithin`). At its reach of the boundary to rounding it is refused
/// (`at_tolerance`, naming the face; D27), for the boolean and for the rules that read a
/// body that exists alike: taken for the boundary there, a body moved far, its distances
/// rounded into the band, read as overlapping itself where in place it did not, and was
/// called invalid (the solids oracle's moved results on 9015ab26, dt and dy, 2026-11-26).
pub fn place(body: *const Body, f: types.FaceIndex, p: Vec3, gap: f64, tol: Tolerance, diag: *Diagnostics) Error!in_face.Place {
    return settled(try placed(body, .own, f, p, gap, tol, diag), f, diag);
}

/// `place`'s decision, at the boundary to rounding answered (`at_tolerance`), not refused:
/// for a probe, a point the caller chose (a sample inside a fragment), which says nothing
/// there and leaves the question to the next. The probe's place is no feature of the
/// solids: a fragment's samples are the centroids of its triangulation, which a mirror
/// changes, and one of them 3.8e-14 past the tolerance from a partner face's boundary
/// refused a union in place that was made mirrored, where no sample lay there
/// (`boolean/classify.zig`'s `sameDomain`; the nightly's locus_solids on 61054773, ec); and
/// the fragment rule's sample over a face of its own operand (`boolean/pipeline.zig`'s
/// `lyingOn`, eo). `read`: how the face's boundary is read (`in_face.Boundary`): a body
/// that exists by its own vertices (`.own`, the overlap rules), a boolean's operand while
/// its paves are live through their merged vertices (`pave.Paves.boundaryOf`: `sameDomain`
/// and `lyingOn` ask a sample against the other operand's face as the paves would place
/// it, the audit of 2026-12-18, A2).
pub fn placed(body: *const Body, read: in_face.Boundary, f: types.FaceIndex, p: Vec3, gap: f64, tol: Tolerance, diag: *Diagnostics) Error!in_face.Placed {
    const decide: incidence.Decider = .{ .tol = tol, .scale = canonical.magnitude(&.{p}) };
    return in_face.placeWithin(decide, read, body, f, p, gap, null, diag);
}

/// Whether `p`, reaching `gap` beyond the tolerance (its vertex's, 0 for a point that is
/// none), lies on the plane of `frame`, face `g` of `body`'s: within its reach of it
/// (`incidence.Decider.onPlane`), as the paves put a vertex on a face. At its reach to
/// rounding it is refused (`at_tolerance`, naming `g`; D27) where the height decides, `p`
/// in `g` or on its boundary (`place`); outside `g` it is off the plane, as the paves take
/// it (`boolean/pave.zig`'s `faceVerdict`). The one decision of a point on a face's plane
/// for the overlap rules (`meet`, `query/overlap.zig`'s `onShell`). Read as within, a box's
/// bottom the tolerance over another's top to rounding once moved far lay in its plane,
/// and the two solids' faces "lay on each other" (`faces_intersect`; dt, dy).
pub fn onPlaneOf(body: *const Body, g: types.FaceIndex, frame: Frame, p: Vec3, gap: f64, tol: Tolerance, diag: *Diagnostics) Error!bool {
    return switch (planeVerdict(frame, p, gap, tol)) {
        .same => true,
        .apart => false,
        .at_tolerance => |c| if (try place(body, g, p, gap, tol, diag) == .outside) false else diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, @backingInt(g)), .label = "a point on a face's plane or not", .measured = c.measured, .threshold = c.limit }),
    };
}

/// `onPlaneOf`'s height decision, at its reach to rounding answered (`at_tolerance`), not
/// refused: for a probe, a point the caller chose (`query/overlap.zig`'s `onShell`), which
/// says nothing there, as `placed` answers for `place`. Its band is read at the point's
/// size, the plane's distance from the origin, and how far `p` lies from the frame's own
/// origin along the plane, over which the normal's rounding turns the height: without the
/// last, the height by a needle's short end 1e6 from a frame at its far one was 6.8e4 bands
/// off, made or refused by its rounding (the rounding audit of 2026-12-27, E2).
pub fn planeVerdict(frame: Frame, p: Vec3, gap: f64, tol: Tolerance) canonical.Verdict {
    const plane = planeOf(frame);
    const decide: incidence.Decider = .{ .tol = tol, .scale = @max(@max(canonical.magnitude(&.{p}), @abs(plane.d)), vec.distance(p, frame.origin)) };
    return decide.onPlane(plane.height(p), gap);
}

/// The stretch `range` of `circle`, run its way (`forward`) or back between `ends`, as edges of
/// `o`'s current input in the coordinates of `frame`'s plane, to which it stands at an angle: a
/// face read in the plane of another within reach of it all over, as a short rod's two caps near
/// a half turn from each other. An ellipse there, drawn as the arcs it is seen as
/// (`Circle.seenArc`), in as many pieces as keep each within `SEEN_OFF` of it, a piece all but a
/// line straight. Its own circle, its centre flattened and its radius kept, passed its ends by,
/// and the overlay's reading of the two faces was made up (find is).
fn addSeen(o: *overlay_mod.Overlay, circle: curves.Circle, range: [2]f64, forward: bool, ends: [2]Vec2, frame: Frame, diag: *Diagnostics) Error!void {
    const local: curves.Circle = .{ .c = frame.toLocal(circle.c), .x = frame.toLocalDir(circle.x), .y = frame.toLocalDir(circle.y), .r = circle.r };
    var arcs: [MAX_SEEN]?overlay_mod.Arc = undefined;
    const pieces = seenPieces(local, range, SEEN_OFF * o.tol.zone, &arcs) orelse return diagnostics.notImplemented(diag, "a face with a long arc read in the plane of a face at an angle to it", 5);
    var from = ends[0];
    for (0..pieces) |k| {
        const at = if (forward) k else pieces - 1 - k;
        const to = if (k + 1 == pieces) ends[1] else flatInto(o, frame, circle.eval(pieceEnd(range, pieces, if (forward) at + 1 else at)));
        var arc = arcs[at];
        if (arc) |*a| a.ccw = a.ccw == forward;
        o.addEdge(.{ .a = from, .b = to, .arc = arc }) catch |err| return overlayError(diag, err);
        from = to;
    }
}

/// Where piece `k` of `pieces` even ones of `range` begins.
fn pieceEnd(range: [2]f64, pieces: usize, k: usize) f64 {
    return range[0] + (range[1] - range[0]) * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(pieces));
}

/// Into how many even pieces the stretch `range` of `circle` goes for each to be seen along z
/// as an arc or a line within `off` of it, each half a turn or less, and their arcs into `arcs`,
/// null for a line; null where more than `arcs` holds.
fn seenPieces(circle: curves.Circle, range: [2]f64, off: f64, arcs: []?overlay_mod.Arc) ?usize {
    // Seen nearly from its own plane, the circle is a line there and back
    const flattened = circle.r * @abs(circle.normal()[2]) <= off;
    var pieces: usize = if (range[1] - range[0] > std.math.pi) 2 else 1;
    while (pieces <= arcs.len) : (pieces *= 2) {
        const held = for (arcs[0..pieces], 0..) |*arc, k| {
            const t = [2]f64{ pieceEnd(range, pieces, k), pieceEnd(range, pieces, k + 1) };
            // How far the circle itself bows from the chord is the most its sight does; and
            // seen bowing less, the circle through the piece's points is one of rounding
            const seen = if (flattened or circle.r * (t[1] - t[0]) * (t[1] - t[0]) / 8 <= off) null else circle.seenArc(t, off / 2) orelse break false;
            arc.* = null;
            if (seen) |a| if (vec.lengthSq(vec.sub(circle.eval(t[1]), circle.eval(t[0]))) > 8 * a.r * off / 2) {
                arc.* = .{ .c = a.c, .r = a.r, .ccw = a.ccw };
            };
        } else true;
        if (held) return pieces;
    }
    return null;
}

/// Face `f`'s loops (planar, lines and arcs) as edges of the overlay's current input, in
/// the coordinates of `frame`'s plane: each coedge from its start to its end, a circle's
/// as an arc running the way the coedge does.
pub fn addFace(o: *overlay_mod.Overlay, body: *const Body, f: types.FaceIndex, frame: Frame, diag: *Diagnostics) Error!void {
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| try addLoop(o, body, l, frame, diag);
}

/// `addFace` of one loop.
pub fn addLoop(o: *overlay_mod.Overlay, body: *const Body, l: types.LoopIndex, frame: Frame, diag: *Diagnostics) Error!void {
    var it = traverse.Coedges.init(body, l);
    while (it.next() catch return corrupt(diag)) |c| {
        const coedge = body.coedge(c);
        const e = body.edge(coedge.edge);
        if (e.flags.degenerate) continue;
        // Each corner is some coedge's start
        o.source_size = @max(o.source_size, body.vertex(body.coedgeStart(c)).computed_at);
        const pa = flatInto(o, frame, body.point(body.coedgeStart(c)));
        const pb = flatInto(o, frame, body.point(body.coedgeEnd(c)));
        const edge: overlay_mod.InputEdge = switch (body.geometry.curve(e.curve)) {
            .line => .{ .a = pa, .b = pb },
            .circle => |circle| arc: {
                if (!o.tol.parallel(circle.normal(), frame.z)) {
                    try addSeen(o, circle, .{ e.t0, e.t1 }, coedge.same_sense, .{ pa, pb }, frame, diag);
                    continue;
                }
                break :arc .{ .a = pa, .b = pb, .arc = .{ .c = flatInto(o, frame, circle.c), .r = circle.r, .ccw = circle.ccwAbout(frame.turn(), coedge.same_sense) } };
            },
            else => return diagnostics.notImplemented(diag, "a planar face's edge that is neither a line nor an arc, overlaid", 5),
        };
        o.addEdge(edge) catch |err| return overlayError(diag, err);
    }
}

/// A face of an operand as the last resort of a tie between faces' planes sees it
/// (`TieFace.beforeAlong`).
pub const TieFace = struct {
    frame: Frame,
    /// The face's outward normal.
    outward: Vec3,
    /// The zone of the operand it is a face of.
    zone: f64,
    operand: u1,
    face: u32,

    pub fn of(body: *const Body, operand: u1, face: u32) TieFace {
        const f = types.FaceIndex.of(face);
        const frame = frameOf(body, f).?;
        return .{ .frame = frame, .outward = outward(body, f), .zone = body.tol.zone, .operand = operand, .face = face };
    }

    /// The order a choice between faces' planes that hold what it measures alike (to
    /// rounding) falls back on, the one tie rule of the boolean (D28; `Provenance`'s
    /// coplanar groups, `classify`'s twins, as `blockLines` breaks a tie between lines):
    /// - along the way the planes face (`way`): the inner plane, the one point `at` (the
    ///   region's or the group's, which the planes hold) lies farther outside of along the
    ///   normal facing that way, the way every plane of the faces chosen from faces
    ///   (`wayOf`), none where there is no such way;
    /// - else, or as far to rounding (`canonical.tieToRounding`, alike wherever the model
    ///   lies: to this placement's rounding, two tops 3e-9 apart took the inner in place
    ///   and the operands' order's 3e5 out, the audit of 2026-12-06, C5): the face of
    ///   the operand built at the finer zone, whose plane is stated the more closely;
    /// - else the first operand's, then the lower face of one operand.
    /// None of it changes when the solids are moved whole; only the operands' order, for
    /// two faces of the two at one zone tied to the largest band, which OCCT's same-domain
    /// faces take the first argument's too. That last step is taken only where either
    /// choice makes one result: faces in one plane (one record, D28). A coplanar group
    /// whose planes it tells apart only so, and which are not one plane, takes the plane
    /// between them (`pipeline.Provenance`'s middle plane, D28's exception, Leo
    /// 2026-12-02); a twin pair on two planes, which has none, is refused where the result
    /// keeps its region (`classify.represents`, `select.run`, D27's `at_tolerance`, find
    /// jl). By the planes' normals made canonical (their first
    /// non-zero component positive) and their offsets, it was the operands' order that
    /// changed nothing and a turn that changed the choice: two boxes side by side, their
    /// tops 5e-6 apart and each kept alike, took the lower top in place and the upper
    /// turned 0.3 about x (the audit of the ties, finding 4, 2026-11-22).
    /// Faces are chosen from together: the inner plane is read along `way`, the way all
    /// their planes face (`wayOf`), or not at all where there is none.
    pub fn beforeAlong(x: TieFace, y: TieFace, way: ?Vec3, at: Vec3, tol: Tolerance) bool {
        if (x.aheadAlong(y, way, at, tol)) |first| return first;
        if (x.operand != y.operand) return x.operand < y.operand;
        return x.face < y.face;
    }

    /// Whether `x` comes before `y` by the geometry and the zones, the rule's steps before
    /// the operands' order (`beforeAlong`); null where only the operands' order (or the
    /// faces' indices) tells them apart, a choice the other order of the operands makes the
    /// other way, which says nothing of the geometry.
    pub fn aheadAlong(x: TieFace, y: TieFace, way: ?Vec3, at: Vec3, tol: Tolerance) ?bool {
        if (way) |w| {
            const hx = vec.dot(vec.sub(at, x.frame.origin), x.facing(w));
            const hy = vec.dot(vec.sub(at, y.frame.origin), y.facing(w));
            if (!canonical.tieToRounding(tol, hx, hy)) return hx > hy;
        }
        if (x.zone != y.zone) return x.zone < y.zone;
        return null;
    }

    /// The way all the planes of `faces` (faces whose planes are parallel within the
    /// angular tolerance) face, along which the tie rule reads the inner plane: the way
    /// some face on each plane (to rounding, `onPlaneOf`) faces; null where
    /// every plane has faces both ways, or no way is every plane's. Read pair by pair (the
    /// inner plane of two faces facing alike, the zone or the operands' order of two
    /// facing apart), the rule ordered a group with faces facing both ways in a circle,
    /// and the sort took whichever the operands' order listed first: a plate's side and
    /// the side of a box of its own operand facing it in one plane record (the operand's
    /// two solids touching there), with the side of the other operand's box facing as the
    /// plate's 1e-4 off; that box's side came before the first box's by the finer zone,
    /// the first box's before the plate's by its index, the plate's before that box's as
    /// the inner plane, and the intersection had a vertex more one way round than the
    /// other (find gc, the locus_solids session on 42ba0dd6; find gd, a union, the same
    /// circle with the operands' order in the zone's place). Along the way every plane
    /// faces, the faces compared across planes face alike, and the group is ordered whole.
    pub fn wayOf(faces: []const TieFace, tol: Tolerance) ?Vec3 {
        var way: ?Vec3 = null;
        for (faces) |d| {
            if (way) |w| if (tol.sameDirection(w, d.outward)) continue;
            const every = for (faces) |plane| {
                const faces_it = for (faces) |other| {
                    if (tol.sameDirection(other.outward, d.outward) and other.onPlaneOf(plane, tol)) break true;
                } else false;
                if (!faces_it) break false;
            } else true;
            if (!every) continue;
            if (way != null) return null;
            way = d.outward;
        }
        return way;
    }

    /// The face's normal facing `way` (its plane's, either way).
    fn facing(x: TieFace, way: Vec3) Vec3 {
        return if (vec.dot(x.outward, way) > 0) x.outward else vec.neg(x.outward);
    }

    /// Whether `x`'s plane is `plane`'s to rounding (`onePlane`). Two solids of an operand
    /// touching along a plane may keep a record each, one plane but for rounding (2.9e-14
    /// apart and 1.2e-16 rad in find gd, the two faces facing apart).
    fn onPlaneOf(x: TieFace, plane: TieFace, tol: Tolerance) bool {
        return onePlane(x.frame, plane.frame, tol);
    }
};

/// Whether the planes of frames `a` and `b` are one plane to rounding: parallel to the
/// angle's band, and each frame's origin on the other's plane to the rounding at the
/// largest coordinate `tol` takes (`canonical.tieToRounding`). What the tie rule gathers a
/// group's faces by (`TieFace.wayOf`), and what tells a group's planes alike apart from one
/// plane (`pipeline.Provenance`'s middle plane): choices that refuse nothing, so alike
/// wherever the model lies. To this placement's rounding, two tops 3e-9 apart were two
/// planes in place, the middle taken, and one plane 3e5 out, the first operand's taken (the
/// audit of 2026-12-06, C5).
pub fn onePlane(a: Frame, b: Frame, tol: Tolerance) bool {
    if (!(1.0 - @abs(vec.dot(a.z, b.z)) <= canonical.Comparison.angle(0, 0).band)) return false;
    const apart = vec.sub(a.origin, b.origin);
    return canonical.tieToRounding(tol, vec.dot(apart, b.z), 0) and canonical.tieToRounding(tol, vec.dot(apart, a.z), 0);
}

/// `p` in the coordinates of `frame`'s plane.
pub fn flat(frame: Frame, p: Vec3) Vec2 {
    const l = frame.toLocal(p);
    return .{ l[0], l[1] };
}

/// `p` in the coordinates of `frame`'s plane, for overlay `o`, which takes the size of the
/// coordinates it was computed from, `p`'s and the frame origin's, into its bands
/// (`Overlay.source_size`): every point a face gives the overlay is flattened so.
pub fn flatInto(o: *overlay_mod.Overlay, frame: Frame, p: Vec3) Vec2 {
    o.source_size = @max(o.source_size, canonical.magnitude(&.{ p, frame.origin }));
    return flat(frame, p);
}

pub fn overlayError(diag: *Diagnostics, err: overlay_mod.Error) Error {
    return overlay_mod.refusal(diag, err, .{ .edges = "a face's edges in the overlay", .at_tolerance = "two curves of a face the zone apart to within rounding, touching or not," });
}

fn notPlanar(diag: *Diagnostics, f: types.FaceIndex) Error {
    return diag.fail(error.InvalidInput, .{ .code = .not_implemented, .entity = .of(.face, @backingInt(f)), .label = "a face meeting another as a plane (it is curved)" });
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "a face");
}
