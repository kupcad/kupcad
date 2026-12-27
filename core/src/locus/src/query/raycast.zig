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
//! edge, between its line and its vertices' chord, or in an edge's sliver, where the face's surface runs between the edge and its
//! line with the surface of the face across it, in the face's loops or not).
//!
//! A segment passing an edge within the zone meets the boundary there too, whether or not
//! it meets a surface (`edgePasses`): a boolean's edge kept off its faces' surfaces leaves
//! a crack between them as wide as its gap.
//!
//! The crossings: candidates within the zone of one another are one place, and so is one
//! on the face of the one before within the two faces' reach (`onePlace`), and so are
//! places the segment stays on the boundary between (halfway between them within the zone
//! of it: at a shallow angle to a face, the segment passing within the zone of an edge
//! meets that face more than the zone along from the edge's other faces). A place that
//! is one candidate strictly inside its face, the segment not tangent there, crosses by
//! the sign of its normal against the segment. Any other (an edge, a vertex, a tangency)
//! is decided by what is on either side: the points halfway from the place's ends to the
//! neighbouring places (a place along a face the segment lies in reaches from its first
//! candidate to its last, `Sides.span`; the segment's ends neighbouring the first and the
//! last, since along a tangent the segment stays within the zone of a curved face for
//! √(2·r·zone), past any fixed step)
//! are classified (`point_in_body.zig`), but past a candidate crossing cleanly at either
//! end of the place its normal says the side; the difference is the crossing; no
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
/// How far from a place a sample point stands at least when it is the first or the last
/// and the segment's end is nearer than twice this, in zones.
const SIDE_STEP_ZONES: f64 = 16;
/// Newton steps polishing a free-form root to the last bits after Levenberg–Marquardt.
const POLISH_STEPS: usize = 4;
/// How far past the face's UV box a free-form root's parameters may lie and still be its,
/// as a share of the box's side: the solver's rounding at the box's edge, a parameter's
/// and not a distance (whether the point is on the face is the face's own test).
const PARAMETER_SLACK: f64 = 1e-9;
/// How far from a ring torus the stretches of a line its equation is read over run
/// (`ringStretches`), in the distances from it that are asked about: what is as far off as
/// that is on a stretch whatever its ends round to.
const REACH_MARGIN: f64 = 2;
/// Alternating projections between a segment and a free-form edge, at most (`edgePass`).
const EDGE_ROUNDS: usize = 16;
/// Halvings of a curved edge's parameter range, at most, bounding its distance from a
/// segment (`edgePass`): past them the piece's chord decides.
const MAX_BOW_DEPTH: u8 = 52;
/// Pieces of a curved edge a bound asks at most (`edgePass`): its stack's size.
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
        return self.place == .inside and !self.tangent and @abs(self.cosine) > CLEAN_COSINE;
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

/// Whether two meetings of the line `origin + t·dir` with `body`, `first` the nearer, are
/// one place, not a crossing each: within the zone of each other along the line (an edge
/// or a vertex), or the line on `first`'s face from the one to the other within their reach,
/// `other`'s point in that face and the line nowhere farther between (`strays`), the intersection
/// tolerance and the larger gap of the two faces' vertices (`incidence.reach`, as a
/// boolean holds an edge on a face). Two faces a boolean joined along an edge at a
/// shallow angle stay within that of each other from the edge to their surfaces' true
/// line, `reach / sin` of the angle on, and which is met first there is not the body's to
/// say (D28: the edge keeps its source's line, off the other's surface by up to the
/// reach). A meeting farther off `first`'s tangent plane than the reach of the largest
/// gap a body may hold, the zone, is another place without asking the faces.
pub fn onePlace(body: *const Body, origin: Vec3, dir: Vec3, first: Candidate, other: Candidate, diag: *Diagnostics) Error!bool {
    const along = other.t - first.t;
    if (along <= body.tol.zone) return true;
    if (along * @abs(first.cosine) > incidence.reach(body.tol, body.tol.zone)) return false;
    const reach = incidence.reach(body.tol, @max(try in_face.reachGap(body, first.face, diag), try in_face.reachGap(body, other.face, diag)));
    const p = vec.addScaled(origin, dir, other.t);
    const uv = in_face.uvOf(body, first.face, p);
    const foot = body.geometry.surface(body.face(first.face).surface).eval(uv[0], uv[1]);
    if (vec.distance(foot, p) > reach) return false;
    if (strays(body, first.face, origin, dir, first.t, other.t, if (oneSurface(body, first.face, other.face)) body.tol.zone else reach)) return false;
    return try in_face.meeting(body, first.face, foot, uv, diag) != .outside;
}

