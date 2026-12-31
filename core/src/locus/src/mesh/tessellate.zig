//! The mesh of a body (docs/architecture.md §7.7, D13): its edges discretized once
//! (`edges.zig`), its faces triangulated between them. Each face's loops become a polygon
//! in the face's UV (a plane's by projection, a curved surface's by the coedges' pcurves
//! at the edge points' parameters), the triangulator cuts it (`triangulate.zig`), and the
//! triangles are turned to the face's outward normal. A curved face (cylinder, cone,
//! sphere, torus) is first scaled to be near-isometric (`u` is radians, `v` millimetres)
//! and gets interior points: the tensor grid of its boundary's distinct `u` and `v` values
//! and of the resolution's own parameter lines around each circular direction (the grid
//! a full circle of that direction's largest radius gets, from angle 0: the very grid the
//! edges are cut on, so a boundary along a circle adds no line), inserted into the
//! constrained Delaunay triangulation and mapped through the surface (a structured grid
//! zipped to the edge points, research/solidcraft.md §3; a cylinder's side gets no
//! interior point and keeps the mesh engine's vertices, a hemisphere a latitude-longitude
//! grid); a triangle along a pole (two corners at one vertex) is dropped. A free-form
//! face (an extrusion or a revolution of a free-form curve, a NURBS patch) gets the
//! generator's certified chords (`chords.zig`) and the patch's knots as its lines, and is
//! then refined where a link's or a triangle's midpoint on the surface stands off the
//! mesh by more than a chord of that length may bow. Vertices are welded by
//! construction: a body vertex is one mesh vertex, an edge's interior point one, so a
//! closed body gives a mesh in which every edge appears once each way
//! (`CHECK_EDGE_PAIRS`); a vertex where solids touch is one mesh vertex for each solid, so
//! each solid's mesh is closed by its indices too (3MF judges by them). A face the triangulator refuses is `.failed` with why, a warning
//! names it, and it is filled leniently (a fan of its outer loop) so that the rest of the
//! body is still delivered with no hole in the picture (a viewer wants the part it can
//! draw). A `Budget` bounds a **provisional** mesh for a viewer while a part is being
//! edited (research/solidcraft.md §2): caps on the interior points per edge, per face and
//! per body, met by resampling edges evenly and thinning faces' grids, and the mesh says
//! so (`provisional`); a body within the budget gets its full mesh, unmarked. A capped
//! mesh is a picture, not a measure: never exported, never certified. Two faces near each other
//! are meshed so that their meshes stay apart and the wall between them near its thickness
//! (`walls.zig`): where they do not, the directions that err are refined (`Near`), and a mesh
//! that still does not keep them says so (`Mesh.walls_off`, a warning).

