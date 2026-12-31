//! The primitives (docs/architecture.md §7.1): a box, a cylinder as two half-faces and two
//! caps (D7), a sphere as two hemispheres with degenerate pole edges, a cone as two
//! half-faces with a degenerate apex edge where a radius is 0, a torus as four faces, the
//! planar sketch faces (a square, an exact circle, a polygon, polygons filled by the
//! even-odd rule) as sheet bodies on `z = 0`, and a polyhedron from triangles. Each builds its faces explicitly with analytic surfaces and exact edges, sews
//! them, and returns a body that passes the checker; the outer loops run counter-clockwise
//! seen from outside (the face to the left of each coedge), holes clockwise.

const std = @import("std");
const vec = @import("../math/vec.zig");
const trig = @import("../math/trig.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const canonical = @import("../geometry/canonical.zig");
const incidence = @import("../geometry/incidence.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const check = @import("../topology/check.zig");
const cover = @import("../topology/cover.zig");
const Interner = @import("../spatial/intern.zig").Interner;
const intern_set = @import("../spatial/intern_set.zig");
const sew = @import("sew.zig");
const traverse = @import("../topology/traverse.zig");
const integrals = @import("../topology/integrals.zig");
const sketch_boolean = @import("../sketch/boolean.zig");
const overlay = @import("../sketch/overlay.zig");
const overlap = @import("../query/overlap.zig");
const Body = body_mod.Body;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Frame = geometry.Frame;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;
const TWO_PI = geometry.TWO_PI;
const PI = std.math.pi;
/// The odd multiplier a decided record's key's words are folded in by (the 64-bit golden
/// ratio), and MurmurHash3's two finaliser multipliers (`hashWords`).
const WORD_SPREAD: u64 = 0x9E3779B97F4A7C15;
const MIX = [2]u64{ 0xFF51AFD7ED558CCD, 0xC4CEB9FE1A85EC53 };

/// A decided record's key's hash (`EndsContext`, `HoldsContext`): its words each folded in
/// by an odd multiplier, then mixed by MurmurHash3's 64-bit finaliser, whose every output
/// bit depends on every input bit (as `grid.CellContext`). A byte hash over a key of six
/// words or a face's corners cost a polyhedron's build more than its lines' set
/// (2026-12-10). Only where a key lands depends on it.
fn hashWords(words: []const u64) u64 {
    var h: u64 = 0;
    for (words) |w| {
        h = (h ^ w) *% WORD_SPREAD;
        h ^= h >> 29;
    }
    h ^= h >> 33;
    h *%= MIX[0];
    h ^= h >> 33;
    h *%= MIX[1];
    h ^= h >> 33;
    return h;
}

/// The records kept for each key (what a sweep's lines or sides are swept from), the last first:
/// more than one where a kept one does not hold what asks. Those a line of the profile has are
/// within the zone of each other and past rounding apart, so few.
pub fn Kept(comptime Key: type, comptime Ref: type) type {
    return struct {
        const Self = @This();
        const Item = struct { ref: Ref, before: ?u32 };

        last: std.AutoHashMapUnmanaged(Key, u32) = .empty,
        items: std.ArrayList(Item) = .empty,

        pub const Records = struct {
            items: []const Item,
            at: ?u32,

            pub fn next(self: *Records) ?Ref {
                const item = self.items[self.at orelse return null];
                self.at = item.before;
                return item.ref;
            }
        };

        pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            self.last.deinit(allocator);
            self.items.deinit(allocator);
        }

        pub fn of(self: *const Self, key: Key) Records {
            return .{ .items = self.items.items, .at = self.last.get(key) };
        }

        pub fn add(self: *Self, allocator: std.mem.Allocator, key: Key, ref: Ref) error{OutOfMemory}!void {
            try self.items.append(allocator, .{ .ref = ref, .before = self.last.get(key) });
            try self.last.put(allocator, key, @intCast(self.items.items.len - 1));
        }
    };
}

/// A line's or a plane's record as `Builder` chose it, and whether it was chosen for more than
/// the one who asks: such a record passes by what asked for it, within the zone. One nobody
/// shares was made as it was asked for, and passes nothing by, whatever it is found to do.
pub fn Chosen(comptime Ref: type) type {
    return struct { ref: Ref, shared: bool };
}

/// The records `refs` a set gave its pieces, the set's own after the first `before`, into
/// `chosen`: those more than one piece has are shared.
fn sharedOf(comptime Ref: type, allocator: std.mem.Allocator, refs: []const Ref, before: usize, after: usize, chosen: []Chosen(Ref)) error{OutOfMemory}!void {
    const takers = try allocator.alloc(u32, after - before);
    defer allocator.free(takers);
    @memset(takers, 0);
    for (refs) |ref| takers[ref.index - before] += 1;
    for (refs, chosen) |ref, *c| c.* = .{ .ref = ref, .shared = takers[ref.index - before] > 1 };
}

/// A decided line's key (`Builder.decideLines`): its two ends' bits, the lesser first, so
/// either way round is one key.
fn endsKey(a: Vec3, b: Vec3) [6]u64 {
    const ka: [3]u64 = @bitCast(a);
    const kb: [3]u64 = @bitCast(b);
    const a_first = std.mem.order(u64, &ka, &kb) != .gt;
    const lo = if (a_first) ka else kb;
    const hi = if (a_first) kb else ka;
    return lo ++ hi;
}

/// A decided plane's key (`Builder.decidePlanes`): the corners it was asked with, by their
/// bits.
const HoldsContext = struct {
    pub fn hash(_: HoldsContext, holds: []const Vec3) u64 {
        return hashWords(std.mem.bytesAsSlice(u64, std.mem.sliceAsBytes(holds)));
    }

    pub fn eql(_: HoldsContext, a: []const Vec3, b: []const Vec3) bool {
        return std.mem.eql(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b));
    }
};

/// A decided line's table: by its key (`endsKey`).
const EndsContext = struct {
    pub fn hash(_: EndsContext, key: [6]u64) u64 {
        return hashWords(&key);
    }

    pub fn eql(_: EndsContext, a: [6]u64, b: [6]u64) bool {
        return std.mem.eql(u64, &a, &b);
    }
};

/// A generator line as an edge from one point to another, `off` how far the line kept for it
/// passes them by: see `Builder.generator`.
pub const Generator = struct { curve: geometry.CurveRef, t0: f64, t1: f64, forward: bool, pcurve: geometry.PCurveRef, off: f64 };

const HALF_PI = std.math.pi / 2.0;
pub const DEGENERATE: types.EdgeFlags = .{ .degenerate = true };

