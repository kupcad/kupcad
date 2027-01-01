//! The boolean's last phase on the result (docs/architecture.md §7.4 step 7, KNOWLEDGE §7;
//! Stroud's coplanar annihilation, OCCT's `UnifySameDomain` in little): what the splitting
//! left that the result does not need, removed by Euler operators so every step keeps the
//! structure (topology/euler.zig).
//!
//! - Two faces across an edge on the same surface record, facing the same way, of the same
//!   attribute (two materials on one plane stay two faces), become one (`kef`, the dying
//!   face's holes moved over first), but for those that as one would lie on a third face
//!   (`oneFaces`); never across a seam (D7), and never across an edge
//!   with a copy, where another solid touches the face along the line (merged, the line
//!   would lie inside the face: the overlap rules' find, 2026-11-12).
//! - An edge whose two coedges a merge left in one loop goes: a spur (`kevSpur`, its far
//!   vertex with it unless another shell touches the face there; a hole that was a lone
//!   slit, then a loop of one vertex, with `kvh`) or a bridge between an outer boundary and a hole (`kemr`, the loop
//!   with the larger area about the outward normal kept first, as the outer).
//! - A chain of edges through vertices with two line edges each becomes one edge
//!   (`kevJoin` at each vertex inside it; OCCT's `UnifySameDomain` merging a chain of
//!   edges through two-valent vertices): pieces of one curve record, or on a line of its
//!   edges that holds every vertex of the chain within the intersection tolerance and its
//!   gap, every edge within the angle, and stays on the chain's faces as the checker holds
//!   an edge to them, decided with D27's band. A chain no line holds splits at the vertex
//!   farthest from the chord between its ends (Douglas–Peucker), each side decided alike:
//!   geometry decides, never the vertices' numbering. The boolean gives each edge its
//!   source's line (D28), so pieces of two operands' edges meet so, and the joined edge
//!   keeps one of them; where two hold the run as near its faces to rounding, the line
//!   through the run's ends (`hold`, an exception to D28 at that tie alone).
//! - An edge no longer than the minimum feature size (`check.shortest`, measured as the
//!   checker measures it, `check.edgeLength`, D27's band beyond) collapses, with every
//!   short edge joined to it at a vertex, one cluster at once (OCCT's `MakeVertex` of a
//!   connected group), into the member nearer the lines moved to it, several as near into
//!   their centroid (`settle`, an exception to D28 at that tie alone; `kevMergeCopies`),
//!   the edges at the other members moved there, their ranges taken to it and its gap grown to hold their lines (`coverLine`), when neither of its faces is left with fewer than
//!   three edges; one left is recorded (`recordSlivers`), and the
//!   checker's `edge_too_short` on it refused by design after its faults
//!   (`pipeline.refuseInvalid`), never taken for one. Where solids
//!   touch along it, its copies collapse with it, each solid's edges moved (OCCT's small
//!   edge removal replaces the vertex in every edge that shares it), a copy that is a spur
//!   in a face's loop (a solid touching the face along the edge) leaving that loop. (The paves keep
//!   merged vertices further apart than the intersection tolerance, so this is for what a
//!   vertex merge moved: two vertices of one operand each moved toward the other.)
//!
//! Repeated until nothing changes, then the tombstones are compacted away.

const std = @import("std");
const vec = @import("../math/vec.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const euler = @import("../topology/euler.zig");
const work = @import("../work.zig");
const in_face = @import("../query/in_face.zig");
const canonical = @import("../geometry/canonical.zig");
const incidence = @import("../geometry/incidence.zig");
const predicates = @import("../math/predicates.zig");
const check = @import("../topology/check.zig");
const integrals = @import("../topology/integrals.zig");
const cover = @import("../topology/cover.zig");
const chain_runs = @import("../geometry/runs.zig");
const union_find = @import("../math/union_find.zig");
const planar_faces = @import("../intersect/planar_faces.zig");
const overlap = @import("../query/overlap.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Stray = chain_runs.Stray;
const Body = body_mod.Body;
const Diagnostics = diagnostics.Diagnostics;
const CurveRef = @import("../geometry/types.zig").CurveRef;
const Line = @import("../geometry/curves.zig").Line;
const Off = canonical.LineOff;
const Error = diagnostics.Error;

/// Passes at most: each pass that changes something removes an edge, so the edges bound
/// them; this bounds a body whose operators refuse every change after the first.
const MAX_PASSES: usize = 64;

/// The most edges between two vertices a short edge's collapse takes at once (the edge and
/// its copies, one a solid touching along it); more, and the edge is left.
const MAX_COPIES: usize = 8;

/// What simplification did to the faces, for a caller following them (the boolean's
/// face map): each merge, and the renumbering; and the shortest edge a collapse took, for
/// the boolean's closing rules (`Collapsed`).
pub const Log = struct {
    /// Faces merged away, as `{gone, into}` in the order merged, before compaction.
    merged: std.ArrayList([2]u32) = .empty,
    /// Each face's index after compaction, `Body.Remap.NONE` for one removed; owned.
    faces: []u32 = &.{},
    /// The shortest edge `collapseShortEdges` took, null when it took none.
    collapsed: ?Collapsed = null,
    /// The short edges simplification left (`recordSlivers`), by their index after compaction: the checker's
    /// `edge_too_short` or `at_tolerance` on one is refused by design
    /// (`pipeline.refuseInvalid`).
    slivers: std.ArrayList(u32) = .empty,

    pub fn deinit(self: *Log, allocator: std.mem.Allocator) void {
        self.merged.deinit(allocator);
        self.slivers.deinit(allocator);
        allocator.free(self.faces);
        self.* = undefined;
    }
};

/// A short edge collapsed (`collapseShortEdges`): two features of the body nearer than its
/// minimum feature size, its two ends, made one vertex, the edges at the vertices gone
/// moved to the one kept by up to the edge's length. A move that size may take an edge
/// within the intersection tolerance of a face it was apart from, which no rule of the
/// collapse reads and the body's nearest pair, the edge gone, no longer shows: the caller
/// runs the overlap rules on the body for it (`pipeline.boolean`, `overlap.nearRules`;
/// OCCT reports a sub-shape whose vertices' growth makes it interfere with its own
/// argument, `BOPAlgo_AlertAcquiredSelfIntersection`). `vertex`: the vertex its cluster
/// went into, in the compacted body (`Body.Remap.NONE` where a later pass took it too);
/// `length` the edge's, as the checker measures it; `limit` the length it was short by
/// (`check.shortest` and the margin).
pub const Collapsed = struct { vertex: u32, length: f64, limit: f64 };

/// Simplifies `body` in place and compacts it, its face merges and renumbering in `log`
/// when given.
pub fn run(body: *Body, diag: *Diagnostics, log: ?*Log) Error!void {
    var absorbed: Absorbed = .{};
    defer absorbed.deinit(body.allocator);
    var pass: usize = 0;
    while (pass < MAX_PASSES) : (pass += 1) {
        var changed = false;
        changed = try mergeFaces(body, diag, log) or changed;
        changed = try removeInnerEdges(body, diag) or changed;
        changed = try joinEdges(body, &absorbed, diag) or changed;
        changed = try collapseShortEdges(body, diag, log) or changed;
        if (!changed) break;
    }
    if (log) |l| try recordSlivers(body, diag, &l.slivers);
    var remap = body.compact() catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooMany => diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "entities" }),
    };
    defer remap.deinit(body.allocator);
    if (log) |l| {
        l.faces = try body.allocator.dupe(u32, remap.faces);
        if (l.collapsed) |*c| c.vertex = remap.vertices[c.vertex];
        for (l.slivers.items) |*e| e.* = remap.edges[e.*];
    }
}

/// Whether faces `f` and `g` may be one face: of one attribute, on one surface record the
/// same way. The record is the pipeline's (D28, `pipeline.Provenance`): the fragments of
/// one face of an operand share that face's, and the faces the paves found in one plane
/// (`Paves.coplanar`), with every face on a record of theirs, share their group's, so one
/// record is one plane as the paves decided it, and nothing else is one plane. Decided here again by geometry (the normals within
/// the angular tolerance, each face's corners within the intersection tolerance of the
/// other's plane; OCCT's `UnifySameDomain` asks 1e-12 rad and is no step of its boolean),
/// two faces of one operand were made one where a cut left little of them: a flat
/// tetrahedron's two upper faces, 1.2e-4 rad apart about the edge between them, cut by a
/// hull to a strip 3e-3 wide along that edge, their corners 1.6e-7 off each other's
/// planes. The face made of them met the tetrahedron's lower face along both of the edges
/// the two had met it along, two lines from the tetrahedron's corner, which two planes do
/// not share: 6e-5 apart at the strip's far end, the two faces lay on each other between
/// those edges, and the intersection and the difference were bodies whose faces intersect
/// (`faces_intersect`; the locus session on 5c1e164e, 2026-11-20, br).
/// The vertices each joined edge took the place of, by edge: where they were and how far
/// they reached. A line a later pass joins the edge on must hold them as the first did, or
/// the passes decide a chain twice, the second time without the vertices the first took
/// away: a hull's face across a box's bottom and a wall's 1.5e-5 under it left a chain of
/// vertices C, B, A along the two planes' traces, 2.6e-5 apart in the face; a line held C,
/// B, A and another B, A and the next, the fewest runs either way; one way round the first
/// pass took B away, and the second joined C away on the higher trace, which B lay off by
/// more than the tolerance, the edge now 2.6e-5 from where the faces meet and the union a
/// vertex fewer than the other way round, where the first pass took A (the ReleaseSafe
/// session on ff515852, dj, 2026-11-22). With them kept a later pass finds no run the
/// first did not have, and the chain's count is the fewest of its own vertices'.
const Absorbed = struct {
    const Point = struct { p: vec.Vec3, gap: f64 };

    of: std.AutoHashMapUnmanaged(types.EdgeIndex, std.ArrayList(Point)) = .empty,

    fn deinit(self: *Absorbed, allocator: std.mem.Allocator) void {
        var lists = self.of.valueIterator();
        while (lists.next()) |list| list.deinit(allocator);
        self.of.deinit(allocator);
    }

    fn points(self: *const Absorbed, e: types.EdgeIndex) []const Point {
        return if (self.of.getPtr(e)) |list| list.items else &.{};
    }
};

fn sameDomain(body: *const Body, f: types.FaceIndex, g: types.FaceIndex) bool {
    const a = body.face(f);
    const b = body.face(g);
    return a.attribute == b.attribute and a.surface.eql(b.surface) and a.same_sense == b.same_sense;
}

/// Merges across edges between faces that may be one, but not across an edge with a copy
/// (another edge between its vertices: two solids touching along it, assembled as one edge
/// per solid), whose line the touching solid needs as a boundary of this face.
///
/// Which are one is decided first, of all the faces at once (`oneFaces`): two that as one would
/// lie on a third stay two.
fn mergeFaces(body: *Body, diag: *Diagnostics, log: ?*Log) Error!bool {
    var copies = try Copies.of(body);
    defer copies.deinit(body.allocator);
    const one = try oneFaces(body, &copies, diag) orelse return false;
    defer body.allocator.free(one);
    var changed = false;
    for (0..body.edges.items.len) |i| {
        const f, const g = joinable(body, &copies, i) orelse continue;
        if (one[@backingInt(f)] != one[@backingInt(g)]) continue;
        const c = body.edges.items[i].coedge;
        const p = body.coedge(c).partner;
        // The dying face is the one whose outer loop the edge is on
        const dying_coedge = if (body.face(f).first_loop == body.coedge(c).loop) c else if (body.face(g).first_loop == body.coedge(p).loop) p else continue;
        const dying = body.loop(body.coedge(dying_coedge).loop).face;
        const keep = if (dying == f) g else f;
        // Its holes go to the face it joins
        var hole = body.loop(body.face(dying).first_loop).next_in_face;
        while (hole != .none) {
            const next = body.loop(hole).next_in_face;
            body.removeLoop(dying, hole);
            body.appendLoop(keep, hole);
            body.loop(hole).face = keep;
            hole = next;
        }
        // Its box joins the face's, both in their one record's frame
        body.face(keep).uv_box = body.face(keep).uv_box.merge(body.face(dying).uv_box);
        euler.kef(body, dying_coedge) catch |err| return eulerError(diag, err);
        if (log) |l| try l.merged.append(body.allocator, .{ @backingInt(dying), @backingInt(keep) });
        changed = true;
    }
    return changed;
}

