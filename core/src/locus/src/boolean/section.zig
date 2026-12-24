//! The plane section of a solid (docs/architecture.md §7.3; Stroud p.187–192): KupCAD's
//! `slice`, the solid cut by the plane `z = height`, returned as a sketch (a sheet on
//! `z = 0`). The plane's trace on each face (`intersect/surface_surface.zig`) is imprinted
//! on the face: the trace is split where the face's edges cross the plane
//! (`intersect/curve_surface.zig`, each edge's crossings computed once, so the faces on
//! either side of an edge split at the same points), and each piece is kept when its middle
//! (the middle of the piece the section gives, between its two boundary points) lies inside
//! the face by its loops (`query/in_face.zig`'s `byLoops`), however near the boundary: a
//! piece between two boundary points is in the face or out of it whole. Each
//! kept piece bounds the section with the material on its left, running along `n_plane ×
//! n_face`. The pieces are one input of the overlay (§7.3), and the faces it winds about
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
const trace = @import("../io/trace.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const planar_faces = @import("../intersect/planar_faces.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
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
/// The most points an edge's cut holds (`Cut`): its two ends, each on the plane, and the
/// crossings its curve's height has (`curve_surface.Crossings`, bounded). A conic meets a
/// plane at most twice, so its two ends and two crossings fill four; the slots hold every
/// count the producers can give, whether or not the side of an end and its curve's root
/// agree about it (the audit of 2026-12-06, C8).
const CUT_POINTS = 2 + curve_surface.MAX_CROSSINGS;
/// A face nearer level than upright, its normal within 45° of the plane's (the cosine):
/// the side it covers across an edge in the plane is its inward direction's, leaning by its
/// facing (`Section.flatBound`), well conditioned there; an upright face's by its normal's
/// lean (`Section.steepBound`). The two agree on every edge a face rising from it can
/// hold at 45° (its level lines).
const LEVEL_FACING: f64 = std.math.sqrt1_2;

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
    section.cuts = try allocator.alloc(?Cut, body.edges.items.len);
    @memset(section.cuts, null);
    section.sides = try allocator.alloc(?Side, body.vertices.items.len);
    @memset(section.sides, null);
    const box = bbox.bodyBounds(body) catch return corrupt(diag);
    section.scale = if (box.isEmpty()) 0 else canonical.magnitude(&.{ box.min, box.max, .{ 0, 0, height } });
    // The pieces' points are the solid's, computed among its coordinates, the height
    // included, and flattened by dropping z: their rounding is that size, which their
    // (x, y) understate for a solid far up the z axis, so the overlay's bands are taken at
    // it (`Overlay.source_size`, as a face flattened into its frame, find fj). At (x, y)
    // alone a keel's two crossings the zone and 1e-12 apart, 3.6e6 up, were welded (the
    // section empty) where in place they were kept (`edge_too_short`), and 1e-12 under
    // the zone apart, 3e5 up, kept where in place they were welded
    o.source_size = section.scale;
    // Each face sliced on its own, in the faces' storage order: a set no measure orders,
    // its refusals gathered and the first by `Code.outranks` reported
    // (`diagnostics.Refusals`, architecture §4.1)
    var refusals: diagnostics.Refusals = .{};
    var shells = traverse.Shells.init(body);
    while (shells.next() catch return corrupt(diag)) |s| {
        var faces = traverse.Faces.init(body, s);
        while (faces.next() catch return corrupt(diag)) |f| {
            try options.checkCancel();
            const mark = diagnostics.Refusals.mark(diag);
            section.face(f) catch |err| try refusals.caught(diag, mark, err);
        }
    }
    try refusals.settle(diag);
    o.run() catch |e| return overlayError(diag, e);
    try closedOutline(allocator, &o, tol, section.scale, diag);
    const keep = try allocator.alloc(bool, o.faces.items.len);
    defer allocator.free(keep);
    for (keep, 0..) |*k, f| k.* = o.windingOf(@intCast(f), 0) > 0;
    var sheet = try sketch_boolean.build(allocator, tol, &o, keep, diag);
    errdefer sheet.deinit();
    try trace.phase(allocator, &options, &sheet, "slice", "section");
    return sheet;
}

/// Where an edge meets the plane: the whole edge, or its crossing points (an end on the
/// plane, `sideOf`, is its vertex, exactly, and stands for a curved edge's root in its
/// contact, `Section.joins`; another crossing within the zone of an end is that end's
/// vertex too), and whether a straight edge crosses the plane between its ends, which lie
/// either side of it.
const Cut = struct {
    lies_in: bool = false,
    crosses: bool = false,
    count: u8 = 0,
    points: [CUT_POINTS]Vec3 = undefined,

    /// Adds `p` unless a point the same as it (`tol`) is there already.
    fn add(self: *Cut, tol: Tolerance, p: Vec3) void {
        for (self.points[0..self.count]) |q| if (tol.samePoint(p, q)) return;
        self.points[self.count] = p;
        self.count += 1;
    }
};

/// A point where a face's boundary meets the plane, at parameter `t` of the trace curve it
/// lies on.
const Mark = struct {
    t: f64,
    p: Vec3,

    fn before(_: void, a: Mark, b: Mark) bool {
        return a.t < b.t;
    }
};

/// Where a vertex lies against the plane, decided once (`Section.sideOf`).
const Side = enum { below, on, above };

/// Whether some vertex of a face lies under the plane, and some over it
/// (`Section.vertexSides`).
const Sides = struct { below: bool = false, above: bool = false };

/// Whether edge `e` of `body` is a straight one (a line, or a degenerate edge, a point).
fn isStraight(body: *const Body, e: types.EdgeIndex) bool {
    const edge = body.edge(e);
    return edge.flags.degenerate or body.geometry.curve(edge.curve) == .line;
}

