//! The boolean's second phase (docs/architecture.md §7.4 step 3, §7.3; OCCT's
//! `BOPAlgo_BuilderFace`): each face of both operands split by what the other operand
//! left on it, through the overlay (D9, the one face-splitting engine). In the face's
//! plane the overlay takes the face's loops, each edge cut at its paves (input 0), and the
//! face's section segments run both ways, splitting but bounding nothing (input 1); each
//! region input 0 winds about is a fragment, its cycles the loops of a face of the result
//! should it be kept, outer first, run as the face's own loops run about its outward
//! normal.
//!
//! The paves made every point the face's pieces meet at, so the overlay's vertices are the
//! merged vertices: each one is read back by its coordinates. A vertex the overlay made
//! itself (a crossing the interferences did not find) would split this face where its
//! neighbour across an edge is not split, so it is refused (`imprint_unmatched`), never
//! sewn into a result with a gap. So is a cut of a piece at a merged vertex the paves did
//! not put on it (its weld at the zone is an accommodation of what the paves decided, D9,
//! never a decision of its own: Milenkovic's condition, research/consistent-tolerances.md
//! T6): every step of a fragment's cycle is one of the face's pieces, a pave block of one
//! of its edges or one of its section segments.
//!
//! Two edges of one operand cut at the same two merged vertices have one piece between them.
//! Where a face runs along it there and back, the face is a line there and none of its regions
//! holds it; a piece in no region of any face is a needle of the operand thinner than the
//! tolerance, all its faces closed onto one line (`Collapsed`). No fragment shows it, so it is
//! kept here for the operation that would keep its side to refuse (`pipeline.refuseCollapsed`).