/// The two faces edge `i` lies between where they may be one (`sameDomain`) and the edge go; null
/// for any other.
fn joinable(body: *const Body, copies: *const Copies, i: usize) ?[2]types.FaceIndex {
    const e = body.edges.items[i];
    if (e.flags.tombstone or e.flags.seam or e.flags.degenerate or e.coedge == .none or copies.has(e)) return null;
    const p = body.coedge(e.coedge).partner;
    if (p == .none) return null;
    const f = body.loop(body.coedge(e.coedge).loop).face;
    const g = body.loop(body.coedge(p).loop).face;
    return if (f == g or !sameDomain(body, f, g)) null else .{ f, g };
}

/// Which faces become one, each face's the least of its group; null where none may. All that lie
/// about one another on one record, but for those that as one would lie on a third face folded back
/// over them (`planar_faces.liesOver`, what the overlap rules find of the two once they are made).
///
/// Two such faces lie in one plane within the tolerance, and each may be a sound face where the two
/// as one are not, for what the outline of the two holds between its corners: a roof whose front
/// falls to its floor along two edges, 5 zones off one line at 0.0145 rad, was given and made in
/// triangles, and cut by a box through its middle, far from the bend, its front was joined, lay on
/// the floor between the edges' far ends, and the difference was refused `below_feature_size` (find
/// vc2). The hull asks the same of its triangles, convex and of no body yet
/// (`construct/hull_faces.zig`'s `lapped`), in the same order: the pairs that lie best in one plane
/// first, so that a floor in one plane is one face and what bends over it stays in pieces, not the
/// other way about. Pairs as near by the longer edge between them, then by where it is, never by the
/// faces' numbers; as near and as long to rounding (`canonical.tieToRounding`), so alike wherever the
/// body lies: two corners bent alike, their offs a rounding apart, joined a front one way in place
/// and another way turned. Where it is, only edges as long say, and a turn may change that.
///
/// Two that as one would lie on a third or not, to rounding, stay two: apart they are sound either way,
/// where the hull, whose triangles are of no body yet, refuses.
///
/// Only faces that would lie on each other joined whole are asked pair by pair: `overlap.foldsBack`
/// gives the pairs that share corners off one line, and a face not on another whole is not in part.
fn oneFaces(body: *const Body, copies: *const Copies, diag: *Diagnostics) Error!?[]u32 {
    const allocator = body.allocator;
    const groups = try allocator.alloc(u32, body.faces.items.len);
    defer allocator.free(groups);
    union_find.alone(groups);
    var any = false;
    for (0..body.edges.items.len) |i| {
        const f, const g = joinable(body, copies, i) orelse continue;
        union_find.unite(groups, @backingInt(f), @backingInt(g));
        any = true;
    }
    if (!any) return null;
    union_find.flatten(groups);
    var asking = try Joining.init(allocator, body, groups, diag);
    defer asking.deinit();
    try asking.foldedPairs();
    if (asking.folded.items.len == 0) return try allocator.dupe(u32, groups);
    return try asking.byPairs(copies);
}

/// The vertices face `face`'s coedges start at, loop by loop.
const Starts = struct {
    body: *const Body,
    face: types.FaceIndex,
    loops: ?traverse.Loops = null,
    coedges: ?traverse.Coedges = null,

    fn next(self: *Starts, diag: *Diagnostics) Error!?types.VertexIndex {
        if (self.loops == null) self.loops = traverse.Loops.init(self.body, self.face);
        while (true) {
            if (self.coedges) |*it| {
                if (it.next() catch return corrupt(diag)) |c| return self.body.coedgeStart(c);
            }
            self.coedges = traverse.Coedges.init(self.body, (self.loops.?.next() catch return corrupt(diag)) orelse return null);
        }
    }
};

/// The faces of a body that may be one (`oneFaces`), and those of them that whole would lie on
/// another.
pub const Joining = struct {
    allocator: std.mem.Allocator,
    body: *const Body,
    diag: *Diagnostics,
    /// Each face's group were all joined, by its least face.
    groups: []const u32,
    /// The faces by group, each group's in a run.
    order: []u32,
    /// The pairs of groups that would lie on each other.
    folded: std.ArrayList([2]u32) = .empty,
    /// Scratch: the set of each side's faces, and of one side's corners, and the corners shared.
    sets: [2]std.DynamicBitSetUnmanaged,
    corners: std.DynamicBitSetUnmanaged,
    shared: std.ArrayList(planar_faces.Mark) = .empty,
    taken: std.ArrayList(types.VertexIndex) = .empty,

    fn init(allocator: std.mem.Allocator, body: *const Body, groups: []const u32, diag: *Diagnostics) Error!Joining {
        const order = try allocator.alloc(u32, groups.len);
        errdefer allocator.free(order);
        union_find.alone(order);
        std.sort.pdq(u32, order, groups, union_find.byRoot);
        var first = try std.DynamicBitSetUnmanaged.initEmpty(allocator, groups.len);
        errdefer first.deinit(allocator);
        var second = try std.DynamicBitSetUnmanaged.initEmpty(allocator, groups.len);
        errdefer second.deinit(allocator);
        return .{ .allocator = allocator, .body = body, .diag = diag, .groups = groups, .order = order, .sets = .{ first, second }, .corners = try .initEmpty(allocator, body.vertices.items.len) };
    }

    fn deinit(self: *Joining) void {
        self.allocator.free(self.order);
        self.folded.deinit(self.allocator);
        for (&self.sets) |*set| set.deinit(self.allocator);
        self.corners.deinit(self.allocator);
        self.shared.deinit(self.allocator);
        self.taken.deinit(self.allocator);
    }

    /// The faces of group `group`.
    fn membersOf(self: *const Joining, group: u32) []const u32 {
        const order: struct { u32, []const u32 } = .{ group, self.groups };
        const range = std.sort.equalRange(u32, self.order, order, struct {
            fn of(key: @TypeOf(order), f: u32) std.math.Order {
                return std.math.order(key[0], key[1][f]);
            }
        }.of);
        return self.order[range[0]..range[1]];
    }

    /// `folded` set to the pairs of groups that would lie on each other joined whole, or to
    /// rounding, one of them at least of several faces.
    fn foldedPairs(self: *Joining) Error!void {
        const body = self.body;
        var faces: std.ArrayList(types.FaceIndex) = .empty;
        defer faces.deinit(self.allocator);
        var as_one: std.ArrayList(u32) = .empty;
        defer as_one.deinit(self.allocator);
        const places = try self.allocator.alloc(u32, body.faces.items.len);
        defer self.allocator.free(places);
        for (body.faces.items, places, 0..) |f, *place, i| {
            if (f.flags.tombstone) continue;
            // A group's least face comes first
            place.* = @intCast(faces.items.len);
            try faces.append(self.allocator, .of(i));
            try as_one.append(self.allocator, places[self.groups[i]]);
        }
        var folds: std.ArrayList(overlap.Fold) = .empty;
        defer folds.deinit(self.allocator);
        try overlap.foldsBack(self.allocator, body, faces.items, as_one.items, .{ .tol = body.tol, .scale = check.extentOf(body) }, &folds, self.diag);
        for (folds.items) |fold| {
            const a = self.membersOf(@backingInt(faces.items[fold.faces[0]]));
            const b = self.membersOf(@backingInt(faces.items[fold.faces[1]]));
            if (a.len == 1 and b.len == 1) continue;
            if (try self.lies(.{ a, b }) != .apart) try self.folded.append(self.allocator, .{ self.groups[a[0]], self.groups[b[0]] });
        }
    }

    /// Whether faces `sides[0]` as one and `sides[1]` as one would lie on each other between the
    /// corners they share.
    fn lies(self: *Joining, sides: [2][]const u32) Error!canonical.Verdict {
        try self.hold(sides[0], true);
        defer self.hold(sides[0], false) catch {};
        return self.liesOnHeld(sides[0], sides[1]);
    }

    /// Faces `faces` and their corners put in the sets `liesOnHeld` reads, or taken out.
    fn hold(self: *Joining, faces: []const u32, in: bool) Error!void {
        for (faces) |f| {
            self.sets[0].setValue(f, in);
            var it: Starts = .{ .body = self.body, .face = .of(f) };
            while (try it.next(self.diag)) |v| self.corners.setValue(@backingInt(v), in);
        }
    }

    /// `lies` of `held`, in the sets (`hold`), and `other`: many are asked against one, at the cost of
    /// their own corners each.
    fn liesOnHeld(self: *Joining, held: []const u32, other: []const u32) Error!canonical.Verdict {
        const body = self.body;
        self.shared.clearRetainingCapacity();
        self.taken.clearRetainingCapacity();
        // Each once, and back among the corners after
        defer for (self.taken.items) |v| self.corners.set(@backingInt(v));
        for (other) |f| {
            var it: Starts = .{ .body = body, .face = .of(f) };
            while (try it.next(self.diag)) |v| if (self.corners.isSet(@backingInt(v))) {
                try self.taken.append(self.allocator, v);
                self.corners.unset(@backingInt(v));
                try self.shared.append(self.allocator, .{ .p = body.point(v), .gap = body.vertex(v).gap, .in_both = true });
            };
        }
        // Two corners are the ends of an edge, or of what lies between two others
        if (self.shared.items.len < 3) return .apart;
        for (other) |f| self.sets[1].set(f);
        defer for (other) |f| self.sets[1].unset(f);
        var asked: [2]planar_faces.Side = undefined;
        const listed = [2][]const types.FaceIndex{ @ptrCast(held), @ptrCast(other) };
        for (&asked, listed, &self.sets) |*side, faces, *set| side.* = .{ .body = body, .f = faces[0], .joined = if (faces.len > 1) .{ .faces = faces, .set = set } else null };
        return planar_faces.liesOver(self.allocator, asked, self.shared.items, body.tol, self.diag);
    }

    /// The groups joined pair by pair where they would lie on another (`folded`), whole elsewhere.
    fn byPairs(self: *Joining, copies: *const Copies) Error![]u32 {
        const allocator = self.allocator;
        const body = self.body;
        const root = try allocator.dupe(u32, self.groups);
        errdefer allocator.free(root);
        for (self.folded.items) |pair| for (pair) |group| for (self.membersOf(group)) |f| {
            root[f] = f;
        };
        var pairs: std.ArrayList(Pair) = .empty;
        defer pairs.deinit(allocator);
        for (0..body.edges.items.len) |i| {
            const f, const g = joinable(body, copies, i) orelse continue;
            if (union_find.rootOf(root, @backingInt(f)) == union_find.rootOf(root, @backingInt(g))) continue;
            try pairs.append(allocator, try .of(body, f, g, .of(i), self.diag));
        }
        Pair.sort(pairs.items, body.tol);
        // The faces of each part so far, by its least
        const parts = try allocator.alloc(std.ArrayList(u32), root.len);
        defer {
            for (parts) |*part| part.deinit(allocator);
            allocator.free(parts);
        }
        @memset(parts, .empty);
        for (self.folded.items) |pair| for (pair) |group| for (self.membersOf(group)) |f| {
            if (parts[f].items.len == 0) try parts[f].append(allocator, f);
        };
        var together: std.ArrayList(u32) = .empty;
        defer together.deinit(allocator);
        var others: std.ArrayList(u32) = .empty;
        defer others.deinit(allocator);
        next: for (pairs.items) |pair| {
            const a = union_find.rootOf(root, @backingInt(pair.faces[0]));
            const b = union_find.rootOf(root, @backingInt(pair.faces[1]));
            if (a == b) continue;
            together.clearRetainingCapacity();
            try together.appendSlice(allocator, parts[a].items);
            try together.appendSlice(allocator, parts[b].items);
            // The parts there are now of each group that would lie on theirs
            others.clearRetainingCapacity();
            for (self.folded.items) |folded| for (0..2) |k| {
                if (folded[k] != self.groups[a]) continue;
                for (self.membersOf(folded[1 - k])) |f| if (union_find.rootOf(root, f) == f) try others.append(allocator, f);
            };
            {
                try self.hold(together.items, true);
                defer self.hold(together.items, false) catch {};
                for (others.items) |other| switch (try self.liesOnHeld(together.items, parts[other].items)) {
                    .apart => {},
                    .same, .at_tolerance => continue :next,
                };
            }
            union_find.unite(root, a, b);
            const least = @min(a, b);
            std.mem.swap(std.ArrayList(u32), &parts[least], &together);
        }
        union_find.flatten(root);
        return root;
    }

    /// Two faces an edge may go from between, and what orders them.
    pub const Pair = struct {
        faces: [2]types.FaceIndex,
        /// How far the farther's corners lie off their plane.
        off: f64,
        /// Less than none by the length of the edge between them, so that the longest comes first.
        short: f64,
        middle: vec.Vec3,

        fn of(body: *const Body, f: types.FaceIndex, g: types.FaceIndex, e: types.EdgeIndex, diag: *Diagnostics) Error!Pair {
            var off: f64 = 0;
            if (planar_faces.frameOf(body, f)) |frame| {
                const plane = planar_faces.planeOf(frame);
                for ([2]types.FaceIndex{ f, g }) |face| {
                    var it: Starts = .{ .body = body, .face = face };
                    while (try it.next(diag)) |v| off = @max(off, @abs(plane.height(body.point(v))));
                }
            }
            const ends = [2]vec.Vec3{ body.point(body.edge(e).start), body.point(body.edge(e).end) };
            return .{ .faces = .{ f, g }, .off = off, .short = -vec.distance(ends[0], ends[1]), .middle = vec.lerp(ends[0], ends[1], 0.5) };
        }

        /// The best in one plane first, of those as good the longest, then by where it is.
        pub fn sort(pairs: []Pair, tol: Tolerance) void {
            tied(pairs, "off", tol);
            var from: usize = 0;
            for (1..pairs.len + 1) |i| if (i == pairs.len or pairs[i].off != pairs[from].off) {
                tied(pairs[from..i], "short", tol);
                from = i;
            };
            std.sort.pdq(Pair, pairs, {}, before);
        }

        /// `pairs` in order of `field`, each run of them a tie with its least given that one's.
        fn tied(pairs: []Pair, comptime field: []const u8, tol: Tolerance) void {
            std.sort.pdq(Pair, pairs, {}, struct {
                fn less(_: void, x: Pair, y: Pair) bool {
                    return @field(x, field) < @field(y, field);
                }
            }.less);
            var least: f64 = -std.math.inf(f64);
            for (pairs) |*pair| {
                if (!canonical.tieToRounding(tol, @field(pair, field), least)) least = @field(pair, field);
                @field(pair, field) = least;
            }
        }

        fn before(_: void, x: Pair, y: Pair) bool {
            if (x.off != y.off) return x.off < y.off;
            if (x.short != y.short) return x.short < y.short;
            return vec.pointBefore(x.middle, y.middle);
        }
    };
};