/// Whether the line `origin + t·dir` goes farther than `reach` from face `f`'s surface between
/// `from` and `to`, near it at both: asked where it can be farthest, at the critical points of
/// the surface's equation along the line, as a tangency is (`surfaceRoots`; a plane has none);
/// halfway for a free-form surface (M5). A line leaves a curved face and comes back to it, and
/// where it comes back is a point of the face as good as where it left: by the two ends alone
/// a ray touching a ring's waist inside the tube, or running shallow and 1.7 zones deep under
/// a cone's side, was one place with its way out of the same face, 0.8 on, and out of the
/// solid from the touch on.
fn strays(body: *const Body, f: types.FaceIndex, origin: Vec3, dir: Vec3, from: f64, to: f64, reach: f64) bool {
    const surface = body.geometry.surface(body.face(f).surface);
    const forms = analytic(surface, origin, dir, from, to, REACH_MARGIN * reach) orelse return offSurface(body, surface, vec.addScaled(origin, dir, (from + to) / 2)) > reach;
    // Between two stretches near the surface, or past one's end, the line is off it
    if (forms.len != 1) return true;
    const form = forms.items[0];
    if (form.lo > from - form.t_c or form.hi < to - form.t_c) return true;
    const crit = poly.criticalPoints(form.f, form.lo, form.hi);
    for (crit.slice()) |s| {
        if (offSurface(body, surface, vec.addScaled(origin, dir, form.t_c + s)) > reach) return true;
    }
    return false;
}

/// Whether two faces lie on one surface: the same face, or the pieces of one a seam or a cut
/// parts. Between two meetings with it nothing but the zone holds the line on the boundary:
/// the reach is for a second face lying off the first's surface by its gap.
fn oneSurface(body: *const Body, f: types.FaceIndex, g: types.FaceIndex) bool {
    return f == g or body.face(f).surface.eql(body.face(g).surface);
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
    try edgePasses(allocator, body, index, origin, dir, -zone, length + zone, &found, diag);
    std.mem.sort(Candidate, found.items, {}, Candidate.lessThan);

    // The runs: candidates each one place with the one before (`onePlace`), as
    // `[first, end)` into `found`
    var runs: std.ArrayList([2]usize) = .empty;
    defer runs.deinit(allocator);
    var start: usize = 0;
    for (found.items, 0..) |c, i| {
        if (i > start and !try onePlace(body, origin, dir, found.items[i - 1], c, diag)) {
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
        // The place: the run and every one after it the segment stays on the boundary to,
        // asked where a run beside the gap is decided by its sides (two crossings clean
        // are each where the segment leaves the boundary)
        var last = k;
        while (last + 1 < runs.items.len and !(sides.clean(last) and sides.clean(last + 1)) and try sides.between(last) == .boundary) last += 1;
        const place = found.items[runs.items[k][0]..runs.items[last][1]];
        const t = std.math.clamp(place[0].t, 0, length);
        const point = vec.addScaled(origin, dir, t);
        const first = k;
        k = last + 1;
        if (last == first and sides.clean(first)) {
            try hits.append(allocator, .{ .t = t, .point = point, .normal = place[0].normal, .crossing = if (place[0].cosine < 0) 1 else -1, .face = place[0].face });
            continue;
        }
        // Decided by the sides: halfway to the neighbouring places, the segment's ends the
        // neighbours of the first and the last (nothing meets it between), or a step out
        // when the place is nearer an end than that. Never a fixed step from the place
        // alone: along a tangent the segment stays within the zone of a curved face for
        // √(2·r·zone), and a side sampled there is on the boundary (the locus fuzzer's
        // find, the nightly of 2026-11-16: a touch 16 zones from its side was an exit)
        // A run at the place's end crossing cleanly is where the segment leaves the
        // boundary, as two clean crossings each are: its normal says the side beyond it,
        // which a sample past it may read on the boundary of the place next (find hj: a
        // ray past the line two extruded regions touch along left one cleanly and entered
        // the other 5.7e-5 on, the two within the zone of each other between)
        const before_place = if (last > first and sides.clean(first))
            cleanSide(place[0], .before)
        else if (first > 0) try sides.between(first - 1) else try sides.at(@min(place[0].t / 2, place[0].t - SIDE_STEP_ZONES * zone));
        const end_t = sides.span(last)[1];
        const after_place = if (last > first and sides.clean(last))
            cleanSide(found.items[runs.items[last][0]], .after)
        else if (last + 1 < runs.items.len) try sides.between(last) else try sides.at(@max((end_t + length) / 2, end_t + SIDE_STEP_ZONES * zone));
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
        } else if (before_place != .inside or after_place != .inside) {
            // A touch from outside (a graze's sides on the boundary too): in and out at once
            try hits.append(allocator, .{ .t = t, .point = point, .normal = entering.normal, .crossing = 1, .face = entering.face });
            try hits.append(allocator, .{ .t = t, .point = point, .normal = leaving.normal, .crossing = -1, .face = leaving.face });
        } else {
            // Strictly inside on both sides: out of one solid and into the one touching it
            // there (or back across a crack), so out first, the count never above one (the
            // fuzzer, 2026-11-12: a ray through the line two extruded regions touch along)
            try hits.append(allocator, .{ .t = t, .point = point, .normal = leaving.normal, .crossing = -1, .face = leaving.face });
            try hits.append(allocator, .{ .t = t, .point = point, .normal = entering.normal, .crossing = 1, .face = entering.face });
        }
    }
    return hits.toOwnedSlice(allocator);
}