const std = @import("std");
const vec = @import("../math/vec.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const planar_faces = @import("../intersect/planar_faces.zig");
const overlay_mod = @import("../sketch/overlay.zig");
const pave = @import("pave.zig");
const surfaces = @import("../geometry/surfaces.zig");
const Body = body_mod.Body;
const Overlay = overlay_mod.Overlay;
const Paves = pave.Paves;
const Vec2 = vec.Vec2;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// A piece of a face of an operand: its loops (`Fragments.loops[first_loop..]`, the outer
/// first), each a cycle of merged vertices.
pub const Fragment = struct {
    operand: u1,
    face: u32,
    first_loop: u32,
    loop_count: u32,
};

/// A piece two or more edges of `operand` have between the same merged vertices (`vertices`, the
/// smaller first) that no fragment runs along: a needle of the operand closed onto a line.
pub const Collapsed = struct {
    operand: u1,
    vertices: [2]u32,
    /// The least of its edges.
    edge: u32,

    fn lessThan(_: void, x: Collapsed, y: Collapsed) bool {
        if (x.operand != y.operand) return x.operand < y.operand;
        if (x.vertices[0] != y.vertices[0]) return x.vertices[0] < y.vertices[0];
        if (x.vertices[1] != y.vertices[1]) return x.vertices[1] < y.vertices[1];
        return x.edge < y.edge;
    }

    fn samePiece(self: Collapsed, other: Collapsed) bool {
        return self.operand == other.operand and std.meta.eql(self.vertices, other.vertices);
    }
};

pub const Fragments = struct {
    allocator: std.mem.Allocator,
    items: std.ArrayList(Fragment) = .empty,
    /// The pieces no fragment has, sorted, each once.
    collapsed: std.ArrayList(Collapsed) = .empty,
    /// Each loop as `vertices[start..][0..count]`.
    loops: std.ArrayList([2]u32) = .empty,
    vertices: std.ArrayList(u32) = .empty,

    pub fn deinit(self: *Fragments) void {
        self.items.deinit(self.allocator);
        self.collapsed.deinit(self.allocator);
        self.loops.deinit(self.allocator);
        self.vertices.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn loopsOf(self: *const Fragments, i: usize) []const [2]u32 {
        const f = self.items.items[i];
        return self.loops.items[f.first_loop..][0..f.loop_count];
    }

    pub fn loopVertices(self: *const Fragments, loop: [2]u32) []const u32 {
        return self.vertices.items[loop[0]..][0..loop[1]];
    }

    /// The largest distance of fragment `i`'s corners (merged vertices of `paves`) from
    /// `plane`.
    pub fn farthest(self: *const Fragments, paves: *const Paves, i: usize, plane: surfaces.Plane) f64 {
        var worst: f64 = 0;
        for (self.loopsOf(i)) |loop| for (self.loopVertices(loop)) |m| {
            worst = @max(worst, @abs(plane.height(paves.point(m))));
        };
        return worst;
    }

    /// Whether fragment `i`'s loops step from merged vertex `from` to `to`.
    pub fn steps(self: *const Fragments, i: usize, from: u32, to: u32) bool {
        for (self.loopsOf(i)) |loop| {
            const vertices = self.loopVertices(loop);
            for (vertices, 0..) |v, k| {
                if (v == from and vertices[(k + 1) % vertices.len] == to) return true;
            }
        }
        return false;
    }
};

/// The fragments of every face of both operands. Each face is imprinted on its own, in
/// the faces' storage order: a set no measure orders, its refusals gathered and the first
/// by `Code.outranks` reported (`diagnostics.Refusals`, architecture §4.1), so one face's
/// overlay at the zone to rounding and another's points no one vertex holds are refused
/// with one code whichever face is stored first.
pub fn run(allocator: std.mem.Allocator, paves: *const Paves, options: diagnostics.Options, diag: *Diagnostics) Error!Fragments {
    var out: Fragments = .{ .allocator = allocator };
    errdefer out.deinit();
    var refusals: diagnostics.Refusals = .{};
    for (0..2) |k| {
        const body = paves.operands[k];
        var shells = traverse.Shells.init(body);
        while (shells.next() catch return corrupt(diag)) |s| {
            var faces = traverse.Faces.init(body, s);
            while (faces.next() catch return corrupt(diag)) |f| {
                try options.checkCancel();
                const mark = diagnostics.Refusals.mark(diag);
                face(allocator, paves, @intCast(k), f, &out, diag) catch |err| try refusals.caught(diag, mark, err);
            }
        }
    }
    try refusals.settle(diag);
    try keepCollapsed(&out);
    return out;
}

/// Of the pieces two edges share along one face (`Fragments.collapsed` as `face` gathers them),
/// each once, those no fragment of the operand runs along: one a fragment has is in the result
/// with it.
pub fn keepCollapsed(out: *Fragments) Error!void {
    if (out.collapsed.items.len == 0) return;
    std.mem.sort(Collapsed, out.collapsed.items, {}, Collapsed.lessThan);
    var stepped: [2]std.AutoHashMapUnmanaged([2]u32, void) = .{ .empty, .empty };
    defer for (&stepped) |*map| map.deinit(out.allocator);
    for (out.items.items, 0..) |fragment, i| for (out.loopsOf(i)) |loop| {
        const vertices = out.loopVertices(loop);
        for (vertices, 0..) |v, k| try stepped[fragment.operand].put(out.allocator, pieceKey(v, vertices[(k + 1) % vertices.len]), {});
    };
    var kept: usize = 0;
    for (out.collapsed.items) |c| {
        if (stepped[c.operand].contains(c.vertices)) continue;
        if (kept > 0 and out.collapsed.items[kept - 1].samePiece(c)) continue;
        out.collapsed.items[kept] = c;
        kept += 1;
    }
    out.collapsed.shrinkRetainingCapacity(kept);
}

/// Every face of both operands whole, one fragment each (the containment table's, when the
/// paves found the operands apart): its loops as its coedges' starts, merged. A loop of one
/// vertex bounds nothing and is left out, as the general path's overlay leaves it out.
pub fn wholeFaces(allocator: std.mem.Allocator, paves: *const Paves, diag: *Diagnostics) Error!Fragments {
    var out: Fragments = .{ .allocator = allocator };
    errdefer out.deinit();
    for (0..2) |k| {
        const body = paves.operands[k];
        var shells = traverse.Shells.init(body);
        while (shells.next() catch return corrupt(diag)) |s| {
            var faces = traverse.Faces.init(body, s);
            while (faces.next() catch return corrupt(diag)) |f| {
                const first_loop: u32 = @intCast(out.loops.items.len);
                var loops = traverse.Loops.init(body, f);
                while (loops.next() catch return corrupt(diag)) |l| {
                    if (body.loop(l).first == .none) continue;
                    const start: u32 = @intCast(out.vertices.items.len);
                    var it = traverse.Coedges.init(body, l);
                    while (it.next() catch return corrupt(diag)) |c| try out.vertices.append(allocator, paves.vertex_of[k][@backingInt(body.coedgeStart(c))]);
                    try out.loops.append(allocator, .{ start, @intCast(out.vertices.items.len - start) });
                }
                try out.items.append(allocator, .{ .operand = @intCast(k), .face = @backingInt(f), .first_loop = first_loop, .loop_count = @intCast(out.loops.items.len - first_loop) });
            }
        }
    }
    return out;
}

/// The point's coordinates, the key the overlay's vertices are read back by.
const Key = [2]u64;

fn keyOf(p: Vec2) Key {
    return .{ @bitCast(p[0]), @bitCast(p[1]) };
}

/// Face `f` of operand `k` split into its fragments, appended to `out`.
fn face(allocator: std.mem.Allocator, paves: *const Paves, k: u1, f: types.FaceIndex, out: *Fragments, diag: *Diagnostics) Error!void {
    const body = paves.operands[k];
    const frame = planar_faces.frameOf(body, f).?;
    var o = Overlay.init(allocator, paves.tol);
    defer o.deinit();
    var lookup: std.AutoHashMapUnmanaged(Key, u32) = .empty;
    defer lookup.deinit(allocator);
    // The pieces the paves made of this face, either way: what a cycle may step along, each
    // with the first edge of the face that has it (`NONE` for a section segment)
    var pieces: std.AutoHashMapUnmanaged([2]u32, u32) = .empty;
    defer pieces.deinit(allocator);
    const Add = struct {
        o: *Overlay,
        lookup: *std.AutoHashMapUnmanaged(Key, u32),
        allocator: std.mem.Allocator,
        paves: *const Paves,
        frame: @import("../geometry/types.zig").Frame,
        diag: *Diagnostics,
        fn edge(self: *const @This(), u: u32, w: u32) Error!void {
            const a = planar_faces.flatInto(self.o, self.frame, self.paves.point(u));
            const b = planar_faces.flatInto(self.o, self.frame, self.paves.point(w));
            try self.lookup.put(self.allocator, keyOf(a), u);
            try self.lookup.put(self.allocator, keyOf(b), w);
            self.o.addEdge(.{ .a = a, .b = b, .computed_at = .{ self.paves.computed.items[u], self.paves.computed.items[w] } }) catch |e| return planar_faces.overlayError(self.diag, e);
        }
    };
    const add: Add = .{ .o = &o, .lookup = &lookup, .allocator = allocator, .paves = paves, .frame = frame, .diag = diag };

    // The face's loops, each edge cut at its paves, in the coedge's direction
    _ = o.addInput() catch |e| return planar_faces.overlayError(diag, e);
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            const coedge = body.coedge(c);
            const list = paves.edge_paves[k][@backingInt(coedge.edge)].items;
            for (0..list.len - 1) |i| {
                const key = pieceKey(list[i].vertex, list[i + 1].vertex);
                const edge = @backingInt(coedge.edge);
                const known = try pieces.getOrPutValue(allocator, key, edge);
                if (known.value_ptr.* != edge) try out.collapsed.append(out.allocator, .{ .operand = k, .vertices = key, .edge = @min(edge, known.value_ptr.*) });
                if (coedge.same_sense) {
                    try add.edge(list[i].vertex, list[i + 1].vertex);
                } else {
                    try add.edge(list[list.len - 1 - i].vertex, list[list.len - 2 - i].vertex);
                }
            }
        }
    }
    // Its section segments, there and back
    _ = o.addInput() catch |e| return planar_faces.overlayError(diag, e);
    for (paves.sections[k][@backingInt(f)].items) |segment| {
        _ = try pieces.getOrPutValue(allocator, pieceKey(segment[0], segment[1]), pave.NONE);
        try add.edge(segment[0], segment[1]);
        try add.edge(segment[1], segment[0]);
    }
    o.run() catch |e| return planar_faces.overlayError(diag, e);

    // A valid face winds once about each of its regions: an operand's face that covers
    // part of its plane twice is named so before any of its regions is read back (its
    // loop's own crossings are no merged vertices, which reading a region would report)
    for (0..o.faces.items.len) |r| {
        const winding = o.windingOf(@intCast(r), 0);
        if (winding != 0 and winding != 1 and winding != -1) return diag.fail(error.InvalidInput, .{ .code = .faces_overlap, .entity = .of(.face, @backingInt(f)), .label = "a face of an operand", .measured = @floatFromInt(winding), .threshold = 1 });
    }
    for (0..o.faces.items.len) |r| {
        const winding = o.windingOf(@intCast(r), 0);
        if (winding == 0) continue;
        const first_loop: u32 = @intCast(out.loops.items.len);
        const region = o.faces.items[r];
        try cycle(&o, &lookup, &pieces, region.outer, winding < 0, out, k, f, diag);
        for (o.holesOf(@intCast(r))) |hole| try cycle(&o, &lookup, &pieces, hole, winding < 0, out, k, f, diag);
        try out.items.append(out.allocator, .{ .operand = k, .face = @backingInt(f), .first_loop = first_loop, .loop_count = @intCast(out.loops.items.len - first_loop) });
    }
}

