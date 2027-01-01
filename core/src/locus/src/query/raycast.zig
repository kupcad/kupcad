//! A segment cast at a solid (docs/architecture.md §7.6): where it crosses the boundary,
//! nearest first, each crossing's point, outward normal and sign (+1 into the solid, −1
//! out of it), so that summed along the segment the signs say how much deeper inside its
//! end is than its origin (KupCAD's `ray_cast`).
//!
//! The candidates: for every face whose box the segment meets (`index.zig`'s BVH), the
//! segment's meetings with the face's surface, in closed form for a plane, a cylinder, a
//! cone, a sphere and a torus (the roots of a polynomial of degree 1, 2 or 4 in the
//! parameter along the segment, `math/poly.zig`, measured from a point of the segment near
//! the surface or its axis so the coefficients don't cancel; for a cone and a torus where the
//! segment's height over the surface changes sign between the polynomial's critical points,
//! `ProfileLine`; a critical point where
//! the segment comes within the zone of the surface is a tangency), by Newton on
//! `S(u, v) = O + t·d` from a grid of seeds over the face's UV box for a swept or NURBS
//! surface (every root found is verified, a grazing pair between two seeds may be
//! missed: the free-form kinds are sampled, the analytic ones are not); each meeting kept
//! when it lies in the face or on its boundary (`in_face.meeting`: within the zone of an
//! edge, or of the side the face is drawn with there).
//!
//! A segment passing an edge within the zone meets the boundary there too, whether or not
//! it meets a surface (`edgePasses`): a boolean's edge kept off its faces' surfaces leaves
//! a strip between them as wide as its lift, whose two sides a segment passes alike.
//!
//! The crossings: candidates within the zone of one another are one place (`onePlace`). The
//! segment meets nothing between two places next to each other, so all of it there is in the solid, or all out of it, or on the
//! boundary; where it stays on the boundary all the way (within the zone of it, as a point's
//! classification takes it, `Sides.along`) the two are one place: at a shallow angle to a face,
//! the segment passing within the zone of an edge meets that face more than the zone along from
//! the edge's other faces, and a segment lying on a face meets it in a segment (OCCT's
//! `IntCurveSurface_IntersectionSegment`). By the faces' reach of each other instead, two ends
//! on one flat face were one place across a slot in it (find pd). A place that
//! is one candidate strictly inside its face, the segment not tangent there, crosses by
//! the sign of its normal against the segment. Any other (an edge, a vertex, a tangency, or a face
//! run on past another beside a lifted edge, which the gap beside it speaks against: `Sides.together`)
//! is decided by what is on either side: the segment between the place's ends and the
//! neighbouring places (a place along a face the segment lies in reaches from its first
//! candidate to its last, `Sides.span`; past the first and the last the segment's own ends,
//! `Sides.toEnd`, since along a tangent the segment stays within the zone of a curved face for
//! √(2·r·zone), past any fixed step; an end on the boundary leaves it to the normals of the
//! place's faces where they agree) are classified (`point_in_body.zig`), and only where that says the
//! boundary does a candidate crossing cleanly at the place's end say it, by its normal; the difference is the crossing; no
//! difference is a touch, reported as an entry and an exit at the same distance, which
//! cancel (as the mesh engine reports a grazed corner).

