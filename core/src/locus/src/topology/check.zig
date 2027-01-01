//! The checker (docs/architecture.md §9.1): `run(body, level)` is a pure function giving
//! the findings, in the order of the rules, stopping at the first structural failure so no
//! geometric rule reads a corrupt graph. Level 0: structural; 1: and orientation and
//! geometric, a face's pcurves inside its UV box and joining among them; 2: and the global
//! rules (holes inside their outer loops, pcurves on their edges at nine samples,
//! redundant topology and singular vertices as warnings). From level 1
//! the report grades every shell in the vocabulary the mesh validator uses too
//! (`condition.zig`: irregular < regular < oriented < closed, and singular vertices).
//! Every test ends with it; every operation's result passes it or the operation fails
//! with the finding.

const std = @import("std");
const builtin = @import("builtin");
const vec = @import("../math/vec.zig");
const ray_crossing = @import("../math/ray_crossing.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const diagnostics = @import("../diagnostics.zig");
const canonical = @import("../geometry/canonical.zig");
const types = @import("types.zig");
const body_mod = @import("body.zig");
const traverse = @import("traverse.zig");
const work = @import("../work.zig");
const grid = @import("../spatial/grid.zig");
const bvh = @import("../spatial/bvh.zig");
const condition = @import("condition.zig");
const smooth_mod = @import("smooth.zig");
const winding = @import("winding.zig");
const Smooth = smooth_mod.Smooth;
const integrals = @import("integrals.zig");
const signed_area = @import("../math/area.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Surface = @import("../geometry/surfaces.zig").Surface;
const Body = body_mod.Body;
const Finding = diagnostics.Finding;
const EntityRef = diagnostics.EntityRef;
const VertexIndex = types.VertexIndex;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const EdgeIndex = types.EdgeIndex;
const CoedgeIndex = types.CoedgeIndex;
const LoopIndex = types.LoopIndex;
const FaceIndex = types.FaceIndex;
const ShellIndex = types.ShellIndex;

/// Samples along an edge for the geometric rules (OCCT uses 23), at the middles of equal
/// parts: never at the ends, so a line's distance from a surface may be past the limit there
/// by up to `EDGE_SAMPLES / (EDGE_SAMPLES - 1)` of it (`bbox.Held.offSurface`).
pub const EDGE_SAMPLES = 7;

/// The choices a maker makes for one edge that may each put it off its face unsaid (`unsaid`).
const UNSAID_CHOICES = 2;

/// Points per coedge of a loop's sampled polygon.
const LOOP_SAMPLES: usize = 4;

/// Samples per pcurve of the pcurve rules (`pcurvesInBoxes`, `pcurvesOnEdges`), the ends
/// among them (OpenGeometry's nine, research/opengeometry.md §6): a fixed count keeps the
/// check linear.
const PCURVE_SAMPLES: usize = 9;
/// What of an entity is at its limit to rounding (`Checker.tied`).
const EDGE_LENGTH = "the length of an edge, the minimum feature size,";
const FACE_WIDTH = "the width of a face, the zone,";
const VERTEX_DISTANCE = "the distance between two vertices, the zone,";
/// The bytes on the stack a body's smooth vertices are tallied in before the heap (three
/// `u32` a vertex: a primitive's or a small sweep's check allocates nothing for them).
const SMOOTH_STACK_BYTES = 1024;

pub const Error = error{OutOfMemory};

/// The rules, as diagnostics codes.
pub const Rule = diagnostics.Code;

pub const Level = enum(u8) { structural = 0, geometric = 1, global = 2 };

pub const ShellGrade = condition.ShellGrade;

/// The findings of a run; empty for a valid body. From level 1, every shell's grade.
pub const Report = struct {
    findings: std.ArrayList(Finding) = .empty,
    shells: std.ArrayList(ShellGrade) = .empty,

    pub fn deinit(self: *Report, allocator: std.mem.Allocator) void {
        self.findings.deinit(allocator);
        self.shells.deinit(allocator);
        self.* = undefined;
    }

    /// No failures; warnings (level 2's "could be merged") are in `findings` still.
    pub fn ok(self: *const Report) bool {
        return self.first() == null;
    }

    /// The first failure.
    pub fn first(self: *const Report) ?Finding {
        for (self.findings.items) |f| if (f.severity == .failure) return f;
        return null;
    }

    /// Whether every failure is of a size (two vertices within the zone or at it to rounding, an edge no longer
    /// than twice it or that long to rounding, a face narrower than it or that wide to
    /// rounding, a solid of no volume): what an operation's input brings about when its
    /// features are too small for the tolerance, refused as such
    /// (`Degenerate`) by the builders and `transform`, where any other failure is the body's
    /// fault (`NotValid`). The boolean's own rule differs: its simplification collapses
    /// short edges, so only slivers are by design there, sliver faces and the short edges
    /// it could not collapse (`simplify.recordSlivers`, `pipeline.refuseInvalid`).
    pub fn onlySizes(self: *const Report) bool {
        for (self.findings.items) |f| {
            if (f.severity != .failure) continue;
            switch (f.code) {
                .vertices_too_close, .edge_too_short, .sliver_face, .below_feature_size => {},
                // The band (D27) of the rules of two vertices, an edge's length and a sliver,
                // the verdicts the checker gives
                .at_tolerance => switch (f.entity.kind) {
                    .vertex, .edge, .face => {},
                    else => return false,
                },
                else => return false,
            }
        }
        return true;
    }

    /// The failure a producer refuses its checked body with (its error `refusedAs`): of sizes alone, the one whose code outranks the
    /// others' (`Code.outranks`; of one code the first found), so a clear edge too short
    /// holds whatever edge at the minimum feature size to rounding the checker met first
    /// (D27). Taken as the first found, a strip's short sides, one clearly short and one
    /// at the limit to rounding, were refused `edge_too_short` or `at_tolerance` by where
    /// its outline's points started and which way a mirror sorted them (find lb). Any
    /// other failure is the body's fault, the first found.
    pub fn refusal(self: *const Report) ?Finding {
        var kept = self.first() orelse return null;
        if (!self.onlySizes()) return kept;
        for (self.findings.items) |f| {
            if (f.severity == .failure and f.code.outranks(kept.code)) kept = f;
        }
        return kept;
    }

    /// The error a producer refuses its checked body's finding `f` with: `Degenerate` where
    /// every failure is of a size the input brought (`onlySizes`), `InvalidInput` where `f`
    /// is the scale guard's, as `diagnostics.input.scale` and the interner pair them (a
    /// body moved or scaled past it is the argument's fault: refused `NotValid`, a cap
    /// moved 3e6 out read as a fault of the kernel's), else `NotValid`, the body's fault.
    pub fn refusedAs(self: *const Report, f: Finding) diagnostics.Error {
        if (self.onlySizes()) return error.Degenerate;
        return if (f.code == .too_large_for_tolerance) error.InvalidInput else error.NotValid;
    }

    pub fn warnings(self: *const Report) usize {
        var n: usize = 0;
        for (self.findings.items) |f| n += @intFromBool(f.severity == .warning);
        return n;
    }
};

/// Checks `body` up to `level`.
pub fn run(allocator: std.mem.Allocator, body: *const Body, level: Level) Error!Report {
    return runFrom(allocator, body, level, 0);
}

/// `run` on a body whose points were computed from coordinates of size `source`
/// (`Overlay.source_size`: a section's, from its solid's), which the rules of its sizes read
/// D27's band at, at least: a disc cut two zones across from a cone, small as it lies, was
/// clearly too narrow or made by how the cone's numbers rounded (find ri).
pub fn runFrom(allocator: std.mem.Allocator, body: *const Body, level: Level, source: f64) Error!Report {
    var report: Report = .{};
    errdefer report.deinit(allocator);
    var checker = Checker{ .allocator = allocator, .body = body, .report = &report, .source = source };
    try checker.structural();
    if (!report.ok() or level == .structural) return report;
    try checker.orientation();
    try checker.geometric();
    // After the level's other rules, which name the cause where they find a fault; a size
    // alone found does not hide one here (`refusal`)
    if (report.onlySizes()) try checker.pcurvesInBoxes();
    if (!report.ok() or level == .geometric) return report;
    try checker.global();
    return report;
}

/// Panics on a structural finding: what the Euler operators call in Debug and tests.
pub fn assertStructural(body: *const Body) void {
    var report = run(body.allocator, body, .structural) catch return;
    defer report.deinit(body.allocator);
    if (report.first()) |f| {
        var buf: [256]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        f.format(&w) catch {};
        @panic(w.buffered());
    }
}

/// The most an edge may lie off its face past what its maker recorded (`Edge.off_face`): the
/// rounding, the largest wherever the tolerance lets a model lie, as `endsAtVertices` reads it.
pub fn offUnrecorded(tol: Tolerance) f64 {
    return canonical.largestBand(tol);
}

/// Whether an edge `off` its face by so much lies on it, with nothing to record. By half of what
/// the checker lets pass unrecorded, so what is made of the edge next, or a map that rounds it
/// anew, has the other half: with one bound for both, an edge made just under it with no record
/// was over it moved, and a sound solid refused `edge_off_surface`.
pub fn onFace(tol: Tolerance, off: f64) bool {
    return off <= offUnrecorded(tol) / 2;
}

/// Whether a choice that puts an edge `off` its face by so much needs no saying. A maker makes
/// two such choices for one edge, each a tie to rounding that refuses nothing: the record of the
/// edge's own curve, and the record of the surface or how far that passes by the edge's ends
/// (`Builder.sweptLines`; `sweep.Sides`, `Run.value`, `centreArcs`). Their offsets add up, so
/// each has its share of what lies on the face (`onFace`), never the whole of it: with the whole
/// for each, three outlines' sides, each 0.4 of the rounding from the last, and two of them 0.6
/// apart, were turned into an edge past what the checker lets pass, and a sound solid refused
/// `edge_off_surface`. A choice past its share is made exact, or said.
///
/// A third, on a partial turn's caps alone, has no share, being the placement's rounding itself:
/// an axis off the profile's plane by no more than coordinates of the model's size round by
/// (`canonical.roundingAt`) is taken as in it (`sweep.ontoAxis`), and the caps, laid through the
/// axis, pass the profile's edges by as much.
pub fn unsaid(tol: Tolerance, off: f64) bool {
    return onFace(tol, UNSAID_CHOICES * @abs(off));
}

/// How far coedge `c`'s pcurve lifts from its edge's curve, the most over the samples the
/// checker holds it to `approx` plus the edge's gap at (`pcurve_off_edge`: the edge's
/// `EDGE_SAMPLES` midpoints, and `PCURVE_SAMPLES` from the coedge's start to its end), the
/// same parameters computed the same way: what a gap that carries a pcurve's lift covers
/// (`cover.coverEdge`), measured as it is checked. 0 for a coedge with no pcurve. No measure of how
/// far the edge lies off its face (`offFace`), only a bound on it: a pcurve beside its edge along
/// the face lifts as far off it as one whose edge stands over the face.
pub fn pcurveLift(b: *const Body, c: CoedgeIndex) f64 {
    const coedge = b.coedge(c);
    if (coedge.pcurve.isNone()) return 0;
    const e = b.edge(coedge.edge);
    const curve = b.geometry.curve(e.curve);
    const pc = b.geometry.pcurve(coedge.pcurve);
    const surface = b.geometry.surface(b.face(b.loop(coedge.loop).face).surface);
    var most: f64 = 0;
    var k: usize = 0;
    while (k < EDGE_SAMPLES) : (k += 1) {
        const t = edgeSample(e.t0, e.t1, k);
        const uv = pc.eval(t);
        most = @max(most, vec.distance(surface.eval(uv[0], uv[1]), curve.eval(t)));
    }
    const from = if (coedge.same_sense) e.t0 else e.t1;
    const to = if (coedge.same_sense) e.t1 else e.t0;
    k = 0;
    while (k < PCURVE_SAMPLES) : (k += 1) {
        const t = from + (to - from) * @as(f64, @floatFromInt(k)) / (PCURVE_SAMPLES - 1);
        const uv = pc.eval(t);
        most = @max(most, vec.distance(surface.eval(uv[0], uv[1]), curve.eval(t)));
    }
    return most;
}

/// How far coedge `c`'s edge lies off its face's surface: on a plane a line's greatest height
/// at its two ends, which bound it, another curve's at the checker's samples (`EDGE_SAMPLES`);
/// elsewhere the farthest sample from its nearest place on the surface. The one measure of it:
/// what is recorded (`Edge.off_face`, `cover.coverEdge`) and what the checker holds the edge to.
pub fn offFace(b: *const Body, c: CoedgeIndex) f64 {
    const coedge = b.coedge(c);
    const e = b.edge(coedge.edge);
    const curve = b.geometry.curve(e.curve);
    const surface = b.geometry.surface(b.face(b.loop(coedge.loop).face).surface);
    if (surface == .plane and curve == .line) return @max(@abs(surface.plane.height(curve.eval(e.t0))), @abs(surface.plane.height(curve.eval(e.t1))));
    var most: f64 = 0;
    for (0..EDGE_SAMPLES) |k| {
        const t = edgeSample(e.t0, e.t1, k);
        const p = curve.eval(t);
        switch (surface) {
            .plane => |plane| {
                most = @max(most, @abs(plane.height(p)));
                continue;
            },
            // As the nearest place on it is, by no angle: an extruded corner's upright has two
            .cylinder => |cylinder| {
                const out = vec.sub(p, cylinder.frame.origin);
                const across = vec.addScaled(out, cylinder.frame.z, -vec.dot(out, cylinder.frame.z));
                most = @max(most, @abs(vec.length(across) - cylinder.r));
                continue;
            },
            // Where the tube reaches past the axis, that of either side: an arc of a disc touching
            // the axis lies on it there to part of the zone past it, where the nearest place
            // `project` gives is on the tube of its own side, twice as far off as it is past
            .torus => |torus| {
                const at = torus.frame.toLocal(p);
                const out = std.math.hypot(at[0], at[1]);
                const own = std.math.hypot(out - torus.major, at[2]) - torus.minor;
                const across = std.math.hypot(out + torus.major, at[2]) - torus.minor;
                most = @max(most, @min(@abs(own), @abs(across)));
                continue;
            },
            .cone, .sphere, .extrusion, .revolution, .nurbs => {},
        }
        const uv = surface.project(p, canonical.largestBand(b.tol), geometry.PROJECT_STEPS);
        most = @max(most, vec.distance(surface.eval(uv[0], uv[1]), p));
    }
    return most;
}

/// How far coedge `c`'s edge lies off its face (`offFace`) where that is past what its maker
/// recorded and the `rounding`, else null; `sampled` is how far the checker's samples lay from
/// it, found only to the approximation tolerance, so no nearer than the edge does. Out of the
/// checker's loop, which slowed by a sixth with this in it.
noinline fn offRecord(b: *const Body, c: CoedgeIndex, sampled: f64, rounding: f64) ?f64 {
    const coedge = b.coedge(c);
    const e = b.edge(coedge.edge);
    const known = e.off_face + rounding;
    // A line leaves a plane the most at an end, past the samples
    const bounded = e.curve.kind == .line and b.face(b.loop(coedge.loop).face).surface.kind == .plane;
    if (!bounded and sampled <= known) return null;
    const off = offFace(b, c);
    return if (off <= known) null else off;
}

/// The parameter of sample `k` of `EDGE_SAMPLES` along an edge from `t0` to `t1`, inside its
/// ends.
fn edgeSample(t0: f64, t1: f64, k: usize) f64 {
    return t0 + (t1 - t0) * (@as(f64, @floatFromInt(k)) + 0.5) / EDGE_SAMPLES;
}

/// A loop's area about its face's outward normal and its length (`Checker.loopMeasure`),
/// and the size of the products the area is summed from, which its rounding is in
/// proportion to.
const LoopMeasure = struct {
    area: f64,
    perimeter: f64,
    size: f64 = 0,
    /// A side could not be measured (`integrals.bulgeOf`): the rest says nothing.
    unmeasured: bool = false,

    /// Whether the area is none to rounding: a lamina or a spur mid-construction, run
    /// neither way round and no sliver. Not an area under the parametric tolerance
    /// squared, 1e-10, which a body's scale does not change: scaled by 1e-3, a sliver
    /// 1e-3 long and 1.5e-8 high was a face of no area, and the sliver rule passed it
    /// (the audit of 2026-11-22, kind 6, item 12).
    fn none(self: LoopMeasure) bool {
        // Its sum's rounding (`math/area.zig`, D27's 64 ulps of the products): a lamina's or
        // a spur's, whatever the body's size
        return @abs(self.area) <= (signed_area.Area{ .value = self.area, .size = self.size }).rounding();
    }

    /// The sliver rule's limit for this perimeter: the zone times half of it, the area of a
    /// strip the zone wide (a strip `w` wide has about `w/2` times its perimeter).
    fn sliverLimit(self: LoopMeasure, zone: f64) f64 {
        return zone * self.perimeter / 2;
    }

    /// How wide a strip of this area and perimeter is, negative run the other way round:
    /// the area over half the perimeter (none for a loop of no length).
    fn width(self: LoopMeasure) f64 {
        return stripWidth(self.area, self.perimeter);
    }
};

/// How wide a strip of this area and perimeter is: the area over half the perimeter, none of no
/// length. A face no wider than the zone is a sliver (`sliverVerdict`).
pub fn stripWidth(area: f64, perimeter: f64) f64 {
    return if (perimeter > 0) area / (perimeter / 2) else 0;
}

/// The sliver rule's one decision, every reading of it: whether a strip `width` wide
/// (`LoopMeasure.width`) is no wider than the zone, at it to rounding `at_tolerance` (D27) at
/// the body's size `extent` (`extentOf`), as the edge-length rule reads a length
/// (`lengthVerdict`). By the plain comparison of the area with its limit a triangle the zone
/// wide was made or refused by how a turn rounded it, 120 of 240 each way, and a disc of a
/// radius of one zone and an ulp by where its seam lay (finds nr, no).
fn sliverVerdict(width: f64, extent: f64, tol: Tolerance) canonical.Verdict {
    return canonical.verdict(&.{canonical.Comparison.distance(width, tol.zone, extent)});
}

/// The polygon of a loop's points taken one by one, its area from its first point and its
/// length, a step from a point that starts an arc counted by the arc's own length (added
/// with its segment by the caller), not its chord.
const LoopWalk = struct {
    outward: Vec3,
    area: f64 = 0,
    perimeter: f64 = 0,
    size: f64 = 0,
    first: ?Vec3 = null,
    last: Vec3 = .{ 0, 0, 0 },
    last_arc: bool = false,

    fn step(self: *LoopWalk, p: Vec3, starts_arc: bool) void {
        if (self.first) |origin| {
            const u = vec.sub(self.last, origin);
            const v = vec.sub(p, origin);
            self.area += vec.dot(vec.cross(u, v), self.outward) / 2;
            self.size += vec.length(u) * vec.length(v) / 2;
            if (!self.last_arc) self.perimeter += vec.distance(self.last, p);
        } else self.first = p;
        self.last = p;
        self.last_arc = starts_arc;
    }

    /// Adds what lies between `curve`, run from `from` to `to`, and its chord, on the side it turns
    /// about `outward`, and its length: an arc's circular segment `r²/2·(φ − sin φ)` and `r·φ`; an
    /// ellipse's or a spline's as the volume's integrals measure them; nothing for a line, whose
    /// length the steps count. False where a side could not be measured.
    fn side(self: *LoopWalk, curve: curves.Curve, from: f64, to: f64, zone: f64) bool {
        switch (curve) {
            .line => {},
            .circle => |circle| {
                const sweep = @abs(to - from);
                const turn: f64 = if (circle.ccwAbout(self.outward, to > from)) 1 else -1;
                self.area += turn * circle.r * circle.r / 2 * curves.segmentTerm(sweep);
                self.size += circle.r * circle.r / 2 * (sweep + @abs(@sin(sweep)));
                self.perimeter += circle.r * sweep;
            },
            .ellipse, .nurbs => {
                const bulge = integrals.bulgeOf(curve, from, to, self.outward, zone) orelse return false;
                const length = integrals.arcLength(curve, from, to) orelse return false;
                self.area += bulge.area;
                // What the quadrature may be off by counts as its rounding
                self.size += length * length / 2 + bulge.area_off / (signed_area.ROUNDING_ULPS * std.math.floatEps(f64));
                self.perimeter += length;
            },
        }
        return true;
    }

    fn close(self: *LoopWalk) LoopMeasure {
        if (self.first) |origin| self.step(origin, false);
        return .{ .area = self.area, .perimeter = self.perimeter, .size = self.size };
    }
};

/// Loop `l`'s area about `outward`, the checker's measure of it (`measureLoop`): what an
/// outer loop's winding and a face's sliver are judged by, and which loop of a face is its
/// outer one (simplify's `outerFirst`). Null where a side could not be measured.
pub fn loopArea(b: *const Body, l: LoopIndex, outward: Vec3) ?f64 {
    const m = measureLoop(b, l, outward);
    return if (m.unmeasured) null else m.area;
}

/// Loop `l`'s area about `outward` and its length, the polygon `integrals.planarFace`
/// measures a face's area on: each curve from its own start to its own end, then a
/// straight step across to the next curve's start where the two miss their vertex by a
/// gap (D28: the boolean's edges keep their source's lines). A curved edge is its chord
/// adding what lies between the two and its own length (`LoopWalk.side`), the same however
/// the edge is cut; a line its samples and its own end. By four samples
/// of a spline a long side's share was whatever they fell on: a sound face in the shape of a C,
/// one spline all round it but for a short line, read as wound backwards. The same polygon
/// whichever way the loop runs, so for a face and its mirror image, and wherever the body is
/// moved. The walk took each curve's own start and never its own end, so a gapped corner was cut one
/// way round and kept the other: a corner triangle whose top edge, a hull's, ended 1e-4
/// under the vertex it met a box's edge at measured 0.9956 of the limit, refused, and
/// its exact mirror image 1.047 of it, made (the equal-zone family of by, 2026-11-22).
fn measureLoop(b: *const Body, l: LoopIndex, outward: Vec3) LoopMeasure {
    var walk: LoopWalk = .{ .outward = outward };
    var it = traverse.Coedges.init(b, l);
    while (it.next() catch return .{ .area = 0, .perimeter = 0 }) |c| {
        const coedge = b.coedge(c);
        const e = b.edge(coedge.edge);
        const curve = b.geometry.curve(e.curve);
        const from: f64 = if (coedge.same_sense) e.t0 else e.t1;
        const to: f64 = if (coedge.same_sense) e.t1 else e.t0;
        if (!walk.side(curve, from, to, b.tol.zone)) return .{ .area = 0, .perimeter = 0, .unmeasured = true };
        if (curve == .line) {
            for (0..LOOP_SAMPLES) |k| walk.step(curve.eval(sampleAt(e, coedge.same_sense, k)), false);
        } else walk.step(curve.eval(from), true);
        // The curve's own end, from which the step to the next curve's start is taken
        walk.step(curve.eval(to), false);
    }
    return walk.close();
}

/// Loop `l`'s area about `outward` by its corners: the polygon of its coedges' start
/// vertices, what a curved side bulges past its chord added as `measureLoop` adds
/// it (`LoopWalk.side`). The second reading of a planar hole's winding (`Checker.windings`): where a side's
/// line passes its corners within their tolerance (D28) the two readings can part, and
/// where they part in sign the hole's way round is the rounding's, not the topology's.
/// An ellipse's and a spline's sides were not read by it, so a hole with one was judged by its
/// curves alone and, where they crossed, named wound backwards (find qi, 2026-12-30). Null where
/// a side could not be measured.
fn cornerMeasure(b: *const Body, l: LoopIndex, outward: Vec3) ?LoopMeasure {
    var walk: LoopWalk = .{ .outward = outward };
    var it = traverse.Coedges.init(b, l);
    while (it.next() catch return null) |c| {
        const coedge = b.coedge(c);
        const e = b.edge(coedge.edge);
        const curve = b.geometry.curve(e.curve);
        const from: f64 = if (coedge.same_sense) e.t0 else e.t1;
        const to: f64 = if (coedge.same_sense) e.t1 else e.t0;
        if (!walk.side(curve, from, to, b.tol.zone)) return null;
        walk.step(b.point(b.coedgeStart(c)), curve != .line);
    }
    return walk.close();
}

/// Whether a body of `body` kind holds a shell of `shell` kind (§5.2: a solid is outer and
/// void shells, a sheet open sheets). The rules that need a closed shell (open edges, the
/// Euler–Poincaré formula, the volume's sign) skip a shell by its own kind, and every
/// consumer that reads `Body.kind` (the boolean, point-in-body, mass) takes the body's:
/// a box without its top, its shell marked a sheet's, passed every rule as a solid (the
/// audit of 2026-12-06, E5).
fn kindHolds(body: body_mod.Kind, shell: types.ShellKind) bool {
    return switch (body) {
        .solid => shell != .sheet,
        .sheet => shell == .sheet,
    };
}

/// What the structural walk from the body's shell list reaches, in one allocation: a
/// face's count of the shell lists it is in, a mark per loop and per shell. The coedges a
/// reached loop runs through are counted, not marked (`Checker.unreached`).
const Reached = struct {
    marks: std.ArrayList(u8) = .empty,
    faces: []u8 = &.{},
    loops: []u8 = &.{},
    shells: []u8 = &.{},

    fn init(allocator: std.mem.Allocator, b: *const Body) Error!Reached {
        const nf = b.faces.items.len;
        const nl = b.loops.items.len;
        var self: Reached = .{};
        // Grown as a list, as the face counts were before the marks joined them: a single
        // `alloc` and `memset` of the same bytes cost the cylinder bench 7% (2026-12-06)
        try self.marks.appendNTimes(allocator, 0, nf + nl + b.shells.items.len);
        self.faces = self.marks.items[0..nf];
        self.loops = self.marks.items[nf .. nf + nl];
        self.shells = self.marks.items[nf + nl ..];
        return self;
    }

    fn deinit(self: *Reached, allocator: std.mem.Allocator) void {
        self.marks.deinit(allocator);
    }
};

const Checker = struct {
    allocator: std.mem.Allocator,
    body: *const Body,
    report: *Report,
    /// The size of the coordinates the body's points were computed from, where larger than
    /// its own (`runFrom`).
    source: f64,

    fn add(self: *Checker, rule: Rule, entity: EntityRef, measured: f64, threshold: f64) Error!void {
        try self.report.findings.append(self.allocator, .{ .code = rule, .entity = entity, .measured = measured, .threshold = threshold });
    }

    /// A size of `entity`, `what`, at its limit to rounding (D27): the label says which, since
    /// the code is every limit's.
    fn tied(self: *Checker, entity: EntityRef, what: []const u8, c: canonical.Comparison) Error!void {
        try self.report.findings.append(self.allocator, .{ .code = .at_tolerance, .entity = entity, .label = what, .measured = c.measured, .threshold = c.limit });
    }

    fn warn(self: *Checker, rule: Rule, entity: EntityRef) Error!void {
        try self.report.findings.append(self.allocator, .{ .code = rule, .severity = .warning, .entity = entity });
    }

    fn live(comptime T: type, item: T) bool {
        return if (@hasField(T, "flags")) !item.flags.tombstone else !item.tombstone;
    }

    // --- structural ---

    fn structural(self: *Checker) Error!void {
        const b = self.body;
        // Every index in range, and pointing at a live entity
        for (b.vertices.items, 0..) |v, i| {
            if (!live(types.Vertex, v)) continue;
            if (@backingInt(v.point) >= b.geometry.points.items.len) try self.add(.index_out_of_range, .of(.vertex, i), @floatFromInt(@backingInt(v.point)), 0);
            if (!self.liveCoedge(v.coedge, true)) try self.add(.index_out_of_range, .of(.vertex, i), 0, 0);
        }
        for (b.edges.items, 0..) |e, i| {
            if (!live(types.Edge, e)) continue;
            if (!self.liveVertex(e.start) or !self.liveVertex(e.end)) try self.add(.index_out_of_range, .of(.edge, i), 0, 0);
            if (!self.liveCoedge(e.coedge, false)) try self.add(.index_out_of_range, .of(.edge, i), 0, 0);
            if (!self.liveCurve(e.curve)) try self.add(.index_out_of_range, .of(.edge, i), 0, 0);
        }
        for (b.coedges.items, 0..) |c, i| {
            if (!live(types.Coedge, c)) continue;
            if (!self.liveEdge(c.edge) or !self.liveLoop(c.loop) or !self.liveCoedge(c.next, false) or !self.liveCoedge(c.prev, false) or !self.liveCoedge(c.partner, true) or !self.livePcurve(c.pcurve)) try self.add(.index_out_of_range, .of(.coedge, i), 0, 0);
        }
        for (b.loops.items, 0..) |l, i| {
            if (!live(types.Loop, l)) continue;
            if (!self.liveFace(l.face) or !self.liveCoedge(l.first, true) or !self.liveVertex(l.vertex) and l.vertex != .none or !self.liveLoop(l.next_in_face) and l.next_in_face != .none) try self.add(.index_out_of_range, .of(.loop, i), 0, 0);
        }
        for (b.faces.items, 0..) |f, i| {
            if (!live(types.Face, f)) continue;
            if (!self.liveShell(f.shell) or !self.liveSurface(f.surface) or (f.next_in_shell != .none and !self.liveFace(f.next_in_shell)) or (f.first_loop != .none and !self.liveLoop(f.first_loop))) try self.add(.index_out_of_range, .of(.face, i), 0, 0);
        }
        for (b.shells.items, 0..) |s, i| {
            if (!live(types.Shell, s)) continue;
            if ((s.first_face != .none and !self.liveFace(s.first_face)) or (s.next_in_body != .none and !self.liveShell(s.next_in_body))) try self.add(.index_out_of_range, .of(.shell, i), 0, 0);
        }
        if (!self.report.ok()) return;

        // Every loop closes within the coedge count and its coedges name it; the coedges
        // the loops run through counted, for `unreached`
        var coedges_in_loops: usize = 0;
        for (b.loops.items, 0..) |l, i| {
            if (!live(types.Loop, l)) continue;
            if (l.first == .none) {
                if (l.vertex == .none) try self.add(.loop_empty, .of(.loop, i), 0, 0);
                continue;
            }
            var it = traverse.Coedges.init(b, LoopIndex.of(i));
            while (it.next() catch {
                try self.add(.loop_not_closed, .of(.loop, i), 0, 0);
                break;
            }) |c| {
                coedges_in_loops += 1;
                if (b.coedge(c).loop != LoopIndex.of(i)) try self.add(.coedge_loop_disagrees, .of(.coedge, @backingInt(c)), 0, 0);
            }
        }
        // next/prev reciprocal; coedge.loop agrees with the loop it is reached from
        var live_coedges: usize = 0;
        for (b.coedges.items, 0..) |c, i| {
            if (!live(types.Coedge, c)) continue;
            live_coedges += 1;
            if (b.coedge(c.next).prev != CoedgeIndex.of(i)) try self.add(.next_prev_not_reciprocal, .of(.coedge, i), 0, 0);
            // partner reciprocal and opposite
            if (c.partner != .none) {
                const p = b.coedge(c.partner);
                if (p.partner != CoedgeIndex.of(i)) try self.add(.partner_not_reciprocal, .of(.coedge, i), 0, 0);
                if (p.edge != c.edge) try self.add(.partner_not_reciprocal, .of(.coedge, i), 0, 0);
                if (p.same_sense == c.same_sense) try self.add(.partner_same_sense, .of(.coedge, i), 0, 0);
            }
            // The next coedge starts where this one ends: the same vertex record
            if (b.coedgeEnd(CoedgeIndex.of(i)) != b.coedgeStart(c.next)) try self.add(.loop_not_connected, .of(.coedge, i), 0, 0);
        }
        // An edge has one or two coedges, both naming it
        var coedge_uses = std.ArrayList(u8).empty;
        defer coedge_uses.deinit(self.allocator);
        try coedge_uses.appendNTimes(self.allocator, 0, b.edges.items.len);
        for (b.coedges.items) |c| {
            if (!live(types.Coedge, c)) continue;
            coedge_uses.items[@backingInt(c.edge)] +|= 1;
        }
        for (b.edges.items, 0..) |e, i| {
            if (!live(types.Edge, e)) continue;
            const uses = coedge_uses.items[i];
            if (uses == 0 or uses > 2) try self.add(.edge_coedge_count, .of(.edge, i), @floatFromInt(uses), 2);
            if (b.coedge(e.coedge).edge != EdgeIndex.of(i)) try self.add(.edge_coedge_count, .of(.edge, i), 0, 0);
            // Degenerate edges have start == end, no other edge does; and a degenerate edge
            // (a pole, an apex) belongs to one face
            if (e.flags.degenerate != (e.start == e.end)) try self.add(.degenerate_edge_vertices, .of(.edge, i), 0, 0);
            if (e.flags.degenerate and uses == 2) try self.add(.edge_coedge_count, .of(.edge, i), 2, 1);
            if (!(e.t0 < e.t1)) try self.add(.edge_range_reversed, .of(.edge, i), e.t0, e.t1);
        }
        // A vertex's coedge leaves it, and a vertex an edge uses names one
        var edge_ends = std.ArrayList(u8).empty;
        defer edge_ends.deinit(self.allocator);
        try edge_ends.appendNTimes(self.allocator, 0, b.vertices.items.len);
        for (b.edges.items) |e| {
            if (!live(types.Edge, e)) continue;
            edge_ends.items[@backingInt(e.start)] = 1;
            edge_ends.items[@backingInt(e.end)] = 1;
        }
        // The live vertices no edge uses, counted, for `unreached`
        var vertices_in_no_edge: usize = 0;
        for (b.vertices.items, 0..) |v, i| {
            if (!live(types.Vertex, v)) continue;
            if (edge_ends.items[i] == 0) vertices_in_no_edge += 1;
            if (v.coedge == .none) {
                if (edge_ends.items[i] != 0) try self.add(.vertex_coedge_missing, .of(.vertex, i), 0, 0);
                continue;
            }
            if (b.coedgeStart(v.coedge) != VertexIndex.of(i)) try self.add(.vertex_coedge_not_leaving, .of(.vertex, i), 0, 0);
        }
        // Each face's loops name it and the face is in exactly one shell's list; and what
        // the walk from the body's shells through their faces and loops reaches, marked
        var reached = try Reached.init(self.allocator, b);
        defer reached.deinit(self.allocator);
        const face_seen = reached.faces;
        var shells = traverse.Shells.init(b);
        while (shells.next() catch {
            try self.add(.shell_list_not_closed, .of(.body, 0), 0, 0);
            return;
        }) |s| {
            reached.shells[@backingInt(s)] = 1;
            if (!kindHolds(b.kind, b.shell(s).kind)) try self.add(.shell_kind_disagrees, .of(.shell, @backingInt(s)), 0, 0);
            var faces = traverse.Faces.init(b, s);
            while (faces.next() catch {
                try self.add(.shell_list_not_closed, .of(.shell, @backingInt(s)), 0, 0);
                return;
            }) |f| {
                face_seen[@backingInt(f)] +|= 1;
                if (b.face(f).shell != s) try self.add(.face_shell_disagrees, .of(.face, @backingInt(f)), 0, 0);
                var loops = traverse.Loops.init(b, f);
                var n: usize = 0;
                while (loops.next() catch {
                    try self.add(.loop_not_closed, .of(.face, @backingInt(f)), 0, 0);
                    break;
                }) |l| {
                    n += 1;
                    if (b.loop(l).face != f) try self.add(.loop_face_disagrees, .of(.loop, @backingInt(l)), 0, 0);
                    reached.loops[@backingInt(l)] = 1;
                }
                if (n == 0) try self.add(.face_without_loop, .of(.face, @backingInt(f)), 0, 0);
            }
        }
        for (b.faces.items, 0..) |f, i| {
            if (!live(types.Face, f)) continue;
            if (face_seen[i] != 1) try self.add(.face_shell_count, .of(.face, i), @floatFromInt(face_seen[i]), 1);
        }
        try self.unreached(&reached, coedges_in_loops == live_coedges, edge_ends.items, vertices_in_no_edge);
        if (!self.report.ok()) return;
        // Euler–Poincaré per shell: V − E + F − (L − F) = 2(S − G), G a whole number ≥ 0
        try self.eulerPoincare();
    }

    /// Every live entity reached from the body's shell list (`unreached`), as OCCT's
    /// `BRepCheck` walks a shape from its top down: shells, then their faces (named by
    /// `face_shell_count`), loops, coedges and edges. Every other rule walks the same
    /// way, so what no walk reaches no rule reads: live coedges in a cycle of their own,
    /// naming a loop that does not reach them, with their own edges, passed every rule
    /// (the audit of 2026-12-06, E4). Vertices too: each reached as a reached loop's lone
    /// vertex or an end of a reached edge (a vertex in no edge or loop, which the
    /// malformed corpus's `vertices_too_close` once added for its second vertex, passed;
    /// the audit of 2026-12-06, item 10).
    ///
    /// The coedges and edges at no cost of their own: every live loop's walk is counted
    /// (`coedges_in_loops`), and a coedge two loops run through names only one of them
    /// (`coedge_loop_disagrees`), so when every live loop is reached and the count is the
    /// live coedges' (`all_coedges_in_loops`), every live coedge is reached, and with it
    /// every live edge (each has a coedge naming it, `edge_coedge_count`). Only otherwise
    /// are the coedges marked from the reached loops, to name the ones left over: a mark
    /// per entity on every check cost the primitives' bench a seventh (2026-12-06). The
    /// vertices so too: with every live edge reached, each vertex an edge uses
    /// (`edge_ends`) is, so only the ones no edge uses (`vertices_in_no_edge`, counted
    /// by the vertex rules) are left to a reached lone vertex loop; none, no mark.
    fn unreached(self: *Checker, reached: *const Reached, all_coedges_in_loops: bool, edge_ends: []const u8, vertices_in_no_edge: usize) Error!void {
        const b = self.body;
        var loops_reached = true;
        for (b.shells.items, reached.shells, 0..) |s, seen, i| {
            if (live(types.Shell, s) and seen == 0) try self.add(.unreached, .of(.shell, i), 0, 0);
        }
        for (b.loops.items, reached.loops, 0..) |l, seen, i| {
            if (live(types.Loop, l) and seen == 0) {
                loops_reached = false;
                try self.add(.unreached, .of(.loop, i), 0, 0);
            }
        }
        if (loops_reached and all_coedges_in_loops) {
            if (vertices_in_no_edge > 0) try self.unreachedVertices(reached, edge_ends, null);
            return;
        }
        const coedge_seen = try self.allocator.alloc(bool, b.coedges.items.len);
        defer self.allocator.free(coedge_seen);
        @memset(coedge_seen, false);
        const edge_seen = try self.allocator.alloc(bool, b.edges.items.len);
        defer self.allocator.free(edge_seen);
        @memset(edge_seen, false);
        for (b.loops.items, reached.loops, 0..) |l, seen, i| {
            if (!live(types.Loop, l) or seen == 0 or l.first == .none) continue;
            // A loop that does not close is named above
            var it = traverse.Coedges.init(b, LoopIndex.of(i));
            while (it.next() catch null) |c| {
                coedge_seen[@backingInt(c)] = true;
                edge_seen[@backingInt(b.coedge(c).edge)] = true;
            }
        }
        for (b.coedges.items, coedge_seen, 0..) |c, seen, i| {
            if (live(types.Coedge, c) and !seen) try self.add(.unreached, .of(.coedge, i), 0, 0);
        }
        for (b.edges.items, edge_seen, 0..) |e, seen, i| {
            if (live(types.Edge, e) and !seen) try self.add(.unreached, .of(.edge, i), 0, 0);
        }
        try self.unreachedVertices(reached, edge_ends, edge_seen);
    }

    /// The live vertices neither a reached loop's lone vertex nor an end of a reached edge,
    /// named `unreached`: the reached edges are `edge_seen`'s, or every live one when null
    /// (their ends `edge_ends`).
    fn unreachedVertices(self: *Checker, reached: *const Reached, edge_ends: []const u8, edge_seen: ?[]const bool) Error!void {
        const b = self.body;
        const vertex_seen = try self.allocator.alloc(bool, b.vertices.items.len);
        defer self.allocator.free(vertex_seen);
        if (edge_seen) |marks| {
            @memset(vertex_seen, false);
            for (b.edges.items, marks) |e, seen| {
                if (!live(types.Edge, e) or !seen) continue;
                vertex_seen[@backingInt(e.start)] = true;
                vertex_seen[@backingInt(e.end)] = true;
            }
        } else for (vertex_seen, edge_ends) |*seen, used| {
            seen.* = used != 0;
        }
        for (b.loops.items, reached.loops) |l, seen| {
            if (live(types.Loop, l) and seen != 0 and l.vertex != .none) vertex_seen[@backingInt(l.vertex)] = true;
        }
        for (b.vertices.items, vertex_seen, 0..) |v, seen, i| {
            if (live(types.Vertex, v) and !seen) try self.add(.unreached, .of(.vertex, i), 0, 0);
        }
    }

    fn eulerPoincare(self: *Checker) Error!void {
        var shells: std.ArrayList(condition.Characteristic) = .empty;
        defer shells.deinit(self.allocator);
        condition.characteristics(self.allocator, self.body, &shells) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Corrupt => return,
        };
        // chi = 2(1 − G) for one shell
        for (shells.items) |c| {
            if (@mod(c.chi, 2) != 0 or c.chi > 2) try self.add(.euler_poincare, .of(.shell, @backingInt(c.shell)), @floatFromInt(c.chi), 2);
        }
    }

    fn liveVertex(self: *const Checker, i: VertexIndex) bool {
        return i != .none and @backingInt(i) < self.body.vertices.items.len and !self.body.vertex(i).tombstone;
    }
    fn liveEdge(self: *const Checker, i: EdgeIndex) bool {
        return i != .none and @backingInt(i) < self.body.edges.items.len and !self.body.edge(i).flags.tombstone;
    }
    fn liveCoedge(self: *const Checker, i: CoedgeIndex, none_ok: bool) bool {
        if (i == .none) return none_ok;
        return @backingInt(i) < self.body.coedges.items.len and !self.body.coedge(i).tombstone;
    }
    fn liveLoop(self: *const Checker, i: LoopIndex) bool {
        return i != .none and @backingInt(i) < self.body.loops.items.len and !self.body.loop(i).tombstone;
    }
    fn liveFace(self: *const Checker, i: FaceIndex) bool {
        return i != .none and @backingInt(i) < self.body.faces.items.len and !self.body.face(i).flags.tombstone;
    }
    fn liveShell(self: *const Checker, i: ShellIndex) bool {
        return i != .none and @backingInt(i) < self.body.shells.items.len and !self.body.shell(i).tombstone;
    }
    fn liveCurve(self: *const Checker, r: geometry.CurveRef) bool {
        const g = &self.body.geometry;
        const n: usize = switch (r.kind) {
            .line => g.lines.items.len,
            .circle => g.circles.items.len,
            .ellipse => g.ellipses.items.len,
            .nurbs => g.nurbs_curves.items.len,
        };
        return r.index < n;
    }
    fn liveSurface(self: *const Checker, r: geometry.SurfaceRef) bool {
        const g = &self.body.geometry;
        const n: usize = switch (r.kind) {
            .plane => g.planes.items.len,
            .cylinder => g.cylinders.items.len,
            .cone => g.cones.items.len,
            .sphere => g.spheres.items.len,
            .torus => g.tori.items.len,
            .extrusion => g.extrusions.items.len,
            .revolution => g.revolutions.items.len,
            .nurbs => g.nurbs_surfaces.items.len,
        };
        if (r.index >= n) return false;
        // And the curve it is swept from
        return switch (r.kind) {
            .extrusion => self.liveCurve(g.extrusions.items[r.index].curve),
            .revolution => self.liveCurve(g.revolutions.items[r.index].curve),
            .plane, .cylinder, .cone, .sphere, .torus, .nurbs => true,
        };
    }
    fn livePcurve(self: *const Checker, r: geometry.PCurveRef) bool {
        const g = &self.body.geometry;
        return r.isNone() or r.index < switch (r.kind) {
            .line2 => g.lines2.items.len,
            .circle2 => g.circles2.items.len,
            .nurbs2 => g.nurbs_pcurves.items.len,
        };
    }

    // --- orientation ---

    fn orientation(self: *Checker) Error!void {
        const b = self.body;
        // Every shell graded: what the edge rules below and the structural ones say in one
        // word, and the singular vertices no edge rule sees
        condition.ofBody(self.allocator, b, &self.report.shells) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Corrupt => return,
        };
        // In a closed shell every edge has two coedges (the manifold condition); on a sheet
        // boundary edges have one
        var shells = traverse.Shells.init(b);
        while (shells.next() catch return) |s| {
            if (b.shell(s).kind == .sheet) continue;
            var faces = traverse.Faces.init(b, s);
            while (faces.next() catch return) |f| {
                var loops = traverse.Loops.init(b, f);
                while (loops.next() catch return) |l| {
                    var it = traverse.Coedges.init(b, l);
                    while (it.next() catch return) |c| {
                        if (b.coedge(c).partner == .none and !b.edge(b.coedge(c).edge).flags.degenerate) try self.add(.open_edge_in_closed_shell, .of(.edge, @backingInt(b.coedge(c).edge)), 0, 0);
                    }
                }
            }
        }
    }

    // --- geometric ---

    fn geometric(self: *Checker) Error!void {
        const b = self.body;
        const tol = b.tol;
        try self.finite();
        try self.orthonormal();
        // The scale guard (architecture §12): the zone must stay above the spacing of the
        // coordinates, measured by the largest one of the vertices (the surfaces pass
        // through them) and the largest reach of the edges' circles and ellipses
        // (`Circle.coordinateReach`), whose points are computed at that size wherever their ends
        // lie (find lh)
        var magnitude: f64 = 0;
        for (b.vertices.items) |v| {
            if (v.tombstone) continue;
            for (b.geometry.point(v.point)) |x| magnitude = @max(magnitude, @abs(x));
        }
        for (b.edges.items) |e| {
            if (e.flags.tombstone) continue;
            switch (b.geometry.curve(e.curve)) {
                .circle => |c| magnitude = @max(magnitude, c.coordinateReach()),
                .ellipse => |el| magnitude = @max(magnitude, el.coordinateReach()),
                .line, .nurbs => {},
            }
        }
        if (diagnostics.pastScale(magnitude, tol)) try self.add(.too_large_for_tolerance, .{ .kind = .body }, magnitude, tol.zone / diagnostics.SCALE_GUARD);
        const extent = @max(extentOf(b), self.source);
        // The smooth vertices decide nothing: a circle's edge ending at one is as long as
        // its run between real vertices (`topology/smooth.zig`)
        var smooth_stack: [SMOOTH_STACK_BYTES]u8 = undefined;
        var smooth_memory = std.heap.BufferFirstAllocator.init(&smooth_stack, self.allocator);
        const smooth_allocator = smooth_memory.allocator();
        var smooth = try Smooth.init(smooth_allocator, b);
        defer smooth.deinit(smooth_allocator);
        // An edge farther off its face than its maker recorded (`Edge.off_face`) and the
        // rounding (`offUnrecorded`). Within the tolerance alone, a side taken for a cylinder with its rims half a
        // zone off it, or a line drawn beside its plane, passed, and the solid was open there:
        // valid to every rule, its volume wrong by the opening times how far out it lay (finds
        // sa, rb and oz, each found by accident). Named last, so a body with a fault of its own
        // is named for that
        const rounding = offUnrecorded(tol);
        var unrecorded: std.ArrayList(Finding) = .empty;
        defer unrecorded.deinit(self.allocator);
        for (b.edges.items, 0..) |e, i| {
            if (e.flags.tombstone) continue;
            const curve = b.geometry.curve(e.curve);
            // Vertex points on the curve's ends within the gaps and xsect
            const p0 = curve.eval(e.t0);
            const p1 = curve.eval(e.t1);
            const d0 = vec.distance(p0, b.point(e.start));
            const d1 = vec.distance(p1, b.point(e.end));
            const allowed0 = tol.xsect + e.gap + b.vertex(e.start).gap;
            const allowed1 = tol.xsect + e.gap + b.vertex(e.end).gap;
            if (!(d0 <= allowed0)) try self.add(.vertex_off_curve, .of(.edge, i), d0, allowed0);
            if (!(d1 <= allowed1)) try self.add(.vertex_off_curve, .of(.edge, i), d1, allowed1);
            // A degenerate edge is a point; a seam (D7) is no feature (`topology/smooth.zig`):
            // a sweep's seam is a copy of the profile's run, which its own rule measured;
            // any other edge is longer than the minimum feature, a verdict (D27): at it to
            // rounding `at_tolerance`, at the body's largest vertex's length or curve's
            // reach (`extent`), the size its vertices were computed at. By the plain
            // comparison, a ring from 1 to 3 turned 2e-5 had its inner arcs, the minimum
            // feature long, refused `edge_too_short` in place and turned (6.8e-18 under)
            // and passed 3e5 out, where its rounding made them longer, to be refused there
            // by another rule (find ky's review, 2026-12-22). At the size of the edge's
            // ends, a strip's short side at the origin, its far end cut from sides of size
            // 1.5, was read clearly short or at the limit to rounding by how a turn rounded
            // the cut, and the strip refused `edge_too_short` in one frame and
            // `at_tolerance` in another (find lb)
            if (e.flags.degenerate) {
                // No place of it is farther than half its length from one of its ends, which alone
                // say nothing of a whole circle: a cylinder with no ends, its rims so flagged, was
                // a sound solid
                const long = integrals.arcLength(curve, e.t0, e.t1) orelse std.math.inf(f64);
                const d = @max(vec.distance(p0, p1), long / 2);
                if (!(d <= tol.xsect)) try self.add(.degenerate_edge_not_point, .of(.edge, i), d, tol.xsect);
            } else if (!e.flags.seam) {
                const len = if (smooth.run(b, @intCast(i))) |piece_of| switch (piece_of) {
                    .open => |span| integrals.arcLength(curve, span.from, span.to),
                    // A whole circle or ellipse has no ends to be too near each other: it is as
                    // long as each half of it, the farthest along it two of its points lie,
                    // whatever pieces it is in, so by the half from its parameter's 0 and not
                    // from where its pieces start (D7). By its whole turn, a hole 1.2 zones
                    // across was long enough, which no other rule names
                    .whole => integrals.arcLength(curve, 0, std.math.pi),
                } else edgeLength(b, e);
                if (len) |long| switch (lengthVerdict(long, extent, tol)) {
                    .same => try self.add(.edge_too_short, .of(.edge, i), long, shortest(tol)),
                    .at_tolerance => |c| try self.tied(.of(.edge, i), EDGE_LENGTH, c),
                    .apart => {},
                } else try self.add(.limit_exceeded, .of(.edge, i), 0, 0);
            }
            // The seam flag says what the edge's faces do (`smooth_mod.isSeam`), smooth
            // across: every rule that leaves a seam out stands on it (finds mz and mg)
            if (e.flags.seam != smooth_mod.isSeam(b, &e) or (e.flags.seam and e.regularity == .c0)) try self.add(.seam_flag, .of(.edge, i), 0, 0);
            // The gaps are ordered: vertex ≥ edge
            for ([_]VertexIndex{ e.start, e.end }) |v| {
                if (b.vertex(v).gap < e.gap) try self.add(.gap_order, .of(.edge, i), e.gap, b.vertex(v).gap);
            }
            if (!(e.gap <= tol.zone)) try self.add(.gap_too_large, .of(.edge, i), e.gap, tol.zone);
            // The curve lies on both faces' surfaces, at samples
            const pair = traverse.coedgesOfEdge(b, EdgeIndex.of(i));
            for (pair) |c| {
                if (c == .none) continue;
                const f = b.loop(b.coedge(c).loop).face;
                const surface = b.geometry.surface(b.face(f).surface);
                // A point is projected to no more than one place of those its pcurve runs through:
                // passed by, a sphere or a cone with a pole's lost was sound, and its mass refused
                if (e.flags.degenerate and surface != .plane and b.coedge(c).pcurve.isNone()) try self.add(.pcurve_missing, .of(.coedge, @backingInt(c)), 0, 0);
                var sampled: f64 = 0;
                var k: usize = 0;
                while (k < EDGE_SAMPLES) : (k += 1) {
                    const t = edgeSample(e.t0, e.t1, k);
                    const p = curve.eval(t);
                    const uv = surface.project(p, tol.approx, geometry.PROJECT_STEPS);
                    const d = vec.distance(surface.eval(uv[0], uv[1]), p);
                    if (!(d <= tol.xsect + e.gap)) {
                        try self.add(.edge_off_surface, .of(.edge, i), d, tol.xsect + e.gap);
                        break;
                    }
                    sampled = @max(sampled, d);
                    // The stored pcurve lifts onto the edge
                    const pc = b.coedge(c).pcurve;
                    if (!pc.isNone()) {
                        const lifted = surface.eval(b.geometry.pcurve(pc).eval(t)[0], b.geometry.pcurve(pc).eval(t)[1]);
                        const dl = vec.distance(lifted, p);
                        if (!(dl <= tol.approx + e.gap)) {
                            try self.add(.pcurve_off_edge, .of(.coedge, @backingInt(c)), dl, tol.approx + e.gap);
                            break;
                        }
                    }
                } else if (offRecord(b, c, sampled, rounding)) |past| {
                    try unrecorded.append(self.allocator, .{ .code = .edge_off_surface, .entity = .of(.edge, i), .measured = past, .threshold = e.off_face + rounding });
                }
            }
        }
        for (b.vertices.items, 0..) |v, i| {
            if (v.tombstone) continue;
            if (!(v.gap <= tol.zone)) try self.add(.gap_too_large, .of(.vertex, i), v.gap, tol.zone);
        }
        // UV boxes inside the surface's domain, without wrap; past an end of it by no more than
        // twice what the zone is worth there, for an end at a seam lies up to the zone from it
        // (`Tolerance.atSeam`, the makers' one limit), which no rounding brings to twice
        for (b.faces.items, 0..) |f, i| {
            if (f.flags.tombstone) continue;
            const surface = b.geometry.surface(f.surface);
            const du = surface.domainU();
            const dv = surface.domainV();
            const box = f.uv_box;
            if (box.isEmpty()) continue;
            if (outsideDomain(surface, du, dv, box, tol)) {
                try self.add(.uv_box_outside_domain, .of(.face, i), box.max[0] - box.min[0], du.t1 - du.t0);
            }
            const slack = uvSlack(surface, .{ (box.min[0] + box.max[0]) / 2, (box.min[1] + box.max[1]) / 2 }, tol.zone);
            if ((du.periodic and box.max[0] - box.min[0] > du.span() + slack[0]) or (dv.periodic and box.max[1] - box.min[1] > dv.span() + slack[1])) {
                try self.add(.uv_box_wraps, .of(.face, i), 0, 0);
            }
        }
        try self.windings(extent);
        try self.verticesApart(&smooth, extent);
        try self.slivers(extent);
        try self.endsAtVertices();
        for (unrecorded.items) |f| try self.add(f.code, f.entity, f.measured, f.threshold);
    }

    /// Every edge's range ends at its vertices' feet on its curve (`vertex_off_curve`), but for
    /// the gaps recorded and the rounding (`canonical.largestBand`): a vertex may stand
    /// beside its curve, within the tolerance, but not on along it from where the edge stops.
    /// Within the tolerance alone, an arc cut the zone short of its vertex passed, and the
    /// faces swept from the arc and from the vertex were open there: a solid valid to every
    /// rule, its volume wrong by the opening times how far out it lay (find sa). Asked last,
    /// so a body with a fault of its own is named for that.
    ///
    /// The rounding is the largest wherever the tolerance lets a model lie, a 70th of the zone,
    /// not the one at the body's size, for a body does not say what its ends were rounded at.
    /// A curve's point is out by a few ulps of its own numbers, a line's origin and its way
    /// from it, which a body cut to a corner has left far behind (a hull 0.03 across on a line
    /// from 2.8 off, 5.9e-16 against 4.2e-16 at its size, the locus_solids smoke on 511d5000).
    /// And vertex and curve are each rounded where they are made and at every place they are
    /// moved to: about an axis named 1e6 along, or moved that far and back, a body of 0.01
    /// keeps an ulp of 1e6, 1e-10. Over bodies of every curve so built, moved and cut, the
    /// most was 5.1e-10, 1.4e6 out, against 1.4e-7 here at a zone of 1e-5. A miss is only
    /// carried, never multiplied: a map that stretches puts the ends at their vertices again,
    /// a spline's by its end control point where it has no point there
    /// (`transform`, `cover.splineEndsAtVertices`). The length rule above and the other bands here are read at the body's size,
    /// for what they compare was computed there; nothing tells where these ends were.
    fn endsAtVertices(self: *Checker) Error!void {
        const b = self.body;
        const rounding = canonical.largestBand(b.tol);
        for (b.edges.items, 0..) |e, i| {
            if (e.flags.tombstone or e.flags.degenerate) continue;
            const curve = b.geometry.curve(e.curve);
            for ([2]VertexIndex{ e.start, e.end }, [2]f64{ e.t0, e.t1 }) |v, t| {
                const tangent = vec.normalized(curve.d1(t)) orelse continue;
                const along = @abs(vec.dot(vec.sub(b.point(v), curve.eval(t)), tangent));
                const recorded = e.gap + b.vertex(v).gap + rounding;
                if (!(along <= recorded)) try self.add(.vertex_off_curve, .of(.edge, i), along, recorded);
            }
        }
    }

    /// No planar face a sliver (architecture §9.1's "face area > zone²", measured as SMLib
    /// and ACIS measure it, against the boundary): its area within the zone times half its
    /// perimeter is a strip narrower than the zone (a strip `w` wide has an area of about
    /// `w/2` times its perimeter), its sides as near each other as vertices this checker
    /// finds too close, or a face a couple of zones across. The area is its loops' about
    /// the outward normal (the surface's, by `same_sense`), holes taking theirs away, each
    /// from its first point, and the perimeter their length, an arc's share exact
    /// (`loopMeasure`): sampled, it went by how many edges an arc was cut into, and a lune
    /// 0.95 of the limit, its arc cut at its circle's seam in two of the eight
    /// quarter turns and mirrors, was made there and refused in the other six (batch E's
    /// probe, cs, 2026-11-22). A face of no area at all is a lamina or a spur mid-
    /// construction, as for the windings; curved faces are M5's (their boundary's polygon
    /// is not their area). A verdict (`sliverVerdict`): the zone wide to rounding, its width
    /// `at_tolerance`; `extent` the body's size.
    fn slivers(self: *Checker, extent: f64) Error!void {
        const b = self.body;
        for (b.faces.items, 0..) |face, i| {
            if (face.flags.tombstone or face.surface.kind != .plane) continue;
            const n = b.geometry.surface(face.surface).normal(0, 0);
            const outward = if (face.same_sense) n else vec.neg(n);
            var face_measure: LoopMeasure = .{ .area = 0, .perimeter = 0 };
            var loops = traverse.Loops.init(b, types.FaceIndex.of(i));
            while (loops.next() catch return) |l| {
                if (b.loop(l).first == .none) continue;
                const m = self.loopMeasure(l, outward);
                // Named by the windings, which measure every loop
                if (m.unmeasured) break;
                face_measure.area += m.area;
                face_measure.perimeter += m.perimeter;
                face_measure.size += m.size;
            } else {
                try self.sliver(types.FaceIndex.of(i), face_measure, extent);
            }
        }
    }

    /// Names face `f` where its loops measure a strip no wider than the zone.
    fn sliver(self: *Checker, f: FaceIndex, measure: LoopMeasure, extent: f64) Error!void {
        const b = self.body;
        if (measure.none()) return;
        switch (sliverVerdict(measure.width(), extent, b.tol)) {
            .same => try self.add(.sliver_face, .of(.face, @backingInt(f)), measure.area, measure.sliverLimit(b.tol.zone)),
            .at_tolerance => |c| try self.tied(.of(.face, @backingInt(f)), FACE_WIDTH, c),
            .apart => {},
        }
    }

    /// Loop `l`'s area about `outward` and its length (`measureLoop`).
    fn loopMeasure(self: *Checker, l: LoopIndex, outward: Vec3) LoopMeasure {
        return measureLoop(self.body, l, outward);
    }

    /// Every loop runs counter-clockwise in UV about its face's outward normal when it is
    /// the outer one, clockwise when a hole (what `same_sense` and the surface's own
    /// orientation make of "the face to the left"): on a plane by the loop's area as the
    /// sliver rule measures it, an arc's share exact; elsewhere by the polygon of its
    /// samples in UV. The samples' polygon of a planar loop went by how its arcs were cut:
    /// an arc of 180° in one edge lost far more area to its four chords than the arc
    /// beside it in two edges lost to its eight, and a C ring 0.3 wide between them read
    /// as wound backwards (`loop_winding`; the audit of 2026-11-22). And the loops of a closed shell are
    /// wound outward: the signed volume they enclose (`integrals.shellSense`, the one
    /// measure of it, which `markVoids` takes a shell's kind from) is positive for an
    /// outer shell, negative for a void. A loop or a shell whose way round the measure cannot say
    /// is named so (`limit_exceeded`), never passed.
    fn windings(self: *Checker, extent: f64) Error!void {
        const b = self.body;
        var uv = std.ArrayList(Vec2).empty;
        defer uv.deinit(self.allocator);
        var scratch = diagnostics.Diagnostics.init(self.allocator);
        defer scratch.deinit();
        var shells = traverse.Shells.init(b);
        while (shells.next() catch return) |s| {
            var faces = traverse.Faces.init(b, s);
            while (faces.next() catch return) |f| {
                const face = b.face(f);
                var loops = traverse.Loops.init(b, f);
                var outer = true;
                var unplaced = false;
                while (loops.next() catch return) |l| : (outer = false) {
                    if (b.loop(l).first == .none) continue;
                    // A planar loop by its area about the outward normal, an arc's share
                    // exact (`loopMeasure`, the sliver rule's measure): positive for the
                    // outer loop, negative for a hole. An outer loop whose area is within
                    // the sliver rule's limit of nothing, either way, is a strip narrower
                    // than the zone, and its sign no sense: its edges keep their sources'
                    // lines (D28), each within the tolerance of its vertices, and across a
                    // strip that narrow two of them can cross, the area going either way
                    // (the solids session on 6e619eb1, gs: a triangle 2.2e-5 across at its
                    // wide end, a side's line 1.3e-5 off the corner it leaves, crossing
                    // the next side 2.3e-5 on; -5.1e-11 against a limit of 1.1e-9). Its
                    // face is a sliver whichever way it runs, which `slivers` names: the
                    // face's area is at most its outer loop's, its holes taking theirs
                    // away (a hole wound backwards named here), and its perimeter at
                    // least the loop's. A hole within its limit, its sides lines and
                    // circles, is read by its corners too (`cornerMeasure`): where the two
                    // readings part in sign, or its corners measure nothing to rounding,
                    // and its corners' area is within their own limit, its way round is
                    // the lines' rounding and it is passed (corners may lie their gaps off
                    // their curves, which the zone does not bound; the solids session
                    // on 5b18f1fc, kv: a
                    // section's hole 1.2e-5 to 4.8e-5 on its sides, +4.4e-11 by its
                    // curves and -2.7e-10 by its corners, against a limit of 5.3e-10).
                    // Where both read it backwards it is wound backwards, a needle with
                    // long sides as well: a hole's limit is no size rule, and nothing
                    // names a sliver hole by its size yet (M5). A hole so passed counts
                    // in its face's area by its curves, off its corners' reading by the
                    // two areas together: a face within that of the sliver limit is named
                    // or passed by how the lines crossed. Within a limit by the sliver
                    // rule's own verdict: an outer loop at it to rounding is `slivers`' to
                    // name too, and a hole passed or wound backwards by a limit it is at to
                    // rounding is neither (D27)
                    if (face.surface.kind == .plane) {
                        const n = b.geometry.surface(face.surface).normal(0, 0);
                        const outward = if (face.same_sense) n else vec.neg(n);
                        const m = self.loopMeasure(l, outward);
                        if (m.unmeasured) {
                            try self.add(.limit_exceeded, .of(.loop, @backingInt(l)), 0, 0);
                            continue;
                        }
                        const narrow = sliverVerdict(@abs(m.width()), extent, b.tol);
                        if (narrow != .apart) {
                            if (outer) continue;
                            if (cornerMeasure(b, l, outward)) |corners| {
                                const parted = corners.none() or (corners.area > 0) != (m.area > 0);
                                if (parted) switch (canonical.both(narrow, sliverVerdict(@abs(corners.width()), extent, b.tol))) {
                                    .same => continue,
                                    .at_tolerance => |c| {
                                        if (!m.none() and m.area > 0) try self.tied(.of(.face, @backingInt(f)), FACE_WIDTH, c);
                                        continue;
                                    },
                                    .apart => {},
                                };
                            }
                        }
                        if (!m.none() and (m.area > 0) != outer) try self.add(.loop_winding, .of(.loop, @backingInt(l)), m.area, 0);
                        continue;
                    }
                    if (!try self.sampleLoop(l, &uv)) {
                        unplaced = true;
                        continue;
                    }
                    const m = shoelace(uv.items);
                    const want_ccw = outer == face.same_sense;
                    // A loop of no area (a spur, a lamina mid-construction) runs neither way
                    if (!m.none() and (m.area > 0) != want_ccw) try self.add(.loop_winding, .of(.loop, @backingInt(l)), m.area, 0);
                }
                // A loop with an edge whose turn only the measure finds: the face by that, its
                // area. Passed by, a cylinder's side turned inside out with a pcurve of it lost
                // was sound, and its area taken from the body's
                if (unplaced) {
                    const backwards = integrals.runsBackwards(b, s, f, &scratch) catch |err| switch (err) {
                        error.OutOfMemory => return error.OutOfMemory,
                        else => false,
                    };
                    if (backwards) try self.add(.loop_winding, .of(.loop, @backingInt(face.first_loop)), 0, 0);
                }
            }
            // A body the structural rules found broken measures nothing
            if (b.shell(s).kind == .sheet) continue;
            const sense = integrals.shellSense(b, s, .{}, &scratch) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return,
            };
            switch (sense) {
                .outward => |enclosed| if (b.shell(s).kind == .void) try self.insideOut(s, enclosed),
                .inward => |enclosed| if (b.shell(s).kind == .outer) try self.insideOut(s, enclosed),
                // Faces that enclose nothing, or no more than their coordinates' rounding all over
                // them: a solid thinner than any can be. A shell of no area either is one
                // mid-construction (a vertex, spurs), not yet a solid's
                .none => |area| if (area > 0) try self.add(.below_feature_size, .of(.shell, @backingInt(s)), 0, shortest(b.tol)),
                // Which way round is not known, so that it is right is not either
                .unmeasured => |f| try self.add(f.code, f.entity, f.measured, f.threshold),
            }
        }
    }

    /// Shell `s` encloses a volume of the wrong sign. One no larger than its faces' own places within
    /// the zone make it says nothing of how they are wound: a tetrahedron under two zones high,
    /// its four faces on one plane or two, was wound inward for one in a hundred, by which planes
    /// they took, which the frame decides (find on); it is a solid thinner than any can be.
    fn insideOut(self: *Checker, s: ShellIndex, enclosed: integrals.Enclosed) Error!void {
        const of: EntityRef = .of(.shell, @backingInt(s));
        if (enclosed.withinFaces(self.body.tol.zone)) return self.add(.below_feature_size, of, 0, shortest(self.body.tol));
        try self.add(.shell_inside_out, of, enclosed.volume, 0);
    }

    /// Whether loop `l` holds the point `p` of its face's UV: by its crossings where it is lines
    /// and arcs on a plane (`planarLoopHolds`), else by how far it turns about it
    /// (`winding.about`). Null where `p` is on it to rounding. By the polygon of four samples a
    /// coedge, a hole beside an ellipse's rim was outside its outer loop, a sound face
    /// (`hole_outside_outer`; find qi, 2026-12-30).
    fn loopHolds(self: *Checker, l: LoopIndex, p: Vec2) ?bool {
        if (self.planarLoopHolds(l, p)) |holds| return holds;
        const turn = winding.about(self.body, l, p) catch return null;
        return @abs(turn orelse return null) > std.math.pi;
    }

    /// Whether loop `l` holds loop `other`, which starts at `first`: by that point, or by the next of
    /// its corners where that one is on `l` to rounding. By the first alone, a hole outside an
    /// ellipse's rim but for that corner was not named (find st, 2026-12-31). Null where all are.
    fn holdsLoop(self: *Checker, l: LoopIndex, other: LoopIndex, first: Vec2) ?bool {
        if (self.loopHolds(l, first)) |holds| return holds;
        var it = traverse.Coedges.init(self.body, other);
        while (it.next() catch return null) |c| if (self.loopHolds(l, winding.startOf(self.body, c))) |holds| return holds;
        return null;
    }

    /// Whether loop `l`'s place in its face's UV is known: a coedge on a periodic surface without
    /// a pcurve may be a turn along.
    fn inPlace(self: *Checker, l: LoopIndex) bool {
        const b = self.body;
        const surface = b.geometry.surface(b.face(b.loop(l).face).surface);
        if (!surface.domainU().periodic and !surface.domainV().periodic) return true;
        var it = traverse.Coedges.init(b, l);
        while (it.next() catch return false) |c| if (b.coedge(c).pcurve.isNone()) return false;
        return true;
    }

    /// Whether loop `l`, of a planar face, holds the point `p` of the face's UV: the parity
    /// of the crossings of the ray from `p` to +x with its edges, exact
    /// (`math/ray_crossing.zig`), each edge from its coedge's start vertex to its end, an
    /// arc about its circle's centre. Null for a loop on any other surface or with an edge
    /// that is neither a line nor a circle's arc (`loopHolds` answers those).
    /// The polygon of four samples a coedge answered for every loop once: a half circle is
    /// half an octagon, 0.924 of the radius between its samples, and a round hole 0.3
    /// inside a disc's rim there was outside its outer loop (`hole_outside_outer`; the
    /// audit of 2026-11-22).
    fn planarLoopHolds(self: *Checker, l: LoopIndex, p: Vec2) ?bool {
        const b = self.body;
        const face = b.face(b.loop(l).face);
        if (face.surface.kind != .plane) return null;
        const plane = b.geometry.planes.items[face.surface.index];
        const up = plane.frame.turn();
        var inside = false;
        var it = traverse.Coedges.init(b, l);
        while (it.next() catch return null) |c| {
            const coedge = b.coedge(c);
            const from = plane.project(b.point(b.coedgeStart(c)));
            const to = plane.project(b.point(b.coedgeEnd(c)));
            const crosses = switch (b.geometry.curve(b.edge(coedge.edge).curve)) {
                .line => ray_crossing.line(from, to, p),
                // Counter-clockwise in UV when its circle turns the plane's way and the
                // coedge runs the circle's way, or neither
                .circle => |circle| ray_crossing.arc(from, to, plane.project(circle.c), circle.r, circle.ccwAbout(up, coedge.same_sense), p),
                .ellipse, .nurbs => return null,
            };
            if (crosses) inside = !inside;
        }
        return inside;
    }

    /// A box in UV holding every point `loopHolds` may find inside loop `l`, null where its walk
    /// fails: every vertex, and each arc's whole circle (its centre and radius as the count of
    /// crossings reads them, the box rounded outward), an ellipse's likewise, a spline's control
    /// points, a pcurve's own bounds. Outside the box the count's ray crosses the loop an even
    /// number of times (above or below it none, east of it none, west of it each crossing of the
    /// closed loop at that height, by the same half-open rule), and the loop turns about nothing.
    /// The face's own box where a side on a curved face has no pcurve.
    fn loopBox(self: *Checker, l: LoopIndex) ?geometry.Box2 {
        const b = self.body;
        const face = b.face(b.loop(l).face);
        var box = geometry.Box2.empty;
        var it = traverse.Coedges.init(b, l);
        while (it.next() catch return null) |c| {
            const coedge = b.coedge(c);
            const e = b.edge(coedge.edge);
            if (!coedge.pcurve.isNone()) {
                const bounds = b.geometry.pcurve(coedge.pcurve).bounds(e.t0, e.t1);
                growRounded(&box, bounds.min, 0);
                growRounded(&box, bounds.max, 0);
                continue;
            }
            if (face.surface.kind != .plane) {
                box.grow(face.uv_box.min);
                box.grow(face.uv_box.max);
                continue;
            }
            const plane = b.geometry.planes.items[face.surface.index];
            box.grow(plane.project(b.point(b.coedgeStart(c))));
            box.grow(plane.project(b.point(b.coedgeEnd(c))));
            switch (b.geometry.curve(e.curve)) {
                .line => {},
                .circle => |circle| growRounded(&box, plane.project(circle.c), circle.r),
                .ellipse => |ellipse| growRounded(&box, plane.project(ellipse.c), @max(ellipse.a, ellipse.b)),
                .nurbs => |free| for (free.points) |q| growRounded(&box, plane.project(vec.project4(q)), 0),
            }
        }
        return box;
    }

    /// A curved face's loop as a polygon in its UV, `LOOP_SAMPLES` points per coedge (by the
    /// pcurve, else by projection): the loop itself where its pcurves are lines, which is all
    /// any operation makes until M5; a free-form one's area is the samples' only. False when a
    /// coedge on a periodic surface has no pcurve: its UV would jump at the seam, so the polygon
    /// is not trusted, and the face's area is asked (`integrals.runsBackwards`).
    fn sampleLoop(self: *Checker, l: LoopIndex, uv: *std.ArrayList(Vec2)) Error!bool {
        const b = self.body;
        const tol = b.tol;
        const face = b.face(b.loop(l).face);
        const surface = b.geometry.surface(face.surface);
        const periodic = surface.domainU().periodic or surface.domainV().periodic;
        uv.clearRetainingCapacity();
        var trusted = true;
        var it = traverse.Coedges.init(b, l);
        while (it.next() catch return false) |c| {
            const coedge = b.coedge(c);
            const e = b.edge(coedge.edge);
            const curve = b.geometry.curve(e.curve);
            var k: usize = 0;
            while (k < LOOP_SAMPLES) : (k += 1) {
                const t = sampleAt(e, coedge.same_sense, k);
                if (!coedge.pcurve.isNone()) {
                    try uv.append(self.allocator, b.geometry.pcurve(coedge.pcurve).eval(t));
                } else if (periodic) {
                    trusted = false;
                } else {
                    try uv.append(self.allocator, surface.project(curve.eval(t), tol.approx, geometry.PROJECT_STEPS));
                }
            }
        }
        return trusted;
    }

    /// The first half of OpenGeometry's pcurve rules (research/opengeometry.md §6): every
    /// coedge's pcurve, at `PCURVE_SAMPLES` parameters from the edge's start to its end, lies
    /// in its face's UV box within the zone over the surface's metric there; and consecutive
    /// coedges of a loop join in UV within that slack. A period apart is no joint: the surface is one
    /// place there, and the face, measured and meshed over its loops in UV, is not. Counted as one, a
    /// tenth of a cylinder's seam drawn at the surface's other end of its turn passed, the volume
    /// measured half; no maker draws a face so, for its loops close in UV (D7).
    /// Where the face is a point (a pole, an apex) that metric is none and the lift says
    /// nothing of where a pcurve runs, by which the face is measured and meshed all the same:
    /// there the slack is the zone where the face is widest (`slackAt`): a sphere's pole a turn along measured half its volume with no finding, and
    /// with its degenerate edges left out none (find nq). A degenerate edge, and a joint
    /// with one, is such a point by its flag, however far off it the metric is read. A coedge without a pcurve takes no
    /// part, its place being its curve's projection (a degenerate edge's has one, `pcurve_missing`). A level-1 rule, which every solid
    /// an operation makes is held to: a face is measured and meshed over its box and its
    /// pcurves, and one whose pcurves ran a turn past its box was made and measured wrong,
    /// every other rule of the level holding (find nd: a leaning disc of 4.18879 for 3.14159).
    fn pcurvesInBoxes(self: *Checker) Error!void {
        const b = self.body;
        const tol = b.tol;
        for (b.faces.items, 0..) |face, fi| {
            if (face.flags.tombstone) continue;
            const surface = b.geometry.surface(face.surface);
            var loops = traverse.Loops.init(b, FaceIndex.of(fi));
            while (loops.next() catch return) |l| {
                var previous_end: ?Vec2 = null;
                // The loop's first coedge, whose pcurve the last one's joins, where it has one
                var first: ?struct { coedge: CoedgeIndex, uv: Vec2 } = null;
                const start_of_loop = b.loop(l).first;
                var it = traverse.Coedges.init(b, l);
                while (it.next() catch return) |c| {
                    const coedge = b.coedge(c);
                    if (coedge.pcurve.isNone()) {
                        previous_end = null;
                        continue;
                    }
                    const e = b.edge(coedge.edge);
                    const pc = b.geometry.pcurve(coedge.pcurve);
                    const from = if (coedge.same_sense) e.t0 else e.t1;
                    const to = if (coedge.same_sense) e.t1 else e.t0;
                    const start_uv = pc.eval(from);
                    const end_uv = pc.eval(to);
                    for (0..PCURVE_SAMPLES) |k| {
                        const uv = if (k == 0) start_uv else if (k == PCURVE_SAMPLES - 1) end_uv else pc.eval(pcurveSample(from, to, k));
                        // The metric is asked only of a point outside
                        if (face.uv_box.contains(uv)) continue;
                        const out = outsideBox(face.uv_box, uv, slackAt(surface, face.uv_box, uv, tol.zone, e.flags.degenerate));
                        if (!(out <= 1)) {
                            try self.add(.pcurve_outside_box, .of(.coedge, @backingInt(c)), out * tol.zone, tol.zone);
                            break;
                        }
                    }
                    if (previous_end) |prev| try self.joined(surface, face.uv_box, prev, start_uv, c);
                    if (c == start_of_loop) first = .{ .coedge = c, .uv = start_uv };
                    previous_end = end_uv;
                }
                // Round the loop: the last pcurve's end to the first's start
                if (previous_end) |prev| if (first) |f| try self.joined(surface, face.uv_box, prev, f.uv, f.coedge);
            }
        }
    }

    /// Whether coedge `c`'s pcurve starts, at `start`, where the one before it ends, at `end`,
    /// on a face over `box`: at a point of the surface where either is degenerate.
    fn joined(self: *Checker, surface: anytype, box: geometry.Box2, end: Vec2, start: Vec2, c: CoedgeIndex) Error!void {
        if (end[0] == start[0] and end[1] == start[1]) return;
        const b = self.body;
        const pole = b.edge(b.coedge(c).edge).flags.degenerate or b.edge(b.coedge(b.coedge(c).prev).edge).flags.degenerate;
        const gap = uvGap(end, start, slackAt(surface, box, start, b.tol.zone, pole));
        if (!(gap <= 1)) try self.add(.pcurves_disjoint, .of(.coedge, @backingInt(c)), gap * b.tol.zone, b.tol.zone);
    }

    /// The other half: every coedge's pcurve lifts onto its edge's curve within `approx`
    /// (plus the edge's gap) at the same parameters, the ends among them, where level 1 asks
    /// it between them (`EDGE_SAMPLES`).
    fn pcurvesOnEdges(self: *Checker) Error!void {
        const b = self.body;
        for (b.coedges.items, 0..) |coedge, i| {
            if (coedge.tombstone or coedge.pcurve.isNone()) continue;
            const surface = b.geometry.surface(b.face(b.loop(coedge.loop).face).surface);
            const e = b.edge(coedge.edge);
            const curve = b.geometry.curve(e.curve);
            const pc = b.geometry.pcurve(coedge.pcurve);
            const allowed = b.tol.approx + e.gap;
            for (0..PCURVE_SAMPLES) |k| {
                const t = pcurveSample(e.t0, e.t1, k);
                const uv = pc.eval(t);
                const d = vec.distance(surface.eval(uv[0], uv[1]), curve.eval(t));
                if (d <= allowed) continue;
                try self.add(.pcurve_off_edge, .of(.coedge, i), d, allowed);
                break;
            }
        }
    }

    /// Every number a live entity uses finite (`not_finite`): its point and gap, its range
    /// and curve, its surface. The rules after it compare with limits, and a NaN fails no
    /// comparison: a body of them would pass every rule (the research review, 2026-11-14).
    fn finite(self: *Checker) Error!void {
        const b = self.body;
        for (b.vertices.items, 0..) |v, i| {
            if (v.tombstone) continue;
            if (!allFinite(.{ b.geometry.point(v.point), v.gap, v.computed_at })) try self.add(.not_finite, .of(.vertex, i), 0, 0);
            // A size: a vertex computed among smaller numbers than none widens no band
            if (v.computed_at < 0) try self.add(.not_positive, .of(.vertex, i), v.computed_at, 0);
        }
        for (b.edges.items, 0..) |e, i| {
            if (e.flags.tombstone) continue;
            if (!allFinite(.{ e.t0, e.t1, e.gap, e.off_face, b.geometry.curve(e.curve) })) try self.add(.not_finite, .of(.edge, i), 0, 0);
        }
        for (b.faces.items, 0..) |f, i| {
            if (f.flags.tombstone) continue;
            if (!allFinite(b.geometry.surface(f.surface))) try self.add(.not_finite, .of(.face, i), 0, 0);
        }
    }

    /// Every live edge's curve and face's surface on axes orthonormal to rounding
    /// (`not_orthonormal`, `geometry.orthonormal`, the rule the reader holds a record to):
    /// a plane whose normal is zero puts every point on it, and a box of six passed every
    /// rule and measured a volume of 0 (the audit of 2026-12-06, G3).
    fn orthonormal(self: *Checker) Error!void {
        const b = self.body;
        const limit = geometry.ORTHONORMAL_ULPS * std.math.floatEps(f64);
        for (b.edges.items, 0..) |e, i| {
            if (e.flags.tombstone) continue;
            const skew = b.geometry.curve(e.curve).skew();
            if (!geometry.orthonormal(skew)) try self.add(.not_orthonormal, .of(.edge, i), skew, limit);
        }
        for (b.faces.items, 0..) |f, i| {
            if (f.flags.tombstone) continue;
            const skew = b.geometry.surface(f.surface).skew();
            if (!geometry.orthonormal(skew)) try self.add(.not_orthonormal, .of(.face, i), skew, limit);
        }
    }

    /// No two vertices within the zone of each other, at it to rounding `at_tolerance` (D27),
    /// the rounding at the body's size `extent` (`extentOf`), as the rules beside it read an
    /// edge's length and a face's width. By the plain comparison a gap squashed to the zone
    /// 1e5 from the origin was made in 2 turns of 8 and refused in the others (find ri).
    /// Sorted along x, each against the
    /// ones that follow within the zone, those a grid finds within the zone of it (in the
    /// order along x: the same findings in the same order as a sweep over every one
    /// following within the zone along x, which asked `k²` pairs of a column of `k`
    /// vertices, `n^1.5` on a grid of holes; the complexity guards, 2026-12-07). Nothing is asked of
    /// a body whose coordinates the grid cannot place: not finite, or so far past the scale guard
    /// that it was named for it, its vertices no nearer than their rounding anyway.
    fn verticesApart(self: *Checker, smooth: *const Smooth, extent: f64) Error!void {
        const b = self.body;
        const reach = b.tol.zone + canonical.Comparison.distance(0, b.tol.zone, extent).band;
        var order = std.ArrayList(u32).empty;
        defer order.deinit(self.allocator);
        // A smooth vertex, or one where seams alone meet, is no feature
        // (`topology/smooth.zig`): asked of no other
        for (b.vertices.items, 0..) |v, i| {
            if (v.tombstone or smooth.decidesNothing(VertexIndex.of(i))) continue;
            try order.append(self.allocator, @intCast(i));
        }
        const Ctx = struct {
            body: *const Body,
            fn lessThan(ctx: @This(), i: u32, j: u32) bool {
                return ctx.body.point(VertexIndex.of(i))[0] < ctx.body.point(VertexIndex.of(j))[0];
            }
        };
        std.mem.sort(u32, order.items, Ctx{ .body = b }, Ctx.lessThan);
        // The grid's items are the vertices in that order
        var cells = grid.Grid.init(2 * reach);
        defer cells.deinit(self.allocator);
        for (order.items, 0..) |i, k| {
            cells.insert(self.allocator, @intCast(k), b.point(VertexIndex.of(i))) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.OutOfRange => return,
            };
        }
        const Near = struct {
            allocator: std.mem.Allocator,
            after: u32,
            out: std.ArrayList(u32) = .empty,
            failed: bool = false,
            fn visit(n: *@This(), k: u32) bool {
                if (k <= n.after) return true;
                n.out.append(n.allocator, k) catch {
                    n.failed = true;
                    return false;
                };
                return true;
            }
        };
        var near: Near = .{ .allocator = self.allocator, .after = 0 };
        defer near.out.deinit(self.allocator);
        for (order.items, 0..) |i, k| {
            const p = b.point(VertexIndex.of(i));
            // The query, and each vertex it finds
            work.add(.check_pairs, 1);
            near.after = @intCast(k);
            near.out.clearRetainingCapacity();
            cells.query(p, reach, &near, Near.visit) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                // Placed, a point's neighbours' cells are too
                error.OutOfRange => unreachable,
            };
            if (near.failed) return error.OutOfMemory;
            std.mem.sort(u32, near.out.items, {}, std.sort.asc(u32));
            for (near.out.items) |m| {
                work.add(.check_pairs, 1);
                const j = order.items[m];
                const q = b.point(VertexIndex.of(j));
                if (q[0] - p[0] > reach) break;
                try self.apart(p, q, j, extent);
            }
        }
    }

    /// Vertex `j` at `q` against one before it at `p` (`verticesApart`).
    fn apart(self: *Checker, p: Vec3, q: Vec3, j: u32, extent: f64) Error!void {
        const d = vec.distance(p, q);
        switch (canonical.verdict(&.{canonical.Comparison.distance(d, self.body.tol.zone, extent)})) {
            .same => try self.add(.vertices_too_close, .of(.vertex, j), d, self.body.tol.zone),
            .at_tolerance => |c| try self.tied(.of(.vertex, j), VERTEX_DISTANCE, c),
            .apart => {},
        }
    }

    // --- global (level 2) ---

    /// What needs the whole face or shell: a hole loop lies inside its face's outer loop
    /// and in no other hole (by a point of it against the loops' own curves, `loopHolds`);
    /// every pcurve lies on its edge (`pcurvesOnEdges`); and, as warnings, topology that a
    /// simplification could remove: an edge whose two faces are one face, or lie on one surface the same
    /// way (never across a seam, which D7 keeps). The rules that need an intersector
    /// (faces of a shell meeting only along shared edges, voids inside the outer shell)
    /// wait for it.
    fn global(self: *Checker) Error!void {
        const b = self.body;
        try self.pcurvesOnEdges();
        // A solid touching itself at a point: valid topology, worth a word (a sheet's
        // regions touching at a corner are its own business)
        for (self.report.shells.items) |sg| {
            if (b.shell(sg.shell).kind == .sheet) continue;
            if (sg.grade.first_singular) |v| try self.warn(.singular_vertex, .of(.vertex, v));
        }
        var holes: Holes = .{};
        defer holes.deinit(self.allocator);
        for (b.faces.items, 0..) |face, fi| {
            if (face.flags.tombstone) continue;
            if (face.first_loop == .none or b.loop(face.first_loop).next_in_face == .none) continue;
            if (!self.inPlace(face.first_loop)) continue;
            holes.clear(self.allocator);
            var loops = traverse.Loops.init(b, types.FaceIndex.of(fi));
            _ = loops.next() catch return;
            // The face's holes, in order: their first points and boxes (a walk
            // that fails ends them, and the rule once they are asked)
            var walked = true;
            while (loops.next() catch failed: {
                walked = false;
                break :failed null;
            }) |l| {
                const first = b.loop(l).first;
                if (first == .none or !self.inPlace(l)) continue;
                try holes.add(self.allocator, l, winding.startOf(b, first), self.loopBox(l) orelse continue);
            }
            try holes.index(self.allocator);
            for (holes.loops.items, holes.points.items, holes.boxes.items, 0..) |l, first, box, i| {
                if (self.holdsLoop(face.first_loop, l, first) == false) try self.add(.hole_outside_outer, .of(.loop, @backingInt(l)), 0, 0);
                // Against each hole before it that may hold its first point or whose first
                // point it may hold, in order (any other holds neither: its box does not)
                work.add(.check_pairs, 1);
                try holes.before(self.allocator, i, first, box);
                for (holes.near.items) |j| {
                    work.add(.check_pairs, 1);
                    const in_other = self.holdsLoop(holes.loops.items[j], l, first) orelse false;
                    const holds_other = self.holdsLoop(l, holes.loops.items[j], holes.points.items[j]) orelse false;
                    if (in_other or holds_other) try self.add(.hole_outside_outer, .of(.loop, @backingInt(l)), 0, 0);
                }
            }
            if (!walked) return;
        }
        for (b.edges.items, 0..) |e, i| {
            if (e.flags.tombstone or e.flags.seam or e.flags.degenerate or e.coedge == .none) continue;
            const partner = b.coedge(e.coedge).partner;
            if (partner == .none) continue;
            const fa = b.face(b.loop(b.coedge(e.coedge).loop).face);
            const fb = b.face(b.loop(b.coedge(partner).loop).face);
            const one_face = b.loop(b.coedge(e.coedge).loop).face == b.loop(b.coedge(partner).loop).face;
            if (one_face or (fa.surface == fb.surface and fa.same_sense == fb.same_sense)) try self.warn(.redundant_topology, .of(.edge, i));
        }
    }
};