/// Edges with both coedges in one loop, left by merges: spurs and bridges, each going
/// whole. A vertex goes with them only when no edge uses it any more: where another shell
/// touches the face at a point, the face needs no record of it (one shell's boundary holds
/// the point), and kept as a slit's tip it hung on the order the edges went in, the
/// operands' (the 10K session on 8db70212, 2026-11-18: a quad lying in a plate's bottom
/// with another shell's corner on it left a slit one way round and a loop of that one
/// vertex the other). An edge with a copy, where another solid touches the face along it,
/// stays (a chain of such slits from the boundary, its first edge taken for a bridge, left
/// the contact inside the face: the solids fuzzer, 2026-11-13).
fn removeInnerEdges(body: *Body, diag: *Diagnostics) Error!bool {
    var copies = try Copies.of(body);
    defer copies.deinit(body.allocator);
    var changed = false;
    for (0..body.edges.items.len) |i| {
        const e = body.edges.items[i];
        if (e.flags.tombstone or e.flags.seam or e.flags.degenerate or e.coedge == .none) continue;
        if (copies.has(e)) continue;
        const c = e.coedge;
        const p = body.coedge(c).partner;
        if (p == .none or body.coedge(c).loop != body.coedge(p).loop) continue;
        const out: ?types.CoedgeIndex = if (body.coedge(c).next == p) c else if (body.coedge(p).next == c) p else null;
        if (out) |spur| {
            const loop = body.coedge(spur).loop;
            euler.kevSpur(body, spur) catch |err| return eulerError(diag, err);
            // A hole that was a lone slit is now a point, and goes too: a loop of one vertex
            // in a face was left for the next boolean, whose containment table sewed the face
            // from its loops (the solids fuzzer, 2026-11-13). Its vertex stays when another
            // shell touches the face there
            if (body.loop(loop).first == .none and body.face(body.loop(loop).face).first_loop != loop) {
                euler.kvh(body, loop) catch |err| return eulerError(diag, err);
            }
        } else {
            const face = body.loop(body.coedge(c).loop).face;
            _ = euler.kemr(body, c) catch |err| return eulerError(diag, err);
            try outerFirst(body, face, diag);
        }
        changed = true;
    }
    return changed;
}

/// Face `f`'s loop of the largest area about its outward normal made its first, each loop's
/// area the checker's (`check.loopArea`: from the loop's own first point, an arc's share
/// exact), which then judges the loops' winding. Summed as the cross products of the
/// vertices' world coordinates, a frame 3e-3 across 3e5 out, its top merged from two
/// U-shaped halves, measured its outer loop at no area to rounding, kept the hole first,
/// and the boolean refused its own result as wound backwards (the audit of 2026-12-06, C6).
fn outerFirst(body: *Body, f: types.FaceIndex, diag: *Diagnostics) Error!void {
    const normal = in_face.outwardNormal(body, f, .{ 0, 0 });
    var best: types.LoopIndex = .none;
    var best_area = -std.math.inf(f64);
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        const along = check.loopArea(body, l, normal) orelse return diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .entity = .of(.loop, @backingInt(l)), .label = "a loop's area" });
        if (along > best_area) {
            best_area = along;
            best = l;
        }
    }
    if (best == .none or best == body.face(f).first_loop) return;
    body.removeLoop(f, best);
    body.loop(best).next_in_face = body.face(f).first_loop;
    body.face(f).first_loop = best;
}

/// Vertices with two edges continuing one line, decided a chain at a time. A chain runs
/// through vertices with exactly two edges, both lines (counted over the whole body: a
/// vertex two solids touch at has a fan of faces for each, and one fan of two is not the
/// vertex's every edge), from one other vertex to the next (OCCT's `UnifySameDomain`
/// merges such a chain of edges whole). The decision is the chain's, never a vertex's
/// with its neighbours as they stand: joined vertex by vertex, each join gave the edge one
/// of its two lines and the next was measured against that line where it ran on, so the
/// error walked down the chain and which vertices went hung on their numbering, the
/// operands' order (the nightly solids fuzzer, run 43773180777, 2026-11-16: a hull's face
/// crossing a box's top and a plate's bottom 3e-5 apart left a chain of four vertices on
/// two lines 8.7e-5 apart, joined whole one way round and to two edges the other).
///
/// Every chain of a pass is decided before any is joined. Chains share no edge and no
/// vertex inside them, but two may end at one vertex, and a join covers its edge again
/// (`coverEdge`), raising its ends' gaps; a chain decided after it read that vertex's
/// reach the larger, before it the smaller, so which lines held it hung on the order the
/// edges are numbered in: a run of a section 3.72 long and a hull's piece 4.4e-3 long
/// met at a vertex another chain's join raised to a gap of 4e-6, the short piece's line
/// 2.01e-5 off it there, held within 2.4e-5 one way and apart against 2e-5 renumbered;
/// as stored the run tied its two records and took the line through its ends, renumbered
/// the section's, 1.2e-8 apart, and the area moved 1.5e-8 (find kt, the locus_solids
/// session on 5b18f1fc). The joins of one pass touch other chains only through those
/// gaps, which only grow, so joined after every decision each is the same whatever the
/// order; the next pass decides the chains left with the gaps they raised.
fn joinEdges(body: *Body, absorbed: *Absorbed, diag: *Diagnostics) Error!bool {
    const allocator = body.allocator;
    const uses = try edgeCounts(body);
    defer allocator.free(uses);
    // Each vertex inside a chain, its two edges
    const pairs = try allocator.alloc(?[2]types.EdgeIndex, body.vertices.items.len);
    defer allocator.free(pairs);
    for (pairs, 0..) |*pair, i| pair.* = try chainPair(body, types.VertexIndex.of(i), uses[i], diag);
    const seen = try allocator.alloc(bool, body.edges.items.len);
    defer allocator.free(seen);
    @memset(seen, false);

    var chains: std.ArrayList(Chain) = .empty;
    defer {
        for (chains.items) |*chain| chain.deinit(allocator);
        chains.deinit(allocator);
    }
    for (body.edges.items, 0..) |e, i| {
        if (seen[i] or e.flags.tombstone or e.coedge == .none or e.curve.kind != .line) continue;
        // An edge with neither end inside a chain is a chain of its own
        if (pairs[@backingInt(e.start)] == null and pairs[@backingInt(e.end)] == null) continue;
        var chain = try Chain.walk(allocator, body, pairs, types.EdgeIndex.of(i));
        errdefer chain.deinit(allocator);
        for (chain.edges.items) |ce| seen[@backingInt(ce)] = true;
        if (chain.vertices.items.len < 3) {
            chain.deinit(allocator);
            continue;
        }
        try chains.append(allocator, chain);
    }

    // Every chain decided on the body as the pass found it, its runs from `firsts[k]`
    var runs: std.ArrayList(Run) = .empty;
    defer runs.deinit(allocator);
    const firsts = try allocator.alloc(usize, chains.items.len + 1);
    defer allocator.free(firsts);
    for (chains.items, 0..) |*chain, k| {
        firsts[k] = runs.items.len;
        try decide(allocator, body, chain, absorbed, &runs, diag);
    }
    firsts[chains.items.len] = runs.items.len;
    var changed = false;
    for (chains.items, 0..) |*chain, k| {
        for (runs.items[firsts[k]..firsts[k + 1]]) |run_| changed = try joinRun(body, chain, run_, absorbed, diag) or changed;
    }
    return changed;
}