const std = @import("std");
const vec = @import("../math/vec.zig");
const poly = @import("../math/poly.zig");
const solve = @import("../math/solve.zig");
const geometry = @import("../geometry/types.zig");
const incidence = @import("../geometry/incidence.zig");
const surfaces = @import("../geometry/surfaces.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const bvh_mod = @import("../spatial/bvh.zig");
const index_mod = @import("index.zig");
const in_face = @import("in_face.zig");
const point_in_body = @import("point_in_body.zig");
const distance = @import("distance.zig");
const traverse = @import("../topology/traverse.zig");
const canonical = @import("../geometry/canonical.zig");
const curves = @import("../geometry/curves.zig");
const work = @import("../work.zig");
const collect = @import("../spatial/collect.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Body = body_mod.Body;
const Box3 = geometry.Box3;
const FaceIndex = index_mod.FaceIndex;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// A crossing is clean when the segment meets the surface no closer to tangent than this
/// (the cosine between the segment and the normal).
pub const CLEAN_COSINE: f64 = 1e-6;
/// Seeds per side of a free-form face's UV box.
const FREE_FORM_GRID: usize = 16;
/// How far beyond its corners' box a free-form cell may bulge, as a share of its size.
const CELL_BULGE: f64 = 0.5;
/// How far from the first or the last place a sample point stands at least where the segment's
/// own end and the place's normals say nothing (`Sides.toEnd`), in zones.
const SIDE_STEP_ZONES: f64 = 16;
/// Newton steps polishing a free-form root to the last bits after Levenberg–Marquardt.
const POLISH_STEPS: usize = 4;
/// How far past the face's UV box a free-form root's parameters may lie and still be its,
/// as a share of the box's side: the solver's rounding at the box's edge, a parameter's
/// and not a distance (whether the point is on the face is the face's own test).
const PARAMETER_SLACK: f64 = 1e-9;
/// Alternating projections between a segment and a free-form edge, at most (`edgePass`).
const EDGE_ROUNDS: usize = 16;
/// Halvings of an ellipse's parameter range, at most, bounding its distance from a
/// segment (`ellipsePass`): past them the piece's chord decides.
const MAX_BOW_DEPTH: u8 = 52;
/// Pieces of an ellipse waiting at most (`ellipsePass`): its stack's size.
const MAX_BOW_PIECES: usize = MAX_BOW_DEPTH + 2;

pub const Hit = struct {
    /// Along the segment from its origin, in its units.
    t: f64,
    point: Vec3,
    /// The face's outward normal there.
    normal: Vec3,
    /// +1 into the solid, −1 out of it.
    crossing: i32,
    face: types.FaceIndex,
};

/// A meeting of the segment with a face (its surface, in the face or on its boundary).
pub const Candidate = struct {
    t: f64,
    face: types.FaceIndex,
    place: in_face.Place,
    normal: Vec3,
    /// The normal against the segment's direction.
    cosine: f64,
    /// Whether it is the segment's nearest approach to the surface and not a crossing of it
    /// (`Meeting.tangent`).
    tangent: bool = false,

    fn lessThan(_: void, a: Candidate, b: Candidate) bool {
        return a.t < b.t;
    }

    /// Whether the segment crosses the boundary there by the sign of `cosine` alone: strictly
    /// inside the face, through its surface and not along it. The one decision of it, for the
    /// crossings (`cast`) and a point's classification (`point_in_body.decide`). Not by the
    /// cosine alone: a tangency's is no zero (find mm).
    pub fn isClean(self: Candidate) bool {
        return self.place == .inside and self.goesThrough();
    }

    /// Whether the segment goes through the face's surface there by the sign of `cosine`, inside
    /// the face or on its boundary.
    fn goesThrough(self: Candidate) bool {
        return !self.tangent and @abs(self.cosine) > CLEAN_COSINE;
    }
};

/// Where a line meets a surface, at `t` along it.
const Meeting = struct {
    t: f64,
    /// Whether the line only comes near the surface there and turns back, within the zone of
    /// it on either side (`surfaceRoots`), or touches it: the place says nothing of which side
    /// the line goes on to.
    tangent: bool = false,
};

/// Whether two meetings of a line with `body`, `first` the nearer, are at one place, whatever lies
/// between them: within the zone of each other along the line. Two farther apart are one where the
/// line stays on the boundary between them (`Sides.between`, `doubtful`).
pub fn onePlace(body: *const Body, first: Candidate, other: Candidate) bool {
    return other.t - first.t <= body.tol.zone;
}

/// How far `p` is from `surface`.
fn offSurface(body: *const Body, surface: surfaces.Surface, p: Vec3) f64 {
    const uv = surface.project(p, body.tol.approx, in_face.NEWTON_STEPS);
    return vec.distance(surface.eval(uv[0], uv[1]), p);
}

/// The crossings of the segment from `origin` to `end` with `body`'s boundary, nearest
/// first. Owned by `allocator`. Its places are its meetings with faces and where it passes
/// an edge within the zone (`edgePasses`, as the point's classification takes a ray there):
/// a boolean's edge kept off its faces' surfaces (D28) leaves a crack between them, and a
/// segment through it met the far face alone, a lone exit from outside (the wedge of find
/// ep, a segment from past its thin edge between its faces' planes).
pub fn cast(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, origin: Vec3, end: Vec3, options: diagnostics.Options, diag: *Diagnostics) Error![]Hit {
    try options.checkCancel();
    const length = vec.distance(origin, end);
    const dir = vec.normalized(vec.sub(end, origin)) orelse return diag.fail(error.InvalidInput, .{ .code = .not_positive, .entity = .{ .kind = .argument }, .label = "the segment's length" });
    const zone = body.tol.zone;
    var found: std.ArrayList(Candidate) = .empty;
    defer found.deinit(allocator);
    try candidates(allocator, body, index, origin, dir, -zone, length + zone, &found, diag);
    // Where it passes an edge within the zone it meets the boundary, met surface or not:
    // a place its sides decide
    try edgePasses(allocator, body, index, origin, dir, -zone, length + zone, .every, &found, diag);
    std.mem.sort(Candidate, found.items, {}, Candidate.lessThan);

    // The runs: candidates each one place with the one before (`onePlace`), as `[first, end)`
    // into `found`
    var runs: std.ArrayList([2]usize) = .empty;
    defer runs.deinit(allocator);
    var start: usize = 0;
    for (found.items, 0..) |c, i| {
        if (i > start and !onePlace(body, found.items[i - 1], c)) {
            try runs.append(allocator, .{ start, i });
            start = i;
        }
    }
    if (start < found.items.len) try runs.append(allocator, .{ start, found.items.len });
    var sides: Sides = try .init(allocator, body, index, origin, dir, found.items, runs.items, options, diag);
    defer sides.deinit();

    var hits: std.ArrayList(Hit) = .empty;
    errdefer hits.deinit(allocator);
    var k: usize = 0;
    while (k < runs.items.len) {
        // The place: the run and every one after it at one place with the one before; the gap after
        // it is asked too, which may doubt it (`Sides.together`)
        var last = k;
        while (last + 1 < runs.items.len and try sides.together(last)) last += 1;
        const place = found.items[runs.items[k][0]..runs.items[last][1]];
        const t = std.math.clamp(place[0].t, 0, length);
        const point = vec.addScaled(origin, dir, t);
        const first = k;
        k = last + 1;
        if (last == first and sides.clean(first)) {
            try hits.append(allocator, cleanHit(origin, dir, length, place[0]));
            continue;
        }
        if (try sides.pastEnd(place, length)) continue;
        // Decided by the sides: between it and the neighbouring places, and before the first and
        // past the last at the segment's own ends (`Sides.toEnd`). Never a fixed step from the place
        // alone: along a tangent the segment stays within the zone of a curved face for
        // √(2·r·zone), and a side sampled there is on the boundary (the locus fuzzer's
        // find, the nightly of 2026-11-16: a touch 16 zones from its side was an exit)
        // Where the segment's own end is on the boundary a clean crossing at the place's end says it
        // (find hj: a ray past the line two extruded regions touch along left one cleanly and entered
        // the other 5.7e-5 on, the two within the zone of each other between)
        const before_place = try sides.beside(first, last, length, .before);
        const after_place = try sides.beside(first, last, length, .after);
        // Clean crossings that agree with one another and with both sides are each where the
        // segment crosses: a chord through a round wall, less than two zones deep
        if (sides.agree(first, last, before_place, after_place)) {
            for (place) |c| try hits.append(allocator, cleanHit(origin, dir, length, c));
            continue;
        }
        // In the solid or on its boundary, within the zone, is 1
        const before: i32 = @intFromBool(before_place != .outside);
        const after: i32 = @intFromBool(after_place != .outside);
        const change = after - before;
        // The normal of the candidate the segment meets most squarely the right way
        var entering = place[0];
        var leaving = place[0];
        for (place) |c| {
            if (c.cosine < entering.cosine) entering = c;
            if (c.cosine > leaving.cosine) leaving = c;
        }
        if (change > 0) {
            try hits.append(allocator, .{ .t = t, .point = point, .normal = entering.normal, .crossing = 1, .face = entering.face });
        } else if (change < 0) {
            try hits.append(allocator, .{ .t = t, .point = point, .normal = leaving.normal, .crossing = -1, .face = leaving.face });
        } else if (before_place != .inside and after_place != .inside) {
            // A touch from outside (a graze's sides on the boundary too): in and out at once
            try hits.append(allocator, .{ .t = t, .point = point, .normal = entering.normal, .crossing = 1, .face = entering.face });
            try hits.append(allocator, .{ .t = t, .point = point, .normal = leaving.normal, .crossing = -1, .face = leaving.face });
        } else {
            // Strictly inside on either side, and the other on the boundary at most: out of one
            // solid and into the one touching it there (or back across a crack), so out first, the
            // count never above one (the fuzzer, 2026-11-12: a ray through the line two extruded
            // regions touch along). With an end of the ray on the boundary it was in first: a ray by a
            // step's inner corner was in the solid twice over, or in it and said to be out of it
            try hits.append(allocator, .{ .t = t, .point = point, .normal = leaving.normal, .crossing = -1, .face = leaving.face });
            try hits.append(allocator, .{ .t = t, .point = point, .normal = entering.normal, .crossing = 1, .face = entering.face });
        }
    }
    return hits.toOwnedSlice(allocator);
}

/// Whether the faces met at `a` and `b` may run past each other there: one of the two points is
/// within the intersection tolerance, the most a boolean lifts an edge, of the other's surface.
fn runPast(body: *const Body, origin: Vec3, dir: Vec3, a: Candidate, b: Candidate) bool {
    for ([_][2]Candidate{ .{ a, b }, .{ b, a } }) |of| {
        const surface = body.geometry.surface(body.face(of[0].face).surface);
        if (offSurface(body, surface, vec.addScaled(origin, dir, of[1].t)) <= body.tol.xsect) return true;
    }
    return false;
}

/// Whether the order the line meets `first` and `other`, a later one, in says nothing: they are at
/// one place (`onePlace`), or their faces may run past each other and the line stays on the boundary
/// from the one to the other.
pub fn doubtful(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, origin: Vec3, dir: Vec3, first: Candidate, other: Candidate, diag: *Diagnostics) Error!bool {
    if (onePlace(body, first, other)) return true;
    if (!runPast(body, origin, dir, first, other)) return false;
    return try clearBetween(allocator, body, index, origin, dir, first.t, other.t, diag) == null;
}

/// Where the line `origin + t·dir` is off `body`'s boundary between `from` and `to`, in the middle
/// of the longest piece that is; null where it stays on the boundary all the way.
///
/// Halfway first, which nearly always says it. But a segment close to a face comes off it
/// where it is as far from the faces at both ends, halfway only when it leans alike on the
/// two: running 1.9 zones deep under a block's top and out by its far edge, it was on the
/// boundary halfway and so throughout, a touch. So else it is cut wherever it comes onto the
/// boundary or off it (`boundaryEnds`), and each piece between two cuts asked by its middle,
/// the one halfway is in too: that may be a cut itself.
fn clearBetween(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, origin: Vec3, dir: Vec3, from: f64, to: f64, diag: *Diagnostics) Error!?f64 {
    const halfway = (from + to) / 2;
    if (!try point_in_body.onBoundary(allocator, body, index, vec.addScaled(origin, dir, halfway), body.tol.zone, diag)) return halfway;
    var cuts: std.ArrayList(f64) = .empty;
    defer cuts.deinit(allocator);
    try boundaryEnds(allocator, body, index, origin, dir, from, to, &cuts, diag);
    var clearest: ?f64 = null;
    var longest: f64 = 0;
    for (cuts.items[1..], cuts.items[0 .. cuts.items.len - 1]) |b, a| {
        if (!(b - a > longest)) continue;
        const middle = a + (b - a) / 2;
        if (try point_in_body.onBoundary(allocator, body, index, vec.addScaled(origin, dir, middle), body.tol.zone, diag)) continue;
        longest = b - a;
        clearest = middle;
    }
    return clearest;
}

/// The hit of a clean crossing `c`, by its normal alone, on the segment of `length`.
fn cleanHit(origin: Vec3, dir: Vec3, length: f64, c: Candidate) Hit {
    const t = std.math.clamp(c.t, 0, length);
    return .{ .t = t, .point = vec.addScaled(origin, dir, t), .normal = c.normal, .crossing = if (c.cosine < 0) 1 else -1, .face = c.face };
}

const Side = enum { before, after };

/// Whether the segment goes through every face it meets at `place` the same way, along none:
/// into the solid or out of it there, at an edge or a vertex as inside a face.
fn crosses(place: []const Candidate) bool {
    for (place) |c| {
        if (!c.goesThrough() or (c.cosine < 0) != (place[0].cosine < 0)) return false;
    }
    return true;
}

/// The side of a clean crossing `c` the segment is on just before or just after it: inside
/// before an exit and after an entry (the normal against the segment), outside otherwise.
fn cleanSide(c: Candidate, side: Side) in_face.Place {
    const entry = c.cosine < 0;
    return if (entry == (side == .after)) .inside else .outside;
}

/// What the segment is between runs of candidates (`cast`'s), each gap asked once: between two
/// runs, it is the side of both.
const Sides = struct {
    allocator: std.mem.Allocator,
    body: *const Body,
    index: *const FaceIndex,
    origin: Vec3,
    dir: Vec3,
    found: []const Candidate,
    runs: []const [2]usize,
    options: diagnostics.Options,
    diag: *Diagnostics,
    /// Between run `k` and run `k + 1`, once asked.
    gaps: []?in_face.Place,
    /// The runs whose clean crossing a gap beside it speaks against (`together`): decided by their
    /// sides like any other place.
    doubted: []bool,

    fn init(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, origin: Vec3, dir: Vec3, found: []const Candidate, runs: []const [2]usize, options: diagnostics.Options, diag: *Diagnostics) Error!Sides {
        const gaps = try allocator.alloc(?in_face.Place, runs.len -| 1);
        errdefer allocator.free(gaps);
        @memset(gaps, null);
        const doubted = try allocator.alloc(bool, runs.len);
        @memset(doubted, false);
        return .{ .allocator = allocator, .body = body, .index = index, .origin = origin, .dir = dir, .found = found, .runs = runs, .options = options, .diag = diag, .gaps = gaps, .doubted = doubted };
    }

    fn deinit(self: *Sides) void {
        self.allocator.free(self.gaps);
        self.allocator.free(self.doubted);
    }

    /// Whether run `k` is one candidate crossing cleanly, and nothing beside it speaks against that.
    fn clean(self: *const Sides, k: usize) bool {
        const run = self.runs[k];
        return run[1] - run[0] == 1 and !self.doubted[k] and self.found[run[0]].isClean();
    }

    /// Where run `k` begins and ends along the segment: its first candidate's distance and
    /// its last's, an interval, not a point: each of its candidates is within the zone of the one
    /// before (`onePlace`), its ends may be farther apart. The one measure of a run's place for its
    /// sides: up to the next run (`between`) and past the last.
    fn span(self: *const Sides, k: usize) [2]f64 {
        const run = self.runs[k];
        return .{ self.found[run[0]].t, self.found[run[1] - 1].t };
    }

    /// The side of the boundary the segment is on between run `k`'s end and run `k + 1`'s start
    /// (`span`), on the boundary when it stays on it all the way: then the two are one place.
    fn between(self: *Sides, k: usize) Error!in_face.Place {
        if (self.gaps[k]) |place| return place;
        const place = try self.along(self.span(k)[1], self.span(k + 1)[0]);
        self.gaps[k] = place;
        return place;
    }

    /// Whether runs `k` and `k + 1` are one place: the segment stays on the boundary between them.
    /// Where it does not, a clean crossing of the two that has it on the other side there is doubted:
    /// past a lifted edge the faces run on beyond each other (D28), and the segment meets them the
    /// wrong way round, or one that ends short of it: out of a solid it never entered. Of two clean
    /// crossings the gap is asked only where they disagree about it or their faces may run past
    /// each other (`runPast`), for elsewhere the segment comes off the boundary between them.
    fn together(self: *Sides, k: usize) Error!bool {
        const a = self.found[self.runs[k][0]];
        const b = self.found[self.runs[k + 1][0]];
        if (self.clean(k) and self.clean(k + 1) and cleanSide(a, .after) == cleanSide(b, .before) and !runPast(self.body, self.origin, self.dir, a, b)) return false;
        const place = try self.between(k);
        if (place == .boundary) return true;
        if (self.clean(k) and cleanSide(a, .after) != place) self.doubted[k] = true;
        if (self.clean(k + 1) and cleanSide(b, .before) != place) self.doubted[k + 1] = true;
        return false;
    }

    /// Whether runs `first` to `last` are all clean crossings that lead from `before` to `after`, each
    /// from the side the one before it leads to.
    fn agree(self: *const Sides, first: usize, last: usize, before: in_face.Place, after: in_face.Place) bool {
        var at_side = before;
        for (first..last + 1) |k| {
            const c = self.found[self.runs[k][0]];
            if (!self.clean(k) or cleanSide(c, .before) != at_side) return false;
            at_side = cleanSide(c, .after);
        }
        return at_side == after;
    }

    /// The side of the place of runs `first` to `last` the segment is on toward its origin or its
    /// far end, `length` on: what it is up to the next place, which a clean crossing at the place's
    /// end says as well, a gap that said otherwise having doubted it; or to its own end (`toEnd`).
    fn beside(self: *Sides, first: usize, last: usize, length: f64, side: Side) Error!in_face.Place {
        const run = if (side == .before) first else last;
        const said: ?in_face.Place = if (self.clean(run)) cleanSide(self.found[self.runs[run][0]], side) else null;
        if (side == .before and first > 0) return said orelse self.between(first - 1);
        if (side == .after and last + 1 < self.runs.len) return said orelse self.between(last);
        return self.toEnd(self.found[self.runs[first][0]..self.runs[last][1]], if (side == .before) 0 else length, side, said);
    }

    /// The side the segment is on from `from` to `to`, where it meets nothing: inside or outside
    /// where any of it is clear of the boundary, for the rest is on that side too or on the
    /// boundary, and on the boundary only where all of it is.
    fn along(self: *const Sides, from: f64, to: f64) Error!in_face.Place {
        const t = try clearBetween(self.allocator, self.body, self.index, self.origin, self.dir, from, to, self.diag) orelse return .boundary;
        return self.at(t);
    }

    /// Whether `place` is past the segment's own end, `length` on or its origin, which is clear of the
    /// boundary: then it is no place of the segment. `cast` asks a zone past the ends for a face that
    /// an end is on, and from there an edge is passed up to a zone farther on: a ray from 1.9 zones
    /// under a sphere's seam, straight away from it, went out and in again where it started.
    fn pastEnd(self: *const Sides, place: []const Candidate, length: f64) Error!bool {
        if (place[place.len - 1].t < 0) return try self.at(0) != .boundary;
        if (place[0].t > length) return try self.at(length) != .boundary;
        return false;
    }

    /// The side before `place` toward the segment's origin (`end` 0) or after it toward its far
    /// end (`end` its length). Nothing meets the segment between, so it is the end's own, where
    /// the end is clear of the boundary; also where the place reaches past the end, by up to the
    /// zone (`cast` asks that far beyond the segment), for the crossings sum to the change from
    /// end to end. A step out from there began beyond an edge the start is a zone and a half off:
    /// in the cube, and the segment left a cube it was never in.
    ///
    /// Halfway to the end is not as good: a segment from 3.5 zones off a round wall to a touch is
    /// 0.9 zones off it there, on the boundary, so in, and the touch was a lone exit from a solid
    /// it never entered; nor is a step past the end, which from inside a wire 10 zones thick was
    /// out on its other side (find or2).
    ///
    /// An end on the boundary says nothing; then the segment between the two does (`along`). Where
    /// all of that is on the boundary too, a place whose every meeting crosses its face the same way
    /// (`crosses`) says it, as a clean crossing does: a shallow way in through a ring's seam from
    /// 0.06 zones off was a touch, and beside the seam an entry. Else a clean crossing at the
    /// place's end (`said`), and last a step out from the place.
    fn toEnd(self: *const Sides, place: []const Candidate, end: f64, side: Side, said: ?in_face.Place) Error!in_face.Place {
        const way: f64 = if (side == .after) 1 else -1;
        const t = if (side == .after) place[place.len - 1].t else place[0].t;
        const left = way * (end - t);
        const own = try self.at(end);
        if (own != .boundary) return own;
        if (left > 0) {
            const place_between = try self.along(@min(t, end), @max(t, end));
            if (place_between != .boundary) return place_between;
        }
        if (crosses(place)) return cleanSide(place[0], side);
        return said orelse self.at(t + way * SIDE_STEP_ZONES * self.body.tol.zone);
    }

    /// At `t` along the segment.
    fn at(self: *const Sides, t: f64) Error!in_face.Place {
        return point_in_body.classify(self.allocator, self.body, self.index, vec.addScaled(self.origin, self.dir, t), self.options, self.diag);
    }
};

/// Appends to `out`, in order, the items of `index` whose boxes, grown by `grow`, the line
/// `origin + t·dir` meets for a `t` from `lo` to `hi`.
fn facesAlong(allocator: std.mem.Allocator, index: *const FaceIndex, origin: Vec3, dir: Vec3, lo: f64, hi: f64, grow: f64, out: *std.ArrayList(u32)) Error!void {
    var found: collect.Items = .{ .allocator = allocator, .out = out };
    index.bvh.querySegment(origin, dir, lo, hi, grow, &found, collect.Items.visit);
    try found.done();
    std.mem.sort(u32, out.items, {}, std.sort.asc(u32));
}

/// Appends to `out` every meeting of the line `origin + t·dir` (`dir` unit), `t` in
/// `[lo, hi]`, with a face of `body` (in the face or on its boundary), in no order.
pub fn candidates(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, origin: Vec3, dir: Vec3, lo: f64, hi: f64, out: *std.ArrayList(Candidate), diag: *Diagnostics) Error!void {
    var items: std.ArrayList(u32) = .empty;
    defer items.deinit(allocator);
    try facesAlong(allocator, index, origin, dir, lo, hi, readBeyond(body), &items);
    work.add(.ray_faces, items.items.len);

    var meetings: std.ArrayList(Meeting) = .empty;
    defer meetings.deinit(allocator);
    for (items.items) |item| {
        const f = index.faces[item];
        const face = body.face(f);
        const surface = body.geometry.surface(face.surface);
        meetings.clearRetainingCapacity();
        try surfaceRoots(allocator, body, surface, face.uv_box, origin, dir, lo, hi, &meetings);
        for (meetings.items) |m| {
            const p = vec.addScaled(origin, dir, m.t);
            const uv = in_face.uvOf(body, f, p);
            const place = try in_face.meeting(body, f, p, uv, try index.edgesOf(item, body, diag), diag);
            if (place == .outside) continue;
            const normal = in_face.outwardNormal(body, f, uv);
            try out.append(allocator, .{ .t = m.t, .face = f, .place = place, .normal = normal, .cosine = vec.dot(normal, dir), .tangent = m.tangent });
        }
    }
}

/// Which edges a ray's passes are asked of (`edgePasses`): every one, or those kept off a face's
/// plane alone (`in_face.drawnSide`).
pub const Passed = enum { every, lifted };

/// Whether the clean meeting `first` of a line with a planar face says nothing because the line goes
/// on to a lifted edge along the boundary: where a boolean keeps an edge off a face's plane, the
/// face across it runs on past that plane as far as the edge (D28), and the line meets it there from
/// behind out of no solid, the strip beside the edge next. Only as far as the line is within the
/// intersection tolerance of the face's plane, the most an edge is lifted; up to `reach`.
pub fn runsToEdge(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, origin: Vec3, dir: Vec3, first: Candidate, reach: f64, diag: *Diagnostics) Error!bool {
    if (body.face(first.face).surface.kind != .plane) return false;
    var passes: std.ArrayList(Candidate) = .empty;
    defer passes.deinit(allocator);
    const to = @min(reach, first.t + body.tol.xsect / @abs(first.cosine));
    try edgePasses(allocator, body, index, origin, dir, first.t, to, .lifted, &passes, diag);
    for (passes.items) |pass| if (try doubtful(allocator, body, index, origin, dir, first, pass, diag)) return true;
    return false;
}

/// Appends to `out` a candidate for each face's edge (or loop's vertex) that the line
/// `origin + t·dir` (`dir` unit), `t` in `[lo, hi]`, comes within the body's zone of, for
/// each face of the edge the query reads (`readBeyond`), at the line's nearest approach to
/// the edge: a meeting with the face's boundary, `.boundary`, whether or not the line
/// meets a surface there (`edgePass`). A boolean's edge kept off its faces' surfaces (D28)
/// leaves a crack between them as wide as its gap, which a line meeting neither surface
/// passes through; it has met the boundary there all the same, as a point within the zone
/// of an edge is on it (`in_face.atEdge`). The one decision of a ray passing an edge for
/// the point's classification (`point_in_body.passesEdge`: such a ray says nothing) and
/// the crossings (`cast`: such a place is decided by its sides), at the body's zone and
/// never a query's band: the crack lies within its edge's gap, at most the zone, of it,
/// and the faces' meetings are read at the zone too (`in_face.meeting`).
pub fn edgePasses(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, origin: Vec3, dir: Vec3, lo: f64, hi: f64, which: Passed, out: *std.ArrayList(Candidate), diag: *Diagnostics) Error!void {
    const zone = body.tol.zone;
    var items: std.ArrayList(u32) = .empty;
    defer items.deinit(allocator);
    try facesAlong(allocator, index, origin, dir, lo, hi, readBeyond(body), &items);
    const a = vec.addScaled(origin, dir, lo);
    const b = vec.addScaled(origin, dir, hi);
    var places: std.ArrayList(u32) = .empty;
    defer places.deinit(allocator);
    for (items.items) |item| {
        const f = index.faces[item];
        // A face of many edges: those whose boxes, grown by the zone, the segment meets,
        // and its lone vertices, in its loops' order
        if (try index.edgesOf(item, body, diag)) |edges| if (zone <= edges.reach) {
            try edges.alongSegment(allocator, origin, dir, lo, hi, &places);
            var last_lone: ?u32 = null;
            for (places.items) |key| {
                if (key % 2 == 1) {
                    if (which == .lifted and in_face.drawnSide(body, f, edges.edges[key / 2]) == null) continue;
                    const at = edgePass(body, f, edges.edges[key / 2], a, b, zone) orelse continue;
                    try appendPass(allocator, body, f, a, b, lo, hi, dir, at, out);
                    continue;
                }
                if (last_lone == key) continue;
                last_lone = key;
                for (edges.lone, edges.lone_at) |lone, lone_at| {
                    if (lone_at != key / 2) continue;
                    const near = distance.segmentSegment(a, b, body.point(lone), body.point(lone));
                    if (near.distance <= zone) try appendPass(allocator, body, f, a, b, lo, hi, dir, near.p, out);
                }
            }
            continue;
        };
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            const lone = body.loop(l).vertex;
            if (lone != .none) {
                const near = distance.segmentSegment(a, b, body.point(lone), body.point(lone));
                if (near.distance <= zone) try appendPass(allocator, body, f, a, b, lo, hi, dir, near.p, out);
            }
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(diag)) |c| {
                if (which == .lifted and in_face.drawnSide(body, f, body.coedge(c).edge) == null) continue;
                const at = edgePass(body, f, body.coedge(c).edge, a, b, zone) orelse continue;
                try appendPass(allocator, body, f, a, b, lo, hi, dir, at, out);
            }
        }
    }
}