/// The parameter of a loop's `k`-th sample along a coedge of `e`, of the `LOOP_SAMPLES`
/// from its start: the edge's own samples, `t0` and each `LOOP_SAMPLES`-th of its range
/// on, taken from its end down for a coedge against the edge. So an edge's two coedges
/// walk one polygon, point for point (D28: the edge's record, as `integrals.planarFace`
/// takes each edge's integral over its own range and the coedge's sense), and a spur or a
/// slit, a loop running an edge there and back, bounds no area but its sum's rounding.
/// Each coedge stepping through the range from its own start, a slit 2e-3 long where two
/// solids of a union touch along a line, 3.7e5 out, ran through points apart by the
/// rounding there both ways, and read as a hole of 7e-15 wound backwards: the boolean
/// failed on its own result (find fr, 2026-11-29).
fn sampleAt(e: *const types.Edge, same_sense: bool, k: usize) f64 {
    const j = if (same_sense) k else LOOP_SAMPLES - k;
    if (j == LOOP_SAMPLES) return e.t1;
    return e.t0 + (e.t1 - e.t0) * @as(f64, @floatFromInt(j)) / LOOP_SAMPLES;
}

/// How far a pcurve may lie from its place in each direction of UV (`pcurvesInBoxes`): the
/// parameter `distance` is worth at `uv` on a face of `surface` over `box` (`uvSlack`). Where that
/// is the box's whole width the face is a point there, every parameter one place, and its
/// neighbours tell which it is: the parameter `distance` is worth where the face is widest, in
/// closed form (`Surface.widest`), or on a surface without one over `PCURVE_SAMPLES` places across
/// the box. Not the parametric tolerance, taken as radians: 1e-5 on a radius of 1000 is 1000 zones.
///
/// On a degenerate edge (`pole`) the face is a point in `u`, the angle about its axis,
/// whatever the metric says: its vertex is on the axis within the zone and so up to the
/// zone off the surface's own pole, and there the box's width is worth up to its angle in
/// zones. Read by the metric alone a lens's pole 1/π of the zone off the axis or more was
/// no point of a face half a turn wide, and its pcurve, held to a whole radian there,
/// passed 0.95 along, the volume 5.5 % off (find nw).
fn slackAt(surface: Surface, box: geometry.Box2, uv: Vec2, distance: f64, pole: bool) Vec2 {
    var slack = uvSlack(surface, uv, distance);
    if (box.isEmpty()) return slack;
    for (0..2) |k| {
        if (!(slack[k] >= box.max[k] - box.min[k]) and !(pole and k == 0)) continue;
        if (k == 0) if (surface.widest(box.min[1], box.max[1])) |radius| {
            slack[0] = @min(slack[0], distance / radius);
            continue;
        };
        var place: Vec2 = undefined;
        place[k] = (box.min[k] + box.max[k]) / 2;
        for (0..PCURVE_SAMPLES) |j| {
            place[1 - k] = pcurveSample(box.min[1 - k], box.max[1 - k], j);
            slack[k] = @min(slack[k], uvSlack(surface, place, distance)[k]);
        }
    }
    return slack;
}

