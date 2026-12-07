//! The faces of a body indexed for the queries (docs/architecture.md §7.6, §12): each live
//! face's box grown by the zone, a BVH over them, and the body's box. Built once per body
//! and kept beside it by the host (a body never changes), so the viewer's ray at every
//! pointer move and a containment test cost a descent, not a pass over every face.

const std = @import("std");
const geometry = @import("../geometry/types.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const bbox = @import("../topology/bbox.zig");
const bvh_mod = @import("../spatial/bvh.zig");
const canonical = @import("../geometry/canonical.zig");
const face_edges = @import("face_edges.zig");
const Body = body_mod.Body;
const Box3 = geometry.Box3;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// The box a face is read within by the rules that pair faces through the index: its
/// edges' bounds and its vertices' points, each grown by its gap; then by twice the zone
/// and the largest edge gap, as far as the checker lets the face's surface lie off its
/// edges (`edge_off_surface`), the rules reading a face by its surface; then by the zone
/// and D27's band at the face's size, half the reach of two faces read within twice the
/// zone of each other. Grown by the zone alone from the edges, a face whose plane lay 1.6e-5
/// off its corners, 1.5e-5 from a coplanar face of another solid that its corners kept 3.1e-5
/// from, was never paired with it in place, the boxes along the axes, and paired and read
/// `faces_intersect` once the body was turned 0.014 rad and moved to 3e5 (the locus session
/// on 86fb10ff, hh; audit 2026-12-04, A2 and A5).
fn readBox(body: *const Body, f: types.FaceIndex, face_box: Box3, diag: *Diagnostics) Error!Box3 {
    var held = face_box;
    var reach: f64 = 0;
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        var coedges = traverse.Coedges.init(body, l);
        while (coedges.next() catch return corrupt(diag)) |c| {
            const e = body.edge(body.coedge(c).edge);
            reach = @max(reach, e.gap);
            for ([_]types.VertexIndex{ e.start, e.end }) |v| {
                var at = Box3.empty;
                at.grow(body.point(v));
                held = Box3.merge(held, at.inflated(body.vertex(v).gap));
            }
        }
    }
    const band = canonical.Comparison.distance(0, body.tol.zone, canonical.magnitude(&.{ held.min, held.max })).band;
    return held.inflated(body.tol.xsect + reach + body.tol.zone + band);
}