const std = @import("std");
const vec = @import("../math/vec.zig");
const tolerance = @import("../tolerance.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const geometry = @import("../geometry/types.zig");
const surfaces = @import("../geometry/surfaces.zig");
const edges_mod = @import("edges.zig");
const apart = @import("apart.zig");
const triangulate = @import("triangulate.zig");
const chords = @import("chords.zig");
const overlap = @import("../query/overlap.zig");
const walls = @import("walls.zig");
const within = @import("within.zig");
const canonical = @import("../geometry/canonical.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Body = body_mod.Body;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

const NONE: u32 = std.math.maxInt(u32);
/// The corners of a triangle no rule of the walls reads: a fold's, or a failed face's fan's.
const NO_UV: [3]Vec2 = @splat(@splat(std.math.nan(f64)));
const TWO_PI: f64 = 2 * std.math.pi;
/// Two parameter values closer than this share of the face's UV box are one grid line
/// (an edge's grid point within the zone of its end is left to the vertex).
const GRID_MERGE: f64 = 1e-9;
/// How often a free-form face is triangulated again with the midpoints that stood off.
const MAX_REFINE_ROUNDS: usize = 8;
/// The most points a face's triangulation takes before refinement stops, and its edges' own
/// lines give its grid (`Builder.collectInterior`).
const MAX_FACE_POINTS: usize = 1 << 18;

/// The most triangles a mesh is refined on from for its walls' sake (`Near.refine`), an STL of 25 MB
/// and some seconds' work, or `MAX_NEAR_GROWTH` times what the resolution gives where that is more.
/// Two faces whose meshes still cross beside a cusp ask for up to four times as many each round.
const MAX_NEAR_TRIANGLES: usize = 1 << 19;
const MAX_NEAR_GROWTH: usize = 4;
/// How far past that one round may be reckoned to go: the reckoning is rough, a free-form face's
/// midpoints up to a hundred times off.
const NEAR_ROUND: usize = 2;
/// How often the mesh is built again for its walls: a direction of a face is doubled at most
/// `edges.MAX_DOUBLINGS` times, and a face may ask for the one direction after the other.
const NEAR_ROUNDS: usize = 2 * @as(usize, edges_mod.MAX_DOUBLINGS);
/// An edge runs along a direction of its face when it reaches this share as far that way as the
/// other.
const ALONG: f64 = 0.25;

/// The caps of a provisional mesh: interior points per edge, per face (its grid and
/// refinement) and per body (the edges' total, then the faces' share of what is left).
pub const Budget = struct {
    points_per_edge: u32,
    points_per_face: u32,
    points_per_body: u32,
    /// The most triangles the walls may have the mesh refined on from: a whole mesh is bounded by
    /// it too, and says so (`Mesh.walls_off`).
    triangles_for_walls: usize = MAX_NEAR_TRIANGLES,

    pub const unbounded: Budget = .{ .points_per_edge = std.math.maxInt(u32), .points_per_face = std.math.maxInt(u32), .points_per_body = std.math.maxInt(u32) };
};

/// What became of a face.
pub const Status = enum(u8) {
    ok,
    /// The triangulator refused the face's polygon (`FaceRange.reason` says why): a
    /// defect upstream, in the loops; the face is filled leniently.
    failed,
};

/// A face's triangles: `triangles[first..first + count]`.
pub const FaceRange = struct {
    face: types.FaceIndex,
    first: u32,
    count: u32,
    status: Status,
    /// Why the face `.failed`; null otherwise.
    reason: ?diagnostics.Code = null,
    /// A loop of the face had a lens thinner than its chords (an arc's polyline fallen
    /// onto another edge's), pruned from the polygon and kept as the flat triangles of its
    /// folds, or left out where its two sides are one polyline (`Builder.pruneSpikes`). Its
    /// arcs are refined like a failed face's, so this stays set only past
    /// `edges.MAX_DOUBLINGS` (a sliver no resolution the tessellator uses resolves; on a
    /// solid, the mesh there encloses nothing), and a warning names the face. A fold no
    /// refinement opens is not counted: two arcs tangent at a cusp are as thin as they are.
    spikes_pruned: bool = false,
};

/// An edge's polyline as mesh vertices: `edge_vertices[first..first + count]`, from its
/// `t0` end; a tombstoned edge has none, a degenerate one its vertex.
pub const EdgeRange = struct {
    edge: types.EdgeIndex,
    first: u32,
    count: u32,
    /// `c0` is a crease the viewer draws; `g1` and `g2` (a seam, a fillet's boundary) it
    /// leaves out.
    regularity: types.Regularity,
};

/// Two faces of a mesh that does not keep what is between them, and how (`walls.Fault`).
pub const WallsOff = struct { faces: [2]types.FaceIndex, what: walls.Fault.What, off: f64, allowed: f64 };

pub const Mesh = struct {
    positions: []Vec3,
    /// Counter-clockwise about the face's outward normal, as indices into `positions`.
    triangles: [][3]u32,
    faces: []FaceRange,
    edges: []EdgeRange,
    edge_vertices: []u32,
    /// Two faces near each other whose meshes cross, or whose wall is off, or the gap between them
    /// if nothing worse is, in this mesh, the finest the tessellator went or a `Budget` let it
    /// (`walls.find`); null for a mesh that keeps the body's walls and gaps.
    walls_off: ?WallsOff = null,
    /// Whether a `Budget` cut the mesh short of the resolution's: a picture, not a measure.
    provisional: bool = false,

    pub fn deinit(self: *Mesh, allocator: std.mem.Allocator) void {
        allocator.free(self.positions);
        allocator.free(self.triangles);
        allocator.free(self.faces);
        allocator.free(self.edges);
        allocator.free(self.edge_vertices);
        self.* = undefined;
    }

    pub fn of(self: Mesh, range: FaceRange) []const [3]u32 {
        return self.triangles[range.first .. range.first + range.count];
    }

    pub fn verticesOf(self: Mesh, range: EdgeRange) []const u32 {
        return self.edge_vertices[range.first .. range.first + range.count];
    }
};

/// The mesh of `body` at `resolution`; owned by `allocator`. `error.LimitExceeded` for a
/// free-form edge no chord certifies. A face whose chorded outline crosses itself at the resolution (a
/// chord of an arc cutting across a hole or a neighbouring edge that the arc itself
/// clears) has its curved edges refined, the mesh built again, up to
/// `edges.MAX_DOUBLINGS` times; what still fails is reported `.failed` with a warning. So are two
/// faces nearer each other than their chords tell apart (`Near`).
pub fn tessellate(allocator: std.mem.Allocator, body: *const Body, resolution: tolerance.Resolution, options: diagnostics.Options, diag: *Diagnostics) Error!Mesh {
    return tessellateWithin(allocator, body, resolution, Budget.unbounded, options, diag);
}

/// As `tessellate`, within `budget`: the mesh is `provisional` when a cap cut it short.
pub fn tessellateWithin(allocator: std.mem.Allocator, body: *const Body, resolution: tolerance.Resolution, budget: Budget, options: diagnostics.Options, diag: *Diagnostics) Error!Mesh {
    try options.checkCancel();
    const doublings = try allocator.alloc(u8, body.edges.items.len);
    defer allocator.free(doublings);
    @memset(doublings, 0);
    const face_doublings = try allocator.alloc([2]u8, body.faces.items.len);
    defer allocator.free(face_doublings);
    @memset(face_doublings, .{ 0, 0 });
    // The edges whose arcs are cut to clear one another (`apart`), and those cut since the last mesh
    var clear: Clear = .{ .asked = try allocator.alloc(bool, body.edges.items.len), .thin = &.{}, .cut = &.{} };
    defer allocator.free(clear.asked);
    @memset(clear.asked, false);
    clear.thin = try allocator.alloc(bool, body.edges.items.len);
    defer allocator.free(clear.thin);
    @memset(clear.thin, false);
    clear.cut = try allocator.alloc(bool, body.edges.items.len);
    defer allocator.free(clear.cut);
    var near: Near = .{ .most = budget.triangles_for_walls };
    defer near.deinit(allocator);
    var round: u8 = 0;
    while (true) : (round += 1) {
        var attempt = Diagnostics.init(allocator);
        defer attempt.deinit();
        var mesh = build(allocator, body, resolution, .{ .edges = doublings, .faces = face_doublings, .clear = .{ .asked = clear.asked, .thin = clear.thin } }, &near, budget, options, &attempt) catch |err| {
            // What it was refused for is the caller's to read
            for (attempt.findings.items) |finding| try diag.add(finding);
            return err;
        };
        errdefer mesh.deinit(allocator);
        var refined = false;
        try clear.ask(allocator, body, &mesh, &near, diag);
        if (round < edges_mod.MAX_DOUBLINGS) {
            for (mesh.faces) |range| {
                // A failed face, or one with a lens thinner than its chords (on a solid its
                // two sides would collapse onto one quad): cut where its chords come inside one
                // another, and its curved edges refined where none does
                if (range.status == .ok and !range.spikes_pruned) continue;
                if (try clear.isCut(body, range.face, diag) or try refineCurved(body, range.face, doublings, diag)) refined = true;
            }
            if (try refineDoubled(allocator, body, &mesh, doublings)) refined = true;
        }
        if (round < NEAR_ROUNDS) {
            // Two faces whose meshes cross, or are nearer or farther apart than the faces.
            // A budget's mesh takes no finer one: it says what it does not keep
            if (!refined and !mesh.provisional and try near.refine(allocator, body, &clear, doublings, face_doublings, diag)) refined = true;
        }
        if (!refined) {
            for (attempt.findings.items) |finding| try diag.add(finding);
            // A lens still thinner than its chords past the last refinement is flat in the
            // face's mesh, or left out of it (on a solid its two sides one quad there): said, not silent
            // (the mesher audit, 2026-11-22)
            for (mesh.faces) |range| {
                if (range.spikes_pruned) try diag.warn(.{ .code = .limit_exceeded, .entity = .of(.face, @backingInt(range.face)), .label = "the refinements of a face's lens thinner than its chords (flat in the mesh, or left out)", .measured = @floatFromInt(round), .threshold = @floatFromInt(edges_mod.MAX_DOUBLINGS) });
            }
            if (near.faults.items.len > 0) {
                const fault = walls.worst(near.faults.items);
                const face = near.sheets.items[fault.sheets[0]].face;
                try diag.warn(switch (fault.what) {
                    .crossing => .{ .code = .limit_exceeded, .entity = .of(.face, @backingInt(face)), .label = "the refinements of two faces near each other whose meshes cross", .measured = @floatFromInt(round), .threshold = @floatFromInt(NEAR_ROUNDS) },
                    .wall => .{ .code = .limit_exceeded, .entity = .of(.face, @backingInt(face)), .label = "the share of a wall's thickness its two faces' chords change", .measured = fault.off, .threshold = fault.allowed },
                    .gap => .{ .code = .limit_exceeded, .entity = .of(.face, @backingInt(face)), .label = "the share of a gap's width its two faces' chords change", .measured = fault.off, .threshold = fault.allowed },
                });
                mesh.walls_off = .{ .faces = .{ face, near.sheets.items[fault.sheets[1]].face }, .what = fault.what, .off = fault.off, .allowed = fault.allowed };
            }
            return mesh;
        }
        mesh.deinit(allocator);
    }
}

/// The arcs cut where their chords come inside other edges (`apart`).
const Clear = struct {
    /// The edges of every face yet that was broken or in another's way.
    asked: []bool,
    /// Those of them of two faces the wall or the gap between which the chords changed.
    thin: []bool,
    /// Those of them a chord of the last mesh is to be cut on.
    cut: []bool,

    /// Reads the last mesh: adds the edges of its broken faces and of those in each other's way.
    fn ask(self: *Clear, allocator: std.mem.Allocator, body: *const Body, mesh: *const Mesh, near: *const Near, diag: *Diagnostics) Error!void {
        @memset(self.cut, false);
        var any = false;
        for (mesh.faces) |range| if (range.status == .failed or range.spikes_pruned) {
            try add(self.asked, body, range.face, diag);
            any = true;
        };
        for (near.faults.items) |fault| for (fault.sheets) |i| {
            try add(self.asked, body, near.sheets.items[i].face, diag);
            if (fault.what != .crossing) try add(self.thin, body, near.sheets.items[i].face, diag);
            any = true;
        };
        if (!any) return;
        var points: std.ArrayList(Vec3) = .empty;
        defer points.deinit(allocator);
        const starts = try allocator.alloc(u32, body.edges.items.len + 1);
        defer allocator.free(starts);
        @memset(starts, 0);
        for (mesh.edges) |range| starts[@backingInt(range.edge) + 1] = range.count;
        for (starts[1..], starts[0 .. starts.len - 1]) |*to, from| to.* += from;
        try points.resize(allocator, starts[starts.len - 1]);
        for (mesh.edges) |range| for (mesh.verticesOf(range), points.items[starts[@backingInt(range.edge)]..][0..range.count]) |v, *p| {
            p.* = mesh.positions[v];
        };
        var places: std.ArrayList(apart.Place) = .empty;
        defer places.deinit(allocator);
        try apart.find(allocator, body, .{ .points = points.items, .starts = starts }, self.asked, self.thin, &places);
        for (places.items) |place| self.cut[place.edge] = true;
    }

    fn add(edges: []bool, body: *const Body, f: types.FaceIndex, diag: *Diagnostics) Error!void {
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            var coedges = traverse.Coedges.init(body, l);
            while (coedges.next() catch return corrupt(diag)) |c| edges[@backingInt(body.coedge(c).edge)] = true;
        }
    }

    /// Whether an edge of face `f` is cut in the next mesh.
    fn isCut(self: *const Clear, body: *const Body, f: types.FaceIndex, diag: *Diagnostics) Error!bool {
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            var coedges = traverse.Coedges.init(body, l);
            while (coedges.next() catch return corrupt(diag)) |c| if (self.cut[@backingInt(body.coedge(c).edge)]) return true;
        }
        return false;
    }
};

/// How often each edge's points and each face's own lines, `u` and `v`, are doubled.
const Refinement = struct {
    edges: []const u8,
    faces: []const [2]u8,
    /// The edges whose arcs are cut to clear one another (`Clear`).
    clear: edges_mod.Clear,
};