/// Where a body is built (the sweeps build with it too): the body, its interner, and the
/// diagnostics.
pub const Builder = struct {
    allocator: std.mem.Allocator,
    body: Body,
    interner: Interner,
    diag: *Diagnostics,
    /// The operation's options, for the rules a made solid is finished with (`finish`).
    options: diagnostics.Options = .{},
    /// Whose faces a refusal of the made-solid rules names, set by an operation whose input
    /// can bring features nearer than the minimum feature size (the sweeps, the hull,
    /// polyhedron) and by the cylinder and the cone, whose two ends are as near as the height
    /// asked for, with no edge between them but seams, which the checker measures nothing by:
    /// one 1.05 to 1.9 zones high was made and its own check refused it (`pinched`; my's
    /// review), where a revolve of the same profile refuses. Null for the box, whose upright
    /// edges are as short as it is thin, which the checker refuses, and for the sphere and the
    /// torus, which have no planar face and no edge but seams: nothing the rules read (M5).
    made: ?[]const u8 = null,
    /// Whether every face is a triangle the caller gave, which may pass through another anywhere
    /// (`overlap.refuseMadeOfTriangles`): a polyhedron's alone.
    triangles: bool = false,
    /// The least distance between features of the solid that do not meet, where the
    /// construction knows it: past what the made-solid rules read they are not run
    /// (`overlap.mayRefuseMade`, which says of what solids). A cylinder's and a cone's two ends
    /// are the height apart, and nothing else of theirs is apart at all: a circle, a cap or an
    /// apex at one end is no nearer any of the other's, whatever the radii.
    apart: ?f64 = null,
    /// How narrow a primitive with round faces is across them, where its construction knows it:
    /// a cylinder's diameter, a cone's at its smaller end (an apex narrows to a point as any
    /// corner does), a sphere's, a torus's tube's or its hole's. The made solid's rules read it
    /// as they read `apart` (`overlap.roundWidths`).
    across: ?f64 = null,
    /// The size of the coordinates the body's points were computed from, where the
    /// construction's own are smaller (`check.runFrom`).
    source_size: f64 = 0,
    /// The lines and the planes the construction decided as sets (`decideLines`,
    /// `decidePlanes`), which `line` and `facingPlane` then read: a line by its two ends
    /// either way round, a plane by the corners it was asked with.
    decided_lines: ?std.HashMapUnmanaged([6]u64, Chosen(geometry.CurveRef), EndsContext, std.hash_map.default_max_load_percentage) = null,
    decided_planes: ?std.HashMapUnmanaged([]const Vec3, Chosen(geometry.SurfaceRef), HoldsContext, std.hash_map.default_max_load_percentage) = null,
    /// The lines asked for one at a time (`chosenLine`), by their two ends: the two faces of an
    /// edge ask for one line, which that edge has alone.
    asked_lines: std.HashMapUnmanaged([6]u64, Chosen(geometry.CurveRef), EndsContext, std.hash_map.default_max_load_percentage) = .empty,
    /// The planes asked for with no corners (`facingPlane`), by their frames: what is asked for
    /// again as it was is the one asked for, with nobody else on it for that.
    asked_planes: std.AutoHashMapUnmanaged([9]u64, Chosen(geometry.SurfaceRef)) = .empty,
    /// The corners the decided planes were asked with, which their keys are slices of.
    plane_holds: []Vec3 = &.{},

    pub fn init(allocator: std.mem.Allocator, tol: Tolerance, kind: body_mod.Kind, diag: *Diagnostics) Error!Builder {
        try diagnostics.input.tolerance(diag, tol);
        var body = Body.init(allocator, tol);
        body.kind = kind;
        return .{ .allocator = allocator, .body = body, .interner = Interner.init(tol), .diag = diag };
    }

    /// Frees the interner alone: the body is the result, or freed by the caller's errdefer
    /// (after which `body.allocator` is gone, so the builder keeps its own).
    pub fn deinit(self: *Builder) void {
        self.interner.deinit(self.allocator);
        if (self.decided_lines) |*t| t.deinit(self.allocator);
        self.asked_lines.deinit(self.allocator);
        self.asked_planes.deinit(self.allocator);
        if (self.decided_planes) |*t| t.deinit(self.allocator);
        self.allocator.free(self.plane_holds);
    }

    /// Every line the construction will ask for (`line`, `straight`), the straight pieces
    /// it knows together, decided as one set (`Interner.lineSet`): pieces whose lines may be
    /// one are one line or each their own whatever order the construction makes them in.
    /// Asked one at a time, the first line kept took a later piece whose ends it held, and
    /// a mirror, reversing loops, kept the other first (2026-12-09). Once.
    pub fn decideLines(self: *Builder, pieces: []const intern_set.Piece) Error!void {
        std.debug.assert(self.decided_lines == null);
        var table: std.HashMapUnmanaged([6]u64, Chosen(geometry.CurveRef), EndsContext, std.hash_map.default_max_load_percentage) = .empty;
        errdefer table.deinit(self.allocator);
        // Each piece once, whichever way round it comes
        var unique: std.ArrayList(intern_set.Piece) = .empty;
        defer unique.deinit(self.allocator);
        try table.ensureTotalCapacity(self.allocator, @intCast(pieces.len));
        try unique.ensureTotalCapacity(self.allocator, pieces.len);
        for (pieces) |piece| {
            if (curves.Line.through(piece[0], piece[1]) == null) return self.diag.fail(error.Degenerate, .{ .code = .edge_too_short, .label = "an edge" });
            const entry = table.getOrPutAssumeCapacity(endsKey(piece[0], piece[1]));
            if (entry.found_existing) continue;
            unique.appendAssumeCapacity(piece);
        }
        const refs = try self.allocator.alloc(geometry.CurveRef, unique.items.len);
        defer self.allocator.free(refs);
        const before = self.body.geometry.lines.items.len;
        self.interner.lineSet(self.body.allocator, &self.body.geometry, unique.items, refs) catch |e| return self.fail(e);
        const chosen = try self.allocator.alloc(Chosen(geometry.CurveRef), refs.len);
        defer self.allocator.free(chosen);
        try sharedOf(geometry.CurveRef, self.allocator, refs, before, self.body.geometry.lines.items.len, chosen);
        for (unique.items, chosen) |piece, c| table.getPtr(endsKey(piece[0], piece[1])).?.* = c;
        self.decided_lines = table;
    }

    /// The lines of `pieces`, edges that decide nothing (a seam's upright), each its own
    /// record, after `decideLines`: none asked against another, nor any against it, as a
    /// seam's point is (`seamVertex`).
    pub fn seamLines(self: *Builder, pieces: []const intern_set.Piece) Error!void {
        const table = &self.decided_lines.?;
        for (pieces) |piece| {
            const entry = try table.getOrPut(self.allocator, endsKey(piece[0], piece[1]));
            if (entry.found_existing) continue;
            errdefer table.removeByPtr(entry.key_ptr);
            entry.value_ptr.* = .{ .ref = try self.ownLine(piece), .shared = false };
        }
    }

    /// The line through `piece`'s ends, a record of its own.
    fn ownLine(self: *Builder, piece: intern_set.Piece) Error!geometry.CurveRef {
        var ref: [1]geometry.CurveRef = undefined;
        self.interner.lineSet(self.body.allocator, &self.body.geometry, &.{piece}, &ref) catch |e| return self.fail(e);
        return ref[0];
    }

    /// An edge of a curved face swept from a line: its ends, the line's record in what is swept
    /// and which copy of it this is.
    pub const SweptLine = struct { ends: intern_set.Piece, line: geometry.CurveRef, copy: u32 };

    /// The lines of `edges`, after `decideLines`: one record per line swept and copy, taken
    /// where it passes an edge's own ends to its share of the rounding (`check.unsaid`), else one
    /// of its own. Which edges are on
    /// one line what is swept decided, so none is asked against another by the zone: a face on a
    /// plane holds any line near it by its height, a cylinder or a cone its own generator alone.
    /// None passes its edges by, and none is said to (`Chosen.shared`).
    pub fn sweptLines(self: *Builder, edges: []const SweptLine) Error!void {
        const table = &self.decided_lines.?;
        const Key = struct { line: geometry.CurveRef, copy: u32 };
        var kept: Kept(Key, geometry.CurveRef) = .{};
        defer kept.deinit(self.allocator);
        for (edges) |edge| {
            const entry = try table.getOrPut(self.allocator, endsKey(edge.ends[0], edge.ends[1]));
            if (entry.found_existing) continue;
            errdefer table.removeByPtr(entry.key_ptr);
            const key: Key = .{ .line = edge.line, .copy = edge.copy };
            var records = kept.of(key);
            const held = while (records.next()) |ref| {
                const line_of = self.body.geometry.curve(ref).line;
                for (edge.ends) |end| {
                    if (!check.unsaid(self.body.tol, canonical.lineOffset(line_of, end))) break;
                } else break ref;
            } else null;
            if (held) |ref| {
                entry.value_ptr.* = .{ .ref = ref, .shared = false };
                continue;
            }
            if (curves.Line.through(edge.ends[0], edge.ends[1]) == null) return self.diag.fail(error.Degenerate, .{ .code = .edge_too_short, .label = "an edge" });
            const own = try self.ownLine(edge.ends);
            entry.value_ptr.* = .{ .ref = own, .shared = false };
            try kept.add(self.allocator, key, own);
        }
    }

    /// Every plane the construction will ask for with its corners (`facingPlane`), decided
    /// as one set (`Interner.planeSet`), as `decideLines`. A plane asked with no corners
    /// (one of exact geometry) is asked one at a time still. Once.
    pub fn decidePlanes(self: *Builder, faces: []const intern_set.Face) Error!void {
        std.debug.assert(self.decided_planes == null);
        var count: usize = 0;
        for (faces) |face| count += face.holds.len;
        self.plane_holds = try self.allocator.alloc(Vec3, count);
        var table: std.HashMapUnmanaged([]const Vec3, Chosen(geometry.SurfaceRef), HoldsContext, std.hash_map.default_max_load_percentage) = .empty;
        errdefer table.deinit(self.allocator);
        var unique: std.ArrayList(intern_set.Face) = .empty;
        defer unique.deinit(self.allocator);
        try table.ensureTotalCapacity(self.allocator, @intCast(faces.len));
        try unique.ensureTotalCapacity(self.allocator, faces.len);
        var at: usize = 0;
        for (faces) |face| {
            const holds = self.plane_holds[at..][0..face.holds.len];
            @memcpy(holds, face.holds);
            at += face.holds.len;
            const entry = table.getOrPutAssumeCapacity(holds);
            if (entry.found_existing) continue;
            unique.appendAssumeCapacity(.{ .frame = face.frame, .holds = holds });
        }
        const refs = try self.allocator.alloc(geometry.SurfaceRef, unique.items.len);
        defer self.allocator.free(refs);
        const before = self.body.geometry.planes.items.len;
        self.interner.planeSet(self.body.allocator, &self.body.geometry, unique.items, refs) catch |e| return self.fail(e);
        const chosen = try self.allocator.alloc(Chosen(geometry.SurfaceRef), refs.len);
        defer self.allocator.free(chosen);
        try sharedOf(geometry.SurfaceRef, self.allocator, refs, before, self.body.geometry.planes.items.len, chosen);
        for (unique.items, chosen) |face, c| table.getPtr(face.holds).?.* = c;
        self.decided_planes = table;
    }

    /// The arena's, the interner's and the sewer's errors as the operation's.
    pub fn fail(self: *Builder, err: anyerror) Error {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.TooMany => self.diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "entities" }),
            // The builder's fault, never an input's
            error.UsesDisagree => self.diag.fail(error.NotValid, .{ .code = .list_corrupt, .label = "an edge its two faces give different flags" }),
            error.OutOfRange => self.diag.fail(error.InvalidInput, .{ .code = .too_large_for_tolerance, .label = "a coordinate" }),
            error.NotManifold => self.diag.fail(error.NotValid, .{ .code = .edge_coedge_count, .label = "an edge" }),
            error.AtTolerance => self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "a point, curve or surface the zone from a kept one to within rounding: the same record or not, either could be computed", .measured = self.interner.refused.?.measured, .threshold = self.interner.refused.?.limit }),
            else => unreachable,
        };
    }

    pub fn vertex(self: *Builder, p: Vec3) Error!types.VertexIndex {
        return self.vertexAt(try self.point(p));
    }

    /// The interned point at `p`: one record for every point within the zone of it.
    pub fn point(self: *Builder, p: Vec3) Error!geometry.PointIndex {
        return self.interner.point(self.body.allocator, &self.body.geometry, p) catch |e| return self.fail(e);
    }

    /// A vertex at a seam D7 splits a circle at, its point no other is the same as
    /// (`Interner.seam`).
    pub fn seamVertex(self: *Builder, p: Vec3) Error!types.VertexIndex {
        return self.vertexAt(self.interner.seam(self.body.allocator, &self.body.geometry, p) catch |e| return self.fail(e));
    }

    pub fn vertexAt(self: *Builder, at: geometry.PointIndex) Error!types.VertexIndex {
        return self.body.addVertex(.{ .point = at }) catch |e| return self.fail(e);
    }

    /// The line from `a` to `b` interned, drawn through `a` when asked alone: a generator's
    /// pcurve and a cylinder's seam read `t = 0` there. A line the construction decided as
    /// a set (`decideLines`) is that set's record.
    pub fn line(self: *Builder, a: Vec3, b: Vec3) Error!geometry.CurveRef {
        return (try self.chosenLine(a, b, curves.Line.through(a, b))).ref;
    }

    /// The line from `a` to `b` as `line` finds it, asked alone drawn as `drawn` (null where the
    /// two are one place).
    fn chosenLine(self: *Builder, a: Vec3, b: Vec3, drawn: ?curves.Line) Error!Chosen(geometry.CurveRef) {
        if (self.decided_lines) |table| return table.get(endsKey(a, b)).?;
        const key = endsKey(a, b);
        if (self.asked_lines.get(key)) |chosen| return chosen;
        const l = drawn orelse return self.diag.fail(error.Degenerate, .{ .code = .edge_too_short, .label = "an edge" });
        const before = self.body.geometry.lines.items.len;
        const ref = self.interner.line(self.body.allocator, &self.body.geometry, l, a, b) catch |e| return self.fail(e);
        const chosen: Chosen(geometry.CurveRef) = .{ .ref = ref, .shared = self.body.geometry.lines.items.len == before };
        try self.asked_lines.put(self.allocator, key, chosen);
        return chosen;
    }

    /// The range of an edge from `a` to `b` on the line chosen for them, which way it runs it, and
    /// how far each end lies off the line by what was chosen: none where nobody shares it.
    pub const OnLine = struct { curve: geometry.CurveRef, t0: f64, t1: f64, forward: bool, off: [2]f64 };

    /// The edge from `a` to `b` on the line `chosenLine` finds.
    pub fn onLine(self: *Builder, a: Vec3, b: Vec3, drawn: ?curves.Line) Error!OnLine {
        const chosen = try self.chosenLine(a, b, drawn);
        const l = self.body.geometry.curve(chosen.ref).line;
        const ta = l.project(a);
        const tb = l.project(b);
        const off: [2]f64 = if (chosen.shared) .{ vec.distance(l.eval(ta), a), vec.distance(l.eval(tb), b) } else .{ 0, 0 };
        return .{ .curve = chosen.ref, .t0 = @min(ta, tb), .t1 = @max(ta, tb), .forward = ta < tb, .off = off };
    }

    /// The plane of `frame` interned for a face spanning `holds` (its corners; none for a
    /// face of exact geometry no other plane comes near, `Interner.plane`).
    pub fn plane(self: *Builder, frame: Frame, holds: []const Vec3) Error!geometry.SurfaceRef {
        return self.interner.plane(self.body.allocator, &self.body.geometry, .{ .frame = frame }, holds) catch |e| return self.fail(e);
    }

    /// A planar face's surface and sense: the plane of `frame` interned, which may be a
    /// record of the same plane facing the other way (the interner keeps one per plane),
    /// and whether the face, facing along `frame.z`, faces the record's way. A face that
    /// took the record's normal for its own was inside out when a coplanar face facing the
    /// other way had made the record first (two sides of a sweep on one line, a groove's
    /// walls; `polyhedron` and the sweeps, 2026-11-12).
    pub fn facingPlane(self: *Builder, frame: Frame, holds: []const Vec3) Error!Facing {
        const chosen = try self.chosenPlane(frame, holds);
        const record = self.body.geometry.planes.items[chosen.ref.index];
        const passes: surfaces.Plane = if (chosen.shared) record else .{ .frame = frame };
        // A face of exact geometry has its corners on the plane it asks for
        var off: f64 = if (holds.len == 0) @abs(passes.height(frame.origin)) else 0;
        for (holds) |p| off = @max(off, @abs(passes.height(p)));
        return .{ .surface = chosen.ref, .same_sense = vec.dot(record.frame.z, frame.z) > 0, .off = off, .shared = chosen.shared };
    }

    /// The plane of `frame` for a face with the corners `holds`, a record of its own whatever
    /// others lie near it: for a face its maker keeps from a neighbour one plane would hold it
    /// with, which one record would make one face with it again (a boolean's simplification).
    pub fn ownPlane(self: *Builder, frame: Frame, holds: []const Vec3) Error!Facing {
        var refs: [1]geometry.SurfaceRef = undefined;
        self.interner.planeSet(self.body.allocator, &self.body.geometry, &.{.{ .frame = frame, .holds = holds }}, &refs) catch |e| return self.fail(e);
        var off: f64 = 0;
        for (holds) |p| off = @max(off, @abs((surfaces.Plane{ .frame = frame }).height(p)));
        return .{ .surface = refs[0], .same_sense = true, .off = off };
    }

    /// The plane of `frame` for a face with the corners `holds`, as `facingPlane` finds it.
    fn chosenPlane(self: *Builder, frame: Frame, holds: []const Vec3) Error!Chosen(geometry.SurfaceRef) {
        if (holds.len > 0) if (self.decided_planes) |table| return table.get(holds).?;
        const key: [9]u64 = @bitCast([3]Vec3{ frame.origin, frame.x, frame.z });
        if (holds.len == 0) if (self.asked_planes.get(key)) |chosen| return chosen;
        const before = self.body.geometry.planes.items.len;
        const ref = try self.plane(frame, holds);
        const chosen: Chosen(geometry.SurfaceRef) = .{ .ref = ref, .shared = self.body.geometry.planes.items.len == before };
        if (holds.len == 0) try self.asked_planes.put(self.allocator, key, chosen);
        return chosen;
    }

    /// `off`: how far the farthest of the corners the plane was asked to hold lies off it, no
    /// more than the zone (`canonical.planeHolds`), which the face's edges record; where nobody
    /// shares it, off the plane that was asked for.
    pub const Facing = struct { surface: geometry.SurfaceRef, same_sense: bool, off: f64 = 0, shared: bool = false };

    /// The straight edge from vertex `a` to `b`, in a loop's direction. The line is
    /// interned, so it may run the other way: the edge's own range follows the line, and
    /// `forward` says which way the loop runs it. Drawn through the edge's middle
    /// (`curves.Line.throughMiddle`), the same line whichever end the loop starts the edge
    /// at, so a distance measured on it does not round by the loop's direction: through
    /// its start, a point the reach and a band off a triangle's side was at the tolerance,
    /// and outside with the loop run the other way (`in_face.placeWithin`, the symmetry
    /// audit of 2026-12-10, find E).
    pub fn straight(self: *Builder, a: types.VertexIndex, b: types.VertexIndex) Error!sew.EdgeSpec {
        const pa = self.body.point(a);
        const pb = self.body.point(b);
        const on = try self.onLine(pa, pb, curves.Line.throughMiddle(pa, pb));
        return .{ .start = a, .end = b, .curve = on.curve, .t0 = on.t0, .t1 = on.t1, .forward = on.forward, .off = @max(on.off[0], on.off[1]) };
    }

    /// The line from `a` to `b` interned, as the curve, range and direction of an edge from
    /// `a` to `b`, with its pcurve `(u, v)` on a surface whose `v` is the distance along the
    /// line from `a` (a cone's or an extrusion's generator).
    pub fn generator(self: *Builder, a: Vec3, b: Vec3, u: f64) Error!Generator {
        const on = try self.onLine(a, b, curves.Line.through(a, b));
        const ta = if (on.forward) on.t0 else on.t1;
        // v(t) = s·(t − ta), s the line's direction relative to a → b
        const sign: f64 = if (on.forward) 1 else -1;
        const pcurve = self.body.geometry.addLine2(self.allocator, .{ .o = .{ u, -ta * sign }, .d = .{ 0, sign } }) catch |e| return self.fail(e);
        // Two generators of a cone so low that they are one line within the zone: it was drawn
        // for the first, and passes the second's ends by
        return .{ .curve = on.curve, .t0 = on.t0, .t1 = on.t1, .forward = on.forward, .pcurve = pcurve, .off = @max(on.off[0], on.off[1]) };
    }

    /// A zero-radius circle at `p`: the curve of a degenerate edge (a pole, an apex), whose
    /// parameter is the `u` of its pcurve.
    pub fn pointCurve(self: *Builder, p: Vec3) Error!geometry.CurveRef {
        return self.interner.circle(self.allocator, &self.body.geometry, .{ .c = p, .x = vec.X3, .y = vec.Y3, .r = 0 }) catch |e| return self.fail(e);
    }

    pub fn pcurveLine(self: *Builder, o: Vec2, d: Vec2) Error!geometry.PCurveRef {
        return self.body.geometry.addLine2(self.allocator, .{ .o = o, .d = d }) catch |e| return self.fail(e);
    }

    /// The body, checked, or the checker's first finding as `error.NotValid`: a solid to
    /// level 1; a sheet to level 2 as well, whose hole rule is what tells a sketch of
    /// several outlines (a word's letters) from one with holes, which the even-odd builder
    /// cannot until the 2D kernel nests them. A solid an operation made of its input (`made`
    /// set) then takes the rules every such operation runs on it (`overlap.refuseMade`: a
    /// pinch, faces lying on each other where features come nearer than the minimum feature
    /// size), as the boolean's result does: the sweeps ran them, the hull and polyhedron did
    /// not (audit of 2026-11-22).
    pub fn finish(self: *Builder, faces: []const sew.FaceSpec, kind: types.ShellKind) Error!Body {
        _ = sew.sew(&self.body, faces, kind) catch |e| return self.fail(e);
        try self.covered();
        _ = try self.checked(if (kind == .sheet) .global else .geometric);
        return self.finished();
    }

    /// `finish` of a solid whose sewn shells may bound voids: each enclosing negative
    /// volume is one (`markVoids`: a revolved sheet's hole sweeps a cavity). The other
    /// builders keep `finish`, where a shell wound inward is their fault, found.
    pub fn finishWithVoids(self: *Builder, faces: []const sew.FaceSpec) Error!Body {
        _ = sew.sew(&self.body, faces, .outer) catch |e| return self.fail(e);
        try markVoids(&self.body, self.diag);
        try self.covered();
        _ = try self.checked(.geometric);
        return self.finished();
    }

    /// The body, a solid an operation made of its input through the rules of a made solid
    /// (`overlap.refuseMade`).
    fn finished(self: *Builder) Error!Body {
        if (self.body.kind == .solid) if (self.made) |label| {
            if (self.apart orelse self.across) |known| {
                if (!overlap.mayRefuseMade(&self.body, @min(known, self.across orelse known), self.options)) return self.body;
            }
            _ = try if (self.triangles)
                overlap.refuseMadeOfTriangles(self.allocator, &self.body, label, self.options, self.diag)
            else
                overlap.refuseMade(self.allocator, &self.body, label, self.options, self.diag);
        };
        return self.body;
    }

    /// The gaps of a solid an operation made of its input (`made` set) grown to where its
    /// edges lie (`cover.coverEdge`, the boolean's rule): an input within its tolerance
    /// (a sheet's vertex off its arc's circle within the zone) sweeps edges off their
    /// faces' surfaces by as much, which the gaps carry, as OCCT's `SameParameter` grows an
    /// edge's tolerance to its pcurves. The primitives' edges lie on their faces: a cylinder's
    /// and a cone's (`apart`, their height) to rounding, which a cone's half angle, all but a
    /// right one where it is wide and low, grows by the width over the height
    /// (`v = height / cos`), and nothing is measured where that is within the approximation
    /// tolerance a pcurve may lift by. Not where the two ends are as near as the made-solid
    /// rules read: under the zone they share records, and an edge is off its face by the height.
    fn covered(self: *Builder) Error!void {
        if (self.body.kind != .solid or self.made == null) return;
        // A sphere's and a torus's edges lie on their faces, circles of the same numbers
        if (self.apart == null and self.across != null) return;
        if (self.apart) |apart| {
            const extent = check.extentOf(&self.body);
            const lift = canonical.roundingAt(extent * (1 + extent / apart));
            if (lift < self.body.tol.approx and !overlap.mayRefuseMade(&self.body, apart, self.options)) return;
        }
        for (self.body.edges.items, 0..) |e, i| {
            if (e.flags.tombstone) continue;
            try cover.coverEdge(&self.body, types.EdgeIndex.of(i), .declared, self.diag);
        }
    }

    fn checked(self: *Builder, level: check.Level) Error!Body {
        var report = check.runFrom(self.body.allocator, &self.body, level, self.source_size) catch return error.OutOfMemory;
        defer report.deinit(self.body.allocator);
        // A size the input brought (two points past the zone but too near, a hull's edge
        // between them; audit of 2026-11-22) refused as such, any other fault as the body's
        if (report.refusal()) |f| return self.diag.fail(report.refusedAs(f), f);
        return self.body;
    }
};