/// The parameter a move of `distance` is worth in each direction of `surface` at `uv`:
/// the distance over the surface's metric there (the derivative's length); unbounded
/// where the metric vanishes (at a pole any `u` is the same point).
fn uvSlack(surface: anytype, uv: Vec2, distance: f64) Vec2 {
    const s = surface.sample(uv[0], uv[1]);
    const du = vec.length(s.du);
    const dv = vec.length(s.dv);
    return .{ if (du > 0) distance / du else std.math.inf(f64), if (dv > 0) distance / dv else std.math.inf(f64) };
}

/// Whether `box` passes `surface`'s domain, `du` by `dv`, at an end of either by more than
/// twice what an end at a seam lies from it (`Tolerance.atSeam`), the surface's metric read
/// at that end and half way across the box.
fn outsideDomain(surface: anytype, du: geometry.Domain, dv: geometry.Domain, box: geometry.Box2, tol: Tolerance) bool {
    for ([2]geometry.Domain{ du, dv }, 0..) |domain, k| {
        for ([2]f64{ box.min[k], box.max[k] }, [2]f64{ domain.t0, domain.t1 }, [2]f64{ -1, 1 }) |at, end, way| {
            const past = way * (at - end);
            if (!(past > 0)) continue;
            var place: Vec2 = .{ (box.min[0] + box.max[0]) / 2, (box.min[1] + box.max[1]) / 2 };
            place[k] = end;
            if (past > 2 * uvSlack(surface, place, tol.zone)[k]) return true;
        }
    }
    return false;
}