/// A candidate of face `f` at `at`, the point of the segment from `a` (`lo`) to `b`
/// (`hi`) along `dir` where it passes the face's boundary (`edgePasses`).
fn appendPass(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, a: Vec3, b: Vec3, lo: f64, hi: f64, dir: Vec3, at: Vec3, out: *std.ArrayList(Candidate)) Error!void {
    const length = vec.distance(a, b);
    const t = if (length > 0) lo + (hi - lo) * vec.distance(a, at) / length else lo;
    const normal = in_face.outwardNormal(body, f, in_face.uvOf(body, f, at));
    try out.append(allocator, .{ .t = t, .face = f, .place = .boundary, .normal = normal, .cosine = vec.dot(normal, dir) });
}

/// The point of the segment from `a` to `b` nearest edge `e` when it comes within `zone` of the edge,
/// or nearest the side face `f` is drawn with along it when it comes within that of the side alone
/// (`in_face.drawnSide`, as `in_face.atEdge` has a point there), else null. Exact for a line
/// (`distance.segmentSegment`) and in closed form for a circle, and an ellipse that is one to rounding
/// (`distance.segmentArc`). For another ellipse, bounded: a piece of the edge over a parameter range
/// `Δt` lies within `bow = Δt²/8 · M` of its chord, `M` the largest |C''| (the larger semi-axis), so
/// the segment's distance from the piece is its distance from the chord to within `bow`
/// (the interpolation error bound). The nearest piece is found by halving, a piece
/// dropped when even its nearest could not be nearer than the zone or the nearest found,
/// down to a bow of D27's band at the coordinates' size, where the chord decides (`ellipsePass`). Not by
/// alternating projection from one seed, which stops at a local nearest (a segment
/// passing an arc near both its ends) and so can say a segment keeps clear that does not.
/// A free-form edge (M5) is still by alternating projection from the segment's point
/// nearest the edge's chord, a distance of two points of both and so never below the
/// true one: it can miss a pass, never invent one.
pub fn edgePass(body: *const Body, f: types.FaceIndex, e: types.EdgeIndex, a: Vec3, b: Vec3, zone: f64) ?Vec3 {
    const side = in_face.drawnSide(body, f, e) orelse return curvePass(body, e, a, b, zone);
    const reach = side.reach(zone);
    if (curvePass(body, e, a, b, reach)) |at| return at;
    const near = distance.segmentSegment(a, b, side.a, side.b);
    return if (near.distance <= reach) near.p else null;
}