/// Each outer shell of `body` enclosing negative volume made a void (`integrals.shellSense`):
/// a cavity's faces, sewn as an outer shell's, face into it. One rule for the builders of
/// voids, the boolean's assembly and a revolved sheet with a hole. A shell whose volume cannot
/// be told from nothing is refused, by what was not measured: which kind it is nobody knows.
pub fn markVoids(body: *Body, diag: *Diagnostics) Error!void {
    var shells = traverse.Shells.init(body);
    while (shells.next() catch return diagnostics.corrupt(diag, "the body")) |s| {
        if (body.shell(s).kind != .outer) continue;
        switch (try integrals.shellSense(body, s, .{}, diag)) {
            .outward, .none => {},
            .inward => body.shell(s).kind = .void,
            .unmeasured => |f| return diag.fail(error.LimitExceeded, f),
        }
    }
}

/// A box of `x` by `y` by `z` from the origin along each axis, or about the origin when
/// `center`. Six planar faces with outward normals, twelve edges, eight vertices.
pub fn box(allocator: std.mem.Allocator, tol: Tolerance, x: f64, y: f64, z: f64, center: bool, diag: *Diagnostics) Error!Body {
    try diagnostics.input.positive(diag, "x", x);
    try diagnostics.input.positive(diag, "y", y);
    try diagnostics.input.positive(diag, "z", z);
    var b = try Builder.init(allocator, tol, .solid, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const o = if (center) Vec3{ -x / 2.0, -y / 2.0, -z / 2.0 } else vec.ZERO3;
    const corners = [8]Vec3{
        o,                         .{ o[0] + x, o[1], o[2] },     .{ o[0] + x, o[1] + y, o[2] },     .{ o[0], o[1] + y, o[2] },
        .{ o[0], o[1], o[2] + z }, .{ o[0] + x, o[1], o[2] + z }, .{ o[0] + x, o[1] + y, o[2] + z }, .{ o[0], o[1] + y, o[2] + z },
    };
    var v: [8]types.VertexIndex = undefined;
    for (corners, 0..) |p, i| v[i] = try b.vertex(p);
    // Each face: its corners counter-clockwise about the outward normal, and the frame
    // (origin at the first corner, x along the first edge, z outward)
    const quads = [6][4]u8{ .{ 0, 3, 2, 1 }, .{ 4, 5, 6, 7 }, .{ 0, 1, 5, 4 }, .{ 1, 2, 6, 5 }, .{ 2, 3, 7, 6 }, .{ 3, 0, 4, 7 } };
    const normals = [6]Vec3{ vec.neg(vec.Z3), vec.Z3, vec.neg(vec.Y3), vec.X3, vec.Y3, vec.neg(vec.X3) };
    var specs: [6]sew.FaceSpec = undefined;
    var edges: [6][4]sew.EdgeSpec = undefined;
    var loops: [6][1]sew.LoopSpec = undefined;
    for (quads, 0..) |q, f| {
        const first_edge = vec.normalized(vec.sub(corners[q[1]], corners[q[0]])).?;
        const frame = Frame.init(corners[q[0]], first_edge, normals[f]);
        var uv = geometry.Box2.empty;
        for (q) |k| {
            const l = frame.toLocal(corners[k]);
            uv.grow(.{ l[0], l[1] });
        }
        for (0..4) |k| edges[f][k] = try b.straight(v[q[k]], v[q[(k + 1) % 4]]);
        loops[f] = .{.{ .edges = &edges[f] }};
        specs[f] = .{ .surface = try b.plane(frame, &.{ corners[q[0]], corners[q[1]], corners[q[2]], corners[q[3]] }), .loops = &loops[f], .uv_box = uv };
    }
    return b.finish(&specs, .outer);
}

/// Refuses a cylinder or a cone whose smaller circle (`ends`, about the axis, an apex's of
/// radius 0) is clearly too short for the two halves D7 splits it into, by the checker's own
/// measure and verdict, before anything is built of it. Under half a zone the halves' two
/// ends are one point's record and the generators from them one line's, and what the checker
/// then meets first in the body is by its edges' order: a cone from an apex to a top of 0.3
/// zones was refused `pcurve_off_edge`, a fault of the body's, and upside down
/// `edge_too_short` (the second review of find nc). At the shortest edge to rounding the
/// halves' ends are points of their own, and what the body is refused by is the checker's.
fn refuseShortCircle(ends: [2]curves.Circle, tol: Tolerance, diag: *Diagnostics) Error!void {
    const smaller = if (ends[1].r == 0 or (ends[0].r > 0 and ends[0].r <= ends[1].r)) ends[0] else ends[1];
    // The size the checker reads the body's edges at (`check.extentOf`)
    const extent = @max(ends[0].lengthReach(), ends[1].lengthReach());
    const half = PI * smaller.r;
    if (check.lengthVerdict(half, extent, tol) != .same) return;
    // The scale guard's refusal, which the first point past it takes, holds before a size's
    try diagnostics.input.scale(diag, canonical.largestCoordinate(&.{ .{ ends[0].r, ends[1].r, 0 }, ends[0].c, ends[1].c }), tol);
    return diag.fail(error.Degenerate, .{ .code = .edge_too_short, .entity = .{ .kind = .argument }, .label = "half the circle of the smaller radius", .measured = half, .threshold = check.shortest(tol) });
}

/// A circle about the z axis at height `z`, from the x axis.
fn aboutAxis(z: f64, r: f64) curves.Circle {
    return .{ .c = .{ 0, 0, z }, .x = vec.X3, .y = vec.Y3, .r = r };
}

/// A cylinder of radius `r` and `height` along `z` from the origin, or about it when
/// `center`: two half-faces on one cylindrical surface split at `u = 0` and `u = π` (D7),
/// two planar caps, two seam edges, four arcs, four vertices.
pub fn cylinder(allocator: std.mem.Allocator, tol: Tolerance, r: f64, height: f64, center: bool, diag: *Diagnostics) Error!Body {
    try diagnostics.input.positive(diag, "radius", r);
    try diagnostics.input.positive(diag, "height", height);
    var b = try Builder.init(allocator, tol, .solid, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    b.made = "faces of the cylinder, within its features nearer than the minimum feature size,";
    b.apart = height;
    b.across = 2 * r;
    const z0: f64 = if (center) -height / 2.0 else 0;
    const z1 = z0 + height;
    try refuseShortCircle(.{ aboutAxis(z0, r), aboutAxis(z1, r) }, tol, diag);
    const g = &b.body.geometry;
    // Vertices at angles 0 and π on each cap
    const v0 = try b.vertex(.{ r, 0, z0 });
    const v1 = try b.vertex(.{ -r, 0, z0 });
    const v2 = try b.vertex(.{ r, 0, z1 });
    const v3 = try b.vertex(.{ -r, 0, z1 });
    // The surface and the curves
    const side = b.interner.cylinder(allocator, g, .{ .frame = Frame.init(.{ 0, 0, z0 }, vec.X3, vec.Z3), .r = r }) catch |e| return b.fail(e);
    const bottom_circle = b.interner.circle(allocator, g, aboutAxis(z0, r)) catch |e| return b.fail(e);
    const top_circle = b.interner.circle(allocator, g, aboutAxis(z1, r)) catch |e| return b.fail(e);
    const seam0 = try b.line(.{ r, 0, z0 }, .{ r, 0, z1 });
    const seam1 = try b.line(.{ -r, 0, z0 }, .{ -r, 0, z1 });
    // Pcurves on the side: arcs are horizontal lines, seams vertical ones, in (u, v)
    const pc_bottom = g.addLine2(allocator, .{ .o = .{ 0, 0 }, .d = .{ 1, 0 } }) catch |e| return b.fail(e);
    const pc_top = g.addLine2(allocator, .{ .o = .{ 0, height }, .d = .{ 1, 0 } }) catch |e| return b.fail(e);
    const pc_seam0 = g.addLine2(allocator, .{ .o = .{ 0, 0 }, .d = .{ 0, 1 } }) catch |e| return b.fail(e);
    const pc_seam_pi = g.addLine2(allocator, .{ .o = .{ PI, 0 }, .d = .{ 0, 1 } }) catch |e| return b.fail(e);
    const pc_seam_2pi = g.addLine2(allocator, .{ .o = .{ TWO_PI, 0 }, .d = .{ 0, 1 } }) catch |e| return b.fail(e);
    // Face A: u in [0, π]; counter-clockwise in UV (the normal is outward)
    const a_edges = [4]sew.EdgeSpec{
        .{ .start = v0, .end = v1, .curve = bottom_circle, .t0 = 0, .t1 = PI, .pcurve = pc_bottom },
        .{ .start = v1, .end = v3, .curve = seam1, .t0 = 0, .t1 = height, .pcurve = pc_seam_pi },
        .{ .start = v3, .end = v2, .curve = top_circle, .t0 = 0, .t1 = PI, .forward = false, .pcurve = pc_top },
        .{ .start = v2, .end = v0, .curve = seam0, .t0 = 0, .t1 = height, .forward = false, .pcurve = pc_seam0 },
    };
    // Face B: u in [π, 2π]
    const b_edges = [4]sew.EdgeSpec{
        .{ .start = v1, .end = v0, .curve = bottom_circle, .t0 = PI, .t1 = TWO_PI, .pcurve = pc_bottom },
        .{ .start = v0, .end = v2, .curve = seam0, .t0 = 0, .t1 = height, .pcurve = pc_seam_2pi },
        .{ .start = v2, .end = v3, .curve = top_circle, .t0 = PI, .t1 = TWO_PI, .forward = false, .pcurve = pc_top },
        .{ .start = v3, .end = v1, .curve = seam1, .t0 = 0, .t1 = height, .forward = false, .pcurve = pc_seam_pi },
    };
    // The bottom cap, normal −z: clockwise seen from above, so the arcs run backwards
    const bottom_edges = [2]sew.EdgeSpec{
        .{ .start = v0, .end = v1, .curve = bottom_circle, .t0 = PI, .t1 = TWO_PI, .forward = false },
        .{ .start = v1, .end = v0, .curve = bottom_circle, .t0 = 0, .t1 = PI, .forward = false },
    };
    // The top cap, normal +z: counter-clockwise seen from above
    const top_edges = [2]sew.EdgeSpec{
        .{ .start = v2, .end = v3, .curve = top_circle, .t0 = 0, .t1 = PI },
        .{ .start = v3, .end = v2, .curve = top_circle, .t0 = PI, .t1 = TWO_PI },
    };
    // Caps of exact circles, the only planes there
    const bottom_plane = try b.plane(Frame.init(.{ 0, 0, z0 }, vec.X3, vec.neg(vec.Z3)), &.{});
    const top_plane = try b.plane(Frame.init(.{ 0, 0, z1 }, vec.X3, vec.Z3), &.{});
    const cap_box = geometry.Box2{ .min = .{ -r, -r }, .max = .{ r, r } };
    const specs = [4]sew.FaceSpec{
        .{ .surface = side, .loops = &.{.{ .edges = &a_edges }}, .uv_box = .{ .min = .{ 0, 0 }, .max = .{ PI, height } } },
        .{ .surface = side, .loops = &.{.{ .edges = &b_edges }}, .uv_box = .{ .min = .{ PI, 0 }, .max = .{ TWO_PI, height } } },
        .{ .surface = bottom_plane, .loops = &.{.{ .edges = &bottom_edges }}, .uv_box = cap_box },
        .{ .surface = top_plane, .loops = &.{.{ .edges = &top_edges }}, .uv_box = cap_box },
    };
    return b.finish(&specs, .outer);
}

/// A sphere of radius `r` about the origin: two hemispheres `u ∈ [0, π]` and `[π, 2π]` over
/// `v ∈ [−π/2, π/2]` (D7), the meridian through `(r, 0, 0)` one great circle used in two
/// halves as the seams, and a degenerate edge at each pole in each face.
pub fn sphere(allocator: std.mem.Allocator, tol: Tolerance, r: f64, diag: *Diagnostics) Error!Body {
    try diagnostics.input.positive(diag, "radius", r);
    var b = try Builder.init(allocator, tol, .solid, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    b.made = "faces of the sphere, within its features nearer than the minimum feature size,";
    b.across = 2 * r;
    const g = &b.body.geometry;
    const south = try b.vertex(.{ 0, 0, -r });
    const north = try b.vertex(.{ 0, 0, r });
    const surface = b.interner.sphere(allocator, g, .{ .frame = Frame.world, .r = r }) catch |e| return b.fail(e);
    // The meridian in the xz-plane, parameter θ: θ = v on the half at u = 0 (south to
    // north through (r, 0, 0)), θ = π − v on the half at u = π (north to south)
    const meridian = b.interner.circle(allocator, g, .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Z3, .r = r }) catch |e| return b.fail(e);
    const pole_s = try b.pointCurve(.{ 0, 0, -r });
    const pole_n = try b.pointCurve(.{ 0, 0, r });
    const pc_south = try b.pcurveLine(.{ 0, -HALF_PI }, .{ 1, 0 });
    const pc_north = try b.pcurveLine(.{ 0, HALF_PI }, .{ 1, 0 });
    const pc_m0 = try b.pcurveLine(.{ 0, 0 }, .{ 0, 1 });
    const pc_mpi = try b.pcurveLine(.{ PI, PI }, .{ 0, -1 });
    const pc_m2pi = try b.pcurveLine(.{ TWO_PI, 0 }, .{ 0, 1 });
    // Face A: u in [0, π], counter-clockwise in UV: the south pole, up the seam at u = π,
    // the north pole backwards, down the seam at u = 0
    const a_edges = [4]sew.EdgeSpec{
        .{ .start = south, .end = south, .curve = pole_s, .t0 = 0, .t1 = PI, .pcurve = pc_south, .flags = DEGENERATE },
        .{ .start = south, .end = north, .curve = meridian, .t0 = HALF_PI, .t1 = 3.0 * HALF_PI, .forward = false, .pcurve = pc_mpi },
        .{ .start = north, .end = north, .curve = pole_n, .t0 = 0, .t1 = PI, .forward = false, .pcurve = pc_north, .flags = DEGENERATE },
        .{ .start = north, .end = south, .curve = meridian, .t0 = -HALF_PI, .t1 = HALF_PI, .forward = false, .pcurve = pc_m0 },
    };
    // Face B: u in [π, 2π]
    const b_edges = [4]sew.EdgeSpec{
        .{ .start = south, .end = south, .curve = pole_s, .t0 = PI, .t1 = TWO_PI, .pcurve = pc_south, .flags = DEGENERATE },
        .{ .start = south, .end = north, .curve = meridian, .t0 = -HALF_PI, .t1 = HALF_PI, .pcurve = pc_m2pi },
        .{ .start = north, .end = north, .curve = pole_n, .t0 = PI, .t1 = TWO_PI, .forward = false, .pcurve = pc_north, .flags = DEGENERATE },
        .{ .start = north, .end = south, .curve = meridian, .t0 = HALF_PI, .t1 = 3.0 * HALF_PI, .pcurve = pc_mpi },
    };
    const specs = [2]sew.FaceSpec{
        .{ .surface = surface, .loops = &.{.{ .edges = &a_edges }}, .uv_box = .{ .min = .{ 0, -HALF_PI }, .max = .{ PI, HALF_PI } } },
        .{ .surface = surface, .loops = &.{.{ .edges = &b_edges }}, .uv_box = .{ .min = .{ PI, -HALF_PI }, .max = .{ TWO_PI, HALF_PI } } },
    };
    return b.finish(&specs, .outer);
}

/// A cone from radius `r1` at the bottom to `r2` at the top (one of them may be 0: an
/// apex), `height` along `z` from the origin or about it when `center`: two half-faces of
/// one conical surface split at `u = 0` and `u = π` (D7), two generator seams, a planar
/// cap at each end that has a radius, and a degenerate edge in each face at an apex.
/// Equal radii give the cylinder.
pub fn cone(allocator: std.mem.Allocator, tol: Tolerance, r1: f64, r2: f64, height: f64, center: bool, diag: *Diagnostics) Error!Body {
    try diagnostics.input.finite(diag, "r1", r1);
    try diagnostics.input.finite(diag, "r2", r2);
    if (r1 < 0) return diag.fail(error.InvalidInput, .{ .code = .not_positive, .entity = .{ .kind = .argument }, .label = "r1", .measured = r1 });
    if (r2 < 0) return diag.fail(error.InvalidInput, .{ .code = .not_positive, .entity = .{ .kind = .argument }, .label = "r2", .measured = r2 });
    try diagnostics.input.positive(diag, "the larger radius", @max(r1, r2));
    try diagnostics.input.positive(diag, "height", height);
    if (r1 == r2) return cylinder(allocator, tol, r1, height, center, diag);
    var b = try Builder.init(allocator, tol, .solid, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    b.made = "faces of the cone, within its features nearer than the minimum feature size,";
    b.apart = height;
    b.across = 2 * if (r1 == 0) r2 else if (r2 == 0) r1 else @min(r1, r2);
    const z0: f64 = if (center) -height / 2.0 else 0;
    const z1 = z0 + height;
    try refuseShortCircle(.{ aboutAxis(z0, r1), aboutAxis(z1, r2) }, tol, diag);
    const g = &b.body.geometry;
    // The surface: v is the distance along a generator from the bottom, where the radius
    // is r1; the half-angle is negative for a cone that narrows upward
    const half_angle = trig.atan2(r2 - r1, height);
    // By its rise and its run: over the angle's cosine, which rounds by a share of one, it was up
    // to 0.05 off on a cone 1e5 across and hardly high, refused (find of)
    const v_top = std.math.hypot(height, r2 - r1);
    const surface = b.interner.cone(allocator, g, .{ .frame = Frame.init(.{ 0, 0, z0 }, vec.X3, vec.Z3), .r = r1, .half_angle = half_angle }) catch |e| return b.fail(e);
    // The ends: a circle with two vertices, or an apex
    const bottom_0 = try b.vertex(.{ r1, 0, z0 });
    const bottom_pi = if (r1 > 0) try b.vertex(.{ -r1, 0, z0 }) else bottom_0;
    const top_0 = try b.vertex(.{ r2, 0, z1 });
    const top_pi = if (r2 > 0) try b.vertex(.{ -r2, 0, z1 }) else top_0;
    const bottom_curve = if (r1 > 0) b.interner.circle(allocator, g, aboutAxis(z0, r1)) catch |e| return b.fail(e) else try b.pointCurve(.{ 0, 0, z0 });
    const top_curve = if (r2 > 0) b.interner.circle(allocator, g, aboutAxis(z1, r2)) catch |e| return b.fail(e) else try b.pointCurve(.{ 0, 0, z1 });
    const bottom_flags: types.EdgeFlags = if (r1 > 0) .{} else DEGENERATE;
    const top_flags: types.EdgeFlags = if (r2 > 0) .{} else DEGENERATE;
    const pc_bottom = try b.pcurveLine(.{ 0, 0 }, .{ 1, 0 });
    const pc_top = try b.pcurveLine(.{ 0, v_top }, .{ 1, 0 });
    // The generators at u = 0 (with its pcurve at 0 for face A and at 2π for face B) and π
    const gen_0 = try b.generator(.{ r1, 0, z0 }, .{ r2, 0, z1 }, 0);
    const gen_2pi = try b.generator(.{ r1, 0, z0 }, .{ r2, 0, z1 }, TWO_PI);
    const gen_pi = try b.generator(.{ -r1, 0, z0 }, .{ -r2, 0, z1 }, PI);
    // Face A: u in [0, π], counter-clockwise in UV
    const a_edges = [4]sew.EdgeSpec{
        .{ .start = bottom_0, .end = bottom_pi, .curve = bottom_curve, .t0 = 0, .t1 = PI, .pcurve = pc_bottom, .flags = bottom_flags },
        .{ .start = bottom_pi, .end = top_pi, .curve = gen_pi.curve, .t0 = gen_pi.t0, .t1 = gen_pi.t1, .forward = gen_pi.forward, .pcurve = gen_pi.pcurve, .off = gen_pi.off },
        .{ .start = top_pi, .end = top_0, .curve = top_curve, .t0 = 0, .t1 = PI, .forward = false, .pcurve = pc_top, .flags = top_flags },
        .{ .start = top_0, .end = bottom_0, .curve = gen_0.curve, .t0 = gen_0.t0, .t1 = gen_0.t1, .forward = !gen_0.forward, .pcurve = gen_0.pcurve, .off = gen_0.off },
    };
    // Face B: u in [π, 2π]
    const b_edges = [4]sew.EdgeSpec{
        .{ .start = bottom_pi, .end = bottom_0, .curve = bottom_curve, .t0 = PI, .t1 = TWO_PI, .pcurve = pc_bottom, .flags = bottom_flags },
        .{ .start = bottom_0, .end = top_0, .curve = gen_2pi.curve, .t0 = gen_2pi.t0, .t1 = gen_2pi.t1, .forward = gen_2pi.forward, .pcurve = gen_2pi.pcurve, .off = gen_2pi.off },
        .{ .start = top_0, .end = top_pi, .curve = top_curve, .t0 = PI, .t1 = TWO_PI, .forward = false, .pcurve = pc_top, .flags = top_flags },
        .{ .start = top_pi, .end = bottom_pi, .curve = gen_pi.curve, .t0 = gen_pi.t0, .t1 = gen_pi.t1, .forward = !gen_pi.forward, .pcurve = gen_pi.pcurve, .off = gen_pi.off },
    };
    // The caps, as the cylinder's: the bottom clockwise seen from above, the top counter-
    // clockwise
    const bottom_edges = [2]sew.EdgeSpec{
        .{ .start = bottom_0, .end = bottom_pi, .curve = bottom_curve, .t0 = PI, .t1 = TWO_PI, .forward = false },
        .{ .start = bottom_pi, .end = bottom_0, .curve = bottom_curve, .t0 = 0, .t1 = PI, .forward = false },
    };
    const top_edges = [2]sew.EdgeSpec{
        .{ .start = top_0, .end = top_pi, .curve = top_curve, .t0 = 0, .t1 = PI },
        .{ .start = top_pi, .end = top_0, .curve = top_curve, .t0 = PI, .t1 = TWO_PI },
    };
    var specs: [4]sew.FaceSpec = undefined;
    var n: usize = 0;
    specs[n] = .{ .surface = surface, .loops = &.{.{ .edges = &a_edges }}, .uv_box = .{ .min = .{ 0, 0 }, .max = .{ PI, v_top } } };
    n += 1;
    specs[n] = .{ .surface = surface, .loops = &.{.{ .edges = &b_edges }}, .uv_box = .{ .min = .{ PI, 0 }, .max = .{ TWO_PI, v_top } } };
    n += 1;
    if (r1 > 0) {
        specs[n] = .{ .surface = try b.plane(Frame.init(.{ 0, 0, z0 }, vec.X3, vec.neg(vec.Z3)), &.{}), .loops = &.{.{ .edges = &bottom_edges }}, .uv_box = .{ .min = .{ -r1, -r1 }, .max = .{ r1, r1 } } };
        n += 1;
    }
    if (r2 > 0) {
        // Two caps nearer than the zone are on one plane, the bottom's
        const top = try b.facingPlane(Frame.init(.{ 0, 0, z1 }, vec.X3, vec.Z3), &.{});
        specs[n] = .{ .surface = top.surface, .loops = &.{.{ .edges = &top_edges }}, .uv_box = .{ .min = .{ -r2, -r2 }, .max = .{ r2, r2 } }, .off = top.off };
        n += 1;
    }
    return b.finish(specs[0..n], .outer);
}

/// A ring torus about `z` through the origin: the tube of radius `minor` about the circle
/// of radius `major`, as four faces, `u` (about the axis) and `v` (about the tube) each
/// split at 0 and π (D7). The tube must be thinner than the ring.
pub fn torus(allocator: std.mem.Allocator, tol: Tolerance, major: f64, minor: f64, diag: *Diagnostics) Error!Body {
    try diagnostics.input.positive(diag, "major radius", major);
    try diagnostics.input.positive(diag, "minor radius", minor);
    if (!(minor < major)) return diag.fail(error.InvalidInput, .{ .code = .not_positive, .entity = .{ .kind = .argument }, .label = "the ring's width (major − minor)", .measured = major - minor });
    var b = try Builder.init(allocator, tol, .solid, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    b.made = "faces of the torus, within its features nearer than the minimum feature size,";
    b.across = 2 * @min(minor, major - minor);
    const g = &b.body.geometry;
    const surface = b.interner.torus(allocator, g, .{ .frame = Frame.world, .major = major, .minor = minor }) catch |e| return b.fail(e);
    // The vertices at (u, v) in {0, π}²; the circles along u at v = 0 (outer) and v = π
    // (inner), and along v (the tube) at u = 0 and u = π, each with its own parameter
    const corner = [2][2]types.VertexIndex{
        .{ try b.vertex(.{ major + minor, 0, 0 }), try b.vertex(.{ major - minor, 0, 0 }) },
        .{ try b.vertex(.{ -(major + minor), 0, 0 }), try b.vertex(.{ -(major - minor), 0, 0 }) },
    };
    const outer = b.interner.circle(allocator, g, .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .r = major + minor }) catch |e| return b.fail(e);
    const inner = b.interner.circle(allocator, g, .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .r = major - minor }) catch |e| return b.fail(e);
    const tube_0 = b.interner.circle(allocator, g, .{ .c = .{ major, 0, 0 }, .x = vec.X3, .y = vec.Z3, .r = minor }) catch |e| return b.fail(e);
    const tube_pi = b.interner.circle(allocator, g, .{ .c = .{ -major, 0, 0 }, .x = vec.neg(vec.X3), .y = vec.Z3, .r = minor }) catch |e| return b.fail(e);
    const along_u = [2]geometry.CurveRef{ outer, inner };
    const along_v = [2]geometry.CurveRef{ tube_0, tube_pi };
    // Pcurves: a line at v = 0, π, 2π along u, and at u = 0, π, 2π along v
    var pc_u: [3]geometry.PCurveRef = undefined;
    var pc_v: [3]geometry.PCurveRef = undefined;
    for (0..3) |k| {
        const at = @as(f64, @floatFromInt(k)) * PI;
        pc_u[k] = try b.pcurveLine(.{ 0, at }, .{ 1, 0 });
        pc_v[k] = try b.pcurveLine(.{ at, 0 }, .{ 0, 1 });
    }
    // Each face (i, j) covers u in [iπ, (i+1)π], v in [jπ, (j+1)π]: counter-clockwise in
    // UV, along u at the low v, along v at the high u, back along u at the high v, back
    // along v at the low u
    var edges: [4][4]sew.EdgeSpec = undefined;
    var loops: [4][1]sew.LoopSpec = undefined;
    var specs: [4]sew.FaceSpec = undefined;
    for (0..2) |i| for (0..2) |j| {
        const f = i * 2 + j;
        const u_low = @as(f64, @floatFromInt(i)) * PI;
        const v_low = @as(f64, @floatFromInt(j)) * PI;
        edges[f] = .{
            .{ .start = corner[i][j], .end = corner[1 - i][j], .curve = along_u[j], .t0 = u_low, .t1 = u_low + PI, .pcurve = pc_u[j] },
            .{ .start = corner[1 - i][j], .end = corner[1 - i][1 - j], .curve = along_v[1 - i], .t0 = v_low, .t1 = v_low + PI, .pcurve = pc_v[i + 1] },
            .{ .start = corner[1 - i][1 - j], .end = corner[i][1 - j], .curve = along_u[1 - j], .t0 = u_low, .t1 = u_low + PI, .forward = false, .pcurve = pc_u[j + 1] },
            .{ .start = corner[i][1 - j], .end = corner[i][j], .curve = along_v[i], .t0 = v_low, .t1 = v_low + PI, .forward = false, .pcurve = pc_v[i] },
        };
        loops[f] = .{.{ .edges = &edges[f] }};
        specs[f] = .{ .surface = surface, .loops = &loops[f], .uv_box = .{ .min = .{ u_low, v_low }, .max = .{ u_low + PI, v_low + PI } } };
    };
    return b.finish(&specs, .outer);
}

/// A sheet body of one planar face on `z = 0` bounded by the polygon `points` (counter-
/// clockwise; a clockwise outline is turned around), with no holes.
pub fn polygon(allocator: std.mem.Allocator, tol: Tolerance, points: []const Vec2, diag: *Diagnostics) Error!Body {
    const outline = [_][]const Vec2{points};
    return polygonsEvenOdd(allocator, tol, &outline, diag);
}

/// A rectangle of `x` by `y` from the origin, or about it when `center`.
pub fn square(allocator: std.mem.Allocator, tol: Tolerance, x: f64, y: f64, center: bool, diag: *Diagnostics) Error!Body {
    try diagnostics.input.positive(diag, "x", x);
    try diagnostics.input.positive(diag, "y", y);
    const ox: f64 = if (center) -x / 2.0 else 0;
    const oy: f64 = if (center) -y / 2.0 else 0;
    const points = [4]Vec2{ .{ ox, oy }, .{ ox + x, oy }, .{ ox + x, oy + y }, .{ ox, oy + y } };
    return polygon(allocator, tol, &points, diag);
}

/// A sheet body of one planar face on `z = 0`: the exact disc of radius `r` about the
/// origin, bounded by two half-circle edges meeting at `(±r, 0)`.
pub fn circle(allocator: std.mem.Allocator, tol: Tolerance, r: f64, diag: *Diagnostics) Error!Body {
    try diagnostics.input.positive(diag, "radius", r);
    var b = try Builder.init(allocator, tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const v0 = try b.vertex(.{ r, 0, 0 });
    const v1 = try b.vertex(.{ -r, 0, 0 });
    const c = b.interner.circle(allocator, &b.body.geometry, .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .r = r }) catch |e| return b.fail(e);
    const edges = [2]sew.EdgeSpec{
        .{ .start = v0, .end = v1, .curve = c, .t0 = 0, .t1 = PI },
        .{ .start = v1, .end = v0, .curve = c, .t0 = PI, .t1 = TWO_PI },
    };
    // A sheet's one plane
    const plane = try b.plane(Frame.world, &.{});
    const specs = [1]sew.FaceSpec{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ -r, -r }, .max = .{ r, r } } }};
    return b.finish(&specs, .sheet);
}