/// Vertex `v`'s two edges when it lies inside a chain: live, used by two edges in all,
/// exactly two coedges leaving it, both of distinct lines' edges.
fn chainPair(body: *const Body, v: types.VertexIndex, uses: u32, diag: *Diagnostics) Error!?[2]types.EdgeIndex {
    const vertex = body.vertex(v);
    if (vertex.tombstone or vertex.coedge == .none or uses != 2) return null;
    var umbrella = traverse.Umbrella.init(body, v);
    var leaving: [3]types.CoedgeIndex = undefined;
    var count: usize = 0;
    while (umbrella.next() catch return corrupt(diag)) |c| {
        if (count == leaving.len) break;
        leaving[count] = c;
        count += 1;
    }
    if (count != 2) return null;
    const first = body.coedge(leaving[0]).edge;
    const second = body.coedge(leaving[1]).edge;
    if (first == second or body.edge(first).curve.kind != .line or body.edge(second).curve.kind != .line) return null;
    return .{ first, second };
}

/// Edges end to end through vertices inside a chain: `vertices` one more than `edges`,
/// edge `i` between vertices `i` and `i + 1`. A closed chain is walked round twice
/// (`round`), wherever it starts.
const Chain = struct {
    vertices: std.ArrayList(types.VertexIndex) = .empty,
    edges: std.ArrayList(types.EdgeIndex) = .empty,
    closed: bool = false,

    fn deinit(self: *Chain, allocator: std.mem.Allocator) void {
        self.vertices.deinit(allocator);
        self.edges.deinit(allocator);
    }

    /// The chain through edge `e`.
    fn walk(allocator: std.mem.Allocator, body: *const Body, pairs: []const ?[2]types.EdgeIndex, e: types.EdgeIndex) error{OutOfMemory}!Chain {
        var chain: Chain = .{};
        errdefer chain.deinit(allocator);
        // Back from the edge's start to the chain's first vertex
        var at = body.edge(e).start;
        var through = e;
        while (pairs[@backingInt(at)]) |pair| {
            const next = if (pair[0] == through) pair[1] else pair[0];
            if (next == e) break; // closed
            through = next;
            at = otherEnd(body, next, at);
        }
        const first = at;
        // Forward from there
        try chain.vertices.append(allocator, first);
        var edge = through;
        at = first;
        while (true) {
            try chain.edges.append(allocator, edge);
            at = otherEnd(body, edge, at);
            try chain.vertices.append(allocator, at);
            if (at == first) break;
            const pair = pairs[@backingInt(at)] orelse break;
            edge = if (pair[0] == edge) pair[1] else pair[0];
        }
        if (chain.vertices.items[0] == chain.vertices.items[chain.vertices.items.len - 1]) try chain.round(allocator);
        return chain;
    }

    /// A closed chain walked round twice, so that a run may pass its first vertex
    /// (`chain_runs.decideClosed`): vertex `k + n` is vertex `k`, edge `k + n` edge `k`.
    fn round(self: *Chain, allocator: std.mem.Allocator) error{OutOfMemory}!void {
        const n = self.edges.items.len;
        try self.edges.ensureTotalCapacity(allocator, 2 * n);
        try self.vertices.ensureTotalCapacity(allocator, 2 * n + 1);
        self.edges.appendSliceAssumeCapacity(self.edges.items[0..n]);
        self.vertices.appendSliceAssumeCapacity(self.vertices.items[1 .. n + 1]);
        self.closed = true;
    }
};

/// Vertices `lo` to `hi` of a chain become one edge on `line`.
const Run = chain_runs.Run(RunLine);

/// The line a run is joined on: a record of one of its edges' (D28), or the line through
/// the run's two ends (`throughEnds`), where two records hold it as near the faces to
/// rounding (`hold`).
const RunLine = union(enum) { record: CurveRef, ends };

fn otherEnd(body: *const Body, e: types.EdgeIndex, v: types.VertexIndex) types.VertexIndex {
    const edge = body.edge(e);
    return if (edge.start == v) edge.end else edge.start;
}

/// The runs of `chain`: the fewest edges it can be made, each run of its edges one edge on
/// a line of theirs that holds them (`hold`), decided by the one programme for chains
/// of pieces (`chain_runs.decide`, shared with the sketch's cycles): geometry alone
/// decides how many edges the chain keeps and which vertices stay, never the order the
/// vertices are numbered in nor where the chain is placed. Douglas–Peucker's split at the vertex
/// farthest from the chord decided it by which of two vertices was farther, a difference
/// the rounding of the placement could not resolve: two vertices 5.135159e-6 and
/// 5.135130e-6 from the chord, apart by 2.9e-11, in place the one farther and the other
/// three joined, moved whole 3e5 out tied to rounding (a band of 4e-9 there) and no run
/// joined (the solids fuzzer, cm, 2026-11-22; cd, the exact tie, before it). A run held
/// only to rounding is refused when the count depends on it (`at_tolerance`).
///
/// Of runs as few, the ones whose lines lie nearest the points they hold (the least sum of
/// `Holds.stray`), so geometry decides which vertices stay as well as how many. The last
/// run the longest, the chain's own order, picked among them before: the chain is walked
/// from its edge of least index, which the operands' order and a mirror's reversed loops
/// change, and a hull's edge along a wall's top joined across two pieces kept a vertex
/// 0.11 along it one way round and another the other, mirrored too (the replay of dj under
/// the sweep of ties, 2026-11-30); a later pass then kept a vertex more one way (fn, 79
/// against 78 vertices mirrored). Two ways as near to rounding (a chain symmetric end for
/// end, or near it) are refused (`at_tolerance`), as a count that depends on it is.
///
/// A closed chain (every vertex inside it) is decided over every start
/// (`chain_runs.decideClosed`), on the chain walked round twice: not from its vertex
/// least in coordinates, which a turn of the frame moves (audit W, W4's family: an inset
/// face's loop, its least vertex one a run passes in one frame and a corner in another,
/// kept eight edges one way and four the other).
fn decide(allocator: std.mem.Allocator, body: *const Body, chain: *const Chain, absorbed: *const Absorbed, out: *std.ArrayList(Run), diag: *Diagnostics) Error!void {
    const ctx: ChainHold = .{ .allocator = allocator, .body = body, .chain = chain, .absorbed = absorbed };
    const n = chain.edges.items.len;
    const refused = if (chain.closed) try chain_runs.decideClosed(RunLine, allocator, n / 2, ctx, out) else try chain_runs.decide(RunLine, allocator, n, ctx, out);
    const r = refused orelse return;
    const edge = chain.edges.items[r.piece];
    return switch (r.reason) {
        .count_at_rounding => diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.edge, @backingInt(edge)), .label = "edges meeting end to end, on one line or not, to within rounding", .measured = r.comparison.measured, .threshold = r.comparison.limit }),
        .tied => diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.edge, @backingInt(edge)), .label = "edges meeting end to end, joined as few either way on lines as near their vertices to within rounding", .measured = r.comparison.measured, .threshold = r.comparison.limit }),
    };
}

/// `hold` as `chain_runs` asks it.
const ChainHold = struct {
    allocator: std.mem.Allocator,
    body: *const Body,
    chain: *const Chain,
    absorbed: *const Absorbed,

    pub fn holdRun(self: ChainHold, lo: usize, hi: usize) Error!Hold {
        return hold(self.allocator, self.body, self.chain, self.absorbed, lo, hi);
    }
};

/// Whether a line holds vertices `lo` to `hi` of `chain` (`hold`), not yet taken: held on
/// the line, apart, or at the tolerance to rounding.
const Hold = chain_runs.Hold(RunLine);

/// A record of the run's edges whose line holds it, and how far that line lies off the
/// chain's faces (`hold`'s candidates).
const Holding = struct { curve: CurveRef, off: Off, stray: Stray };