/// The faces near each other whose meshes are not (`walls.find`), of the last mesh built.
const Near = struct {
    faults: std.ArrayList(walls.Fault) = .empty,
    sheets: std.ArrayList(walls.Sheet) = .empty,
    /// The most triangles to refine on from: by the first mesh asked.
    most: usize,

    fn deinit(self: *Near, allocator: std.mem.Allocator) void {
        self.faults.deinit(allocator);
        self.sheets.deinit(allocator);
    }

    fn ask(self: *Near, allocator: std.mem.Allocator, body: *const Body, resolution: tolerance.Resolution, b: *const Builder) Error!void {
        const first = self.sheets.items.len == 0;
        if (first) self.most = @max(self.most, MAX_NEAR_GROWTH * b.triangles.items.len);
        for (b.faces.items, 0..) |range, i| {
            if (first) try self.sheets.append(allocator, sheetOf(body, resolution, b, range));
            // A budget's chords are longer than the resolution's
            if (b.provisional) self.sheets.items[i] = sheetOf(body, resolution, b, range);
            self.sheets.items[i].first = range.first;
            self.sheets.items[i].count = range.count;
        }
        try walls.find(allocator, .{ .body = body, .positions = b.positions.items, .seen = b.positions.items, .triangles = b.triangles.items, .uv = b.triangle_uv.items, .sheets = self.sheets.items }, &self.faults);
    }

    fn sheetOf(body: *const Body, resolution: tolerance.Resolution, b: *const Builder, range: FaceRange) walls.Sheet {
        const face = body.face(range.face);
        const surface = body.geometry.surface(face.surface);
        var bow: f64 = 0;
        var round: f64 = 0;
        var keeps: f64 = 1;
        const box = face.uv_box;
        for (circleRadii(surface, box), 0..) |r, axis| {
            if (!(r > 0)) continue;
            var turn = @min(TWO_PI / @as(f64, @floatFromInt(resolution.segmentsFor(r))), box.max[axis] - box.min[axis]);
            if (b.provisional) turn = @min(@max(turn, widestOf(b, range, axis)), std.math.pi);
            const own = r * (1 - @cos(turn / 2));
            bow += own;
            if (axis == 0) round = own;
            keeps *= @cos(turn / 2);
        }
        if (kindOf(surface) == .free_form) {
            var longest: f64 = 0;
            for (b.triangles.items[range.first..][0..range.count]) |t| for (0..3) |k| {
                longest = @max(longest, vec.distance(b.positions.items[t[k]], b.positions.items[t[(k + 1) % 3]]));
            };
            bow = @max(bow, resolution.chordBow(longest));
        }
        var exact = kindOf(surface) == .planar;
        if (exact) {
            var loops = traverse.Loops.init(body, range.face);
            walk: while (loops.next() catch null) |l| {
                var coedges = traverse.Coedges.init(body, l);
                while (coedges.next() catch null) |c| if (body.geometry.curve(body.edge(body.coedge(c).edge).curve) != .line) {
                    exact = false;
                    break :walk;
                };
            }
        }
        return .{ .face = range.face, .first = range.first, .count = range.count, .bow = bow, .round = round, .keeps = keeps, .exact = exact };
    }

    /// The farthest a triangle of the face goes along `u` (axis 0) or `v`.
    fn widestOf(b: *const Builder, range: FaceRange, axis: usize) f64 {
        var widest: f64 = 0;
        for (b.triangle_uv.items[range.first..][0..range.count]) |t| widest = @max(widest, @max(t[0][axis], @max(t[1][axis], t[2][axis])) - @min(t[0][axis], @min(t[1][axis], t[2][axis])));
        return widest;
    }

    /// Refines the faces of every fault once: the directions their chords err in (`Fault.refine`),
    /// two planar faces by their curved edges. The edges along a direction are cut as fine as the
    /// face. Whether any was refined: not past `edges.MAX_DOUBLINGS`, nor
    /// where the mesh would have far more triangles than `most`.
    fn refine(self: *Near, allocator: std.mem.Allocator, body: *const Body, clear: *const Clear, doublings: []u8, face_doublings: [][2]u8, diag: *Diagnostics) Error!bool {
        if (self.faults.items.len == 0) return false;
        const wanted = try allocator.alloc(Wanted, self.sheets.items.len);
        defer allocator.free(wanted);
        @memset(wanted, .{});
        var any = false;
        for (self.faults.items) |fault| {
            // Chords cut to clear one another cross no more, however coarse
            var cut = false;
            for (fault.sheets) |i| if (try clear.isCut(body, self.sheets.items[i].face, diag)) {
                cut = true;
            };
            any = any or cut;
            if (cut) continue;
            var turned = false;
            for (fault.sheets, fault.refine) |i, way| for (way, &wanted[i].lines) |yes, *w| if (yes) {
                w.* = true;
                turned = true;
            };
            if (!turned) for (fault.sheets) |i| {
                wanted[i].edges = true;
            };
        }
        if (self.tooMany(wanted)) return any;
        for (self.sheets.items, wanted) |s, w| {
            const have = &face_doublings[@backingInt(s.face)];
            for (have, w.lines) |*h, yes| if (yes and h.* < edges_mod.MAX_DOUBLINGS) {
                h.* += 1;
                any = true;
            };
            if (w.lines[0] or w.lines[1]) try refineAlong(body, s.face, have.*, doublings, diag);
            if (w.edges and try refineCurved(body, s.face, doublings, diag)) any = true;
        }
        return any;
    }

    /// Whether to double a sheet's own lines, `u` and `v`, and its curved edges alone.
    const Wanted = struct { lines: [2]bool = .{ false, false }, edges: bool = false };

    /// Whether the mesh would have more triangles than it may, refined so.
    fn tooMany(self: *const Near, wanted: []const Wanted) bool {
        var next: usize = 0;
        for (self.sheets.items, wanted) |s, w| {
            next += @as(usize, s.count) << (@as(u2, @intFromBool(w.lines[0])) + @intFromBool(w.lines[1]));
        }
        return next > NEAR_ROUND *| self.most;
    }

    /// The curved edges of face `f` that run along `u`, and along `v`, cut at least as fine as
    /// the face's own lines there: by its pcurve's reach each way, lengths on the surface.
    fn refineAlong(body: *const Body, f: types.FaceIndex, to: [2]u8, doublings: []u8, diag: *Diagnostics) Error!void {
        const face = body.face(f);
        const scale = isometricScale(body.geometry.surface(face.surface), face.uv_box);
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            var coedges = traverse.Coedges.init(body, l);
            while (coedges.next() catch return corrupt(diag)) |c| {
                const coedge = body.coedge(c);
                const e = body.edge(coedge.edge);
                if (e.flags.degenerate or coedge.pcurve.isNone() or body.geometry.curve(e.curve) == .line) continue;
                var box = geometry.Box2.empty;
                for ([_]f64{ e.t0, (e.t0 + e.t1) / 2, e.t1 }) |t| box.grow(body.geometry.pcurve(coedge.pcurve).eval(t));
                const reach = scaledBy(box.size(), scale);
                for (reach, to) |r, d| if (r >= ALONG * @max(reach[0], reach[1])) {
                    const have = &doublings[@backingInt(coedge.edge)];
                    have.* = @max(have.*, d);
                };
            }
        }
    }
};

/// Refines every curved edge of face `f` once more (a circle's grid doubled, a free-form
/// edge's certified spans halved, `edges.discretizeRefined`); whether it had any to refine. An
/// ellipse's or a spline's chord bows up to `Resolution.chordBow` off it and can cross a
/// hole or a neighbour the curve clears as an arc's can (an elliptic plate with a square
/// hole 0.005 inside its rim failed at the default resolution, never refined: the mesher
/// audit, 2026-11-22).
fn refineCurved(body: *const Body, f: types.FaceIndex, doublings: []u8, diag: *Diagnostics) Error!bool {
    var any = false;
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        var coedges = traverse.Coedges.init(body, l);
        while (coedges.next() catch return corrupt(diag)) |c| {
            const e = body.coedge(c).edge;
            if (body.edge(e).flags.degenerate or body.geometry.curve(body.edge(e).curve) == .line) continue;
            const have = &doublings[@backingInt(e)];
            // Past the last doubling the mesh would be the same again
            if (have.* >= edges_mod.MAX_DOUBLINGS) continue;
            have.* += 1;
            any = true;
        }
    }
    return any;
}

/// Refines once more every curved edge that is one chord in `mesh` between the ends of another
/// edge that is one too: the two were one side of four triangles, the mesh of a lens turned part of
/// the way pinched along its middle seam, whose caps' refinement does not reach it. Whether any.
fn refineDoubled(allocator: std.mem.Allocator, body: *const Body, mesh: *const Mesh, doublings: []u8) Error!bool {
    for (mesh.edges) |range| {
        if (isBentChord(body, range)) break;
    } else return false;
    // How many edges are the one chord between two vertices
    var uses: std.AutoHashMapUnmanaged([2]u32, u32) = .empty;
    defer uses.deinit(allocator);
    for (mesh.edges) |range| {
        if (range.count != 2) continue;
        const entry = try uses.getOrPutValue(allocator, endsOf(mesh, range), 0);
        entry.value_ptr.* += 1;
    }
    var any = false;
    for (mesh.edges) |range| {
        if (!isBentChord(body, range) or uses.get(endsOf(mesh, range)).? == 1) continue;
        doublings[@backingInt(range.edge)] += 1;
        any = true;
    }
    return any;
}

/// Whether a curved edge is one chord in its mesh.
fn isBentChord(body: *const Body, range: EdgeRange) bool {
    return range.count == 2 and body.geometry.curve(body.edge(range.edge).curve) != .line;
}

/// The two mesh vertices an edge runs between, the lesser first.
fn endsOf(mesh: *const Mesh, range: EdgeRange) [2]u32 {
    const ids = mesh.verticesOf(range);
    return .{ @min(ids[0], ids[ids.len - 1]), @max(ids[0], ids[ids.len - 1]) };
}