/// `edgePass` by the edge's own curve.
fn curvePass(body: *const Body, e: types.EdgeIndex, a: Vec3, b: Vec3, zone: f64) ?Vec3 {
    const edge = body.edge(e);
    const curve = body.geometry.curve(edge.curve);
    const start = curve.eval(edge.t0);
    const chord = distance.segmentSegment(a, b, start, curve.eval(edge.t1));
    if (curve == .line or edge.flags.degenerate) return if (chord.distance <= zone) chord.p else null;
    switch (curve) {
        .line => unreachable,
        .circle => |c| return arcPass(c, edge, chord, a, b, zone),
        .ellipse => |c| {
            const band = canonical.roundingAt(canonical.magnitude(&.{ a, b, start }));
            if (@abs(c.a - c.b) <= band) return arcPass(.{ .c = c.c, .x = c.x, .y = c.y, .r = c.a }, edge, chord, a, b, zone);
            return ellipsePass(c, edge.t0, edge.t1, a, b, zone, band);
        },
        .nurbs => return freeFormPass(body, e, a, b, zone, chord.p),
    }
}

/// `edgePass` of the arc of `circle` that `edge` is, `chord` the segment's nearest to its chord: no
/// point of the arc is farther from its chord than its middle is, so a segment past that and the zone
/// from the chord is passed over unmeasured (a second zone for the rounding).
fn arcPass(circle: curves.Circle, edge: *const types.Edge, chord: distance.Near, a: Vec3, b: Vec3, zone: f64) ?Vec3 {
    if (chord.distance > circle.r * (1 - @cos((edge.t1 - edge.t0) / 2)) + 2 * zone) return null;
    work.add(.ray_bows, 1);
    const near = distance.segmentArc(a, b, .{ .circle = circle, .from = edge.t0, .to = edge.t1 });
    return if (near.distance <= zone) near.p else null;
}