/// Parameter `k` of the `PCURVE_SAMPLES` from `from` to `to`.
fn pcurveSample(from: f64, to: f64, k: usize) f64 {
    return from + (to - from) * @as(f64, @floatFromInt(k)) / (PCURVE_SAMPLES - 1);
}

/// How far `uv` lies outside `box`, as a share of `slack` in the worse direction (at
/// most 1 inside).
fn outsideBox(box: geometry.Box2, uv: Vec2, slack: Vec2) f64 {
    var worst: f64 = 0;
    for (0..2) |k| {
        const out = @max(box.min[k] - uv[k], uv[k] - box.max[k]);
        if (out > 0) worst = @max(worst, out / slack[k]);
    }
    return worst;
}

/// The gap between two UV points as a share of `slack` in the worse direction.
fn uvGap(a: Vec2, b: Vec2, slack: Vec2) f64 {
    return @max(@abs(a[0] - b[0]) / slack[0], @abs(a[1] - b[1]) / slack[1]);
}

/// The signed area of a polygon in UV, positive counter-clockwise, and its products' size
/// (`math/area.zig`: summed about its first point, as a plane's frame may be far from the
/// face; about UV's origin, a sliver 1e7 out summed to an area of 0).
fn shoelace(points: []const Vec2) LoopMeasure {
    const area = signed_area.ofRing(points);
    return .{ .area = area.value, .perimeter = 0, .size = area.size };
}