pub const FaceIndex = struct {
    /// The live faces, in the order the shells list them: item `i` of the BVH is
    /// `faces[i]`.
    faces: []types.FaceIndex,
    /// The body's box (not grown); empty for the empty body.
    box: Box3,
    bvh: bvh_mod.Bvh,
    /// Each item's face's edges in trees, for the rays' questions of a face of many
    /// (`face_edges.INDEXED_AT_LEAST`), reaching the body's zone (the complexity guards,
    /// 2026-12-07: a ray's meetings walked a plate's top of 64 holes whole, every one).
    /// Built the first time a ray asks of the face (`edgesOf`), not with the index: most
    /// indexes answer few rays, and the boolean's operands' and result's built every large
    /// face's at once, 5% of the union of two 1000-sided prisms.
    trees: []Trees = &.{},
    /// The allocator the index was built with, which a face's trees are built with when
    /// asked: one the threads that query the index may share (`edgesOf`).
    allocator: std.mem.Allocator = undefined,

    /// One face's trees, built once asked: whether the face is of many edges, and the
    /// trees once some query built them. Published by a compare-and-swap from null, with
    /// release order, read with acquire: a query on any thread that sees the pointer sees
    /// the trees whole. Two threads asking at once each build a copy, the first to publish
    /// keeps its, the other frees its own and takes the published one: no thread waits on
    /// another, and every copy is the same trees of the same face, so no answer depends on
    /// which was built first (a per-query cache would build the trees again for each of the
    /// many queries one index answers, the quadratic work this removes).
    const Trees = struct {
        many: bool,
        built: std.atomic.Value(?*face_edges.FaceEdges) = .init(null),
    };

    /// The index of `body`'s faces, their boxes grown by the body's zone. Owned by
    /// `allocator`.
    pub fn build(allocator: std.mem.Allocator, body: *const Body, diag: *Diagnostics) Error!FaceIndex {
        return buildOf(allocator, body, null, diag);
    }

    /// The index of one shell's faces alone: the queries against that shell as a solid of
    /// its own (which voids lie in which outer shell, `construct/decompose.zig`).
    pub fn buildShell(allocator: std.mem.Allocator, body: *const Body, shell: types.ShellIndex, diag: *Diagnostics) Error!FaceIndex {
        return buildOf(allocator, body, shell, diag);
    }

    fn buildOf(allocator: std.mem.Allocator, body: *const Body, only: ?types.ShellIndex, diag: *Diagnostics) Error!FaceIndex {
        var faces: std.ArrayList(types.FaceIndex) = .empty;
        defer faces.deinit(allocator);
        var boxes: std.ArrayList(Box3) = .empty;
        defer boxes.deinit(allocator);
        var box = Box3.empty;
        var shells = traverse.Shells.init(body);
        while (shells.next() catch return corrupt(diag)) |s| {
            if (only != null and only.? != s) continue;
            var it = traverse.Faces.init(body, s);
            while (it.next() catch return corrupt(diag)) |f| {
                const face_box = bbox.faceBounds(body, f) catch return corrupt(diag);
                box = Box3.merge(box, face_box);
                try faces.append(allocator, f);
                try boxes.append(allocator, try readBox(body, f, face_box, diag));
            }
        }
        var tree = try bvh_mod.Bvh.build(allocator, boxes.items);
        errdefer tree.deinit(allocator);
        const trees = try allocator.alloc(Trees, faces.items.len);
        errdefer allocator.free(trees);
        for (faces.items, trees) |f, *slot| {
            var count: usize = 0;
            var loops = traverse.Loops.init(body, f);
            while (loops.next() catch return corrupt(diag)) |l| count += traverse.loopLength(body, l) catch return corrupt(diag);
            slot.* = .{ .many = count >= face_edges.INDEXED_AT_LEAST };
        }
        return .{ .faces = try faces.toOwnedSlice(allocator), .box = box, .bvh = tree, .trees = trees, .allocator = allocator };
    }

    pub fn deinit(self: *FaceIndex, allocator: std.mem.Allocator) void {
        allocator.free(self.faces);
        self.bvh.deinit(allocator);
        for (self.trees) |*slot| if (slot.built.load(.acquire)) |built| {
            built.deinit(self.allocator);
            self.allocator.destroy(built);
        };
        allocator.free(self.trees);
        self.* = undefined;
    }

    /// Item `i`'s face's edges in trees (`body` the index's), built the first time asked;
    /// null for a face of few. Safe to call from several threads at once on one index (its
    /// allocator then one they may share): see `Trees`.
    pub fn edgesOf(self: *const FaceIndex, i: u32, body: *const Body, diag: *Diagnostics) Error!?*const face_edges.FaceEdges {
        const slot = &self.trees[i];
        if (!slot.many) return null;
        if (slot.built.load(.acquire)) |built| return built;
        const mine = try self.allocator.create(face_edges.FaceEdges);
        errdefer self.allocator.destroy(mine);
        mine.* = try face_edges.FaceEdges.buildForRays(self.allocator, body, self.faces[i], body.tol.zone, diag);
        if (slot.built.cmpxchgStrong(null, mine, .acq_rel, .acquire)) |published| {
            mine.deinit(self.allocator);
            self.allocator.destroy(mine);
            return published.?;
        }
        return mine;
    }

    /// The grown box of item `i`'s face.
    pub fn boxOf(self: *const FaceIndex, i: u32) Box3 {
        return self.bvh.boxes[i];
    }
};

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