/// A sheet body on `z = 0` of the region the polygons `contours` fill by the even-odd
/// rule, whichever way each runs: an outline inside another is a hole, one inside the
/// hole an island, outlines apart are faces of their own, and a self-crossing outline
/// fills both its lobes (the overlay engine's fill). A contour of fewer than three points
/// is refused; a point repeating the one before it is that corner once.
pub fn polygonsEvenOdd(allocator: std.mem.Allocator, tol: Tolerance, contours: []const []const Vec2, diag: *Diagnostics) Error!Body {
    try diagnostics.input.nonEmpty(diag, "contours", contours.len);
    for (contours) |c| {
        if (c.len < 3) return diag.fail(error.InvalidInput, .{ .code = .empty_input, .label = "a contour", .measured = @floatFromInt(c.len), .threshold = 3 });
        for (c) |p| {
            try diagnostics.input.finite(diag, "a point", p[0]);
            try diagnostics.input.finite(diag, "a point", p[1]);
        }
    }
    var sheet = try sketch_boolean.evenOdd(allocator, tol, contours, diag);
    errdefer sheet.deinit();
    // A region of no area is no polygon (a contour along a line, or outlines cancelling)
    if (sheet.isEmpty()) return diag.fail(error.Degenerate, .{ .code = .empty_input, .label = "the polygon's area" });
    return sheet;
}