/// Grows `box` by the square of half-width `r` about `p`, each side rounded outward by an ulp of
/// the numbers it is made from.
fn growRounded(box: *geometry.Box2, p: Vec2, r: f64) void {
    for (0..2) |k| {
        const ulp = std.math.floatEps(f64) * (@abs(p[k]) + r);
        box.min[k] = @min(box.min[k], p[k] - r - ulp);
        box.max[k] = @max(box.max[k], p[k] + r + ulp);
    }
}

/// A face's holes for the hole rule (`Checker.global`): each's loop, first
/// point and box, and two trees, over the boxes and over the first points, to find the
/// holes a hole is asked against. Every hole against every other was quadratic in a face's
/// holes (the complexity guards, 2026-12-07: a plate of 64 holes asked 9.3 times its 16's).
const Holes = struct {
    loops: std.ArrayList(LoopIndex) = .empty,
    points: std.ArrayList(Vec2) = .empty,
    boxes: std.ArrayList(geometry.Box2) = .empty,
    box_tree: bvh.Bvh = .{},
    point_tree: bvh.Bvh = .{},
    /// The holes `before` found, in order.
    near: std.ArrayList(u32) = .empty,

    fn deinit(self: *Holes, allocator: std.mem.Allocator) void {
        self.clear(allocator);
        self.loops.deinit(allocator);
        self.points.deinit(allocator);
        self.boxes.deinit(allocator);
        self.near.deinit(allocator);
    }

    fn clear(self: *Holes, allocator: std.mem.Allocator) void {
        self.loops.clearRetainingCapacity();
        self.points.clearRetainingCapacity();
        self.boxes.clearRetainingCapacity();
        self.box_tree.deinit(allocator);
        self.point_tree.deinit(allocator);
        self.box_tree = .{};
        self.point_tree = .{};
    }

    fn add(self: *Holes, allocator: std.mem.Allocator, l: LoopIndex, first: Vec2, box: geometry.Box2) Error!void {
        try self.loops.ensureUnusedCapacity(allocator, 1);
        try self.points.ensureUnusedCapacity(allocator, 1);
        try self.boxes.ensureUnusedCapacity(allocator, 1);
        self.loops.appendAssumeCapacity(l);
        self.points.appendAssumeCapacity(first);
        self.boxes.appendAssumeCapacity(box);
    }

    /// The two trees, once every hole is added.
    fn index(self: *Holes, allocator: std.mem.Allocator) Error!void {
        const boxes = try allocator.alloc(geometry.Box3, self.boxes.items.len);
        defer allocator.free(boxes);
        for (self.boxes.items, boxes) |box, *out| out.* = .{ .min = .{ box.min[0], box.min[1], 0 }, .max = .{ box.max[0], box.max[1], 0 } };
        self.box_tree = try bvh.Bvh.build(allocator, boxes);
        for (self.points.items, boxes) |p, *out| out.* = geometry.Box3.ofPoint(.{ p[0], p[1], 0 });
        self.point_tree = try bvh.Bvh.build(allocator, boxes);
    }

    /// The holes before hole `i` (first point `first`, box `box`) whose box holds `first`
    /// or whose first point `box` holds, in `near`, in order.
    fn before(self: *Holes, allocator: std.mem.Allocator, i: usize, first: Vec2, box: geometry.Box2) Error!void {
        const Collect = struct {
            allocator: std.mem.Allocator,
            out: *std.ArrayList(u32),
            below: usize,
            failed: bool = false,
            fn visit(c: *@This(), item: u32) bool {
                if (item >= c.below) return true;
                c.out.append(c.allocator, item) catch {
                    c.failed = true;
                    return false;
                };
                return true;
            }
        };
        self.near.clearRetainingCapacity();
        var collect: Collect = .{ .allocator = allocator, .out = &self.near, .below = i };
        self.box_tree.query(geometry.Box3.ofPoint(.{ first[0], first[1], 0 }), &collect, Collect.visit);
        self.point_tree.query(.{ .min = .{ box.min[0], box.min[1], 0 }, .max = .{ box.max[0], box.max[1], 0 } }, &collect, Collect.visit);
        if (collect.failed) return error.OutOfMemory;
        std.mem.sort(u32, self.near.items, {}, std.sort.asc(u32));
        var kept: usize = 0;
        for (self.near.items) |j| {
            if (kept > 0 and self.near.items[kept - 1] == j) continue;
            self.near.items[kept] = j;
            kept += 1;
        }
        self.near.shrinkRetainingCapacity(kept);
    }
};