/// The side of a clean crossing `c` the segment is on just before or just after it: inside
/// before an exit and after an entry (the normal against the segment), outside otherwise.
fn cleanSide(c: Candidate, side: enum { before, after }) in_face.Place {
    const entry = c.cosine < 0;
    return if (entry == (side == .after)) .inside else .outside;
}

/// What the segment is at its points between runs of candidates (`cast`'s), each classified
/// once: halfway between two runs, it is the side of both.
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
    /// Halfway between run `k` and run `k + 1`, once asked.
    gaps: []?in_face.Place,

    fn init(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, origin: Vec3, dir: Vec3, found: []const Candidate, runs: []const [2]usize, options: diagnostics.Options, diag: *Diagnostics) Error!Sides {
        const gaps = try allocator.alloc(?in_face.Place, runs.len -| 1);
        @memset(gaps, null);
        return .{ .allocator = allocator, .body = body, .index = index, .origin = origin, .dir = dir, .found = found, .runs = runs, .options = options, .diag = diag, .gaps = gaps };
    }

    fn deinit(self: *Sides) void {
        self.allocator.free(self.gaps);
    }

    /// Whether run `k` is one candidate crossing cleanly.
    fn clean(self: *const Sides, k: usize) bool {
        const run = self.runs[k];
        return run[1] - run[0] == 1 and self.found[run[0]].isClean();
    }

    /// Where run `k` begins and ends along the segment: its first candidate's distance and
    /// its last's. Its candidates are each one place with the one before (`onePlace`), the
    /// next on the face of the one before within their reach, so a run along a face the
    /// segment lies in (within the zone of it) holds that face's every meeting and edge
    /// passed: an interval, not a point, as a line lying on a surface meets it in a
    /// segment (OCCT's `IntCurveSurface_IntersectionSegment`). The one measure of a run's
    /// place for its sides: halfway to the next run (`between`) and past the last.
    fn span(self: *const Sides, k: usize) [2]f64 {
        const run = self.runs[k];
        return .{ self.found[run[0]].t, self.found[run[1] - 1].t };
    }

    /// Halfway between run `k`'s end and run `k + 1`'s start (`span`).
    fn between(self: *Sides, k: usize) Error!in_face.Place {
        if (self.gaps[k]) |place| return place;
        const place = try self.at((self.span(k)[1] + self.span(k + 1)[0]) / 2);
        self.gaps[k] = place;
        return place;
    }

    /// At `t` along the segment.
    fn at(self: *const Sides, t: f64) Error!in_face.Place {
        return point_in_body.classify(self.allocator, self.body, self.index, vec.addScaled(self.origin, self.dir, t), self.options, self.diag);
    }
};