/// The line, of the edges between vertices `lo` and `hi` of `chain`, that holds them all
/// within the tolerance: pieces of one curve record always; else a line every edge is
/// parallel to within the angle, every vertex within the intersection tolerance and its
/// gap of, and that over each edge stays on the edge's faces within the tolerance and the
/// edge's gap, as the checker holds an edge to its surfaces (on planes a line's height is
/// linear: its ends decide). Of several, the one lying nearest the chain's faces' planes
/// (`offFaces`: the least gap the joined edge then needs, as OCCT keeps a merged edge's
/// tolerance least): the boolean's lines are its sources' (D28), and which one changes
/// where the edge lies within the tolerance, never which vertices go. By the least record
/// alone the choice hung on the records' order, which a mirror changes: a needle's corner
/// edge took a line 1.5e-5 off one of its faces mirrored and one 1e-5 off it in place, and
/// the solid's area differed by 4% (the solids oracle's mirrored replay on 9015ab26, dw).
/// Apart when none holds them; at the tolerance when none does and one is within rounding
/// of it (`decide` refuses it where the chain's count depends on it). The faces' check: a
/// section's line, through a vertex 1.8e-4 under the plane it lies in at a tolerance of
/// 2e-4, joined a notch's edge on that line and took the joined edge 3.6e-4 under the
/// plane at its far end, the tolerance spent twice (the 10K session, 2026-11-15: a plate's
/// top and a notch's ceiling 1.8e-4 under it, the plate first, `edge_off_surface`).
///
/// Two records as near the faces to rounding are a tie no measure of theirs breaks: two
/// lines symmetric about the faces' planes, each the other's distance off the other's
/// face. The least record broke it, and the records are numbered in the order the
/// fragments' pieces are built, which a mirror changes (it reverses every loop): a box's
/// bottom front edge along a union's edge where a wall's front meets a hull's top, 1.4e-5
/// apart, each line on one of the faces and 1e-5 off the other, the joined edge took the
/// union's line in place and the box's mirrored, and a hull's crossing 2e-5 beside that
/// edge the next step lay within reach of the front's boundary by one line and not by the
/// other: the union refused `below_feature_size` in place and made mirrored (the
/// locus_solids session on 18a39230, gk). There the joined edge takes the line through
/// the run's two ends (`throughEnds`; OCCT's `ShapeUpgrade_UnifySameDomain` joins a chain
/// of line edges on the line between its first and last vertices, `MergeSubSeq`), the one
/// line the tie names whatever the order or the frame: an exception to D28, at that tie
/// alone (Leo, 2026-11-29). It holds the run as a source's line must (`lineHolds`); where
/// it does not, the run's line hangs on the rounding that made the tie, and the run is at
/// the tolerance.
///
/// Which records are as near, and whether they are a tie, is `canonical.nearestLine`'s,
/// the one owner with `Provenance.sharedLine` and the interner, decided over the set:
/// records one line to rounding (`canonical.largestBand`) but two records are a tie too (Leo
/// 2026-12-15, the interner's S16 rule for every line). Each nearest by a running pair
/// hung on an order: the least record (a step's concave edge held by the floor's line and
/// a box's 1e-12 off the faces, the area 9.999999999996 as stored and 9.99999999999525
/// renumbered, the edge matrix's tied-run family, 2026-12-13); the exact height (find kf:
/// two records mirror images about the run's middle plane, as high exactly, read 2e-16
/// apart one way as stored and the other renumbered, the run's line 4.9e-7 apart at one
/// end, the area 1.1e-7); the feet read exactly (find ju).
fn hold(allocator: std.mem.Allocator, body: *const Body, chain: *const Chain, absorbed: *const Absorbed, lo: usize, hi: usize) Error!Hold {
    const edges = chain.edges.items[lo..hi];
    const first = body.edge(edges[0]).curve;
    for (edges[1..]) |e| {
        if (!body.edge(e).curve.eql(first)) break;
    } else return .{ .held = .{ .line = .{ .record = first } } };
    if (bends(body, edges)) return .apart_beyond;
    // Every record of the run's edges whose line holds it, with how far it lies off the faces
    var holding: std.ArrayList(Holding) = .empty;
    defer holding.deinit(allocator);
    var at: ?canonical.Comparison = null;
    // The records whose holding is at the tolerance to rounding, each with its comparison
    var undecided: std.ArrayList(Undecided) = .empty;
    defer undecided.deinit(allocator);
    for (edges, 0..) |candidate, i| {
        const curve = body.edge(candidate).curve;
        const seen = for (edges[0..i]) |earlier| {
            if (body.edge(earlier).curve.eql(curve)) break true;
        } else false;
        if (seen) continue;
        const line = body.geometry.curve(curve).line;
        const holds = try lineHolds(body, line, curve, chain, absorbed, lo, hi);
        switch (holds.verdict) {
            .same => try holding.append(allocator, .{ .curve = curve, .off = offFaces(body, line, chain, lo, hi), .stray = holds.stray }),
            .apart => {},
            .at_tolerance => |c| {
                at = at orelse c;
                try undecided.append(allocator, .{ .curve = curve, .off = offFaces(body, line, chain, lo, hi), .at = c });
            },
        }
    }
    if (holding.items.len == 0) {
        if (at) |c| return .{ .at_tolerance = c };
        return .apart;
    }
    // The nearest and whether the set as near is a tie (`canonical.nearestLine`)
    const ends = [2]vec.Vec3{ body.point(chain.vertices.items[lo]), body.point(chain.vertices.items[hi]) };
    var lines: std.ArrayList(canonical.LineCandidate) = .empty;
    defer lines.deinit(allocator);
    try lines.ensureTotalCapacity(allocator, holding.items.len);
    for (holding.items) |h| lines.appendAssumeCapacity(.{ .line = lineOf(body, h.curve), .height = h.off.height });
    const pick = canonical.nearestLine(body.tol, lines.items, ends);
    const nearest = holding.items[pick.index];
    // A record whose holding is at the tolerance to rounding may be the nearest where its
    // height off the faces, known no better than that comparison's band, can be the
    // nearest's or less: which line the run takes hangs on that rounding (D27), and taking
    // the nearest of the rest decided it one way in one frame and the other way in
    // another. A source's line known over a short span, at the far end of a run 2 long,
    // held it in place and was at the tolerance moved whole 1.1e5 and 3.7e5 out (its band
    // there 9e-5 and 3e-4, its height read 1.75e-9 over the other's at the nearer), and
    // the run took that line in place and another moved whole; the next step's box edge
    // then met the run's edge 1.5e-5 from one line and passed 2.07e-5 from the other, one
    // vertex in place and two far out (the locus session's find hl on 7221c762). Every such
    // record asked, never the one that may lie nearest alone: kept by a strict `<`, of two
    // as near the one asked first stood for both, and one of them one line with the
    // nearest hid another that is not (the audit of 2026-12-14, S1). Refused unless it is
    // a record of the set as near itself, bit for bit (`canonical.nearestLine`): holding,
    // any other would be a second record as near and the run a tie, the line through its
    // ends, so skipped as one line with the nearest to the largest band it kept a record
    // where it was at the tolerance and took the line through the ends where it held, and
    // one line with one of two records tied and not with the other, it made the run or
    // refused it by which stood for the tie (find kf's review)
    var least = std.math.inf(f64);
    for (holding.items) |h| least = @min(least, h.off.height);
    for (undecided.items) |u| {
        const as_near = u.off.height - u.at.band <= nearest.off.height or canonical.tieToRounding(body.tol, u.off.height, nearest.off.height);
        if (!as_near) continue;
        const line = lineOf(body, u.curve);
        const in_set = for (holding.items) |h| {
            if (canonical.tieToRounding(body.tol, h.off.height, least) and std.meta.eql(line, lineOf(body, h.curve))) break true;
        } else false;
        if (!in_set) return .{ .at_tolerance = u.at };
    }
    // A set of one record: the nearest. Two or more: the line the tie names, through the
    // run's ends
    const other = holding.items[pick.other orelse return .{ .held = .{ .line = .{ .record = nearest.curve }, .stray = nearest.stray } }];
    const through = throughEnds(body, chain, lo, hi) orelse return .{ .at_tolerance = tieComparison(nearest, other) };
    const holds = try lineHolds(body, through, null, chain, absorbed, lo, hi);
    return switch (holds.verdict) {
        .same => .{ .held = .{ .line = .ends, .stray = holds.stray } },
        .at_tolerance => |c| .{ .at_tolerance = c },
        .apart => .{ .at_tolerance = tieComparison(nearest, other) },
    };
}

/// Whether the first or the last of `edges` lies more than twice the angular tolerance off
/// another of them: no line has both within that tolerance, as `lineHolds` asks of every edge
/// of a run on any line, so no run holding the two is held, however long (`apart_beyond`).
/// Every two of a longer run need not be asked: the programme grows its runs an edge at a
/// time, and each edge is the last, or the first, of one it asks. Unasked, every run of a
/// chain was measured whole on each of its lines: a star set into a plate in another
/// material, its `n` corners one closed chain, was asked of `n²` runs of up to `n` lines by
/// up to `n` vertices, 1.3 s at 100 corners and 22 s at 200.
fn bends(body: *const Body, edges: []const types.EdgeIndex) bool {
    // `cos 2θ` of the largest θ `lineHolds` may take, what the directions' own rounding may
    // add to it allowed for
    const most = canonical.Comparison.angle(0, body.tol.angle);
    const cos = 1.0 - (most.limit + 2 * most.band);
    const least = 2 * cos * cos - 1;
    const ends = [2]vec.Vec3{ lineOf(body, body.edge(edges[0]).curve).d, lineOf(body, body.edge(edges[edges.len - 1]).curve).d };
    work.add(.run_steps, edges.len);
    for (edges) |e| {
        const d = lineOf(body, body.edge(e).curve).d;
        for (ends) |end| if (@abs(vec.dot(d, end)) < least) return true;
    }
    return false;
}

/// Record `curve`'s line.
fn lineOf(body: *const Body, curve: CurveRef) Line {
    return body.geometry.curve(curve).line;
}

/// A record whose holding of a run is at the tolerance to rounding (`hold`).
const Undecided = struct { curve: CurveRef, off: Off, at: canonical.Comparison };

/// The line through vertices `lo` and `hi` of `chain`, the run's ends: through their
/// middle, so the same line whichever end the chain starts at (null when they coincide).
fn throughEnds(body: *const Body, chain: *const Chain, lo: usize, hi: usize) ?Line {
    return Line.centred(body.point(chain.vertices.items[lo]), body.point(chain.vertices.items[hi]));
}

/// Two records' heights over the faces tied to rounding, as the comparison a refusal of
/// the tie names.
fn tieComparison(nearest: Holding, other: Holding) canonical.Comparison {
    return canonical.Comparison.distance(other.off.height, nearest.off.height, @max(other.off.scale, nearest.off.scale));
}

/// How far `line` lies off the planes of the faces of `chain`'s edges `lo` to `hi`, at its
/// feet at the chain's ends, `lo` and `hi` (`canonical.LineOff`); what `hold` chooses a
/// line by.
fn offFaces(body: *const Body, line: Line, chain: *const Chain, lo: usize, hi: usize) Off {
    const ends = [2]vec.Vec3{ body.point(chain.vertices.items[lo]), body.point(chain.vertices.items[hi]) };
    var off: Off = .{};
    for (chain.edges.items[lo..hi]) |e| {
        for (traverse.coedgesOfEdge(body, e)) |c| {
            if (c == .none) continue;
            const face = body.face(body.loop(body.coedge(c).loop).face);
            if (face.surface.kind != .plane) continue;
            off.over(line, body.geometry.planes.items[face.surface.index], ends);
        }
    }
    return off;
}

/// `hold`'s measures of `line` (the record `curve`) against the edges and vertices `lo`
/// to `hi`. A vertex ending an edge of the run on `curve` is on the line by the body's
/// record, its gap what holds it there, and is not measured again: a box's corner the
/// paves put on a hull's edge 2.12e-5 off its line, its gap the distance less the
/// tolerance, measured against that line at its reach was at the tolerance to rounding,
/// and the union of the two, its edge along the line the hull's on one side of the
/// corner and the box's on the other, was refused `at_tolerance` one way round and made
/// the other, where the edges on both sides were the hull's (find fb, the locus_solids
/// session on 419c261b). Likewise an edge of the run on `curve` lies on its faces by the
/// body's record: its gap covers its line's height over their planes, with D27's band on
/// the set side (`cover.coverEdge`, the one rule for an edge's gap), so its height
/// measured again against the tolerance and that gap with the same band reads the band's
/// edge by construction, and only the last rounding said whether it was within: a hull's
/// edge 2.125e-5 over two boxes' tops, one plane to rounding (`planar_faces.onePlane`), its
/// gap set to cover that, read 4.26e-14 within a band of 4.26e-14 on one top's plane and
/// just past it on the other's, turned 1e-9 rad, the group's plane the first operand's,
/// and the union's run past the edge was refused `at_tolerance` one way round and joined
/// the other (find io, the locus session on 38602144). Its faces are not measured again
/// either; another edge of the run, off `curve`, is held to its faces on `line` as an
/// edge's line lies on a plane between its ends, by their gaps
/// (`incidence.Decider.lineOnPlane`, the one reading, the paves' too; by the edge's own
/// gap, which the checker orders under its ends', a line the paves took on a face between
/// those ends was not held here, the audit of 2026-12-14, S4/O3-d). Every other point is
/// measured on the line where it is known only to the rounding of those vertices
/// (`Known`). `curve` null: the line through the run's
/// ends (`throughEnds`), the two ends on it by construction.
fn lineHolds(body: *const Body, line: Line, curve: ?CurveRef, chain: *const Chain, absorbed: *const Absorbed, lo: usize, hi: usize) Error!Holds {
    const tol = body.tol;
    const known = Known.of(line);
    var tally: canonical.Tally = .{};
    var stray: Stray = .{};
    for (chain.vertices.items[lo .. hi + 1], lo..) |v, k| {
        work.add(.run_steps, 1);
        if (onCurve(body, curve, chain, lo, hi, k)) continue;
        const p = body.point(v);
        const c = canonical.Comparison.distance(canonical.lineOffset(line, p), incidence.reach(tol, body.vertex(v).gap), known.scale(p, line.o));
        tally.add(c);
        if (tally.apart) return .{ .verdict = .apart };
        stray.add(c);
    }
    for (chain.edges.items[lo..hi]) |e| {
        // The vertices the edge took the place of in an earlier pass, as the chain's own
        for (absorbed.points(e)) |was| {
            const c = canonical.Comparison.distance(canonical.lineOffset(line, was.p), incidence.reach(tol, was.gap), known.scale(was.p, line.o));
            tally.add(c);
            stray.add(c);
        }
        work.add(.run_steps, 1);
        const edge = body.edge(e);
        const own = body.geometry.curve(edge.curve).line;
        tally.add(canonical.Comparison.angle(1.0 - @abs(vec.dot(line.d, own.d)), tol.angle));
        if (tally.apart) return .{ .verdict = .apart };
        // On `curve`, on its faces by its gap (`cover.coverEdge`)
        const on_record = if (curve) |record| edge.curve.eql(record) else false;
        for (traverse.coedgesOfEdge(body, e)) |c| {
            if (c == .none) continue;
            const face = body.face(body.loop(body.coedge(c).loop).face);
            if (face.surface.kind != .plane) return .{ .verdict = .apart };
            if (on_record) continue;
            const plane = body.geometry.planes.items[face.surface.index];
            // Its line's height over the plane is known to the rounding of the run's line
            // at its feet (`Known`)
            const ends = [2]vec.Vec3{ body.point(edge.start), body.point(edge.end) };
            var scale: f64 = 0;
            for (ends) |end| scale = @max(scale, known.scale(line.eval(line.project(end)), plane.frame.origin));
            const at: incidence.Decider = .{ .tol = tol, .scale = scale };
            for (at.lineOnPlane(line, plane, ends, .{ body.vertex(edge.start).gap, body.vertex(edge.end).gap })) |held| tally.add(held);
        }
    }
    return .{ .verdict = tally.verdict(), .stray = stray };
}