/// `edgePass` of an ellipse's piece from `t0` to `t1`, by halving down to a bow of `band`, the half
/// nearer the segment first: what is found there leaves out the rest of the piece the segment runs
/// along within the zone. From one end on instead, each piece from where the segment comes within the
/// zone to the nearest was a little nearer than the one before, so all were asked: ten million of them
/// near the origin, where the band is small, 0.5 s for one circle (find ov).
fn ellipsePass(ellipse: curves.Ellipse, t0: f64, t1: f64, a: Vec3, b: Vec3, zone: f64, band: f64) ?Vec3 {
    const Piece = struct {
        u: f64,
        w: f64,
        depth: u8,
        near: distance.Near,

        fn of(oval: curves.Ellipse, u: f64, w: f64, depth: u8, p: Vec3, q: Vec3) @This() {
            work.add(.ray_bows, 1);
            return .{ .u = u, .w = w, .depth = depth, .near = distance.segmentSegment(p, q, oval.eval(u), oval.eval(w)) };
        }
    };
    const bend = @max(ellipse.a, ellipse.b);
    var stack: [MAX_BOW_PIECES]Piece = undefined;
    var n: usize = 1;
    stack[0] = .of(ellipse, t0, t1, 0, a, b);
    var best: ?distance.Near = null;
    while (n > 0) {
        n -= 1;
        const piece = stack[n];
        const near = piece.near;
        const span = piece.w - piece.u;
        const bow = span * span / 8 * bend;
        const reach = if (best) |found| @min(zone, found.distance) else zone;
        if (near.distance - bow > reach) continue;
        if (bow <= band or piece.depth == MAX_BOW_DEPTH) {
            if (near.distance <= zone and (best == null or near.distance < best.?.distance)) best = near;
            continue;
        }
        const mid = piece.u + span / 2;
        const first: Piece = .of(ellipse, piece.u, mid, piece.depth + 1, a, b);
        const second: Piece = .of(ellipse, mid, piece.w, piece.depth + 1, a, b);
        const ahead = first.near.distance <= second.near.distance;
        stack[n] = if (ahead) second else first;
        stack[n + 1] = if (ahead) first else second;
        n += 2;
    }
    return if (best) |found| found.p else null;
}