/// The mesh vertices of a vertex or an edge where solids touch, for each solid after the first
/// that uses it: a copy at the same place, or one mesh edge is of four triangles. Two cubes sharing
/// an edge need their own vertices (research/manifold-parity.md), and two rings that hold one circle
/// its inner points too (find qr).
const Others = struct {
    /// By vertex and solid, its mesh vertex.
    vertices: Copies = .empty,
    /// By edge and solid, where its interior points start.
    edges: Copies = .empty,

    const Copies = std.AutoHashMapUnmanaged([2]u32, u32);

    fn deinit(self: *Others, allocator: std.mem.Allocator) void {
        self.vertices.deinit(allocator);
        self.edges.deinit(allocator);
    }

    /// Finds them by the coedges, in their order, and appends their places to `positions`.
    fn fill(self: *Others, allocator: std.mem.Allocator, body: *const Body, solids: *const overlap.Solids, edge_points: *const edges_mod.EdgePoints, positions: *std.ArrayList(Vec3)) Error!void {
        const first = try allocator.alloc(u32, body.vertices.items.len + body.edges.items.len);
        defer allocator.free(first);
        @memset(first, overlap.NO_SOLID);
        const first_on_vertex = first[0..body.vertices.items.len];
        const first_on_edge = first[body.vertices.items.len..];
        for (body.coedges.items, 0..) |c, i| {
            if (c.tombstone) continue;
            const v = body.coedgeStart(types.CoedgeIndex.of(i));
            const solid = solids.owner[@backingInt(body.face(body.loop(c.loop).face).shell)];
            if (try isAnother(allocator, first_on_vertex, &self.vertices, @backingInt(v), solid, positions)) try positions.append(allocator, body.point(v));
            if (body.edge(c.edge).flags.degenerate) continue;
            const pts = edge_points.of(c.edge);
            if (pts.len > 2 and try isAnother(allocator, first_on_edge, &self.edges, @backingInt(c.edge), solid, positions)) try positions.appendSlice(allocator, pts[1 .. pts.len - 1]);
        }
    }

    /// Whether `solid` uses entity `index` after another and is met there first: its copy is then
    /// noted as the next of `positions`.
    fn isAnother(allocator: std.mem.Allocator, first: []u32, copies: *Copies, index: u32, solid: u32, positions: *const std.ArrayList(Vec3)) Error!bool {
        if (first[index] == overlap.NO_SOLID) first[index] = solid;
        if (first[index] == solid) return false;
        const entry = try copies.getOrPut(allocator, .{ index, solid });
        if (!entry.found_existing) entry.value_ptr.* = @intCast(positions.items.len);
        return !entry.found_existing;
    }
};

/// How a face is meshed, by its surface: projected flat; gridded between its edges on the
/// circle grids; gridded and refined where the surface stands off the mesh.
const Kind = enum { planar, curved, free_form };

fn kindOf(surface: surfaces.Surface) Kind {
    return switch (surface) {
        .plane => .planar,
        .cylinder, .cone, .sphere, .torus => .curved,
        .extrusion, .revolution, .nurbs => .free_form,
    };
}