/// `lineHolds`' verdict, and how far the points it measured stray from the line.
const Holds = struct { verdict: canonical.Verdict, stray: Stray = .{} };

/// Whether vertex `k` of `chain` ends an edge of the run `lo` to `hi` on `curve`: on its
/// line by the body's record; for the line through the run's ends (`curve` null), whether
/// it is one of them, on that line by construction.
fn onCurve(body: *const Body, maybe: ?CurveRef, chain: *const Chain, lo: usize, hi: usize, k: usize) bool {
    const curve = maybe orelse return k == lo or k == hi;
    if (k > lo and body.edge(chain.edges.items[k - 1]).curve.eql(curve)) return true;
    return k < hi and body.edge(chain.edges.items[k]).curve.eql(curve);
}

/// Where a run's line is known: along the span its record carries (`Line.known`), between
/// the two points it was drawn through, each where the rounding of its size leaves it, or
/// everywhere for a line given (a model's edge, copied or moved: its direction one rounding
/// off). Off that span a point of the line is that rounding times the lever,
/// (|t − t0| + |t − t1|) / (t1 − t0), the bound of a line through two points each known
/// to it: within the span the lever is 1, and past it a short span carries its ends'
/// rounding as far as the line reaches. A run's line is its edges' (D28), and a section's
/// is the line through its two merged vertices (`Line.centred`), so a line `hold` takes
/// for a run may be drawn over a short span, its direction known to its ends' rounding
/// over that length: a section 4.2e-4 long down a plate's upright edge between a hull's
/// two edges on another line 2e-4 less 7e-13 beside it, its line held the hull's far
/// vertices 0.5 away within the tolerance at the origin (by the band there, 2.8e-14,
/// clear) and moved whole 2.2e3 out, where its direction was 3.7e-10 rad off and the band
/// 2.8e-11, held one of them 8e-11 beyond it: the chain was one edge in place and two
/// moved, a vertex more (find gg, the locus session on 59ce02d1). Measured at the lever,
/// a point of the line within that much of the tolerance is at it (D27), alike wherever
/// the run lies. The span is the record's, not the run's vertices on it: a wall's corner
/// edge, a box's, given, cut to a piece 2e-3 long by the run, was taken as known along
/// those 2e-3 alone and held a hull's corner 0.5 below the tolerance less 5.8e-7 off it
/// clearly in place and only to rounding moved whole 3e5 out (a lever of 500, a band of
/// 2.1e-6), where the run took a section's line and the area moved 9.1e-6 (find gl, the
/// locus session on 18a39230); and a box's edge cut to 3.5e-5 by a plate's nudged corner
/// took a band of 9e-6 at 100 units in place.
const Known = struct {
    line: Line,

    fn of(line: Line) Known {
        return .{ .line = line };
    }

    /// The size a measure between the line's point nearest `p` and `from` (a point of the
    /// other quantity measured, at its own rounding) is rounded at.
    fn scale(self: Known, p: vec.Vec3, from: vec.Vec3) f64 {
        const lever = if (self.line.known) |k| blk: {
            const t = self.line.project(p);
            break :blk if (k[1] > k[0]) (@abs(t - k[0]) + @abs(t - k[1])) / (k[1] - k[0]) else 1;
        } else 1;
        return @max(canonical.magnitude(&.{ p, from }), canonical.magnitude(&.{ p, self.line.o }) * lever);
    }
};

/// Run `r` of `chain` made one edge: each edge put on the run's line, then each vertex
/// inside the run joined away (`kevJoin`), the edge left with the largest of their gaps and
/// covered again where it now ends (`coverEdge`: its line's height over its faces at the
/// run's ends, and those ends' gaps raised to the edge's; a run along a line whose height
/// over a face grows along it took its far piece's gap while its near end kept its own,
/// smaller, and the result failed the checker's `gap_order`, the audit of 2026-11-22).
fn joinRun(body: *Body, chain: *const Chain, r: Run, absorbed: *Absorbed, diag: *Diagnostics) Error!bool {
    const edges = chain.edges.items[r.lo..r.hi];
    const curve = switch (r.line) {
        .record => |record| record,
        .ends => body.geometry.addLine(body.allocator, throughEnds(body, chain, r.lo, r.hi).?) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.TooMany => diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "entities" }),
        },
    };
    var gap: f64 = 0;
    // Every edge's range on the run's line taken by projection, its own line's too: the
    // joins need the pieces' ranges to meet exactly, and an edge kept on its line with the
    // range it came with met its rebased neighbour's by an ulp, and the join was refused
    // (the test of the chain's runs, 2026-11-22)
    for (edges) |e| {
        gap = @max(gap, body.edge(e).gap);
        rebase(body, e, curve);
    }
    // The vertices the run's edge takes the place of: those inside the run, and those its
    // edges took in an earlier pass (`Absorbed`)
    var taken: std.ArrayList(Absorbed.Point) = .empty;
    errdefer taken.deinit(body.allocator);
    for (edges) |e| {
        if (absorbed.of.fetchRemove(e)) |entry| {
            var list = entry.value;
            defer list.deinit(body.allocator);
            try taken.appendSlice(body.allocator, list.items);
        }
    }
    for (chain.vertices.items[r.lo + 1 .. r.hi]) |v| try taken.append(body.allocator, .{ .p = body.point(v), .gap = body.vertex(v).gap });
    var joined = false;
    for (chain.vertices.items[r.lo + 1 .. r.hi]) |v| {
        // A coedge arriving at the vertex, from the edge that runs into it along the line
        var umbrella = traverse.Umbrella.init(body, v);
        var leaving: [2]types.CoedgeIndex = undefined;
        var count: usize = 0;
        while (umbrella.next() catch return corrupt(diag)) |c| {
            if (count == leaving.len) break;
            leaving[count] = c;
            count += 1;
        }
        for (leaving[0..count]) |out| {
            euler.kevJoin(body, body.coedge(out).prev) catch |err| switch (err) {
                error.Invalid => continue,
                else => return eulerError(diag, err),
            };
            joined = true;
            break;
        }
    }
    // Every edge of the run left keeps them all: where a join was refused the run is more
    // than one edge still, each on the run's line
    for (edges) |e| if (!body.edge(e).flags.tombstone) {
        const entry = try absorbed.of.getOrPut(body.allocator, e);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        try entry.value_ptr.appendSlice(body.allocator, taken.items);
    };
    taken.deinit(body.allocator);
    if (joined) for (edges) |e| if (!body.edge(e).flags.tombstone) {
        body.edge(e).gap = gap;
        try cover.coverEdge(body, e, .accepted, diag);
    };
    return joined;
}

/// Edge `e` on `curve` (a line), its own or another: its range the projections of its ends,
/// and run the line's way (its ends and its coedges' senses turned when the line runs from
/// its end to its start).
fn rebase(body: *Body, e: types.EdgeIndex, curve: CurveRef) void {
    const line = body.geometry.curve(curve).line;
    const edge = body.edge(e);
    const ts = line.project(body.point(edge.start));
    const te = line.project(body.point(edge.end));
    edge.curve = curve;
    if (ts <= te) {
        edge.t0 = ts;
        edge.t1 = te;
        return;
    }
    std.mem.swap(types.VertexIndex, &edge.start, &edge.end);
    edge.t0 = te;
    edge.t1 = ts;
    const first = edge.coedge;
    body.coedge(first).same_sense = !body.coedge(first).same_sense;
    const partner = body.coedge(first).partner;
    if (partner != .none) body.coedge(partner).same_sense = !body.coedge(partner).same_sense;
}

/// Each edge the checker would find too short collapsed (see the file's comment). Measured
/// as the checker measures it, the chord of its curve over its range: by the distance
/// between its vertices, an edge 2.06e-5 between ends 1.05e-5 off its line, its chord
/// 1.77e-5, was left, and the checker found it too short in the boolean's own result. A
/// margin beyond the minimum, what rounds to it either way going: the rounding at the
/// largest coordinate the tolerance takes (`canonical.largestBand`), at least what any
/// placement rounds the checker's measure by, and the same wherever the model lies. A
/// choice that refuses nothing: by D27's band at the edge's own coordinates, an edge
/// 1e-9 past the minimum was kept at the origin and collapsed 3e5 out (the audit of
/// 2026-12-06, F1).
///
/// The short edges that may go, joined at their vertices, collapse a cluster at a time
/// into one vertex (`Cluster`, `settle`), as OCCT makes one vertex of each connected
/// group of interfering vertices (`BOPTools_AlgoTools::MakeVertex`). Edge by edge, where
/// the second of two short edges at a vertex collapsed into went was decided after the
/// first had moved it: two short edges from a corner of the union of two boxes, along
/// the two faces of a sliver 2e-5 across, went into the middle of the first edge's ends
/// (a tie) and then into that middle, which a mirror, renumbering the edges, took for the
/// other edge's: the vertex 1.4e-5 from where it stood in place (the locus_solids
/// session on 764f85d7, ii).
///
/// The shortest edge taken goes in `log` (`Collapsed`): the move may bring an edge onto a
/// face it was apart from, for the overlap rules to refuse.
fn collapseShortEdges(body: *Body, diag: *Diagnostics, log: ?*Log) Error!bool {
    const allocator = body.allocator;
    const too_short = check.shortest(body.tol) + canonical.largestBand(body.tol);
    // The short edges, found before any goes: whether one may go is decided against all of
    // them (`collapsible`), not against those the edges' order has taken already
    const short = try allocator.alloc(bool, body.edges.items.len);
    defer allocator.free(short);
    const lengths = try allocator.alloc(f64, body.edges.items.len);
    defer allocator.free(lengths);
    try shortEdges(body, short, lengths, check.extentOf(body), diag);
    // Which go: each short edge and its copies, where solids touch along it, together (the
    // vertex gone is each solid's, `euler.kevMergeCopies`)
    const goes = try allocator.alloc(bool, body.edges.items.len);
    defer allocator.free(goes);
    for (goes, 0..) |*g, i| {
        g.* = false;
        if (!short[i]) continue;
        var copies: [MAX_COPIES]types.EdgeIndex = undefined;
        const n = copiesOf(body, types.EdgeIndex.of(i), &copies) orelse continue;
        g.* = try collapsible(body, copies[0..n], short, diag);
    }
    // The clusters: the vertices the edges that go join, each cluster's run in `members`
    // by its least vertex, then by index
    const root = try allocator.alloc(u32, body.vertices.items.len);
    defer allocator.free(root);
    for (root, 0..) |*r, v| r.* = @intCast(v);
    const touched = try allocator.alloc(bool, body.vertices.items.len);
    defer allocator.free(touched);
    @memset(touched, false);
    for (body.edges.items, goes) |e, g| {
        if (!g) continue;
        union_find.unite(root, @backingInt(e.start), @backingInt(e.end));
        touched[@backingInt(e.start)] = true;
        touched[@backingInt(e.end)] = true;
    }
    var members: std.ArrayList(types.VertexIndex) = .empty;
    defer members.deinit(allocator);
    for (touched, 0..) |t, v| {
        if (t) try members.append(allocator, types.VertexIndex.of(v));
    }
    for (members.items) |v| root[@backingInt(v)] = union_find.rootOf(root, @backingInt(v));
    std.mem.sort(types.VertexIndex, members.items, @as([]const u32, root), byCluster);
    // The clusters, each settled (`settle`) before any collapses: where each goes is
    // decided against the body as the paves left it, never after a cluster earlier in the
    // vertices' order has moved its edges and raised its gaps; the clusters' refusals
    // gathered and the first by `Code.outranks` reported (`diagnostics.Refusals`,
    // architecture §4.1), as OCCT's `MakeVertex` makes each group's vertex from its own
    // vertices. Then each collapsed, its refusals gathered alike.
    const Planned = struct { cluster: Cluster, settled: Settled, shortest: f64 };
    var planned: std.ArrayList(Planned) = .empty;
    defer planned.deinit(allocator);
    var refusals: diagnostics.Refusals = .{};
    var lo: usize = 0;
    while (lo < members.items.len) {
        const id = root[@backingInt(members.items[lo])];
        var hi = lo + 1;
        while (hi < members.items.len and root[@backingInt(members.items[hi])] == id) hi += 1;
        const cluster: Cluster = .{ .members = members.items[lo..hi], .root = root, .id = id, .goes = goes };
        lo = hi;
        if (!whole(body, cluster)) continue;
        // Its shortest edge that goes, read before the collapse takes the edges
        var shortest: f64 = std.math.inf(f64);
        for (body.edges.items[0..goes.len], goes, lengths) |e, g, length| {
            if (g and cluster.inside(e)) shortest = @min(shortest, length);
        }
        const mark = diagnostics.Refusals.mark(diag);
        const settled = settle(body, cluster, diag) catch |err| {
            try refusals.caught(diag, mark, err);
            continue;
        };
        try planned.append(allocator, .{ .cluster = cluster, .settled = settled, .shortest = shortest });
    }
    try refusals.settle(diag);
    var changed = false;
    for (planned.items) |plan| {
        const mark = diagnostics.Refusals.mark(diag);
        const kept = collapseCluster(body, plan.cluster, plan.settled, diag) catch |err| {
            try refusals.caught(diag, mark, err);
            continue;
        } orelse continue;
        changed = true;
        const l = log orelse continue;
        if (l.collapsed == null or plan.shortest < l.collapsed.?.length) l.collapsed = .{ .vertex = @backingInt(kept), .length = plan.shortest, .limit = too_short };
    }
    try refusals.settle(diag);
    return changed;
}