const Section = struct {
    allocator: std.mem.Allocator,
    body: *const Body,
    tol: Tolerance,
    plane: Plane,
    o: *Overlay,
    diag: *Diagnostics,
    /// Each edge's cut, once computed.
    cuts: []?Cut = &.{},
    /// Each vertex's side of the plane, once decided.
    sides: []?Side = &.{},
    /// The size of the coordinates the heights are taken among, for D27's band.
    scale: f64 = 0,
    /// The current face's boundary points on the plane, and those of one trace curve.
    points: std.ArrayList(Vec3) = .empty,
    marks: std.ArrayList(Mark) = .empty,
    /// A loop's coedges, as `ownEdgeInPlane` walks them.
    run: std.ArrayList(Step) = .empty,

    fn deinit(self: *Section) void {
        self.allocator.free(self.cuts);
        self.allocator.free(self.sides);
        self.points.deinit(self.allocator);
        self.marks.deinit(self.allocator);
        self.run.deinit(self.allocator);
    }

    /// Face `f`'s share of the section: its trace's pieces inside it, and its edges lying
    /// in the plane when it rises from them. On the plane is decided once per vertex
    /// (`sideOf`): a straight edge lies in it when its ends do and crosses it between ends
    /// on either side, and a planar face lies in it when its edges do. Its box only prunes,
    /// `PRUNE_ZONES` from the plane: a face's box under a zone tall had it lying in the
    /// plane while edges of it with their ends either side of the zone crossed it (a box's
    /// bottom tilted 0.9e-5 each way across, sliced at its bottom, gave nothing).
    ///
    /// A planar face bounded by straight edges is traced only where it crosses the plane:
    /// an edge of it crosses between its ends (`Cut.crosses`), or its vertices lie on both
    /// sides (`sideOf`). Otherwise it lies on one side of the plane by its vertices, the
    /// polygon they bound, its height along it a linear one, and meets the plane only at
    /// its vertices on it and along its edges lying in it, which bound the section where it
    /// rises from them (`edgeInPlane`); a piece of its trace between two of those vertices
    /// is no part of it, only rounding. A curved edge's heights between its ends are not
    /// theirs (a lying cylinder's end disc, its two arcs from vertices on the plane, one
    /// over it and one under it), and a face with one is traced. A face's plane's trace lies
    /// its vertices' heights within the zone over the sine of its slope from them, as far off
    /// as the face is long when it is parallel to the plane within the angle, and every gap
    /// between two of its marks whose middle the face's loops held was a piece: a sliver's
    /// bottom 1e-6 rad off the plane, its front edge and a hole's floor within the zone
    /// over it (a zone of 1e-4) and its back beyond it under, traced its tilted plane's
    /// line 85 behind its front, two pieces along the front between the hole's corners and
    /// the front's ends bounding nothing, and the outline was left open by 99 (the
    /// locus_solids session's find it on 21e4f795; the vertices decide the side,
    /// `steepEnough` and `flatBound`, the tilt against the face's size decided the trace,
    /// `surface_surface.planeFace`). A face steeper than the angle spreads its vertices on
    /// the plane over the zone over its slope's sine too, and is not traced either where it
    /// does not cross.
    fn face(self: *Section, f: types.FaceIndex) Error!void {
        const body = self.body;
        const box = bbox.faceBounds(body, f) catch return corrupt(self.diag);
        if (box.isEmpty()) return;
        const h = self.plane.d;
        const prune = PRUNE_ZONES * self.tol.zone;
        if (box.max[2] < h - prune or box.min[2] > h + prune) return;
        // A plane face lying in the plane: its edges are the section's from the faces
        // rising from them. A curved face no taller than the zone, the same, its height
        // its box's, its vertices taken in (`bbox.faceBounds`): one with a vertex beyond
        // the zone of the rest is traced, as its vertices are read (none is built in M4:
        // booleans of curved faces are refused, sweeps refuse edges and solids that thin
        // and read a profile's edge within the zone of level as a plane)
        const planar = body.face(f).surface.kind == .plane;
        var sides: Sides = .{};
        if (planar) {
            if (try self.liesIn(f)) return;
            sides = try self.vertexSides(f);
            try self.steepEnough(f, sides);
        } else if (box.max[2] - box.min[2] <= self.tol.zone) return;
        var crossed = sides.below and sides.above;
        self.points.clearRetainingCapacity();
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            const lone = body.loop(l).vertex;
            if (lone != .none and try self.sideOf(lone) == .on) try self.addPoint(body.point(lone));
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(self.diag)) |c| {
                const e = body.coedge(c).edge;
                const cut = try self.cutOf(e);
                // A curved edge's heights between its ends are not its ends'
                crossed = crossed or cut.crosses or !isStraight(body, e);
                if (cut.lies_in) {
                    try self.addPoint(body.point(body.edge(e).start));
                    try self.addPoint(body.point(body.edge(e).end));
                    try self.edgeInPlane(f, c);
                } else for (cut.points[0..cut.count]) |p| try self.addPoint(p);
            }
        }
        if (planar and !crossed) return;
        const near = vec.scale(vec.add(box.min, box.max), 0.5);
        const surface = body.geometry.surface(body.face(f).surface);
        // The face's size in its surface's own frame, the same however the body is turned
        // (`surface_surface.ownExtent`), else its box's in the world's axes
        const uv = body.face(f).uv_box;
        const extent = surface_surface.ownExtent(surface, uv) orelse vec.distance(box.min, box.max);
        const traced = surface_surface.planeFace(self.plane, surface, near, extent, uv, try self.uEndsOn(f, surface, uv), self.tol, self.diag) catch |e| return self.refused(e, f);
        if (traced.kind != .curves) return;
        const traces = traced.slice();
        for (traces, 0..) |curve, k| try self.tracePieces(f, curve, traces, k);
    }

    /// Whether curved face `f`'s vertices at each end of its UV box's u range lie on the
    /// plane: `on` with every one there on it (`sideOf`), `off` with one off it, `inside`
    /// where it has none. A lying cylinder's: a vertex within the zone's step of the end
    /// (`zone / r`, the reach a touch there is read in, `surface_surface.planeFace`); the
    /// other kinds' ends decide nothing there, `inside`.
    fn uEndsOn(self: *Section, f: types.FaceIndex, surface: surfaces.Surface, uv: geometry.Box2) Error![2]curve_surface.End {
        const cyl = switch (surface) {
            .cylinder => |c| c,
            .plane, .cone, .sphere, .torus, .extrusion, .revolution, .nurbs => return .{ .inside, .inside },
        };
        if (uv.isEmpty()) return .{ .inside, .inside };
        const body = self.body;
        const step = self.tol.zone / cyl.r;
        var on: [2]curve_surface.End = .{ .inside, .inside };
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(self.diag)) |c| {
                const v = body.coedgeStart(c);
                const u = cyl.project(body.point(v))[0];
                for ([_]f64{ uv.min[0], uv.max[0] }, &on) |end, *end_on| {
                    if (end_on.* != .off and curve_surface.withinTurn(u, end, step)) end_on.* = if (try self.sideOf(v) == .on) .on else .off;
                }
            }
        }
        return on;
    }

    /// Refuses planar face `f` when it crosses the plane, a vertex of it beyond the zone on
    /// each side, parallel to it within the angular tolerance: the faces about a vertex on
    /// the plane within the zone, as far as `2 zone / sin θ` from the face's trace, put the
    /// section's boundary there while the face puts it on its trace, and no outline holds
    /// both (`planar_faces.refuseCrossingParallel`, as the boolean refuses two such faces
    /// crossing along where they meet; the slicing plane, unbounded, meets the face over
    /// all of it). A wedge 6e-5 thick, its bottom 6.3e-5
    /// rad off the plane, a vertex 6.5e-6 under the plane and 0.12 from the bottom's trace:
    /// the section was left open, no area, where the solid holds material (the solids
    /// oracle's slice on 9015ab26, ea).
    fn steepEnough(self: *Section, f: types.FaceIndex, sides: Sides) Error!void {
        const n = planar_faces.frameOf(self.body, f).?.z;
        const parallel = planar_faces.parallelPlanes(n, self.plane.n, self.tol);
        if (parallel == .apart) return;
        const all = try self.curvedSides(f, sides);
        const crossing: canonical.Verdict = if (all.below and all.above) .same else .apart;
        return planar_faces.refuseCrossingParallel(parallel, crossing, n, self.plane.n, self.tol, .of(.face, @backingInt(f)), self.diag);
    }

    /// Face `f`'s `sides` (its vertices', `vertexSides`) with its curved edges' turns: a
    /// planar face's heights over the plane are greatest and least on its boundary, at a
    /// vertex or where an arc turns (`curve_surface.heights`), each decided as a vertex's
    /// side is (`sideAt`). By its vertices alone, a sphere's wedge's half disc tilted 1e-3
    /// rad off the plane about a line across its arc's bulge, its corners and its seam's
    /// vertex under the plane and the bulge over it beyond the zone, crossed the plane
    /// parallel within the angle and was traced, where a polygon's face would have a corner
    /// there and be refused (the audit of curved edges, 2026-12-11). A free-form edge's cut
    /// refuses it (`cutOf`, M5).
    fn curvedSides(self: *Section, f: types.FaceIndex, sides: Sides) Error!Sides {
        const body = self.body;
        var out = sides;
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(self.diag)) |c| {
                const e = body.coedge(c).edge;
                const edge = body.edge(e);
                if (edge.flags.degenerate) continue;
                const curve = body.geometry.curve(edge.curve);
                switch (curve) {
                    .line, .nurbs => continue,
                    .circle, .ellipse => {},
                }
                const h = curve_surface.heights(curve, edge.t0, edge.t1, self.plane);
                for ([_]f64{ h.least, h.greatest }) |height| switch (try self.sideAt(height, .of(.edge, @backingInt(e)), "a curved edge turning the zone from the slicing plane to within rounding: on it or not, either could be computed")) {
                    .below => out.below = true,
                    .above => out.above = true,
                    .on => {},
                };
            }
        }
        return out;
    }

    /// Whether face `f` has a vertex under the plane and one over it (`sideOf`).
    fn vertexSides(self: *Section, f: types.FaceIndex) Error!Sides {
        const body = self.body;
        var sides: Sides = .{};
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(self.diag)) |c| switch (try self.sideOf(body.coedgeStart(c))) {
                .below => sides.below = true,
                .above => sides.above = true,
                .on => {},
            };
        }
        return sides;
    }

    /// A refusal of `planeSurface`'s, its finding naming face `f`.
    fn refused(self: *Section, err: Error, f: types.FaceIndex) Error {
        if (self.diag.findings.items.len > 0) self.diag.findings.items[self.diag.findings.items.len - 1].entity = .of(.face, @backingInt(f));
        return err;
    }

    fn addPoint(self: *Section, p: Vec3) Error!void {
        for (self.points.items) |q| if (self.tol.samePoint(p, q)) return;
        try self.points.append(self.allocator, p);
    }

    /// Whether every edge of planar face `f` lies in the plane (a face of no edges does not).
    fn liesIn(self: *Section, f: types.FaceIndex) Error!bool {
        const body = self.body;
        var any = false;
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(self.diag)) |c| {
                const e = body.coedge(c).edge;
                if (body.edge(e).flags.degenerate) continue;
                if (!(try self.cutOf(e)).lies_in) return false;
                any = true;
            }
        }
        return any;
    }

    /// Vertex `v`'s side of the plane, decided once: on it within the zone, D27's band
    /// about the zone refused (`at_tolerance`), else below or above.
    fn sideOf(self: *Section, v: types.VertexIndex) Error!Side {
        const i = @backingInt(v);
        if (self.sides[i]) |side| return side;
        const side = try self.sideAt(self.plane.height(self.body.point(v)), .of(.vertex, i), "a vertex the zone from the slicing plane to within rounding: on it or not, either could be computed");
        self.sides[i] = side;
        return side;
    }

    /// The side of the plane a point `height` over it lies on: on it within the zone, D27's
    /// band about the zone refused (`at_tolerance`, naming `entity` with `label`), else
    /// below or above. The one decision for a vertex (`sideOf`) and an arc's turn
    /// (`curvedSides`).
    fn sideAt(self: *Section, height: f64, entity: diagnostics.EntityRef, label: []const u8) Error!Side {
        return switch (canonical.verdict(&.{canonical.Comparison.distance(@abs(height), self.tol.zone, self.scale)})) {
            .same => .on,
            .apart => if (height < 0) .below else .above,
            .at_tolerance => |c| self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = entity, .label = label, .measured = c.measured, .threshold = c.limit }),
        };
    }

    /// Whether face `f`, lying in the plane along some of its edges, rises from it: a
    /// vertex of it over the plane, none under it (`sideOf`; with both, `steepEnough`
    /// refused it).
    fn rises(self: *Section, f: types.FaceIndex) Error!bool {
        const body = self.body;
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(self.diag)) |c| {
                if (try self.sideOf(body.coedgeStart(c)) == .above) return true;
            }
        }
        return false;
    }

    /// Edge `e`'s cut, computed on the first ask: a straight edge's by its ends' sides, a
    /// curved one's by its ends' sides and its own crossings beyond their contacts
    /// (`joins`).
    fn cutOf(self: *Section, e: types.EdgeIndex) Error!Cut {
        const i = @backingInt(e);
        if (self.cuts[i]) |cut| return cut;
        const body = self.body;
        const edge = body.edge(e);
        var cut: Cut = .{};
        if (!edge.flags.degenerate and body.geometry.curve(edge.curve) == .line) {
            const ends = [2]types.VertexIndex{ edge.start, edge.end };
            const sides = [2]Side{ try self.sideOf(edge.start), try self.sideOf(edge.end) };
            if (sides[0] == .on and sides[1] == .on) {
                cut.lies_in = true;
            } else if (sides[0] == .on or sides[1] == .on) {
                cut.points[0] = body.point(ends[if (sides[0] == .on) 0 else 1]);
                cut.count = 1;
            } else if (sides[0] != sides[1]) {
                cut.crosses = true;
                const p0 = body.point(edge.start);
                const p1 = body.point(edge.end);
                // From the end nearer the plane, whichever end the edge starts at: an
                // outline's vertex, the same however the body numbers or runs its edges
                // (`incidence.planeCrossing`; find kr's class)
                cut.points[0] = incidence.planeCrossing(p0, self.plane.height(p0), p1, self.plane.height(p1));
                cut.count = 1;
            }
        } else if (!edge.flags.degenerate) {
            const curve = body.geometry.curve(edge.curve);
            const ends = [2]Vec3{ body.point(edge.start), body.point(edge.end) };
            // Its ends on the plane by their vertices (`sideOf`), the curve's own ends
            // deciding nothing (`curve_surface.curvePlane`)
            const on = [2]bool{ try self.sideOf(edge.start) == .on, try self.sideOf(edge.end) == .on };
            const crossings = try curve_surface.curvePlane(curve, edge.t0, edge.t1, self.plane, self.tol.zone, on, self.diag);
            cut.lies_in = crossings.lies_in;
            // An end on the plane is its edge's crossing there, and a root of the curve's
            // height in that contact is the end's (`joins`)
            if (!cut.lies_in) for (ends, on) |end, end_on| if (end_on) cut.add(self.tol, end);
            for (crossings.params()) |t| {
                if (on[0] and try self.joins(curve, edge.t0, t, edge.start)) continue;
                if (on[1] and try self.joins(curve, t, edge.t1, edge.end)) continue;
                var p = curve.eval(t);
                for (ends) |end| if (self.tol.samePoint(p, end)) {
                    p = end;
                };
                cut.add(self.tol, p);
            }
        }
        self.cuts[i] = cut;
        return cut;
    }

    /// Whether the root of `curve`'s height at one end of `[ta, tb]` is the contact of
    /// vertex `v`, on the plane (`sideOf`), at the other: the curve turns no farther from
    /// the plane than the zone between them (`curve_surface.farthestTurn`), D27's band
    /// refused. A straight edge from a vertex on the plane meets it there alone, its ends'
    /// sides deciding (`cutOf`); a curved one leaving such a vertex at a shallow angle
    /// crosses the plane's height a little beyond the zone from it, and that crossing was
    /// another mark of the faces of the edge: a cylinder's face split there into a sliver
    /// whose trace piece bounded the section beside the bound its ruling through the
    /// vertex, lying in the plane, gave, and the material between the two solids
    /// touching along that ruling was lost (a sheet's arc and line meeting at a corner
    /// 9.8e-6 under the slicing plane, extruded and turned: the 2D chain fuzzer's find fv,
    /// 2026-11-29). An edge meets the plane once in each contact, as a boolean's
    /// planar faces take an edge from a vertex on a face (`planar_faces.crossings`).
    fn joins(self: *Section, curve: Curve, ta: f64, tb: f64, v: types.VertexIndex) Error!bool {
        const far = try curve_surface.farthestTurn(curve, ta, tb, self.plane, self.diag);
        return switch (canonical.verdict(&.{canonical.Comparison.distance(far, self.tol.zone, self.scale)})) {
            .same => true,
            .apart => false,
            .at_tolerance => |c| self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.vertex, @backingInt(v)), .label = "a curved edge from a vertex on the slicing plane turning the zone from it to within rounding: one crossing or two, either could be computed", .measured = c.measured, .threshold = c.limit }),
        };
    }

    /// The pieces of `curve` (the plane's trace on face `f`'s surface, `traces[which]` of its
    /// traces) inside the face, between the face's boundary points on it: every point the
    /// cuts put on the plane (`sideOf`, `cutOf`), each a mark of the trace nearest it, not
    /// measured again. A vertex on the plane within the zone lies its height over the sine
    /// of the face's slope from the trace, so on a face under 30° to the plane farther than
    /// the intersection tolerance: dropped by that distance, the face's trace kept one
    /// mark and the outline was left open at the vertex (the audit of decisions made twice,
    /// 2026-11-22), where OCCT's section takes its vertices from the pave filler's
    /// vertex–face and edge–face results as they are.
    fn tracePieces(self: *Section, f: types.FaceIndex, curve: Curve, traces: []const Curve, which: usize) Error!void {
        const periodic = switch (curve) {
            .line => false,
            .circle => true,
            .ellipse, .nurbs => return self.diag.fail(error.NotImplemented, .{ .code = .not_implemented, .entity = .of(.face, @backingInt(f)), .label = "a section whose trace on a face is an ellipse (a sketch's edges are lines and arcs)", .threshold = NO_MILESTONE }),
        };
        self.marks.clearRetainingCapacity();
        for (self.points.items) |p| {
            const t = projectOnto(curve, p);
            if (nearestTrace(traces, p) == which) try self.marks.append(self.allocator, .{ .t = t, .p = p });
        }
        std.mem.sort(Mark, self.marks.items, {}, Mark.before);
        const marks = self.marks.items;
        if (!periodic) {
            if (marks.len < 2) return;
            for (marks[0 .. marks.len - 1], marks[1..]) |a, b| try self.piece(f, curve, a, b);
            return;
        }
        if (marks.len == 0) {
            // A whole circle, inside the face or not
            const start: Mark = .{ .t = 0, .p = curve.eval(0) };
            return self.piece(f, curve, start, .{ .t = TWO_PI, .p = start.p });
        }
        for (marks, 0..) |a, k| {
            const b: Mark = if (k + 1 < marks.len) marks[k + 1] else .{ .t = marks[0].t + TWO_PI, .p = marks[0].p };
            try self.piece(f, curve, a, b);
        }
    }

    /// The parameter of `p`'s foot on trace `curve` (a line or a circle).
    fn projectOnto(curve: Curve, p: Vec3) f64 {
        return switch (curve) {
            .line => |line| line.project(p),
            .circle => |circle| circle.project(p),
            .ellipse, .nurbs => unreachable,
        };
    }

    /// Which of a face's traces `p` lies nearest (the first of two as near): a lying
    /// cylinder's two lines each take the points of their own side.
    fn nearestTrace(traces: []const Curve, p: Vec3) usize {
        var best: usize = 0;
        var nearest = std.math.inf(f64);
        for (traces, 0..) |curve, k| {
            const d = switch (curve) {
                .line, .circle => vec.distance(curve.eval(projectOnto(curve, p)), p),
                .ellipse, .nurbs => continue,
            };
            if (d < nearest) {
                nearest = d;
                best = k;
            }
        }
        return best;
    }

    /// The piece of `curve` from `a` to `b`, kept when its middle is inside face `f` by the
    /// face's loops (`in_face.byLoops`): the piece runs between two of the points where
    /// the face's boundary meets the plane, so it lies in the face or out of it whole, however
    /// near the boundary its middle is. The middle of the piece as the section gives it,
    /// between the two marks (`middle`), not of the trace: the marks are where the face's
    /// edges cross the plane, by their vertices (D28), which a boolean leaves off the face's
    /// surface by up to their gaps, so they lie off the trace by that height over the sine
    /// of the face's slope, while the loops the middle is tested against run through the
    /// same vertices. A plate less a hull whose corner the paves put on the plate's bottom
    /// edge 7.4e-5 off the plane of the hull's face sloping 19.5° beside it: sliced where
    /// the face is 1.6e-4 across, its edges' crossings lay 1.6e-4 from its trace, the
    /// trace's middle outside the face by its loops, and the piece between the crossings
    /// was dropped, the outline left open and the section empty (the solids oracle's slice
    /// on 3b5e72da, ff). A piece between the two ends of an edge of the face
    /// lying in the plane is that edge, which `edgeInPlane` gives (`ownEdgeInPlane`). Not by
    /// the zone about the boundary:
    /// a face narrower than two zones has no point beyond it, and the piece across it was
    /// dropped and the section's outline left open (a sheet with a strip 2e-5 wide,
    /// extruded: a side face that wide, and the section at 1.11 lost a face of 0.58; the
    /// 2D chain fuzzer's find cc, 2026-11-22).
    fn piece(self: *Section, f: types.FaceIndex, curve: Curve, a: Mark, b: Mark) Error!void {
        if (self.tol.samePoint(a.p, b.p) and b.t - a.t < std.math.pi) return;
        if (try self.ownEdgeInPlane(f, a.p, b.p)) return;
        // Inside by the middle between the marks (`middle`) or by the trace's own middle,
        // either: a face's marks are its vertices on the plane within the zone, and by the
        // marks alone a side 4.2e-5 tall whose bottom edge dipped 1e-5 between its corners,
        // the corners 9.9e-6 under the plane, put the marks' middle within the zone of that
        // edge, on the boundary, and the piece was dropped, where the trace, 8.9e-6 over the
        // corners, ran inside the face (the outline open by 4: the locus_solids session's
        // find hv on 6b2acd45); by the trace alone a face sloping off the trace kept none
        // (ff)
        const mid = middle(curve, a, b);
        const inside = try in_face.byLoops(self.body, f, mid, null, self.diag) == .inside or switch (curve) {
            .line => try in_face.byLoops(self.body, f, curve.eval((a.t + b.t) / 2), null, self.diag) == .inside,
            .circle, .ellipse, .nurbs => false,
        };
        if (!inside) return;
        const uv = in_face.uvOf(self.body, f, mid);
        const dir = vec.cross(self.plane.n, in_face.outwardNormal(self.body, f, uv));
        try self.add(curve, a, b, dir);
    }

    /// The middle of the piece of `curve` from `a` to `b` as `add` gives it: a line's
    /// halfway between the two marks themselves (the piece runs from mark to mark), an
    /// arc's at the middle parameter on its circle.
    fn middle(curve: Curve, a: Mark, b: Mark) Vec3 {
        return switch (curve) {
            .line => vec.lerp(a.p, b.p, 0.5),
            .circle, .ellipse, .nurbs => curve.eval((a.t + b.t) / 2),
        };
    }

    /// Whether `p` and `q`, two of the points where face `f`'s boundary meets the plane,
    /// are the two ends of an edge of the face lying in the plane (`cutOf`): a trace piece
    /// between them is that edge, by the face's own record, which `edgeInPlane` gives when
    /// the face rises from it and nothing gives when it falls from it (the solid just above
    /// the plane). Not by measuring the trace's middle against the edge: the plane within
    /// the zone of a ridge, the two faces falling from it at about 45° each traced a piece
    /// 7e-6 across from it and 7.8e-6 under it, in 3D 1.0e-5 from the ridge on one side and
    /// 1.05e-5 on the other, so one face's piece was the ridge and the other's a bound of
    /// the section, which lost the material beyond it (a plate's mid-plane on a hull's
    /// ridge, less the hull, sliced 7.8e-6 under the ridge: the solids oracle's slice on
    /// 42feb869, ed). OCCT's section likewise takes an edge lying on the plane as the
    /// common block it is (`BOPAlgo_PaveFiller`'s edge–face common part of type edge),
    /// never by a point of a curve near it.
    ///
    /// Or the two ends of a run of the face's edges lying in the plane, one after another
    /// along a loop: the piece between them is that run, which `edgeInPlane` gives edge by
    /// edge. For a face crossing the plane its edges in the plane lie along its trace, the
    /// run and the piece one; for a face parallel to the plane within the angle the trace
    /// says nothing, and its edges in the plane are its bound. A plate's bottom 1e-6 rad off
    /// the plane, four of its corners within the zone of it (a zone of 1e-4) along three
    /// edges in the plane, gave a trace piece 50 long between the run's two ends that
    /// cancelled a side's piece, the outline open (the locus session's find hp on fa3db463).
    /// A face of straight edges that does not cross the plane is no longer traced at all
    /// (`face`, find it), so the run stands for a crossing face's edges in the plane.
    fn ownEdgeInPlane(self: *Section, f: types.FaceIndex, p: Vec3, q: Vec3) Error!bool {
        const body = self.body;
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            // The loop's coedges in order, each its ends and whether its edge lies in the plane
            self.run.clearRetainingCapacity();
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(self.diag)) |c| {
                const e = body.coedge(c).edge;
                try self.run.append(self.allocator, .{ .start = body.point(body.coedgeStart(c)), .end = body.point(body.coedgeEnd(c)), .lies_in = (try self.cutOf(e)).lies_in });
            }
            const n = self.run.items.len;
            // From each coedge in the plane, along the run it starts, either way
            for (0..n) |i| {
                if (!self.run.items[i].lies_in) continue;
                const from = self.run.items[i].start;
                for (0..n) |k| {
                    const step = self.run.items[(i + k) % n];
                    if (!step.lies_in) break;
                    const to = step.end;
                    if ((self.tol.samePoint(p, from) and self.tol.samePoint(q, to)) or (self.tol.samePoint(p, to) and self.tol.samePoint(q, from))) return true;
                }
            }
        }
        return false;
    }

    /// A coedge of a loop as `ownEdgeInPlane` walks it.
    const Step = struct { start: Vec3, end: Vec3, lies_in: bool };

    /// Edge `e` of face `f` (by coedge `c`), lying in the plane: a bound of the section
    /// when the face rises from it, running along `n_plane × n_face`: the material on its
    /// left is on the side the face's outward normal leans away from (a wall's inner side,
    /// a top's own side, a bottom's other side). The two faces rising from one edge then give two
    /// bounds that cancel (a groove's floor, a ridge's underside: the solid just above the
    /// plane is a sliver there), and a face falling from it gives none. A planar face
    /// parallel to the plane within the angular tolerance has no slope to rise by (its
    /// normal's tilt is noise): it rises or falls by its vertices' sides of the plane,
    /// decided once (`sideOf`; its in-plane edges on the plane, the rest over it or under
    /// it, both refused by `steepEnough`), and leans as a face rising from the edge does
    /// facing the way it faces: a top away from its side, a bottom towards it. One rule for
    /// both, so the bounds of a steep face and a parallel one along an edge cancel as two
    /// steep faces' do. Two plates united, the upper's bottom 5e-6 under the lower's top,
    /// sliced 6.2e-6 under that bottom: the lower's top, rising from the upper's walls' edges
    /// on the plane, took no part by the sign of its normal's tilt, and the upper's walls
    /// bounded the section across the lower plate's material, which was lost (the solids
    /// oracle's slice on 4aaaef51, ee). A box's top turned within the angular tolerance,
    /// its edge on the plate's side 7.8e-6 over the plane, a bottom rising from it, gave
    /// nothing against the plate's side rising from it too, and the section closed the box's
    /// notch out of the plate across that edge; a bottom falling from such an edge gave a
    /// second bound where its wall gave one (the solids oracle's slice on 73d5d8ee, ez).
    /// Parallel to rounding, the face is read both ways, by its slope (`steepBound`) and by
    /// its vertices (`flatBound`), and refused only where the two give different pieces, as
    /// the paves settle a decision of two parts: a step's bottom leaving its edge at the
    /// angular tolerance's own angle, sliced through the edge, gave the left half rising
    /// and nothing falling either way, and was refused in every frame (the structural
    /// sweep's class C, 2026-11-30).
    ///
    /// A planar face of straight edges is decided by its vertices at any angle
    /// (`polygonBound`): its height is linear along the polygon they bound, so it rises
    /// from an edge on the plane exactly where a vertex of it is over the plane, and a face
    /// with vertices on both sides holds an edge on the plane only along its trace. By its
    /// slope alone a face past the angle, its vertices on the plane spread across the zone
    /// over its slope's sine, rose from an edge it only touched: a plate's bottom turned 0.02
    /// rad, a hole 2e-4 behind its front edge, sliced 5e-6 under that edge, rose from the
    /// hole's front floor edge toward the front, within the zone of the plane all the way,
    /// its vertices on and under it, and its bound cancelled the hole's wall's, the outline
    /// open by 2 (find it's open case, 2026-12-10). OCCT's near-parallel planes take the
    /// same band as a tolerance grown to `tol / sin a` about their line; here the vertices,
    /// each decided once with D27's band (`sideOf`), say which side the face is on, and no
    /// tolerance grows. A face with a curved edge, whose heights between its vertices are
    /// not theirs, keeps the reading by its slope and, parallel within the angle, by its
    /// vertices as above.
    fn edgeInPlane(self: *Section, f: types.FaceIndex, c: types.CoedgeIndex) Error!void {
        const body = self.body;
        const coedge = body.coedge(c);
        const edge = body.edge(coedge.edge);
        if (edge.flags.degenerate) return;
        const curve = body.geometry.curve(edge.curve);
        const tm = (edge.t0 + edge.t1) / 2;
        const sample = curve.sample(tm);
        const along = vec.normalized(if (coedge.same_sense) sample.d1 else vec.neg(sample.d1)) orelse return;
        const uv = in_face.uvOf(body, f, sample.p);
        const n = in_face.outwardNormal(body, f, uv);
        // A curved face tangent to the plane along the edge (a lying cylinder split at its
        // side) leaves a sliver of no area above it
        if (body.face(f).surface.kind != .plane and self.tol.parallel(n, self.plane.n)) return;
        // Into the face, across the edge: the face lies left of its coedge seen from outside
        const inward = vec.cross(n, along);
        const start: Mark = .{ .t = edge.t0, .p = body.point(edge.start) };
        const end: Mark = .{ .t = edge.t1, .p = body.point(edge.end) };
        const planar = body.face(f).surface.kind == .plane;
        if (planar and try self.straightEdged(f)) {
            const dir = (try self.polygonBound(f, n, inward)) orelse return;
            return self.add(curve, start, end, dir);
        }
        const parallel: canonical.Verdict = if (planar) planar_faces.parallelPlanes(n, self.plane.n, self.tol) else .apart;
        const dir = switch (parallel) {
            .apart => steepBound(n, inward, self.plane.n) orelse return,
            .same => (try self.flatBound(f, n, inward)) orelse return,
            // Parallel to rounding, read both ways: the bound is decided where the two
            // readings give the same pieces, none or alike
            .at_tolerance => |cmp| dir: {
                const steep = steepBound(n, inward, self.plane.n);
                const level = try self.flatBound(f, n, inward);
                if (steep == null and level == null) return;
                if (steep != null and level != null) if (forward(curve, start, end, steep.?)) |ways| {
                    if (forward(curve, start, end, level.?) == ways) break :dir steep.?;
                };
                return self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, @backingInt(f)), .label = "a face on the slicing plane along an edge, parallel to it or not, the angle between them the angular tolerance to rounding, bounding the section one way and not the other", .measured = cmp.measured, .threshold = cmp.limit });
            },
        };
        switch (curve) {
            .line, .circle => try self.add(curve, start, end, dir),
            else => return self.diag.fail(error.NotImplemented, .{ .code = .not_implemented, .entity = .of(.edge, @backingInt(coedge.edge)), .label = "a section along an edge that is neither a line nor an arc", .threshold = NO_MILESTONE }),
        }
    }

    /// `edgeInPlane`'s bound of a face across the plane (its normal `n`, `inward` into it
    /// across the edge): the direction the section runs along the edge where the face rises
    /// from it, by its slope (the material on the left of `plane_n × n`); null where it
    /// falls.
    fn steepBound(n: Vec3, inward: Vec3, plane_n: Vec3) ?Vec3 {
        if (vec.dot(inward, plane_n) <= 0) return null;
        return vec.cross(plane_n, n);
    }

    /// `edgeInPlane`'s bound of planar face `f` of straight edges (its normal `n`, `inward`
    /// into it across the edge), by its vertices at any angle (`vertexSides`): a face with
    /// vertices on both sides crosses the plane, and its edge in it lies along its trace,
    /// its slope deciding (`steepBound`); otherwise it rises from the edge where a vertex of
    /// it is over the plane and falls where none is, and covers the side a face rising from
    /// the edge covers, leaning by its facing when nearer level than upright (`flatBound`'s
    /// lean, `LEVEL_FACING`) and by its normal when upright (`steepBound`'s).
    fn polygonBound(self: *Section, f: types.FaceIndex, n: Vec3, inward: Vec3) Error!?Vec3 {
        const sides = try self.vertexSides(f);
        if (sides.below and sides.above) return steepBound(n, inward, self.plane.n);
        if (!sides.above) return null;
        if (@abs(vec.dot(n, self.plane.n)) >= LEVEL_FACING) return levelLean(n, inward, self.plane.n);
        return vec.cross(self.plane.n, n);
    }

    /// Whether every edge of face `f` is straight (`isStraight`).
    fn straightEdged(self: *Section, f: types.FaceIndex) Error!bool {
        const body = self.body;
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(self.diag)) |c| if (!isStraight(body, body.coedge(c).edge)) return false;
        }
        return true;
    }

    /// The direction a bound runs along an edge of a face rising from it by its vertices,
    /// the face nearer level than upright (its normal `n`, `inward` into it across the
    /// edge): leaning as a face rising from the edge does facing the way it faces, a top
    /// away from its side, a bottom towards it.
    fn levelLean(n: Vec3, inward: Vec3, plane_n: Vec3) Vec3 {
        return vec.cross(plane_n, if (vec.dot(n, plane_n) > 0) vec.neg(inward) else inward);
    }

    /// `edgeInPlane`'s bound of face `f` parallel to the plane within the angular tolerance:
    /// where it rises from the plane by its vertices (`rises`), leaning as a face rising from
    /// the edge does facing the way it faces; null where it does not rise.
    fn flatBound(self: *Section, f: types.FaceIndex, n: Vec3, inward: Vec3) Error!?Vec3 {
        if (!try self.rises(f)) return null;
        return levelLean(n, inward, self.plane.n);
    }

    /// The piece of `curve` from `a` to `b` (increasing parameter) as an overlay edge on
    /// `z = 0` running along `dir` (any length): a line's ends swapped when it runs against
    /// it, an arc run clockwise from `b` when the circle's turn is against it, and an arc
    /// of more than half a turn in two halves (an arc from a point to itself has no
    /// direction), both run the piece's way (`forward`).
    fn add(self: *Section, curve: Curve, a: Mark, b: Mark, dir: Vec3) Error!void {
        const ahead = forward(curve, a, b, dir) orelse unreachable;
        switch (curve) {
            .line => try self.emit(if (ahead) .{ .a = flat(a.p), .b = flat(b.p) } else .{ .a = flat(b.p), .b = flat(a.p) }),
            .circle => |circle| {
                if (b.t - a.t <= std.math.pi) return self.arc(circle, a, b, ahead);
                const mid: Mark = .{ .t = (a.t + b.t) / 2, .p = circle.eval((a.t + b.t) / 2) };
                try self.arc(circle, a, mid, ahead);
                try self.arc(circle, mid, b, ahead);
            },
            .ellipse, .nurbs => unreachable,
        }
    }

    /// The arc of `circle` from `a` to `b`, at most half a turn, run forward (increasing
    /// parameter) or against it, as an overlay edge on `z = 0`.
    fn arc(self: *Section, circle: curves.Circle, a: Mark, b: Mark, ahead: bool) Error!void {
        const shape: overlay_mod.Arc = .{ .c = flat(circle.c), .r = circle.r, .ccw = circle.ccwAbout(self.plane.n, ahead) };
        try self.emit(if (ahead) .{ .a = flat(a.p), .b = flat(b.p), .arc = shape } else .{ .a = flat(b.p), .b = flat(a.p), .arc = shape });
    }

    /// Whether the piece of `curve` from `a` to `b` runs forward (increasing parameter)
    /// along `dir`, decided once for the whole piece at its middle, where `dir` is taken
    /// (`piece`, `edgeInPlane`): a line by `dir · (b − a)`, an arc by `dir` against its
    /// tangent there. Not at each half's own middle when `add` splits an arc: a quarter
    /// turn from where `dir` was taken, the tangent there is square to it and the dot
    /// product a rounding, and a whole circle's halves ran against each other (a sphere
    /// turned 0.4 rad about x, sliced at 4.9 over its seam's highest point: its face's trace
    /// had no marks, the outline was left open, the audit of 2026-12-06's C1); both
    /// negative, the circle would have run clockwise, a hole. Null for a curve `add` takes
    /// none of. Also how two bounds along one edge are compared (`edgeInPlane`): the same
    /// way, the same pieces.
    fn forward(curve: Curve, a: Mark, b: Mark, dir: Vec3) ?bool {
        return switch (curve) {
            .line => vec.dot(dir, vec.sub(b.p, a.p)) >= 0,
            .circle => |circle| vec.dot(dir, circle.sample((a.t + b.t) / 2).d1) >= 0,
            .ellipse, .nurbs => null,
        };
    }

    fn emit(self: *Section, e: InputEdge) Error!void {
        self.o.addEdge(e) catch |err| return overlayError(self.diag, err);
    }
};