/// The mesh under construction: the vertices so far and one face's rings.
const Builder = struct {
    allocator: std.mem.Allocator,
    body: *const Body,
    edge_points: *const edges_mod.EdgePoints,
    refinement: Refinement,
    positions: std.ArrayList(Vec3) = .empty,
    /// Each body vertex's mesh vertex (`NONE` when tombstoned): for the first solid that
    /// uses it, where solids touch.
    vertex_id: []u32,
    /// Where each edge's interior points start among the mesh vertices: the first solid's that
    /// uses it, where solids touch.
    interior_start: []u32,
    /// Where solids touch: each shell's solid (`overlap.Solids`), and what each solid after the
    /// first has of its own. Null for one solid.
    solids: ?*const overlap.Solids = null,
    others: ?*const Others = null,
    triangles: std.ArrayList([3]u32) = .empty,
    /// Each triangle's corners on its face's surface (`walls.View.uv`).
    triangle_uv: std.ArrayList([3]Vec2) = .empty,
    faces: std.ArrayList(FaceRange) = .empty,
    /// The current face's loops in UV, their mesh vertices, and where each ring starts.
    ring_uv: std.ArrayList(Vec2) = .empty,
    ring_id: std.ArrayList(u32) = .empty,
    /// Whether each ring point's step to the next is one no refinement cuts (`isFinest`).
    ring_finest: std.ArrayList(bool) = .empty,
    starts: std.ArrayList(u32) = .empty,
    /// Scratch: a loop's points before its slits are taken out, the edge each one's step
    /// runs along, and the rings `triangulate.splitSlits` makes of it.
    loop_uv: std.ArrayList(Vec2) = .empty,
    loop_id: std.ArrayList(u32) = .empty,
    loop_step: std.ArrayList(u32) = .empty,
    loop_finest: std.ArrayList(bool) = .empty,
    loop_order: std.ArrayList(u32) = .empty,
    loop_split: std.ArrayList(u32) = .empty,
    /// Scratch: the rings scaled near-isometric, the interior points, their mesh vertices.
    scaled: std.ArrayList(Vec2) = .empty,
    extra: std.ArrayList(Vec2) = .empty,
    extra_scaled: std.ArrayList(Vec2) = .empty,
    extra_id: std.ArrayList(u32) = .empty,
    grid_u: std.ArrayList(f64) = .empty,
    grid_v: std.ArrayList(f64) = .empty,
    /// Scratch: the resolution's own lines of a face (`naturalGrid`).
    own_u: std.ArrayList(f64) = .empty,
    own_v: std.ArrayList(f64) = .empty,
    /// The current face's cap on interior points, and whether any cap cut the mesh.
    face_cap: usize = std.math.maxInt(usize),
    provisional: bool = false,
    /// Where the current face's triangles start: its rings' folds are the first (`pruneSpikes`).
    face_first: u32 = 0,
    /// Whether the current face's rings had a spike pruned that a finer mesh may resolve.
    spiked: bool = false,
    /// Whether the current face has a degenerate edge, a pole or an apex (`besidePole`).
    poled: bool = false,

    fn deinit(self: *Builder) void {
        self.positions.deinit(self.allocator);
        self.triangles.deinit(self.allocator);
        self.triangle_uv.deinit(self.allocator);
        self.faces.deinit(self.allocator);
        self.ring_uv.deinit(self.allocator);
        self.ring_id.deinit(self.allocator);
        self.ring_finest.deinit(self.allocator);
        self.starts.deinit(self.allocator);
        self.loop_uv.deinit(self.allocator);
        self.loop_id.deinit(self.allocator);
        self.loop_step.deinit(self.allocator);
        self.loop_finest.deinit(self.allocator);
        self.loop_order.deinit(self.allocator);
        self.loop_split.deinit(self.allocator);
        self.scaled.deinit(self.allocator);
        self.extra.deinit(self.allocator);
        self.extra_scaled.deinit(self.allocator);
        self.extra_id.deinit(self.allocator);
        self.grid_u.deinit(self.allocator);
        self.grid_v.deinit(self.allocator);
        self.own_u.deinit(self.allocator);
        self.own_v.deinit(self.allocator);
    }

    /// Body vertex `v`'s mesh vertex in the solid of shell `s`.
    fn idOf(self: *const Builder, v: types.VertexIndex, s: types.ShellIndex) u32 {
        const others = self.others orelse return self.vertex_id[@backingInt(v)];
        return others.vertices.get(.{ @backingInt(v), self.solids.?.owner[@backingInt(s)] }) orelse self.vertex_id[@backingInt(v)];
    }

    /// The mesh vertex of point `k` of edge `e`, of `count` with its ends, in the solid of shell
    /// `s`: the one owner of an edge's points as mesh vertices.
    fn idOnEdge(self: *const Builder, e: types.EdgeIndex, k: usize, count: usize, s: types.ShellIndex) u32 {
        const edge = self.body.edge(e);
        if (k == 0) return self.idOf(edge.start, s);
        if (k == count - 1) return self.idOf(edge.end, s);
        const first = self.interior_start[@backingInt(e)];
        const start = if (self.others) |others| others.edges.get(.{ @backingInt(e), self.solids.?.owner[@backingInt(s)] }) orelse first else first;
        return start + @as(u32, @intCast(k - 1));
    }

    /// The face's loops as rings in UV (`ring_uv`, `ring_id`, `starts`): each coedge's
    /// points the coedge's way, its last left to the next coedge, through the pcurve at
    /// the points' parameters, or projected onto a plane; a degenerate edge (a pole, an
    /// apex) its pcurve's start, so the ring runs along the pole line. A loop's spurs and
    /// slits (an edge it runs both ways, where another solid touches the face along a
    /// line; not a seam, whose two sides lie apart in UV) bound nothing and are taken out
    /// (`triangulate.splitSlits`), spikes pruned, rings of fewer than three points left
    /// out, every ring counter-clockwise about the face's outward normal.
    fn collectRings(self: *Builder, f: types.FaceIndex, surface: surfaces.Surface, scale: Vec2, resolution: tolerance.Resolution, diag: *Diagnostics) Error!void {
        const body = self.body;
        const face = body.face(f);
        const shell = face.shell;
        self.ring_uv.clearRetainingCapacity();
        self.ring_id.clearRetainingCapacity();
        self.ring_finest.clearRetainingCapacity();
        self.starts.clearRetainingCapacity();
        self.spiked = false;
        self.poled = false;
        self.face_first = @intCast(self.triangles.items.len);
        try self.starts.append(self.allocator, 0);
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            self.loop_uv.clearRetainingCapacity();
            self.loop_id.clearRetainingCapacity();
            self.loop_step.clearRetainingCapacity();
            self.loop_finest.clearRetainingCapacity();
            var coedges = traverse.Coedges.init(body, l);
            while (coedges.next() catch return corrupt(diag)) |c| {
                const coedge = body.coedge(c);
                const e = body.edge(coedge.edge);
                const along = if (e.flags.seam) triangulate.NOT_A_SLIT else @backingInt(coedge.edge);
                if (e.flags.degenerate) {
                    self.poled = true;
                    if (coedge.pcurve.isNone()) continue;
                    const t = if (coedge.same_sense) e.t0 else e.t1;
                    try self.loop_uv.append(self.allocator, body.geometry.pcurve(coedge.pcurve).eval(t));
                    try self.loop_id.append(self.allocator, self.idOf(e.start, shell));
                    try self.loop_step.append(self.allocator, along);
                    try self.loop_finest.append(self.allocator, true);
                    continue;
                }
                const pts = self.edge_points.of(coedge.edge);
                const params = self.edge_points.paramsOf(coedge.edge);
                const curve = body.geometry.curve(e.curve);
                for (0..pts.len - 1) |step| {
                    const k = if (coedge.same_sense) step else pts.len - 1 - step;
                    const id = self.idOnEdge(coedge.edge, k, pts.len, shell);
                    const uv = if (coedge.pcurve.isNone()) surface.project(pts[k], body.tol.approx, geometry.PROJECT_STEPS) else body.geometry.pcurve(coedge.pcurve).eval(params[k]);
                    try self.loop_uv.append(self.allocator, uv);
                    try self.loop_id.append(self.allocator, id);
                    try self.loop_step.append(self.allocator, along);
                    const next = if (coedge.same_sense) k + 1 else k - 1;
                    try self.loop_finest.append(self.allocator, edges_mod.isFinest(curve, e.t1 - e.t0, params[k], params[next], resolution, self.body.tol.zone));
                }
            }
            self.loop_order.clearRetainingCapacity();
            self.loop_split.clearRetainingCapacity();
            try triangulate.splitSlits(self.allocator, self.loop_id.items, self.loop_step.items, &self.loop_order, &self.loop_split);
            for (self.loop_split.items, 0..) |from, r| {
                const to = if (r + 1 < self.loop_split.items.len) self.loop_split.items[r + 1] else self.loop_order.items.len;
                const ring_start = self.ring_uv.items.len;
                for (self.loop_order.items[from..to]) |k| {
                    try self.ring_uv.append(self.allocator, self.loop_uv.items[k]);
                    try self.ring_id.append(self.allocator, self.loop_id.items[k]);
                    try self.ring_finest.append(self.allocator, self.loop_finest.items[k]);
                }
                try self.finishRing(face.same_sense, scale, ring_start);
            }
        }
    }

    /// The ring from `ring_start` to the end of `ring_uv` and `ring_id`, a loop's or a
    /// part of one between its slits: its spikes pruned, left out when fewer than three
    /// points are left, run counter-clockwise, and its end recorded in `starts`.
    fn finishRing(self: *Builder, same_sense: bool, scale: Vec2, ring_start: usize) Error!void {
        // A lens thinner than its chords (a line and a slight arc between two vertices, the
        // arc's polyline fallen onto the line; two arcs from one vertex to points of one
        // line, their chords fallen onto it) is a spike of no area in the polygon: pruned,
        // its area within the chords' error, and the face's arcs refined. A ring that is
        // all spike at this resolution is left out
        if (try self.pruneSpikes(scale, ring_start)) self.spiked = true;
        if (self.ring_uv.items.len - ring_start < 3) {
            if (self.ring_uv.items.len > ring_start) self.spiked = true;
            self.ring_uv.shrinkRetainingCapacity(ring_start);
            self.ring_id.shrinkRetainingCapacity(ring_start);
            self.ring_finest.shrinkRetainingCapacity(ring_start);
            return;
        }
        // Loops run counter-clockwise in UV about the surface's normal (`du × dv`) when the
        // outward normal is the surface's; the triangulator wants them so
        if (!same_sense) {
            std.mem.reverse(Vec2, self.ring_uv.items[ring_start..]);
            std.mem.reverse(u32, self.ring_id.items[ring_start..]);
        }
        try self.starts.append(self.allocator, @intCast(self.ring_uv.items.len));
    }

    /// Removes every spike from the ring at `start`, a point where the ring turns back on
    /// itself: one whose neighbours are one mesh vertex goes with the step back; one whose
    /// neighbours lie along one ray from it to rounding (`foldAt`) goes alone, the ring
    /// running on from the one neighbour to the other along that ray. Again until none is
    /// left (a spike of several steps shrinks from its tip). Whether any was that a finer
    /// mesh may resolve.
    ///
    /// One of the second kind whose two steps no refinement cuts (`edges.isFinest`) is none,
    /// nor is a point one place with its neighbour (`Fold.point`): it is a lens as thin as it
    /// is, two arcs tangent at the tip with a point each, a circle's seam or its grid's, a few
    /// zones on. Its area is nothing to rounding and stays in the mesh as the triangle of the
    /// tip and its neighbours, which the faces beside it share their sides with. Refined for it, a crescent came to 17,222 triangles for 84, its caps open
    /// at the tip all the same (find nn).
    fn pruneSpikes(self: *Builder, scale: Vec2, start: usize) Error!bool {
        const zone = self.body.tol.zone;
        var any = false;
        var pruned = true;
        while (pruned) {
            pruned = false;
            const ids = self.ring_id.items[start..];
            const uvs = self.ring_uv.items[start..];
            const finest = self.ring_finest.items[start..];
            const n = ids.len;
            if (n < 3) return any;
            var size: f64 = 0;
            for (uvs) |p| size = @max(size, @abs(p[0]) * scale[0], @abs(p[1]) * scale[1]);
            var i: usize = 0;
            while (i < n) : (i += 1) {
                const before = (i + n - 1) % n;
                const after = (i + 1) % n;
                if (ids[before] != ids[after]) {
                    const fold = foldAt(scaledBy(uvs[before], scale), scaledBy(uvs[i], scale), scaledBy(uvs[after], scale), size, zone);
                    if (fold == .none) continue;
                    any = any or !(fold == .point or (finest[before] and finest[i]));
                    try self.addTriangle(.{ ids[before], ids[i], ids[after] }, NO_UV);
                    finest[before] = finest[before] and finest[i];
                    self.dropPoint(start + i);
                } else {
                    // Drop the tip `i` and the step back to `before`: the later index first
                    any = true;
                    finest[before] = finest[after];
                    self.dropPoint(start + @max(i, after));
                    self.dropPoint(start + @min(i, after));
                }
                pruned = true;
                break;
            }
        }
        return any;
    }

    fn addTriangle(self: *Builder, t: [3]u32, uv: [3]Vec2) Error!void {
        try self.triangles.append(self.allocator, t);
        try self.triangle_uv.append(self.allocator, uv);
    }

    fn dropPoint(self: *Builder, at: usize) void {
        _ = self.ring_uv.orderedRemove(at);
        _ = self.ring_id.orderedRemove(at);
        _ = self.ring_finest.orderedRemove(at);
    }

    /// The interior points of a curved face: the tensor grid of the rings' distinct `u`
    /// and `v` values and the resolution's parameter lines (`naturalGrid`), those inside
    /// the polygon and no nearer a ring's edge than the merge tolerance (`extra`,
    /// unscaled): the grid's own lines hold the boundary's points, and two edges' ends
    /// agree only to rounding (a seam's end parameter against a circle's pcurve height),
    /// so a candidate a few ulps inside an edge is the boundary's, not a sliver's.
    fn collectInterior(self: *Builder, surface: surfaces.Surface, box: geometry.Box2, resolution: tolerance.Resolution, doublings: [2]u8, scale: Vec2, diag: *Diagnostics) Error!void {
        self.extra.clearRetainingCapacity();
        self.grid_u.clearRetainingCapacity();
        self.grid_v.clearRetainingCapacity();
        for (self.ring_uv.items) |uv| {
            try self.grid_u.append(self.allocator, uv[0]);
            try self.grid_v.append(self.allocator, uv[1]);
        }
        distinct(&self.grid_u);
        distinct(&self.grid_v);
        self.own_u.clearRetainingCapacity();
        self.own_v.clearRetainingCapacity();
        try naturalGrid(self.allocator, surface, box, resolution, self.body.tol.zone, doublings, &self.own_u, &self.own_v, diag);
        // The rings' lines multiply, as the square of a trimmed face's outline and by up to
        // 2^`edges.MAX_DOUBLINGS` each way where a neighbour had its edges refined: past the
        // limit fewer of them, and the surface's own all the same. Every point of the edges is
        // the polygon's anyway
        while ((self.grid_u.items.len + self.own_u.items.len) * (self.grid_v.items.len + self.own_v.items.len) > MAX_FACE_POINTS and self.grid_u.items.len + self.grid_v.items.len > 2) {
            thin(&self.grid_u, 2);
            thin(&self.grid_v, 2);
        }
        try self.grid_u.appendSlice(self.allocator, self.own_u.items);
        try self.grid_v.appendSlice(self.allocator, self.own_v.items);
        distinct(&self.grid_u);
        distinct(&self.grid_v);
        // Under a budget, both grids thinned alike until their product fits the cap
        if (self.grid_u.items.len * self.grid_v.items.len > self.face_cap) {
            const step: usize = @intFromFloat(@ceil(@sqrt(@as(f64, @floatFromInt(self.grid_u.items.len * self.grid_v.items.len)) / @as(f64, @floatFromInt(@max(self.face_cap, 1))))));
            thin(&self.grid_u, step);
            thin(&self.grid_v, step);
            self.provisional = true;
        }
        const polygon: triangulate.Polygon = .{ .points = self.scaled.items, .starts = self.starts.items };
        var extent = geometry.Box2.empty;
        for (self.scaled.items) |p| extent.grow(p);
        const near = GRID_MERGE * vec.distance2(extent.min, extent.max);
        const across = self.grid_u.items.len;
        const xs = try self.allocator.alloc(f64, across);
        defer self.allocator.free(xs);
        for (xs, self.grid_u.items) |*x, u| x.* = u * scale[0];
        const holds = try self.allocator.alloc(bool, across * self.grid_v.items.len);
        defer self.allocator.free(holds);
        var rows = try within.Rows.init(self.allocator, polygon, near);
        defer rows.deinit();
        for (self.grid_v.items, 0..) |v, j| try rows.row(v * scale[1], xs, holds[j * across ..][0..across]);
        for (self.grid_u.items, 0..) |u, i| {
            for (self.grid_v.items, 0..) |v, j| {
                if (holds[j * across + i]) try self.extra.append(self.allocator, .{ u, v });
            }
        }
    }

    /// The mesh vertex of triangle corner `index` of the current face: a ring's point, or
    /// an interior point of `surface`, evaluated and added on first use.
    fn vertexOf(self: *Builder, index: u32, surface: surfaces.Surface) Error!u32 {
        const n_ring: u32 = @intCast(self.ring_id.items.len);
        if (index < n_ring) return self.ring_id.items[index];
        const k = index - n_ring;
        if (self.extra_id.items[k] == NONE) {
            self.extra_id.items[k] = @intCast(self.positions.items.len);
            const uv = self.extra.items[k];
            try self.positions.append(self.allocator, surface.eval(uv[0], uv[1]));
        }
        return self.extra_id.items[k];
    }

    /// Triangulates the current face's rings (with `extra` interior points when curved)
    /// and appends its triangles, turned to the face's outward normal; a triangle with two
    /// corners at one mesh vertex (along a pole) is dropped. A free-form face (an
    /// extrusion, a revolution, a NURBS patch, whose grid is the knots' and the generator's
    /// chords) is refined where a link's or a triangle's midpoint on the surface stands off
    /// the mesh by more than a chord of that length may bow: the midpoint joins the
    /// interior points and the face is triangulated again, `MAX_REFINE_ROUNDS` times at
    /// most and `MAX_FACE_POINTS` points at most. The face's range.
    fn meshFace(self: *Builder, f: types.FaceIndex, kind: Kind, surface: surfaces.Surface, scale: Vec2, resolution: tolerance.Resolution, diag: *Diagnostics) Error!FaceRange {
        const face = self.body.face(f);
        const doublings = self.refinement.faces[@backingInt(f)];
        const first = self.face_first;
        // No ring left: the folds alone (`pruneSpikes`)
        if (self.starts.items.len < 2) return .{ .face = f, .first = first, .count = @intCast(self.triangles.items.len - first), .status = .ok };
        const points = if (kind == .planar) self.ring_uv.items else self.scaled.items;
        const polygon: triangulate.Polygon = .{ .points = points, .starts = self.starts.items };
        // What a chord may bow is a share of its length (`Resolution.chordBow`), so a doubling of the
        // grid halves it; a link between two rings' points may span two steps, so the first asks no
        // more: held to one step, or quartered, every such link got its middle, and those links theirs
        // (an extruded lens: 1,003,536 triangles for 804; a notch: 1,378,056)
        const share = std.math.ldexp(@as(f64, 1), -@as(i32, @max(doublings[0], doublings[1]) -| 1));
        var round: usize = 0;
        while (true) : (round += 1) {
            self.extra_scaled.clearRetainingCapacity();
            for (self.extra.items) |uv| try self.extra_scaled.append(self.allocator, scaledBy(uv, scale));
            try self.extra_id.resize(self.allocator, self.extra.items.len);
            @memset(self.extra_id.items, NONE);
            var face_diag = Diagnostics.init(self.allocator);
            defer face_diag.deinit();
            const local = triangulate.triangulateWith(self.allocator, polygon, self.extra_scaled.items, &face_diag) catch |err| switch (err) {
                error.InvalidInput, error.LimitExceeded => {
                    const code = if (face_diag.first()) |finding| finding.code else .not_simple;
                    try diag.warn(.{ .code = code, .entity = .of(.face, @backingInt(f)), .label = "a face's polygon" });
                    try self.fanFill(face.same_sense);
                    return .{ .face = f, .first = first, .count = @intCast(self.triangles.items.len - first), .status = .failed, .reason = code };
                },
                else => return err,
            };
            defer self.allocator.free(local);
            if (kind == .free_form and round < MAX_REFINE_ROUNDS) {
                if (self.extra.items.len + self.ring_uv.items.len < @min(MAX_FACE_POINTS, self.face_cap)) {
                    if (try self.refineWhereOff(local, surface, resolution, share, scale)) continue;
                } else if (self.face_cap < MAX_FACE_POINTS) {
                    self.provisional = true;
                }
            }
            for (local) |t| {
                const a = try self.vertexOf(t[0], surface);
                const b = try self.vertexOf(t[1], surface);
                const c = try self.vertexOf(t[2], surface);
                if (a == b or b == c or a == c) continue;
                // Counter-clockwise in UV is about the surface's normal: turned over when
                // the face's outward normal is its opposite
                const at: [3]Vec2 = .{ self.uvOf(t[0]), self.uvOf(t[1]), self.uvOf(t[2]) };
                const uv = if (self.poled) besidePole(surface, at, self.body.tol.zone) else at;
                if (face.same_sense) try self.addTriangle(.{ a, b, c }, uv) else try self.addTriangle(.{ a, c, b }, .{ uv[0], uv[2], uv[1] });
            }
            return .{ .face = f, .first = first, .count = @intCast(self.triangles.items.len - first), .status = .ok };
        }
    }

    /// The UV of triangle corner `index` of the current face, unscaled.
    fn uvOf(self: *const Builder, index: u32) Vec2 {
        const n_ring: u32 = @intCast(self.ring_uv.items.len);
        return if (index < n_ring) self.ring_uv.items[index] else self.extra.items[index - n_ring];
    }

    /// Adds to `extra` the UV midpoint of every link, and the centroid of every triangle,
    /// whose point on the surface stands off the mesh by more than a chord of its length
    /// may bow (`Resolution.chordBow`); whether any was added. A midpoint on or near a
    /// ring's edge is the boundary's (its edge was cut by its own certified chords).
    fn refineWhereOff(self: *Builder, local: []const [3]u32, surface: surfaces.Surface, resolution: tolerance.Resolution, share: f64, scale: Vec2) Error!bool {
        const before = self.extra.items.len;
        var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
        defer seen.deinit(self.allocator);
        // Those that stand off, to be asked together whether the polygon holds them
        var asked: std.ArrayList(Vec2) = .empty;
        defer asked.deinit(self.allocator);
        const polygon: triangulate.Polygon = .{ .points = self.scaled.items, .starts = self.starts.items };
        var extent = geometry.Box2.empty;
        for (self.scaled.items) |p| extent.grow(p);
        const near = GRID_MERGE * vec.distance2(extent.min, extent.max);
        for (local) |t| {
            var corners: [3]Vec3 = undefined;
            var uvs: [3]Vec2 = undefined;
            for (0..3) |k| {
                uvs[k] = self.uvOf(t[k]);
                corners[k] = surface.eval(uvs[k][0], uvs[k][1]);
            }
            for (0..3) |k| {
                const i = t[k];
                const j = t[(k + 1) % 3];
                const key = (@as(u64, @min(i, j)) << 32) | @max(i, j);
                if ((try seen.getOrPut(self.allocator, key)).found_existing) continue;
                const mid_uv = vec.lerp2(uvs[k], uvs[(k + 1) % 3], 0.5);
                const chord = vec.distance(corners[k], corners[(k + 1) % 3]);
                const off = vec.distance(surface.eval(mid_uv[0], mid_uv[1]), vec.lerp(corners[k], corners[(k + 1) % 3], 0.5));
                if (off > share * resolution.chordBow(chord)) try asked.append(self.allocator, mid_uv);
            }
            const centre_uv = vec.scale2(vec.add2(vec.add2(uvs[0], uvs[1]), uvs[2]), 1.0 / 3.0);
            const centre = vec.scale(vec.add(vec.add(corners[0], corners[1]), corners[2]), 1.0 / 3.0);
            const longest = @max(vec.distance(corners[0], corners[1]), @max(vec.distance(corners[1], corners[2]), vec.distance(corners[2], corners[0])));
            const off = vec.distance(surface.eval(centre_uv[0], centre_uv[1]), centre);
            if (off > share * resolution.chordBow(longest)) try asked.append(self.allocator, centre_uv);
        }
        const points = try self.allocator.alloc(Vec2, asked.items.len);
        defer self.allocator.free(points);
        for (points, asked.items) |*p, uv| p.* = .{ uv[0] * scale[0], uv[1] * scale[1] };
        const holds = try self.allocator.alloc(bool, points.len);
        defer self.allocator.free(holds);
        try within.holdsEach(self.allocator, polygon, points, near, holds);
        for (asked.items, holds) |uv, held| if (held) try self.extra.append(self.allocator, uv);
        return self.extra.items.len > before;
    }

    /// The lenient fill of a face the triangulator refused: a fan of its outer ring from
    /// its first point (the holes left out; the triangles may overlap where the ring
    /// bends in), so the picture has no hole where the defect is.
    fn fanFill(self: *Builder, same_sense: bool) Error!void {
        const ids = self.ring_id.items[self.starts.items[0]..self.starts.items[1]];
        for (1..ids.len - 1) |i| {
            const a = ids[0];
            const b = ids[i];
            const c = ids[i + 1];
            if (a == b or b == c or a == c) continue;
            try self.addTriangle(if (same_sense) .{ a, b, c } else .{ a, c, b }, NO_UV);
        }
    }
};