/// `edgePass` of a free-form edge: alternating projection from `seed`, the segment's point
/// nearest the edge's chord (`EDGE_ROUNDS`), as `distance.zig` polishes a pair.
fn freeFormPass(body: *const Body, e: types.EdgeIndex, a: Vec3, b: Vec3, zone: f64, seed: Vec3) ?Vec3 {
    var q = seed;
    var d = std.math.inf(f64);
    for (0..EDGE_ROUNDS) |_| {
        const on_edge = in_face.nearestOnEdge(body, e, q);
        const back = distance.segmentSegment(a, b, on_edge, on_edge);
        if (back.distance >= d) break;
        d = back.distance;
        q = back.p;
    }
    return if (d <= zone) q else null;
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}

/// How far beyond a face's indexed box (its edges' lines and curves, grown by the zone) a
/// ray query reads the face: its loops run through its vertices' points, each up to the
/// intersection tolerance and two gaps off its edges' curves (the checker's
/// `vertex_off_curve`), and what is near the side they end on is on its boundary
/// (`in_face.drawnSide`): the reach of a gap, the zone, beyond the box's own.
fn readBeyond(body: *const Body) f64 {
    return incidence.reach(body.tol, body.tol.zone);
}

/// Appends to `out` where in `[lo, hi]` the line `origin + t·dir` (`dir` unit) meets
/// `surface`: its crossings, and its tangencies, the critical points of the surface's equation
/// along the line within the zone of the surface, marked so. A tangency is a crossing nowhere:
/// the line passes the surface up to a zone outside it, or up to a zone inside it with a
/// crossing either side. By the cosine there it was one: the equation's critical point is the
/// line's nearest point to a cylinder or a sphere, but to a torus or a cone only within the
/// zone over the size of the surface, and the normal there leans off the square by as much, so
/// a ray 0.9 zones outside a ring of tube 1 entered it once and never left, 1 time in 4 (find
/// mm). A root that is the critical point itself is a double one, a tangency its cosine tells,
/// zero to rounding (`CLEAN_COSINE`).
fn surfaceRoots(allocator: std.mem.Allocator, body: *const Body, surface: surfaces.Surface, uv_box: geometry.Box2, origin: Vec3, dir: Vec3, lo: f64, hi: f64, out: *std.ArrayList(Meeting)) Error!void {
    const form = analytic(surface, origin, dir, lo, hi) orelse return freeFormRoots(allocator, body, surface, uv_box, origin, dir, lo, hi, out);
    const roots = formRoots(form);
    for (roots.slice()) |s| try keep(body, surface, origin, dir, .{ .t = form.t_c + s }, out, allocator);
    // A tangency: the segment's nearest approach to the surface, within the zone of it
    for (poly.criticalPoints(form.f, form.lo, form.hi).slice()) |s| {
        const t = form.t_c + s;
        if (offSurface(body, surface, vec.addScaled(origin, dir, t)) > body.tol.zone) continue;
        var near = false;
        for (out.items) |known| near = near or @abs(known.t - t) <= body.tol.zone;
        if (!near) try keep(body, surface, origin, dir, .{ .t = t, .tangent = true }, out, allocator);
    }
}

/// Appends to `out`, in order, `from`, `to` and every place between them where the line
/// `origin + t·dir` (`dir` unit) may come onto `body`'s boundary or off it, as a ray
/// takes the boundary (`point_in_body.onBoundary`): between two of them all of
/// the line is on it or none is. The line is within the zone of a face where it is between the
/// face's surface moved the zone out and the zone in, its foot in the face, and it is within the
/// zone of an edge where it is in the tube of that radius about it, closed by a ball at each
/// end: so where it passes those surfaces, in closed form (`crossings`). Its foot leaves the
/// face only across an edge, in that edge's tube. For a free-form surface or edge, and an
/// ellipse, which have no such surface in closed form, the places are sampled: ever nearer both
/// ends and `FREE_FORM_GRID` between (M5).
fn boundaryEnds(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, origin: Vec3, dir: Vec3, from: f64, to: f64, out: *std.ArrayList(f64), diag: *Diagnostics) Error!void {
    const zone = body.tol.zone;
    try out.append(allocator, from);
    try out.append(allocator, to);
    var items: std.ArrayList(u32) = .empty;
    defer items.deinit(allocator);
    try facesAlong(allocator, index, origin, dir, from, to, 0, &items);
    var places: std.ArrayList(u32) = .empty;
    defer places.deinit(allocator);
    var sampled = false;
    for (items.items) |item| {
        const f = index.faces[item];
        const surface = body.geometry.surface(body.face(f).surface);
        for ([_]f64{ -zone, zone }) |by| switch (surface) {
            .extrusion, .revolution, .nurbs => sampled = true,
            .plane, .cylinder, .cone, .sphere, .torus => if (movedOut(surface, by)) |moved| try crossings(allocator, moved, origin, dir, from, to, out),
        };
        if (try index.edgesOf(item, body, diag)) |edges| if (zone <= edges.reach) {
            try edges.alongSegment(allocator, origin, dir, from, to, &places);
            for (places.items) |key| {
                if (key % 2 == 1) sampled = try tubeEnds(allocator, body, f, edges.edges[key / 2], origin, dir, from, to, out) or sampled;
            }
            for (edges.lone) |lone| try ballEnds(allocator, body, body.point(lone), origin, dir, from, to, out);
            continue;
        };
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            const lone = body.loop(l).vertex;
            if (lone != .none) try ballEnds(allocator, body, body.point(lone), origin, dir, from, to, out);
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(diag)) |c| sampled = try tubeEnds(allocator, body, f, body.coedge(c).edge, origin, dir, from, to, out) or sampled;
        }
    }
    if (sampled) {
        const n: f64 = @floatFromInt(FREE_FORM_GRID);
        for (1..FREE_FORM_GRID) |i| try out.append(allocator, from + (to - from) * @as(f64, @floatFromInt(i)) / n);
        var step = (to - from) / n / 2;
        while (step > zone) : (step /= 2) {
            try out.append(allocator, from + step);
            try out.append(allocator, to - step);
        }
    }
    std.mem.sort(f64, out.items, {}, std.sort.asc(f64));
}

/// An analytic `surface` moved `by` along its normal, away from its axis or centre when positive;
/// null where nothing of it is left (a thin tube moved in by more than its radius).
fn movedOut(surface: surfaces.Surface, by: f64) ?surfaces.Surface {
    var moved = surface;
    switch (moved) {
        .plane => |*s| s.frame.origin = vec.addScaled(s.frame.origin, s.frame.z, by),
        .cylinder => |*s| s.r += by,
        .sphere => |*s| s.r += by,
        .torus => |*s| s.minor += by,
        .cone => |*s| s.r += by / @cos(s.half_angle),
        .extrusion, .revolution, .nurbs => unreachable,
    }
    return switch (moved) {
        .cylinder => |s| if (s.r > 0) moved else null,
        .sphere => |s| if (s.r > 0) moved else null,
        .torus => |s| if (s.minor > 0) moved else null,
        .plane, .cone => moved,
        .extrusion, .revolution, .nurbs => unreachable,
    };
}