/// The section's outline closed: at every vertex of the arrangement as much of the pieces
/// arrives as leaves (each edge's contributions summed, along less against). Where it does
/// not, the faces' pieces left an end open and the outline bounds nothing there: built,
/// the section came out empty or short where the solid holds material, with nothing said.
/// The ends left open within the minimum feature size of one another are features of the
/// section below it, refused as the booleans refuse them (`below_feature_size`; at it to
/// rounding, `at_tolerance`): the plane under the tip of a notch 1.6e-5 wide crossed the
/// notch's two sides and the hull's edge between the faces filling it at three points,
/// the middle within the zone of each side's and the sides' 1.6e-5 apart; each face's
/// pieces drop marks within the zone of each other, so the faces filling the notch kept
/// none, the notch's own face kept both ends, and the overlay welded neither (the locus
/// session's find hm on 871cf560; ff, cc and ea before it, each open at one site). Farther
/// apart the section failed (`loop_not_closed`).
fn closedOutline(allocator: std.mem.Allocator, o: *const Overlay, tol: Tolerance, scale: f64, diag: *Diagnostics) Error!void {
    const balance = try allocator.alloc(i32, o.points.items.len);
    defer allocator.free(balance);
    @memset(balance, 0);
    for (o.edges.items) |e| {
        var net: i32 = 0;
        for (o.contributions.items[e.first_contribution..][0..e.contributions]) |c| net += if (c.along) 1 else -1;
        balance[e.a] -= net;
        balance[e.b] += net;
    }
    var nearest: ?canonical.Comparison = null;
    for (balance, 0..) |b, i| {
        if (b == 0) continue;
        // The nearest other open end, how far
        var d = std.math.inf(f64);
        for (balance, 0..) |other, j| {
            if (other == 0 or j == i) continue;
            d = @min(d, vec.distance(o.points.items[i], o.points.items[j]));
        }
        const c = canonical.Comparison.distance(d, tol.xsect, scale);
        if (nearest == null or c.measured > nearest.?.measured) nearest = c;
    }
    const c = nearest orelse return;
    return switch (canonical.verdict(&.{c})) {
        .same => diag.fail(error.Degenerate, .{ .code = .below_feature_size, .label = "the section's outline, left open by its features nearer than the minimum feature size,", .measured = c.measured, .threshold = c.limit }),
        .at_tolerance => diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "the section's outline, left open by its features at the minimum feature size to within rounding,", .measured = c.measured, .threshold = c.limit }),
        .apart => diag.fail(error.IntersectionFailed, .{ .code = .loop_not_closed, .label = "the section's outline, left open,", .measured = c.measured, .threshold = c.limit }),
    };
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