fn build(allocator: std.mem.Allocator, body: *const Body, resolution: tolerance.Resolution, refinement: Refinement, near: *Near, budget: Budget, options: diagnostics.Options, diag: *Diagnostics) Error!Mesh {
    var edges_capped = false;
    var edge_points = try edges_mod.discretizeRefined(allocator, body, resolution, refinement.edges, refinement.clear, .{ .per_edge = budget.points_per_edge, .total = budget.points_per_body }, &edges_capped, diag);
    defer edge_points.deinit(allocator);

    const vertex_id = try allocator.alloc(u32, body.vertices.items.len);
    defer allocator.free(vertex_id);
    const interior_start = try allocator.alloc(u32, body.edges.items.len);
    defer allocator.free(interior_start);
    var b: Builder = .{ .allocator = allocator, .body = body, .edge_points = &edge_points, .refinement = refinement, .vertex_id = vertex_id, .interior_start = interior_start, .provisional = edges_capped };
    defer b.deinit();

    // Mesh vertices: the body's vertices first, then each edge's interior points
    for (body.vertices.items, vertex_id) |v, *id| {
        id.* = if (v.tombstone) NONE else @intCast(b.positions.items.len);
        if (!v.tombstone) try b.positions.append(allocator, body.geometry.point(v.point));
    }
    for (body.edges.items, 0..) |e, i| {
        interior_start[i] = @intCast(b.positions.items.len);
        if (e.flags.tombstone or e.flags.degenerate) continue;
        const pts = edge_points.of(types.EdgeIndex.of(i));
        try b.positions.appendSlice(allocator, pts[1 .. pts.len - 1]);
    }
    // Where solids touch, each after the first has its own
    var solids: ?overlap.Solids = if (body.counts().shells > 1) try overlap.Solids.init(allocator, body, options, diag) else null;
    defer if (solids) |*s| s.deinit(allocator);
    var others: Others = .{};
    defer others.deinit(allocator);
    if (solids) |*s| {
        try others.fill(allocator, body, s, &edge_points, &b.positions);
        b.solids = s;
        b.others = &others;
    }
    // The edges' polylines, as those vertices
    var edge_ranges: std.ArrayList(EdgeRange) = .empty;
    errdefer edge_ranges.deinit(allocator);
    var edge_vertices: std.ArrayList(u32) = .empty;
    errdefer edge_vertices.deinit(allocator);
    for (body.edges.items, 0..) |e, i| {
        const first: u32 = @intCast(edge_vertices.items.len);
        if (!e.flags.tombstone) {
            const shell = if (e.coedge == .none) types.ShellIndex.of(0) else body.face(body.loop(body.coedge(e.coedge).loop).face).shell;
            if (e.flags.degenerate) {
                try edge_vertices.append(allocator, b.idOf(e.start, shell));
            } else {
                const count = edge_points.of(types.EdgeIndex.of(i)).len;
                for (0..count) |k| try edge_vertices.append(allocator, b.idOnEdge(types.EdgeIndex.of(i), k, count, shell));
            }
        }
        try edge_ranges.append(allocator, .{ .edge = types.EdgeIndex.of(i), .first = first, .count = @intCast(edge_vertices.items.len - first), .regularity = e.regularity });
    }

    var shells = traverse.Shells.init(body);
    while (shells.next() catch return corrupt(diag)) |s| {
        var it = traverse.Faces.init(body, s);
        while (it.next() catch return corrupt(diag)) |f| {
            try options.checkCancel();
            const face = body.face(f);
            const surface = body.geometry.surface(face.surface);
            const kind = kindOf(surface);
            const scale = if (kind == .planar) Vec2{ 1, 1 } else isometricScale(surface, face.uv_box);
            try b.collectRings(f, surface, scale, resolution, diag);
            b.extra.clearRetainingCapacity();
            if (kind != .planar) {
                // The face's share of the body's budget: what the edges left
                const remaining = @as(usize, budget.points_per_body) -| b.positions.items.len;
                b.face_cap = @min(@as(usize, budget.points_per_face), remaining);
                b.scaled.clearRetainingCapacity();
                for (b.ring_uv.items) |uv| try b.scaled.append(allocator, scaledBy(uv, scale));
                if (b.starts.items.len >= 2) try b.collectInterior(surface, face.uv_box, resolution, refinement.faces[@backingInt(f)], scale, diag);
            }
            var range = try b.meshFace(f, kind, surface, scale, resolution, diag);
            range.spikes_pruned = b.spiked;
            try b.faces.append(allocator, range);
        }
    }
    near.faults.clearRetainingCapacity();
    try near.ask(allocator, body, resolution, &b);
    const owned_positions = try b.positions.toOwnedSlice(allocator);
    errdefer allocator.free(owned_positions);
    const owned_triangles = try b.triangles.toOwnedSlice(allocator);
    errdefer allocator.free(owned_triangles);
    const owned_faces = try b.faces.toOwnedSlice(allocator);
    errdefer allocator.free(owned_faces);
    const owned_edges = try edge_ranges.toOwnedSlice(allocator);
    errdefer allocator.free(owned_edges);
    return .{ .positions = owned_positions, .triangles = owned_triangles, .faces = owned_faces, .edges = owned_edges, .edge_vertices = try edge_vertices.toOwnedSlice(allocator), .provisional = b.provisional };
}