/// Appends to `out` every meeting of the line `origin + t·dir` (`dir` unit), `t` in
/// `[lo, hi]`, with a face of `body` (in the face or on its boundary), in no order.
pub fn candidates(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, origin: Vec3, dir: Vec3, lo: f64, hi: f64, out: *std.ArrayList(Candidate), diag: *Diagnostics) Error!void {
    var items: std.ArrayList(u32) = .empty;
    defer items.deinit(allocator);
    const Collect = struct {
        allocator: std.mem.Allocator,
        items: *std.ArrayList(u32),
        failed: bool = false,
        fn visit(self: *@This(), item: u32) bool {
            self.items.append(self.allocator, item) catch {
                self.failed = true;
                return false;
            };
            return true;
        }
    };
    var collect: Collect = .{ .allocator = allocator, .items = &items };
    index.bvh.querySegment(origin, dir, lo, hi, readBeyond(body), &collect, Collect.visit);
    if (collect.failed) return error.OutOfMemory;
    work.add(.ray_faces, items.items.len);
    std.mem.sort(u32, items.items, {}, std.sort.asc(u32));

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
            const place = try in_face.meetingIn(allocator, body, f, p, uv, try index.edgesOf(item, body, diag), diag);
            if (place == .outside) continue;
            const normal = in_face.outwardNormal(body, f, uv);
            try out.append(allocator, .{ .t = m.t, .face = f, .place = place, .normal = normal, .cosine = vec.dot(normal, dir), .tangent = m.tangent });
        }
    }
}