/// Appends to `out` where between `from` and `to` the line comes within the zone of edge `e` or
/// leaves it (`boundaryEnds`); true, and only its ends', for an edge that is sampled.
fn tubeEnds(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, e: types.EdgeIndex, origin: Vec3, dir: Vec3, from: f64, to: f64, out: *std.ArrayList(f64)) Error!bool {
    const zone = body.tol.zone;
    const edge = body.edge(e);
    const curve = body.geometry.curve(edge.curve);
    // The curve's own ends and the vertices', which may lie off them by their gaps
    for ([_]Vec3{ curve.eval(edge.t0), curve.eval(edge.t1), body.point(edge.start), body.point(edge.end) }) |p| try ballEnds(allocator, body, p, origin, dir, from, to, out);
    if (edge.flags.degenerate) return false;
    if (in_face.drawnSide(body, f, e)) |side| {
        for ([_]Vec3{ side.a, side.b }) |p| try ballEnds(allocator, body, p, origin, dir, from, to, out);
        if (vec.normalized(vec.sub(side.b, side.a))) |axis| try crossings(allocator, .{ .cylinder = .{ .frame = .fromAxis(side.a, axis), .r = side.reach(zone) } }, origin, dir, from, to, out);
    }
    switch (curve) {
        .line => |line| if (vec.normalized(line.d)) |axis| {
            try crossings(allocator, .{ .cylinder = .{ .frame = .fromAxis(line.o, axis), .r = zone } }, origin, dir, from, to, out);
        },
        .circle => |circle| try crossings(allocator, .{ .torus = .{ .frame = .init(circle.c, circle.x, vec.cross(circle.x, circle.y)), .major = circle.r, .minor = zone } }, origin, dir, from, to, out),
        .ellipse, .nurbs => return true,
    }
    return false;
}

/// `tubeEnds` of a point.
fn ballEnds(allocator: std.mem.Allocator, body: *const Body, p: Vec3, origin: Vec3, dir: Vec3, from: f64, to: f64, out: *std.ArrayList(f64)) Error!void {
    try crossings(allocator, .{ .sphere = .{ .frame = .{ .origin = p, .x = vec.X3, .y = vec.Y3, .z = vec.Z3 }, .r = body.tol.zone } }, origin, dir, from, to, out);
}

/// Appends to `out` where between `from` and `to` the line crosses `surface`, an analytic one.
fn crossings(allocator: std.mem.Allocator, surface: surfaces.Surface, origin: Vec3, dir: Vec3, from: f64, to: f64, out: *std.ArrayList(f64)) Error!void {
    const form = analytic(surface, origin, dir, from, to).?;
    const found = formRoots(form);
    for (found.slice()) |s| try out.append(allocator, std.math.clamp(form.t_c + s, from, to));
}

/// Newton on `S(u, v) − (O + t·d) = 0` with the surface's own derivatives (the Jacobian's
/// columns `S_u`, `S_v`, `−d`, solved by Cramer's rule), from a root Levenberg–Marquardt
/// found within its tolerance, to the last bits; a step that would not shrink the
/// residual is not taken.
fn polish(surface: surfaces.Surface, origin: Vec3, dir: Vec3, x: *[3]f64) void {
    var r = vec.sub(surface.eval(x[0], x[1]), vec.addScaled(origin, dir, x[2]));
    for (0..POLISH_STEPS) |_| {
        const s = surface.sample(x[0], x[1]);
        const c = vec.neg(dir);
        const det = vec.dot(s.du, vec.cross(s.dv, c));
        if (!(det != 0) or !std.math.isFinite(det)) return;
        const minus_r = vec.neg(r);
        const next: [3]f64 = .{
            x[0] + vec.dot(minus_r, vec.cross(s.dv, c)) / det,
            x[1] + vec.dot(s.du, vec.cross(minus_r, c)) / det,
            x[2] + vec.dot(s.du, vec.cross(s.dv, minus_r)) / det,
        };
        const next_r = vec.sub(surface.eval(next[0], next[1]), vec.addScaled(origin, dir, next[2]));
        if (!(vec.length(next_r) < vec.length(r))) return;
        x.* = next;
        r = next_r;
    }
}

/// Appends `meeting` unless the surface's form rules the point out (a cone's other nappe).
fn keep(body: *const Body, surface: surfaces.Surface, origin: Vec3, dir: Vec3, meeting: Meeting, out: *std.ArrayList(Meeting), allocator: std.mem.Allocator) Error!void {
    if (surface == .cone) {
        const cone = surface.cone;
        const local = cone.frame.toLocal(vec.addScaled(origin, dir, meeting.t));
        if (cone.r + local[2] * @tan(cone.half_angle) < -body.tol.zone) return;
    }
    try out.append(allocator, meeting);
}

/// An analytic surface's implicit equation along the line, as a polynomial in the
/// parameter less `t_c`, for that from `lo` to `hi`. `t_c` is a point of the line where the
/// equation's terms are as small as the surface there, so that they do not cancel. For a
/// cone and a torus the line in its frame too: the polynomial says where the line turns,
/// and which side of the surface it is on is the line's own height (`ProfileLine`).
const Form = struct { f: poly.Poly, t_c: f64, lo: f64, hi: f64, line: ?ProfileLine = null };

/// The line `o + s·d` in the frame of a cone or a torus, and how far outside the surface's
/// profile it is. The roots along the line are those of `height` between the critical
/// points of the equation (`poly.signChanges`), not the equation's own, for two reasons.
///
/// The equation is zero as well on a sheet no face lies on: a cone's other nappe, and the
/// tube of a spindle torus (its circle crossing the axis, `|R| < r`: a disc cut by the axis
/// and turned about it, an apple or a lemon) carried on past the axis,
/// `(ρ + R)² + z² = r²`. `Torus.project` takes a point of that one to the surface's own
/// sheet, so it passed for a point of a face and an apple's points read in for out (find
/// ml). `height`'s sign says the side of the own sheet alone. Not the quartic's roots
/// sorted by the sheet they read on: by the poles of a disc turned nearly about its centre
/// the two sheets are nearer than the quartic's rounding tells apart, `√ε·r²/R` of the
/// axis, and a root there, or the critical point standing for two, reads on either.
///
/// And a root is as good as what is evaluated for it: `height` is good to the rounding of
/// the point, where the equation is a difference of squares. The hit on a wall drafted from
/// radius 5 to 5.0001 over 100 was 41 zones off it, read from the apex 5e6 away, and on a
/// ring of radius 1e5 and tube 1e-3, `(ρ² + z² + R² − r²)²` less `4R²ρ²` was nothing but
/// rounding: half the points about it were read in the wrong place (the rounding audit of
/// 2026-12-27, D2 and D3). Where the line turns the equation says well enough: what cancels is
/// its constant, which its derivative has not.
const ProfileLine = struct {
    profile: union(enum) {
        /// Of radius `r` at the frame's origin, growing by `slope` along its axis.
        cone: struct { r: f64, slope: f64 },
        /// The tube's circle, its centre `major` off the axis, of radius `minor`.
        torus: struct { major: f64, minor: f64 },
    },
    o: Vec3,
    d: Vec3,

    /// How far outside the surface the line's point at `s` is, inside it under 0 (for a cone,
    /// square to its axis).
    fn height(self: ProfileLine, s: f64) f64 {
        const p = vec.addScaled(self.o, self.d, s);
        const rho = @sqrt(p[0] * p[0] + p[1] * p[1]);
        switch (self.profile) {
            .cone => |c| return rho - (c.r + c.slope * p[2]),
            .torus => |t| {
                const off = rho - t.major;
                return @sqrt(off * off + p[2] * p[2]) - t.minor;
            },
        }
    }
};