/// Keeps every `step`-th value of `values`, the first always.
fn thin(values: *std.ArrayList(f64), step: usize) void {
    if (step <= 1) return;
    var kept: usize = 0;
    for (values.items, 0..) |x, i| {
        if (i % step != 0) continue;
        values.items[kept] = x;
        kept += 1;
    }
    values.shrinkRetainingCapacity(kept);
}

fn scaledBy(uv: Vec2, scale: Vec2) Vec2 {
    return .{ uv[0] * scale[0], uv[1] * scale[1] };
}

/// The factors that make the face's UV near-isometric: the lengths of the surface's
/// derivatives at the middle of its UV box (on a cylinder `u` is radians, so `r`; on a
/// sphere `u` shrinks towards the poles, so the parallel's radius at mid-latitude), or
/// at a corner of the box where the middle is a pole; one where neither helps.
fn isometricScale(surface: surfaces.Surface, box: geometry.Box2) Vec2 {
    if (box.isEmpty()) return .{ 1, 1 };
    const mid = Vec2{ (box.min[0] + box.max[0]) / 2.0, (box.min[1] + box.max[1]) / 2.0 };
    var scale = derivativeLengths(surface, mid);
    const corners = [4]Vec2{ box.min, .{ box.max[0], box.min[1] }, box.max, .{ box.min[0], box.max[1] } };
    for (corners) |corner| {
        if (scale[0] > 0 and scale[1] > 0) break;
        const at = derivativeLengths(surface, corner);
        if (scale[0] == 0) scale[0] = at[0];
        if (scale[1] == 0) scale[1] = at[1];
    }
    return .{ if (scale[0] > 0) scale[0] else 1, if (scale[1] > 0) scale[1] else 1 };
}