/// Overlay cycle `c` as a loop of merged vertices, reversed when the face's loops run
/// clockwise in its plane's coordinates (its outward normal against the plane's); each of
/// its steps one of the face's `pieces`.
fn cycle(o: *const Overlay, lookup: *const std.AutoHashMapUnmanaged(Key, u32), pieces: *const std.AutoHashMapUnmanaged([2]u32, u32), c: u32, reverse: bool, out: *Fragments, k: u1, f: types.FaceIndex, diag: *Diagnostics) Error!void {
    const start: u32 = @intCast(out.vertices.items.len);
    for (o.halvesOf(c)) |half| {
        const v = lookup.get(keyOf(o.point(o.origin(half)))) orelse return diag.fail(error.IntersectionFailed, .{ .code = .imprint_unmatched, .entity = .of(.face, @backingInt(f)), .label = if (k == 0) "a face of the first operand, imprinted with what the second leaves on it (face–face)" else "a face of the second operand, imprinted with what the first leaves on it (face–face)" });
        try out.vertices.append(out.allocator, v);
    }
    const count: u32 = @intCast(out.vertices.items.len - start);
    const ring = out.vertices.items[start..];
    for (ring, 0..) |u, i| {
        if (pieces.contains(pieceKey(u, ring[(i + 1) % ring.len]))) continue;
        return diag.fail(error.IntersectionFailed, .{ .code = .imprint_unmatched, .entity = .of(.face, @backingInt(f)), .label = if (k == 0) "a face of the first operand, its overlay cutting a piece at a merged vertex the paves did not put on it" else "a face of the second operand, its overlay cutting a piece at a merged vertex the paves did not put on it" });
    }
    if (reverse) std.mem.reverse(u32, out.vertices.items[start..]);
    try out.loops.append(out.allocator, .{ start, count });
}

/// A piece by its two merged vertices, either way.
fn pieceKey(u: u32, w: u32) [2]u32 {
    return .{ @min(u, w), @max(u, w) };
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "an operand");
}