/// Vertices by their cluster (`root`, its least vertex), then by index.
fn byCluster(root: []const u32, a: types.VertexIndex, b: types.VertexIndex) bool {
    const ra = root[@backingInt(a)];
    const rb = root[@backingInt(b)];
    if (ra != rb) return ra < rb;
    return @backingInt(a) < @backingInt(b);
}

/// A cluster of vertices joined by short edges that go (`goes`, by edge), its members in
/// order of index, each with `root` its `id`.
const Cluster = struct {
    members: []const types.VertexIndex,
    root: []const u32,
    id: u32,
    goes: []const bool,

    /// Whether `v` is a member: only members were joined, so only they have the cluster's
    /// least member for their root.
    fn has(self: Cluster, v: types.VertexIndex) bool {
        const i = @backingInt(v);
        return i < self.root.len and self.root[i] == self.id;
    }

    /// Whether edge `e` lies inside the cluster, both its ends members.
    fn inside(self: Cluster, e: types.Edge) bool {
        return self.has(e.start) and self.has(e.end);
    }

    /// The line of edge `e` moved to the vertex the cluster collapses into: an edge at a
    /// member other than `except` (the vertex kept, whose own edges move nothing) that
    /// leaves the cluster; null for any other, and for a curve.
    fn movedLine(self: Cluster, body: *const Body, e: types.Edge, except: ?types.VertexIndex) ?Line {
        if (e.flags.tombstone or self.inside(e)) return null;
        const at = if (self.has(e.start)) e.start else if (self.has(e.end)) e.end else return null;
        if (except != null and at == except.?) return null;
        return switch (body.geometry.curve(e.curve)) {
            .line => |l| l,
            .circle, .ellipse, .nurbs => null,
        };
    }
};

/// Where a cluster collapses (`settle`): into vertex `keep`, its own point (D28), or into
/// `middle`, a point of its own, carrying the members' largest gap.
const Settled = union(enum) { keep: types.VertexIndex, middle: struct { point: vec.Vec3, gap: f64, computed_at: f64 } };

/// The cluster collapsed into one vertex where `settle` puts it, its lines' ranges taken
/// to it and its gap grown to hold them: that vertex; null where the cluster is left: an
/// edge inside it that does not go (it would end where it starts), or no member the merges
/// can keep (a vertex where two solids touch, its edges not one fan about it). Merged edge
/// by edge into the vertex kept, the cluster's outcome is one whatever the order of the
/// merges, all of them or none (a checkpoint where there are several).
fn collapseCluster(body: *Body, cluster: Cluster, settled: Settled, diag: *Diagnostics) Error!?types.VertexIndex {
    const keepers: []const types.VertexIndex = switch (settled) {
        .keep => |*k| k[0..1],
        .middle => cluster.members,
    };
    const keep = for (keepers) |keeper| {
        if (try mergeInto(body, cluster, keeper, diag)) break keeper;
    } else return null;
    // Into the middle: a point of its own, carrying the members' gaps (each the reach the
    // paves accepted its vertex by, carried, not measured again) and the largest size any of
    // them was computed at
    switch (settled) {
        .keep => {},
        .middle => |m| {
            body.vertex(keep).point = body.geometry.addPoint(body.allocator, m.point) catch |err| return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.TooMany => diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "entities" }),
            };
            body.vertex(keep).gap = m.gap;
            body.vertex(keep).computed_at = m.computed_at;
        },
    }
    // The lines at the vertex kept: their ranges reach its point, its gap their lines
    // (an edge moved over ended at a vertex gone, up to a short edge off it), and each
    // edge covered again where it now ends (`coverEdge`: its height over its faces at the
    // new end, and the kept vertex's gap raised to the edges' gaps, which moved edges
    // brought from the vertices gone; the audit of 2026-11-22)
    const at = body.point(keep);
    for (0..body.edges.items.len) |j| {
        const other = &body.edges.items[j];
        if (other.flags.tombstone or (other.start != keep and other.end != keep)) continue;
        const line = switch (body.geometry.curve(other.curve)) {
            .line => |l| l,
            .circle, .ellipse, .nurbs => continue,
        };
        if (other.start == keep) other.t0 = line.project(at) else other.t1 = line.project(at);
        try cover.coverLine(body, keep, line, .of(.vertex, @backingInt(keep)), "a vertex a short edge collapsed into, off the line of an edge moved to it past the intersection tolerance by", diag);
        try cover.coverEdge(body, types.EdgeIndex.of(j), .accepted, diag);
    }
    return keep;
}

/// Whether every edge inside `cluster` goes: a cluster with an edge between two members
/// that stays is left whole.
fn whole(body: *const Body, cluster: Cluster) bool {
    for (body.edges.items, 0..) |e, i| {
        if (!e.flags.tombstone and cluster.inside(e) and !cluster.goes[i]) return false;
    }
    return true;
}

/// Every edge of `cluster` that goes merged into `keeper` (`kevMergeCopies`, an edge and
/// its copies at once), each edge at the vertex kept in turn until none is left; false,
/// the body as it was, where a merge is refused (`Invalid`) or an edge that goes is left.
/// A cluster of two vertices is one merge, which changes nothing where it is refused;
/// several are merged after a checkpoint, restored where one is refused.
fn mergeInto(body: *Body, cluster: Cluster, keeper: types.VertexIndex, diag: *Diagnostics) Error!bool {
    var saved: ?Body.Checkpoint = if (cluster.members.len > 2) body.checkpoint() catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooMany => diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "entities" }),
    } else null;
    defer if (saved) |*c| c.deinit();
    if (try mergeAll(body, cluster, keeper, diag)) return true;
    if (saved) |*c| {
        c.restore(body);
        saved = null;
    }
    return false;
}

fn mergeAll(body: *Body, cluster: Cluster, keeper: types.VertexIndex, diag: *Diagnostics) Error!bool {
    var progress = true;
    while (progress) {
        progress = false;
        for (0..body.edges.items.len) |i| {
            const e = body.edges.items[i];
            if (!cluster.goes[i] or e.flags.tombstone or !cluster.inside(e) or (e.start == keeper) == (e.end == keeper)) continue;
            var copies: [MAX_COPIES]types.EdgeIndex = undefined;
            const n = copiesOf(body, types.EdgeIndex.of(i), &copies) orelse return false;
            var outs: [MAX_COPIES]types.CoedgeIndex = undefined;
            for (copies[0..n], outs[0..n]) |copy, *o| {
                const first = body.edge(copy).coedge;
                o.* = if (body.coedgeStart(first) == keeper) first else body.coedge(first).partner;
            }
            euler.kevMergeCopies(body, outs[0..n]) catch |err| return switch (err) {
                error.Invalid => false,
                else => eulerError(diag, err),
            };
            progress = true;
        }
    }
    for (body.edges.items, 0..) |e, i| {
        if (cluster.goes[i] and !e.flags.tombstone and cluster.inside(e)) return false;
    }
    return true;
}

/// The live edges between edge `e`'s two vertices, `e` first, in `out`; null when more than
/// `MAX_COPIES`.
fn copiesOf(body: *const Body, e: types.EdgeIndex, out: *[MAX_COPIES]types.EdgeIndex) ?usize {
    const pair = Copies.pairOf(body.edge(e).*);
    out[0] = e;
    var n: usize = 1;
    for (body.edges.items, 0..) |other, j| {
        if (j == @backingInt(e) or other.flags.tombstone or !std.meta.eql(Copies.pairOf(other), pair)) continue;
        if (n == MAX_COPIES) return null;
        out[n] = types.EdgeIndex.of(j);
        n += 1;
    }
    return n;
}

/// Whether short edges `copies` (an edge and its copies) may collapse: each between two
/// faces, two loops, or a spur in one loop (a solid touching the face along the edge: its
/// two coedges one after the other, which leave the loop as the edge goes), and no loop
/// left with fewer than three edges once every short edge in it (`short`, the pass's) is
/// gone. A copy that was a spur taken for none, a hull's corner 2e-5 inside a thin
/// plate's side and 2.5e-5 under its top, its section by the top merged into an edge of
/// 1.39e-5 along which the hull touched the top, was left, and the union's own result had
/// an edge too short (`NotValid`), where the difference collapsed the hull's edge into
/// its corner (the locus_solids session on b2ca647d, ib). Against the edges gone so far, it went by the
/// edges' order, which a mirror reverses: a sliver face between a box's top and a side
/// 2·zone + 1e-12 across, its two short edges each in the margin, kept the corner at one
/// end in place and at the other mirrored, the first edge taken going and the second left
/// to a loop of three (the edge matrix's gapped-edge family, after F1 of the audit of
/// 2026-12-06 took such edges in place). Both or neither go, whatever the order.
fn collapsible(body: *const Body, copies: []const types.EdgeIndex, short: []const bool, diag: *Diagnostics) Error!bool {
    for (copies) |copy| {
        const c = body.edge(copy).coedge;
        if (c == .none) return false;
        const p = body.coedge(c).partner;
        if (p == .none) return false;
        if (body.coedge(c).loop == body.coedge(p).loop and body.coedge(c).next != p and body.coedge(p).next != c) return false;
        if (try keptOf(body, body.coedge(c).loop, short, diag) < 3) return false;
        if (try keptOf(body, body.coedge(p).loop, short, diag) < 3) return false;
    }
    return true;
}