/// The resolution's own parameter lines across `box`, appended to `grid_u` and `grid_v`:
/// in a direction that runs around a circle (`u` on every analytic curved kind and on a
/// revolution; `v` on a sphere, a meridian, and on a torus, the tube) the grid a full
/// circle of that direction's largest radius gets, `segmentsFor(r)` equal steps from
/// angle 0 (`edges.zig` cuts the edges on it, so a boundary along such a circle lies on
/// these lines), strictly inside the box; along a generator curve (an extrusion's `u`, a
/// revolution's `v`) the curve's certified chords (`chords.zig`, as its edges are cut);
/// on a NURBS patch the knots; none along a straight direction (a cylinder's or a cone's
/// `v`, an extrusion's `v`).
fn naturalGrid(allocator: std.mem.Allocator, surface: surfaces.Surface, box: geometry.Box2, resolution: tolerance.Resolution, zone: f64, doublings: [2]u8, grid_u: *std.ArrayList(f64), grid_v: *std.ArrayList(f64), diag: *Diagnostics) Error!void {
    if (box.isEmpty()) return;
    switch (surface) {
        .extrusion => |s| if (box.max[0] > box.min[0]) {
            try chords.sampleParams(allocator, s.curve, box.min[0], box.max[0], resolution, grid_u, diag, .none);
            try chords.halveSpans(allocator, box.min[0], box.max[0], grid_u, doublings[0], diag, .none);
        },
        .revolution => |s| if (box.max[1] > box.min[1]) {
            try chords.sampleParams(allocator, s.curve, box.min[1], box.max[1], resolution, grid_v, diag, .none);
            try chords.halveSpans(allocator, box.min[1], box.max[1], grid_v, doublings[1], diag, .none);
        },
        .nurbs => |s| {
            for (s.knots_u) |k| if (k > box.min[0] and k < box.max[0]) try grid_u.append(allocator, k);
            for (s.knots_v) |k| if (k > box.min[1] and k < box.max[1]) try grid_v.append(allocator, k);
        },
        .plane, .cylinder, .cone, .sphere, .torus => {},
    }
    const radii = circleRadii(surface, box);
    for (radii, [2]*std.ArrayList(f64){ grid_u, grid_v }, 0..) |r, grid, axis| {
        if (!(r > 0)) continue;
        const step = TWO_PI / @as(f64, @floatFromInt(edges_mod.segmentsOf(resolution, r, box.max[axis] - box.min[axis], zone, doublings[axis])));
        const lo = box.min[axis];
        const hi = box.max[axis];
        const first: i64 = @intFromFloat(@floor(lo / step));
        const last: i64 = @intFromFloat(@ceil(hi / step));
        var k = first;
        while (k <= last) : (k += 1) {
            const angle = @as(f64, @floatFromInt(k)) * step;
            if (angle > lo and angle < hi) try grid.append(allocator, angle);
        }
    }
}

/// The largest radius of the circles a surface runs along in `u` and in `v` over `box`; 0 where
/// it runs along none.
fn circleRadii(surface: surfaces.Surface, box: geometry.Box2) [2]f64 {
    return switch (surface) {
        .cylinder => |s| .{ s.r, 0 },
        .cone => |s| .{ @max(@abs(s.radiusAt(box.min[1])), @abs(s.radiusAt(box.max[1]))), 0 },
        .sphere => |s| .{ s.r, s.r },
        .torus => |s| .{ s.major + s.minor, s.minor },
        .revolution => |s| .{ farthestFromAxis(s, box), 0 },
        .plane, .extrusion, .nurbs => .{ 0, 0 },
    };
}

/// How far the revolution's generator reaches from its axis over the box's `v` range: the
/// farthest corner of the generator's bounding box.
fn farthestFromAxis(s: surfaces.Revolution, box: geometry.Box2) f64 {
    const gen = s.curve.bounds(box.min[1], box.max[1]);
    if (gen.isEmpty()) return 0;
    var rho: f64 = 0;
    for ([_]f64{ gen.min[0], gen.max[0] }) |x| {
        for ([_]f64{ gen.min[1], gen.max[1] }) |y| {
            for ([_]f64{ gen.min[2], gen.max[2] }) |z| {
                const l = s.frame.toLocal(.{ x, y, z });
                rho = @max(rho, @sqrt(l[0] * l[0] + l[1] * l[1]));
            }
        }
    }
    return rho;
}

/// A triangle's corners with one at a pole or an apex, which has every `u`, turned to the middle of
/// the other two's: the ring gives it the `u` of an end of the pole line, up to a whole turn from the
/// triangle, and a place read between the corners would lie as far round the axis.
fn besidePole(surface: surfaces.Surface, uv: [3]Vec2, zone: f64) [3]Vec2 {
    switch (surface) {
        .cone, .sphere, .torus, .revolution => {},
        .plane, .cylinder, .extrusion, .nurbs => return uv,
    }
    var out = uv;
    for (uv, &out, 0..) |c, *o, k| {
        if (vec.length(surface.sample(c[0], c[1]).du) <= zone) o[0] = (uv[(k + 1) % 3][0] + uv[(k + 2) % 3][0]) / 2;
    }
    return out;
}

fn derivativeLengths(surface: surfaces.Surface, uv: Vec2) Vec2 {
    const s = surface.sample(uv[0], uv[1]);
    const du = vec.length(s.du);
    const dv = vec.length(s.dv);
    return .{ if (std.math.isFinite(du)) du else 0, if (std.math.isFinite(dv)) dv else 0 };
}

/// Sorts `values` and keeps one of each run of values within `GRID_MERGE` of their span.
fn distinct(values: *std.ArrayList(f64)) void {
    const items = values.items;
    if (items.len == 0) return;
    std.mem.sort(f64, items, {}, std.sort.asc(f64));
    const merge = GRID_MERGE * @max(items[items.len - 1] - items[0], 0);
    var kept: usize = 1;
    for (items[1..]) |x| {
        if (x - items[kept - 1] <= merge) continue;
        items[kept] = x;
        kept += 1;
    }
    values.shrinkRetainingCapacity(kept);
}

/// What a ring does at a point: nothing (`none`), turn back on itself (`lens`), or stand where a
/// neighbour does (`point`), to rounding, or within the zone of it where the ring turns back
/// there. A finer mesh does not part the two of the last: two seams' vertices 3e-9 apart past a
/// cusp were on one line with the next grid point, the nearer that came.
const Fold = enum { none, lens, point };

/// Whether a ring turns back on itself at `tip`, from `before` to `after`: both lie on
/// one side of it, the nearer within the rounding of the ring's coordinates (near-isometric; `size`, the
/// largest of them; D27's band there, `canonical.Comparison.distance`) of the line from
/// the tip through the farther. The triangulator's own reading of a point touching an
/// edge (`triangulate.crossingPair`, the band at the polygon's coordinates) at the
/// ring's: a fold is a touch at this resolution, and as the triangulator's refusal of a
/// touch it sends the face back to be refined, so it is a refusal of the resolution, not
/// a choice that refuses nothing, and takes this placement's band, never the largest
/// (`canonical.tieToRounding`). To the largest band (1.4e-7, the audit of 2026-12-14's
/// O3-c) two arcs crossing at 7e-3 rad, the one's grid point 1.3e-5 from the vertex at
/// every doubling, read as a fold however fine the grid (its distance off the other
/// chord the short chord's length times the angle): the tip pruned from both caps of the
/// extrusion while its sides ran through it, the mesh open there (the 2D chain fuzzer's
/// find kl, 2026-12-16). A lens thinner than its chords with two different ends: the
/// chords of two arcs leaving one vertex, each to a point of one line through it, fallen
/// onto that line (a sheet's region between two such arcs and the line, extruded: its
/// cap's polygon three points of one line, meshed as one triangle of no area, the 2D
/// chain fuzzer's find cf, 2026-11-22).
fn foldAt(before: Vec2, tip: Vec2, after: Vec2, size: f64, zone: f64) Fold {
    const u = vec.sub2(before, tip);
    const v = vec.sub2(after, tip);
    const band = canonical.Comparison.distance(0, 0, size).band;
    if (@min(vec.length2(u), vec.length2(v)) <= band) return .point;
    if (!(vec.dot2(u, v) > 0)) return .none;
    const far = if (vec.length2(u) >= vec.length2(v)) u else v;
    const near = if (vec.length2(u) >= vec.length2(v)) v else u;
    const off = @abs(vec.cross2(far, near)) / vec.length2(far);
    if (off > band) return .none;
    return if (vec.length2(near) <= zone) .point else .lens;
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