/// The minimum feature size: an edge no longer than it is too short (`edge_too_short`).
/// Simplify collapses by the same measure (`edgeLength`), so what the checker would find
/// too short is gone or refused by design (an edge left because its collapse would leave a face
/// with too few edges, say, `simplify.recordSlivers`, refused by design by `pipeline.refuseInvalid`).
pub fn shortest(tol: Tolerance) f64 {
    return 2.0 * tol.zone;
}

/// Whether an edge `len` long, measured from coordinates of size `scale` (its body's
/// largest vertex's length, or the largest pair of an extrusion's upright edges), is too
/// short: no longer than the minimum feature size (`shortest`), at it to rounding
/// `at_tolerance` (D27). The checker's rule and what a construction asks of an edge it will make before
/// it makes it (`sweep.extrude`'s height).
pub fn lengthVerdict(len: f64, scale: f64, tol: Tolerance) canonical.Verdict {
    return canonical.verdict(&.{canonical.Comparison.distance(len, shortest(tol), scale)});
}

/// The size the edge-length rule reads D27's band at (`lengthVerdict`): the largest
/// vertex's length from the origin, which a turn about it keeps (the largest coordinate
/// grows by up to √3 under a turn, and a strip 3e-14 past the minimum feature size was made
/// or refused at the tolerance by the turn; find lb's review), and the largest reach of its
/// curves (`curveReach`), which its vertices on them and its curved edges' lengths are
/// computed from: at the vertices' alone, a cap of radius 1e4 cut to a strip 2e-5 and a
/// hair wide had its arc piece made or refused too short by the turn, and a box's side cut
/// by that arc, as short, made or refused alike (the review of 86459232). The checker's,
/// and the boolean's simplification's, which decides the short edges before it
/// (`simplify.shortEdges`): one reading of an edge's length. A vertex computed on a curve the
/// body no longer has says so itself (`types.Vertex.computed_at`): of a cap of radius 1e4 hulled to
/// its chord, a prism the zone under a box was joined to it as one shape in some turns of the
/// drawing and as another in the rest (find lp).
pub fn extentOf(b: *const Body) f64 {
    var extent: f64 = 0;
    for (b.vertices.items) |v| {
        if (v.tombstone) continue;
        extent = @max(extent, vec.length(b.geometry.point(v.point)), v.computed_at);
    }
    for (b.edges.items) |e| {
        if (e.flags.tombstone) continue;
        extent = @max(extent, curveReach(b.geometry.curve(e.curve), vec.ZERO3));
    }
    return extent;
}