/// Where the line crosses the surface of `form`, less its `t_c`.
fn formRoots(form: Form) poly.Roots {
    return if (form.line) |line| poly.signChanges(line, ProfileLine.height, form.f, form.lo, form.hi) else poly.roots(form.f, form.lo, form.hi);
}

/// The equation of `surface` along `origin + t·dir` for `t` from `lo` to `hi`; null for a
/// free-form surface.
fn analytic(surface: surfaces.Surface, origin: Vec3, dir: Vec3, lo: f64, hi: f64) ?Form {
    const frame = switch (surface) {
        .extrusion, .revolution, .nurbs => return null,
        inline else => |s| s.frame,
    };
    const o0 = frame.toLocal(origin);
    const d = frame.toLocalDir(dir);
    // How fast the line leaves the axis, squared
    const a = d[0] * d[0] + d[1] * d[1];
    const to_axis = if (a > 0) -(o0[0] * d[0] + o0[1] * d[1]) / a else 0;
    switch (surface) {
        .plane => return .{ .f = poly.Poly.of(&.{ o0[2], d[2] }), .t_c = 0, .lo = lo, .hi = hi },
        .cylinder => |s| {
            const o = vec.addScaled(o0, d, to_axis);
            const f = poly.Poly.of(&.{ o[0] * o[0] + o[1] * o[1] - s.r * s.r, 2 * (o[0] * d[0] + o[1] * d[1]), a });
            return .{ .f = f, .t_c = to_axis, .lo = lo - to_axis, .hi = hi - to_axis };
        },
        .sphere => |s| {
            const t_c = -vec.dot(o0, d) / vec.dot(d, d);
            const o = vec.addScaled(o0, d, t_c);
            const f = poly.Poly.of(&.{ vec.dot(o, o) - s.r * s.r, 2 * vec.dot(o, d), vec.dot(d, d) });
            return .{ .f = f, .t_c = t_c, .lo = lo - t_c, .hi = hi - t_c };
        },
        .cone => |s| {
            const k = @tan(s.half_angle);
            // The point of the segment nearest the axis: of a slight draft's, the one nearest
            // the apex is as far off as the apex is
            const t_c = std.math.clamp(to_axis, lo, hi);
            const o = vec.addScaled(o0, d, t_c);
            const l = @sqrt(o[0] * o[0] + o[1] * o[1]);
            const rho = s.r + k * o[2];
            const f = poly.Poly.of(&.{ (l - rho) * (l + rho), 2 * (o[0] * d[0] + o[1] * d[1]) - 2 * k * d[2] * rho, a - k * k * d[2] * d[2] });
            return .{ .f = f, .t_c = t_c, .lo = lo - t_c, .hi = hi - t_c, .line = .{ .profile = .{ .cone = .{ .r = s.r, .slope = k } }, .o = o, .d = d } };
        },
        .torus => |s| {
            const t_c = -vec.dot(o0, d) / vec.dot(d, d);
            const o = vec.addScaled(o0, d, t_c);
            const g = poly.Poly.of(&.{ vec.dot(o, o) + s.major * s.major - s.minor * s.minor, 2 * vec.dot(o, d), vec.dot(d, d) });
            const h = poly.Poly.of(&.{ o[0] * o[0] + o[1] * o[1], 2 * (o[0] * d[0] + o[1] * d[1]), a });
            const line: ProfileLine = .{ .profile = .{ .torus = .{ .major = s.major, .minor = s.minor } }, .o = o, .d = d };
            return .{ .f = g.mul(g).add(h.scale(-4 * s.major * s.major)), .t_c = t_c, .lo = lo - t_c, .hi = hi - t_c, .line = line };
        },
        .extrusion, .revolution, .nurbs => unreachable,
    }
}

/// The line's meetings with a free-form surface over the face's UV box: from the centre of
/// every cell of a `FREE_FORM_GRID` square grid whose box (its corners' and centre's,
/// grown by `CELL_BULGE`) the segment meets, Newton (Levenberg–Marquardt) on
/// `S(u, v) − (O + t·d) = 0`, held to the UV box; a root is kept when its residual is within `approx`, its
/// parameters in the box and `t` in range, once (within the zone). One `polish` does not
/// bring to rounding is a tangency (`Meeting.tangent`): the line's nearest approach within
/// `approx` of the surface, or two roots so near each other that Newton's steps crawl.
fn freeFormRoots(allocator: std.mem.Allocator, body: *const Body, surface: surfaces.Surface, box: geometry.Box2, origin: Vec3, dir: Vec3, lo: f64, hi: f64, out: *std.ArrayList(Meeting)) Error!void {
    if (box.isEmpty()) return;
    const tol = body.tol;
    const n: f64 = @floatFromInt(FREE_FORM_GRID);
    const du = (box.max[0] - box.min[0]) / n;
    const dv = (box.max[1] - box.min[1]) / n;
    const Ctx = struct {
        surface: surfaces.Surface,
        origin: Vec3,
        dir: Vec3,
        fn residuals(self: @This(), x: *const [3]f64, r: *[3]f64) void {
            const s = self.surface.eval(x[0], x[1]);
            const l = vec.addScaled(self.origin, self.dir, x[2]);
            r.* = vec.sub(s, l);
        }
    };
    const ctx: Ctx = .{ .surface = surface, .origin = origin, .dir = dir };
    const bounds = [3][2]f64{ .{ box.min[0], box.max[0] }, .{ box.min[1], box.max[1] }, .{ -std.math.inf(f64), std.math.inf(f64) } };
    const computed_at = surface.computedAt();
    for (0..FREE_FORM_GRID) |i| {
        for (0..FREE_FORM_GRID) |j| {
            const cell_u = box.min[0] + du * @as(f64, @floatFromInt(i));
            const cell_v = box.min[1] + dv * @as(f64, @floatFromInt(j));
            const centre = surface.eval(cell_u + du / 2, cell_v + dv / 2);
            var cell = Box3.ofPoint(centre);
            for ([_]f64{ 0, 1 }) |a| for ([_]f64{ 0, 1 }) |b| cell.grow(surface.eval(cell_u + a * du, cell_v + b * dv));
            if (!bvh_mod.segmentMeetsBox(cell.inflated(CELL_BULGE * cell.extent() + tol.zone), origin, dir, lo, hi)) continue;
            var x: [3]f64 = .{ cell_u + du / 2, cell_v + dv / 2, vec.dot(vec.sub(centre, origin), dir) };
            const result = solve.levenbergMarquardt(3, 3, ctx, Ctx.residuals, &x, &bounds, tol.approx / 4, 0, in_face.NEWTON_STEPS);
            if (!(result.max_residual <= tol.approx)) continue;
            polish(surface, origin, dir, &x);
            const slack_u = (box.max[0] - box.min[0]) * PARAMETER_SLACK;
            const slack_v = (box.max[1] - box.min[1]) * PARAMETER_SLACK;
            if (x[0] < box.min[0] - slack_u or x[0] > box.max[0] + slack_u or x[1] < box.min[1] - slack_v or x[1] > box.max[1] + slack_v) continue;
            if (x[2] < lo or x[2] > hi) continue;
            var known = false;
            for (out.items) |m| known = known or @abs(m.t - x[2]) <= tol.zone;
            if (known) continue;
            // No root to the last bits: the least distance found, a tangency. The last bits
            // are the larger numbers', the ray's or those the surface's points come from: by
            // the ray's alone, square crossings of a wall of radius 1000 passing the origin
            // were tangencies, and a point between two such had no ray to say its side
            const p = vec.addScaled(origin, dir, x[2]);
            const off = vec.distance(surface.eval(x[0], x[1]), p);
            try out.append(allocator, .{ .t = x[2], .tangent = off > canonical.roundingAt(@max(canonical.magnitude(&.{ origin, p }), computed_at)) });
        }
    }
}