/// An edge of an outline for `outlines`: from `a` to `b`, straight, or along the circle of
/// `arc` (its centre and radius; counter-clockwise about the centre when `ccw`).
pub const OutlineEdge = overlay.InputEdge;
pub const OutlineArc = overlay.Arc;

/// A sheet body on `z = 0` filled by the even-odd rule from closed outlines of lines and
/// arcs: a closed path, a rectangle with rounded corners, a polygon with eased corners,
/// exact. An outline's edges run head to tail, each ending within the zone of where the
/// next starts, and an arc's ends lie on its circle within the zone; a full circle is two
/// arcs. Which way an outline runs does not matter (the even-odd rule: an outline inside
/// another is a hole, a self-crossing one fills both lobes). Refused with a finding when
/// an edge is unchained, an arc's end is off its circle, a radius is not positive, or the
/// outlines enclose no area.
pub fn outlines(allocator: std.mem.Allocator, tol: Tolerance, contours: []const []const OutlineEdge, diag: *Diagnostics) Error!Body {
    try diagnostics.input.nonEmpty(diag, "outlines", contours.len);
    for (contours) |c| {
        try diagnostics.input.nonEmpty(diag, "an outline", c.len);
        for (c, 0..) |e, i| {
            for ([_]f64{ e.a[0], e.a[1], e.b[0], e.b[1] }) |x| try diagnostics.input.finite(diag, "a point", x);
            if (e.arc) |arc| {
                try diagnostics.input.finite(diag, "an arc's centre", arc.c[0]);
                try diagnostics.input.finite(diag, "an arc's centre", arc.c[1]);
                try diagnostics.input.positive(diag, "an arc's radius", arc.r);
                for ([_]Vec2{ e.a, e.b }) |p| {
                    const off = @abs(vec.distance2(p, arc.c) - arc.r);
                    if (off > tol.zone) return diag.fail(error.InvalidInput, .{ .code = .vertex_off_curve, .entity = .of(.edge, i), .label = "an arc's end off its circle", .measured = off, .threshold = tol.zone });
                }
            }
            const gap = vec.distance2(e.b, c[(i + 1) % c.len].a);
            if (gap > tol.zone) return diag.fail(error.InvalidInput, .{ .code = .loop_not_connected, .entity = .of(.edge, i), .label = "an outline's edge ends off the next one's start", .measured = gap, .threshold = tol.zone });
        }
    }
    var sheet = try sketch_boolean.evenOddEdges(allocator, tol, contours, diag);
    errdefer sheet.deinit();
    if (sheet.isEmpty()) return diag.fail(error.Degenerate, .{ .code = .empty_input, .label = "the outlines' area" });
    return sheet;
}