/// The size of the largest numbers a distance from `b`'s features is computed from, and rounded
/// at: how far it reaches (`extentOf`), and where its curves and surfaces are computed
/// (`computedAt`). A cut keeps its operand's records (D28): a cube cut from the end of a bar
/// 3e6 long has lines and planes through the bar's middle. The paves', which read points
/// against both: at the reach alone, a side of the cube at the tolerance from a corner was
/// made in three turns of four and refused `at_tolerance` in the fourth (find pb).
pub fn computedAt(b: *const Body) f64 {
    var size = extentOf(b);
    for (b.edges.items) |e| {
        if (!e.flags.tombstone and !e.flags.degenerate) size = @max(size, b.geometry.curve(e.curve).computedAt());
    }
    for (b.faces.items) |f| {
        if (!f.flags.tombstone) size = @max(size, b.geometry.surface(f.surface).computedAt());
    }
    return size;
}

/// How far from the origin a curve the edge-length rule evaluates reaches, moved by `by`:
/// a circle's or an ellipse's centre's length and its largest radius, the size its points
/// are computed at; a line's and a spline's points are their ends' and their control
/// points', 0 here (the vertices' `extent` holds a line's; splines' edges are M5's). The
/// checker's size, and an extrusion's, whose side edges are its profile's curves moved.
pub fn curveReach(curve: curves.Curve, by: Vec3) f64 {
    return switch (curve) {
        inline .circle, .ellipse => |given| {
            var moved = given;
            moved.c = vec.add(given.c, by);
            return moved.lengthReach();
        },
        .line, .nurbs => 0,
    };
}

/// An edge's length as the rule measures it: its curve's own over its range (not the
/// distance between its vertices, which lie off the curve by up to their gaps), exact as the
/// measures take it (`integrals.arcLength`). Null where that is refused. By seven chords, an arc
/// up to 0.8 % past the minimum feature size was too short, and a spline of 250 waves two and a
/// half times it (find qi, 2026-12-30).
pub fn edgeLength(body: *const Body, e: types.Edge) ?f64 {
    return integrals.arcLength(body.geometry.curve(e.curve), e.t0, e.t1);
}

/// Whether every number in `value` (a number, or an array, slice, struct, tuple or union
/// of them, as deep as they go) is finite.
fn allFinite(value: anytype) bool {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .float, .comptime_float => return value - value == 0,
        .array => {
            for (value) |x| if (!allFinite(x)) return false;
            return true;
        },
        .pointer => |info| {
            if (info.size != .slice) return true;
            for (value) |x| if (!allFinite(x)) return false;
            return true;
        },
        .@"struct" => {
            inline for (comptime std.meta.fieldNames(T)) |name| if (!allFinite(@field(value, name))) return false;
            return true;
        },
        .@"union" => switch (value) {
            inline else => |payload| return allFinite(payload),
        },
        else => return true,
    }
}