/// Appends to `out` a candidate for each face's edge (or loop's vertex) that the line
/// `origin + t·dir` (`dir` unit), `t` in `[lo, hi]`, comes within the body's zone of, for
/// each face of the edge the query reads (`readBeyond`), at the line's nearest approach to
/// the edge: a meeting with the face's boundary, `.boundary`, whether or not the line
/// meets a surface there (`edgePass`). A boolean's edge kept off its faces' surfaces (D28)
/// leaves a crack between them as wide as its gap, which a line meeting neither surface
/// passes through; it has met the boundary there all the same, as a point within the zone
/// of an edge is on it (`in_face.nearEdge`). The one decision of a ray passing an edge for
/// the point's classification (`point_in_body.passesEdge`: such a ray says nothing) and
/// the crossings (`cast`: such a place is decided by its sides), at the body's zone and
/// never a query's band: the crack lies within its edge's gap, at most the zone, of it,
/// and the faces' meetings are read at the zone too (`in_face.meeting`).
pub fn edgePasses(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, origin: Vec3, dir: Vec3, lo: f64, hi: f64, out: *std.ArrayList(Candidate), diag: *Diagnostics) Error!void {
    const zone = body.tol.zone;
    var items: std.ArrayList(u32) = .empty;
    defer items.deinit(allocator);
    const Collect = struct {
        allocator: std.mem.Allocator,
        items: *std.ArrayList(u32),
        failed: bool = false,
        fn visit(self: *@This(), item: u32) bool {
            self.items.append(self.allocator, item) catch {
                self.failed = true;
                return false;
            };
            return true;
        }
    };
    var collect: Collect = .{ .allocator = allocator, .items = &items };
    index.bvh.querySegment(origin, dir, lo, hi, readBeyond(body), &collect, Collect.visit);
    if (collect.failed) return error.OutOfMemory;
    std.mem.sort(u32, items.items, {}, std.sort.asc(u32));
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
                    const at = edgePass(body, edges.edges[key / 2], a, b, zone) orelse continue;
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
                const at = edgePass(body, body.coedge(c).edge, a, b, zone) orelse continue;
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

/// The point of the segment from `a` to `b` nearest edge `e` when it comes within `zone`
/// of the edge, else null. Exact for a line (`distance.segmentSegment`). For a circle or an
/// ellipse, bounded: a piece of the edge over a parameter range `Δt` lies within `bow =
/// Δt²/8 · M` of its chord, `M` the largest |C''| (the radius; the larger semi-axis), so
/// the segment's distance from the piece is its distance from the chord to within `bow`
/// (the interpolation error bound). The nearest piece is found by halving, a piece
/// dropped when even its nearest could not be nearer than the zone or the nearest found,
/// down to a bow of D27's band at the coordinates' size, where the chord decides. Not by
/// alternating projection from one seed, which stops at a local nearest (a segment
/// passing an arc near both its ends) and so can say a segment keeps clear that does not.
/// A free-form edge (M5) is still by alternating projection from the segment's point
/// nearest the edge's chord, a distance of two points of both and so never below the
/// true one: it can miss a pass, never invent one.
pub fn edgePass(body: *const Body, e: types.EdgeIndex, a: Vec3, b: Vec3, zone: f64) ?Vec3 {
    const edge = body.edge(e);
    const curve = body.geometry.curve(edge.curve);
    const start = curve.eval(edge.t0);
    const chord = distance.segmentSegment(a, b, start, curve.eval(edge.t1));
    if (curve == .line or edge.flags.degenerate) return if (chord.distance <= zone) chord.p else null;
    const bend: f64 = switch (curve) {
        .circle => |c| c.r,
        .ellipse => |c| @max(c.a, c.b),
        .line => unreachable,
        .nurbs => return freeFormPass(body, e, a, b, zone, chord.p),
    };
    return bowedPass(curve, bend, edge.t0, edge.t1, a, b, zone, canonical.roundingAt(canonical.magnitude(&.{ a, b, start })));
}

/// `edgePass` of a circle's or an ellipse's piece from `t0` to `t1`, `bend` the largest
/// |C''|, by halving down to a bow of `band`.
fn bowedPass(curve: curves.Curve, bend: f64, t0: f64, t1: f64, a: Vec3, b: Vec3, zone: f64, band: f64) ?Vec3 {
    const Piece = struct { u: f64, w: f64, depth: u8 };
    var stack: [MAX_BOW_PIECES]Piece = undefined;
    var n: usize = 1;
    stack[0] = .{ .u = t0, .w = t1, .depth = 0 };
    var best: ?distance.Near = null;
    while (n > 0) {
        n -= 1;
        const piece = stack[n];
        const near = distance.segmentSegment(a, b, curve.eval(piece.u), curve.eval(piece.w));
        const span = piece.w - piece.u;
        const bow = span * span / 8 * bend;
        const reach = if (best) |found| @min(zone, found.distance) else zone;
        if (near.distance - bow > reach) continue;
        if (bow <= band or piece.depth == MAX_BOW_DEPTH) {
            if (near.distance <= zone and (best == null or near.distance < best.?.distance)) best = near;
            continue;
        }
        const mid = piece.u + span / 2;
        stack[n] = .{ .u = mid, .w = piece.w, .depth = piece.depth + 1 };
        stack[n + 1] = .{ .u = piece.u, .w = mid, .depth = piece.depth + 1 };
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
/// `vertex_off_curve`), and a meeting between the two is on its boundary
/// (`in_face.betweenLineAndChord`): the reach of a gap, the zone, beyond the box's own.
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
    const forms = analytic(surface, origin, dir, lo, hi, REACH_MARGIN * body.tol.zone) orelse return freeFormRoots(allocator, body, surface, uv_box, origin, dir, lo, hi, out);
    for (forms.slice()) |form| {
        const roots = if (form.line) |line| poly.signChanges(line, ProfileLine.height, form.f, form.lo, form.hi) else poly.roots(form.f, form.lo, form.hi);
        for (roots.slice()) |s| try keep(body, surface, origin, dir, .{ .t = form.t_c + s }, out, allocator);
    }
    // A tangency: the segment's nearest approach to the surface, within the zone of it
    for (forms.slice()) |form| for (poly.criticalPoints(form.f, form.lo, form.hi).slice()) |s| {
        const t = form.t_c + s;
        if (offSurface(body, surface, vec.addScaled(origin, dir, t)) > body.tol.zone) continue;
        var near = false;
        for (out.items) |known| near = near or @abs(known.t - t) <= body.tol.zone;
        if (!near) try keep(body, surface, origin, dir, .{ .t = t, .tangent = true }, out, allocator);
    };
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
/// parameter less `t_c`, for that from `lo` to `hi`; every meeting of the line with the
/// surface in the range asked for is in one's. `t_c` is a point of the line where the
/// equation's terms are as small as the surface there, so that they do not cancel. For a
/// cone and a torus the line in its frame too: the polynomial says where the line turns,
/// and which side of the surface it is on is the line's own height (`ProfileLine`).
const Form = struct { f: poly.Poly, t_c: f64, lo: f64, hi: f64, line: ?ProfileLine = null };

/// The equations of one surface along a line: two for a ring torus crossed on both sides
/// of its hole, none where the line stays off one.
const Forms = struct {
    items: [2]Form = undefined,
    len: usize = 0,

    fn slice(self: *const Forms) []const Form {
        return self.items[0..self.len];
    }

    fn one(form: Form) Forms {
        return .{ .items = .{ form, undefined }, .len = 1 };
    }
};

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
/// 2026-12-27, D2 and D3).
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

/// The equations of `surface` along `origin + t·dir` for `t` from `lo` to `hi`, wherever
/// the line is within `margin` of it; null for a free-form surface.
fn analytic(surface: surfaces.Surface, origin: Vec3, dir: Vec3, lo: f64, hi: f64, margin: f64) ?Forms {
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
        .plane => return .one(.{ .f = poly.Poly.of(&.{ o0[2], d[2] }), .t_c = 0, .lo = lo, .hi = hi }),
        .cylinder => |s| {
            const o = vec.addScaled(o0, d, to_axis);
            const f = poly.Poly.of(&.{ o[0] * o[0] + o[1] * o[1] - s.r * s.r, 2 * (o[0] * d[0] + o[1] * d[1]), a });
            return .one(.{ .f = f, .t_c = to_axis, .lo = lo - to_axis, .hi = hi - to_axis });
        },
        .sphere => |s| {
            const t_c = -vec.dot(o0, d) / vec.dot(d, d);
            const o = vec.addScaled(o0, d, t_c);
            const f = poly.Poly.of(&.{ vec.dot(o, o) - s.r * s.r, 2 * vec.dot(o, d), vec.dot(d, d) });
            return .one(.{ .f = f, .t_c = t_c, .lo = lo - t_c, .hi = hi - t_c });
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
            return .one(.{ .f = f, .t_c = t_c, .lo = lo - t_c, .hi = hi - t_c, .line = .{ .profile = .{ .cone = .{ .r = s.r, .slope = k } }, .o = o, .d = d } });
        },
        .torus => |s| {
            const profile: @FieldType(ProfileLine, "profile") = .{ .torus = .{ .major = s.major, .minor = s.minor } };
            if (@abs(s.major) < s.minor) {
                const t_c = -vec.dot(o0, d) / vec.dot(d, d);
                const o = vec.addScaled(o0, d, t_c);
                const g = poly.Poly.of(&.{ vec.dot(o, o) + s.major * s.major - s.minor * s.minor, 2 * vec.dot(o, d), vec.dot(d, d) });
                const h = poly.Poly.of(&.{ o[0] * o[0] + o[1] * o[1], 2 * (o[0] * d[0] + o[1] * d[1]), a });
                return .one(.{ .f = g.mul(g).add(h.scale(-4 * s.major * s.major)), .t_c = t_c, .lo = lo - t_c, .hi = hi - t_c, .line = .{ .profile = profile, .o = o, .d = d } });
            }
            var out: Forms = .{};
            for (ringStretches(s.major, s.minor + margin, o0, d, lo, hi)) |stretch| {
                const from, const to = stretch orelse continue;
                const t_c = from + (to - from) / 2;
                const o = vec.addScaled(o0, d, t_c);
                const l = @sqrt(o[0] * o[0] + o[1] * o[1]);
                // With `A = ρ² − R²` and `B = z² − r²` the torus's equation is `(A + B)² + 4R²B = 0`,
                // and over `4R²` each term is of the tube's size on the stretch
                const across = poly.Poly.of(&.{ (l - s.major) * (l + s.major), 2 * (o[0] * d[0] + o[1] * d[1]), a });
                const along = poly.Poly.of(&.{ (o[2] - s.minor) * (o[2] + s.minor), 2 * o[2] * d[2], d[2] * d[2] });
                const w = across.add(along).scale(1 / (2 * s.major));
                out.items[out.len] = .{ .f = w.mul(w).add(along), .t_c = t_c, .lo = from - t_c, .hi = to - t_c, .line = .{ .profile = profile, .o = o, .d = d } };
                out.len += 1;
            }
            return out;
        },
        .extrusion, .revolution, .nurbs => unreachable,
    }
}

/// Where the line `o + t·d` in a ring torus's frame is, between `lo` and `hi`, within
/// `reach` of the plane of its ring and with its distance from the axis within `reach` of
/// `major`: one stretch, or one on each side of the hole. Each is found from the point of
/// the line nearest the axis: the way from there to a radius `R` is `c / (b + √(b² + a·c))`, `c = (R − l)(R + l)`, no two of its terms cancelling.
fn ringStretches(major: f64, reach: f64, o: Vec3, d: Vec3, lo: f64, hi: f64) [2]?[2]f64 {
    var from = lo;
    var to = hi;
    if (d[2] != 0) {
        const t0 = (-reach - o[2]) / d[2];
        const t1 = (reach - o[2]) / d[2];
        from = @max(from, @min(t0, t1));
        to = @min(to, @max(t0, t1));
    } else if (@abs(o[2]) > reach) return .{ null, null };
    if (!(from <= to)) return .{ null, null };
    const a = d[0] * d[0] + d[1] * d[1];
    const near = if (a > 0) std.math.clamp(-(o[0] * d[0] + o[1] * d[1]) / a, from, to) else from;
    const p = vec.addScaled(o, d, near);
    const l = @sqrt(p[0] * p[0] + p[1] * p[1]);
    if (l > major + reach) return .{ null, null };
    const along = p[0] * d[0] + p[1] * d[1];
    const first = @max(from, near - wayToRadius(l, @max(-along, 0), a, major + reach));
    const last = @min(to, near + wayToRadius(l, @max(along, 0), a, major + reach));
    const hole = major - reach;
    if (l >= hole) return .{ .{ first, last }, null };
    const into = near - wayToRadius(l, @max(-along, 0), a, hole);
    const out_of = near + wayToRadius(l, @max(along, 0), a, hole);
    return .{
        if (first <= into) .{ first, into } else null,
        if (out_of <= last) .{ out_of, last } else null,
    };
}

/// How far a line goes from a point `l` from the axis, leaving it at `b ≥ 0` (times `l`) and
/// `a` (its rate across the axis, squared), to be `r ≥ l` from it; infinite when it never is.
fn wayToRadius(l: f64, b: f64, a: f64, r: f64) f64 {
    const c = (r - l) * (r + l);
    const root = b + @sqrt(b * b + a * c);
    return if (root > 0) c / root else std.math.inf(f64);
}

/// The line's meetings with a free-form surface over the face's UV box: from the centre of
/// every cell of a `FREE_FORM_GRID` square grid whose box (its corners' and centre's,
/// grown by `CELL_BULGE`) the segment meets, Newton (Levenberg–Marquardt) on
/// `S(u, v) − (O + t·d) = 0`; a root is kept when its residual is within `approx`, its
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
            const result = solve.levenbergMarquardt(3, 3, ctx, Ctx.residuals, &x, tol.approx / 4, 0, in_face.NEWTON_STEPS);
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