/// Each live edge's length as the checker measures it (`check.edgeLength`, infinite for
/// none) in `lengths`, and in `short` whether it is no longer than the minimum feature size
/// and the margin past it (`check.shortest`, D27's band): the one reading
/// `collapseShortEdges` and `recordSlivers` take. The margin's own limit is a limit like
/// any other: an edge at it to rounding is refused (D27), never collapsed in one placement
/// and kept in another (the audit of tolerance semantics, 2026-12-10: two boxes stacked
/// that far apart sideways kept their union's slivers whole 3e5 out and collapsed an edge
/// of one in place and one of each turned 0.3, the edges of one length to rounding).
///
/// Read at the checker's size (`scale`, `check.extentOf`), as the checker reads the
/// minimum itself: one reading of an edge's length, so an edge simplification keeps is
/// read alike by the checker (find lb's check, 2026-12-24).
fn shortEdges(body: *const Body, short: []bool, lengths: []f64, scale: f64, diag: *Diagnostics) Error!void {
    const too_short = check.shortest(body.tol) + canonical.largestBand(body.tol);
    for (body.edges.items, short, lengths, 0..) |e, *s, *length, i| {
        length.* = if (e.flags.tombstone or e.coedge == .none) std.math.inf(f64) else check.edgeLength(body, e) orelse return integrals.unmeasured(diag);
        s.* = false;
        if (e.flags.tombstone or e.flags.seam or e.flags.degenerate or e.coedge == .none) continue;
        s.* = switch (canonical.verdict(&.{canonical.Comparison.distance(length.*, too_short, scale)})) {
            .same => true,
            .apart => false,
            .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.edge, i), .label = "an edge of a boolean's result the minimum feature size and the margin past it long to rounding: collapsed or kept, either could be computed", .measured = c.measured, .threshold = c.limit }),
        };
    }
}

/// Once the passes settle, every short edge left (`shortEdges`), appended to `out` by its index
/// before compaction. Each is a feature of the result below its minimum size that
/// simplification could not take away: its collapse would leave a loop of its faces with fewer
/// than three edges or its faces no pair to close over it (`collapsible`), its cluster was not
/// whole, or its cluster's merges were refused (no member they can keep, `collapseCluster`).
/// Where the checker finds it too short, or at the minimum to rounding, the model cannot hold the
/// result: refused by design (`edge_too_short` or `at_tolerance`, `TooSmallEdge`) as a sliver face
/// is, by `pipeline.refuseInvalid` after the checker's faults, which outrank it, so a fault is
/// never hidden behind it. What the checker finds is in the list: both read one length
/// (`check.edgeLength`) at one size (`check.extentOf`), and the list's limit is a margin over
/// the checker's. A box's front crossing a hull's three edges 4e-5 from their corner, where they
/// run within 26 degrees of each other, made the intersection a tetrahedron 1e-4 across, the
/// paves' crossing on two of the edges, whose edge from it along one edge's line was 1.9e-5 long
/// on that line: two of its triangles left with two edges had it gone, and the checker's finding
/// was the boolean's fault (`NotValid`; find ko, 2026-12-17). A box united with a hull left such an
/// edge 2e-5 and 5.7e-14 long, its cluster's merge refused, and the checker, reading it at the
/// body's extent, found it at the tolerance: `NotValid` (the locus_solids smoke on 13ca768f, find
/// lb's check).
fn recordSlivers(body: *const Body, diag: *Diagnostics, out: *std.ArrayList(u32)) Error!void {
    const allocator = body.allocator;
    const short = try allocator.alloc(bool, body.edges.items.len);
    defer allocator.free(short);
    const lengths = try allocator.alloc(f64, body.edges.items.len);
    defer allocator.free(lengths);
    try shortEdges(body, short, lengths, check.extentOf(body), diag);
    for (short, 0..) |s, i| if (s) try out.append(allocator, @intCast(i));
}

/// How many edges of loop `l` are not `short`: what it keeps once they go.
fn keptOf(body: *const Body, l: types.LoopIndex, short: []const bool, diag: *Diagnostics) Error!usize {
    var it = traverse.Coedges.init(body, l);
    var n: usize = 0;
    while (it.next() catch return corrupt(diag)) |c| {
        if (!short[@backingInt(body.coedge(c).edge)]) n += 1;
    }
    return n;
}

/// Where `cluster` collapses: into the member nearest the lines that move to it, the
/// largest distance from it to a line of another member's edges leaving the cluster
/// (`reachOf`), so the gap it takes to hold them (`coverLine`) is the least, and made
/// against refused (`gap_too_large`) does not go by which way an edge runs or which of its
/// coedges it records, which follow the operands' order (the audit of 2026-11-22: kept at
/// its start, a corner needed a gap past the zone for a line moved to it, where the other
/// end needed one within it). The member kept stays its own point, as the paves merged it
/// (D28). Decided for the whole cluster at once: edge by edge, the second of two short
/// edges at a vertex was decided after the first had moved it, by the edges' order (find
/// ii, `collapseShortEdges`).
///
/// Members as near as the nearest to rounding (`canonical.tieToRounding`, alike wherever
/// the model lies: to this placement's rounding, reaches 1e-12 apart were told apart in
/// place and tied 3e5 out, the edge collapsing into an end in place and into the middle
/// moved, the audit of 2026-12-06, C3) are a tie no measure of theirs breaks, and the end
/// kept went by the edge's direction, which a mirror or the other order of the operands
/// turns: a box's corner split off by an edge to a vertex 1.96e-5 from it, the edge up
/// moved to that vertex on a line 1.9e-5 from the corner, the vertex 1.9e-5 from the
/// corner's other edge's line, kept the corner, and with the edge run the other way the
/// vertex (audit A's site 33, the sweep of ties, 2026-11-30). There the cluster collapses
/// into the centroid of the tied members, the middle of two, the one point the tie names
/// whatever the order or the frame, as OCCT's `BOPTools_AlgoTools::MakeVertex` makes one
/// vertex of several at their centre: a new point, D28's exception beside `hold`'s line
/// through a run's ends (Leo, 2026-12-02; for a cluster, 2026-12-09), each coordinate
/// summed correctly rounded (`predicates.roundedSum`), so neither the members' order nor
/// a mirror rounds it differently. It must hold every line moved to it, the lines of
/// every member's edges leaving the cluster, as `coverLine` holds a line (within the
/// tolerance and the zone, D27's band): where it does not, which point the cluster
/// collapses into hangs on the rounding that made the tie, refused (`at_tolerance`).
fn settle(body: *const Body, cluster: Cluster, diag: *Diagnostics) Error!Settled {
    const allocator = body.allocator;
    const reaches = try allocator.alloc(f64, cluster.members.len);
    defer allocator.free(reaches);
    var least = std.math.inf(f64);
    for (cluster.members, reaches) |v, *r| {
        r.* = reachOf(body, cluster, v);
        least = @min(least, r.*);
    }
    var tied: usize = 0;
    var only: types.VertexIndex = .none;
    for (cluster.members, reaches) |v, r| {
        if (!canonical.tieToRounding(body.tol, r, least)) continue;
        tied += 1;
        only = v;
    }
    if (tied == 1) return .{ .keep = only };
    // The centroid of the tied members, each coordinate correctly rounded
    const values = try allocator.alloc(f64, 2 * tied);
    defer allocator.free(values);
    var middle: vec.Vec3 = undefined;
    for (0..3) |axis| {
        var k: usize = 0;
        for (cluster.members, reaches) |v, r| {
            if (!canonical.tieToRounding(body.tol, r, least)) continue;
            values[k] = body.point(v)[axis];
            k += 1;
        }
        middle[axis] = predicates.roundedSum(values[0..tied], values[tied..]) / @as(f64, @floatFromInt(tied));
    }
    var gap: f64 = 0;
    var computed_at: f64 = 0;
    for (cluster.members) |v| {
        gap = @max(gap, body.vertex(v).gap);
        computed_at = @max(computed_at, body.vertex(v).computed_at);
    }
    // Every line moved there, at any member
    var tally: canonical.Tally = .{};
    var farthest: ?canonical.Comparison = null;
    for (body.edges.items) |e| {
        const line = cluster.movedLine(body, e, null) orelse continue;
        const held = canonical.Comparison.distance(canonical.lineOffset(line, middle), body.tol.xsect + body.tol.zone, canonical.magnitude(&.{ middle, line.o }));
        tally.add(held);
        if (farthest == null or held.measured > farthest.?.measured) farthest = held;
    }
    if (tally.verdict() == .same) return .{ .middle = .{ .point = middle, .gap = gap, .computed_at = computed_at } };
    return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.vertex, @backingInt(cluster.members[0])), .label = "short edges whose ends lie as far from the lines moved to them to within rounding, collapsed into the centroid of those ends, off a line moved there past the tolerance and the zone by", .measured = farthest.?.measured, .threshold = farthest.?.limit });
}

/// The largest distance from member `keep` of `cluster` to the line of an edge at another
/// member leaving the cluster (the edges inside it go): what holding the edges the other
/// members would move to `keep` takes.
fn reachOf(body: *const Body, cluster: Cluster, keep: types.VertexIndex) f64 {
    const p = body.point(keep);
    var farthest: f64 = 0;
    for (body.edges.items) |e| {
        const line = cluster.movedLine(body, e, keep) orelse continue;
        farthest = @max(farthest, canonical.lineOffset(line, p));
    }
    return farthest;
}

/// The live edges between each pair of vertices: more than one where solids touch along a
/// line, an edge per solid (the assembly's copies).
const Copies = struct {
    const Pair = struct { lo: u32, hi: u32 };
    counts: std.AutoHashMapUnmanaged(Pair, u32) = .empty,

    fn of(body: *const Body) error{OutOfMemory}!Copies {
        var self: Copies = .{};
        errdefer self.deinit(body.allocator);
        for (body.edges.items) |e| {
            if (e.flags.tombstone) continue;
            const entry = try self.counts.getOrPut(body.allocator, pairOf(e));
            entry.value_ptr.* = if (entry.found_existing) entry.value_ptr.* + 1 else 1;
        }
        return self;
    }

    fn deinit(self: *Copies, allocator: std.mem.Allocator) void {
        self.counts.deinit(allocator);
    }

    /// Whether edge `e` has a copy (counted when the table was made).
    fn has(self: *const Copies, e: types.Edge) bool {
        return (self.counts.get(pairOf(e)) orelse 0) > 1;
    }

    fn pairOf(e: types.Edge) Pair {
        return .{ .lo = @min(@backingInt(e.start), @backingInt(e.end)), .hi = @max(@backingInt(e.start), @backingInt(e.end)) };
    }
};

/// How many live edges end at each vertex; owned by the body's allocator.
fn edgeCounts(body: *const Body) error{OutOfMemory}![]u32 {
    const uses = try body.allocator.alloc(u32, body.vertices.items.len);
    @memset(uses, 0);
    for (body.edges.items) |e| {
        if (e.flags.tombstone) continue;
        uses[@backingInt(e.start)] += 1;
        uses[@backingInt(e.end)] += 1;
    }
    return uses;
}

fn eulerError(diag: *Diagnostics, err: euler.Error) Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Corrupt => corrupt(diag),
        else => diag.fail(error.NotValid, .{ .code = .loop_not_closed, .label = "a boolean's result while it was simplified" }),
    };
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "a boolean's result");
}