/// A solid from triangles over `points` (each triangle's corners counter-clockwise seen
/// from outside), coplanar triangles sharing one plane record, a triangle facing against
/// the record's normal taking the opposite sense (two parts touching across a plane): a
/// closed triangulated polyhedron. Triangles that don't close a shell, or that pass through
/// each other (`faces_intersect`), are `error.NotValid`.
pub fn polyhedron(allocator: std.mem.Allocator, tol: Tolerance, points: []const Vec3, triangles: []const [3]u32, diag: *Diagnostics) Error!Body {
    try diagnostics.input.nonEmpty(diag, "points", points.len);
    try diagnostics.input.nonEmpty(diag, "triangles", triangles.len);
    for (triangles) |t| for (t) |i| {
        if (i >= points.len) return diag.fail(error.InvalidInput, .{ .code = .index_out_of_range, .label = "a triangle's corner", .measured = @floatFromInt(i), .threshold = @floatFromInt(points.len) });
    };
    for (points) |p| for (p) |c| try diagnostics.input.finite(diag, "a point", c);
    var b = try Builder.init(allocator, tol, .solid, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    b.made = "the triangles' faces, within their features nearer than the minimum feature size,";
    b.triangles = true;
    // Every point record becomes one vertex: points the interner welds (a corner listed
    // twice, as an indexed mesh with duplicated vertices has it) are one vertex, as the
    // hull maps them; the hull's unused points are the caller's to drop
    const vertices = try allocator.alloc(types.VertexIndex, points.len);
    defer allocator.free(vertices);
    var of_record: std.AutoHashMapUnmanaged(u32, types.VertexIndex) = .empty;
    defer of_record.deinit(allocator);
    for (points, 0..) |p, i| {
        const r = try b.point(p);
        const slot = try of_record.getOrPut(allocator, @backingInt(r));
        if (!slot.found_existing) slot.value_ptr.* = try b.vertexAt(r);
        vertices[i] = slot.value_ptr.*;
    }
    const edges = try allocator.alloc([3]sew.EdgeSpec, triangles.len);
    defer allocator.free(edges);
    const loops = try allocator.alloc([1]sew.LoopSpec, triangles.len);
    defer allocator.free(loops);
    const specs = try allocator.alloc(sew.FaceSpec, triangles.len);
    defer allocator.free(specs);
    // Each triangle's welded corners, as its edges and its plane hold them, and its frame;
    // its edges' lines and its plane then decided as sets, what the triangles know together
    // (`decideLines`, `decidePlanes`): asked triangle by triangle, the first kept took a
    // later one it held, in the order the triangles come in
    const corners = try allocator.alloc([3]Vec3, triangles.len);
    defer allocator.free(corners);
    const faces = try allocator.alloc(intern_set.Face, triangles.len);
    defer allocator.free(faces);
    const pieces = try allocator.alloc([2]Vec3, 3 * triangles.len);
    defer allocator.free(pieces);
    for (triangles, corners, faces, 0..) |t, *c, *face, f| {
        const p0 = b.body.point(vertices[t[0]]);
        const p1 = b.body.point(vertices[t[1]]);
        const p2 = b.body.point(vertices[t[2]]);
        // A triangle two of whose corners are welded into one collapses to its edge
        for (0..3) |k| {
            if (vertices[t[k]] == vertices[t[(k + 1) % 3]]) return diag.fail(error.Degenerate, .{ .code = .edge_too_short, .label = "a triangle's edge", .measured = @floatFromInt(f) });
        }
        // The plane read from the corners whichever is listed first: normal and origin taken
        // at the first, a needle's plane 1e6 long missed its own corners by 2.6 zones, and
        // two solids 1.9 zones apart were made or refused by the listing (the rounding
        // audit of 2026-12-27, E2)
        const plane = incidence.CornersPlane.through(.{ p0, p1, p2 }) orelse return diag.fail(error.Degenerate, .{ .code = .face_without_loop, .label = "a flat triangle", .measured = @floatFromInt(f) });
        const x = vec.normalized(vec.sub(p1, p0)) orelse return diag.fail(error.Degenerate, .{ .code = .edge_too_short, .label = "a triangle's edge", .measured = @floatFromInt(f) });
        c.* = .{ p0, p1, p2 };
        face.* = .{ .frame = Frame.init(plane.on, x, plane.normal), .holds = c };
        for (0..3) |k| pieces[3 * f + k] = .{ c[k], c[(k + 1) % 3] };
    }
    try b.decideLines(pieces);
    try b.decidePlanes(faces);
    for (triangles, corners, faces, 0..) |t, *c, face, f| {
        for (0..3) |k| {
            edges[f][k] = try b.straight(vertices[t[k]], vertices[t[(k + 1) % 3]]);
        }
        loops[f] = .{.{ .edges = &edges[f] }};
        // The plane record is shared whichever way a coplanar triangle faces
        const facing = try b.facingPlane(face.frame, c);
        // The plane a face was given has its own x; the UV box is in that plane's frame
        const given = b.body.geometry.planes.items[facing.surface.index].frame;
        var uv = geometry.Box2.empty;
        for (t) |k| {
            const l = given.toLocal(b.body.point(vertices[k]));
            uv.grow(.{ l[0], l[1] });
        }
        specs[f] = .{ .surface = facing.surface, .same_sense = facing.same_sense, .loops = &loops[f], .uv_box = uv, .off = facing.off };
    }
    return b.finish(specs, .outer);
}
