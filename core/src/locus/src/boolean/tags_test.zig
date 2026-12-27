//! Tag stability (research/vcad-operations.md §9, the stability check its item 8 lists;
//! MILESTONES, the checks for closing M4 from the vcad research): the map from a boolean's
//! result faces to their tags is the same across the members of a family where only a
//! parameter changes (a nudge within one regime of the tolerance, a size) and the topology
//! does not, and the same when an operand is built with its faces listed in another order.
//!
//! "The same map" is read without indices. A face's lineage is the set of host names at
//! the roots of its tag (through splits and merges, each name once) and the kind of its own
//! row (named, split, merged); an edge's alike. The test names the operands' faces itself,
//! by geometry: a face takes the name of the face of a reference body facing its way whose
//! centroid is nearest its own (`nameLike`), so a face listed elsewhere, or moved a little,
//! keeps its name. Across a family the result's lineages, sorted, are equal member for
//! member, the normals of the faces of one lineage within `NORMAL_SLACK` of each other
//! (`expectSameLineages`), and the counts of entities equal (the family's premise); within
//! each member every root names an operand face whose plane holds the result face, its
//! normal parallel and its centroid within `PLANE_SLACK_XSECTS` of it (`expectInPlace`):
//! a lineage swapped between faces in every member alike is caught there. Across an order,
//! each face and edge of one result is one of the other's, at the same place, with the same
//! lineage (`expectSameByPlace`), each operation both ways round.
//!
//! What the tests cannot see today. Locus's constructors name nothing themselves (a host
//! does, as the test does here). An extrusion gives both caps its sheet face's tag and its
//! sides none (`construct/sweep.zig`; M7's "tags by profile entity", after M4): a cap
//! given the other's lineage, or a side another side's, would change no tag, so the
//! extrusions of the families and orders are named by the test like any operand; what the
//! sweep assigns is checked as far as it goes (`expectCapsNamed`: both caps the sheet
//! face's name, resolved in the solid's own table, through a boolean and the body JSON).
//! No operation tags an edge yet (architecture §8's boolean edge from the pair
//! of its faces' tags is not built; a box's, a hull's and a sweep's edges are untagged):
//! the edges' lineages are compared, every one empty today, so the check holds the day
//! they are not.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const types = @import("../topology/types.zig");
const tags = @import("../topology/tags.zig");
const primitives = @import("../construct/primitives.zig");
const hull_mod = @import("../construct/hull.zig");
const sweep = @import("../construct/sweep.zig");
const faces_query = @import("../query/faces.zig");
const in_face = @import("../query/in_face.zig");
const body_json = @import("../io/body_json.zig");
const pipeline = @import("pipeline.zig");
const helpers = @import("pipeline_test.zig");
const matrix = @import("matrix_test.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Op = pipeline.Op;

/// The operations every case runs.
const OPS = [_]Op{ .@"union", .difference, .intersection };
/// The first operand's zone (the edge matrix's), and the second's over it.
const ZONE = 1e-5;
const RATIOS = [_]f64{ 1, 10 };
/// The names the test gives the first operand's faces (from 100) and the second's (from
/// 200).
const A_NAMES: u32 = 100;
const B_NAMES: u32 = 200;
/// The host's operation numbers: its naming, and the boolean's rows.
const NAMING_OP: u32 = 1;
const TAG_OP: u32 = 7;
/// The most host names one lineage holds (a face merged of both operands' triangles).
const MAX_ROOTS = 32;
/// How far a face's normal may turn from a reference face's and still take its name, as
/// 1 − cos: the families' nudges turn a hull's faces by about the tolerance over its size.
const NAME_TURN = 1e-2;
/// How far the normals of two results' faces of one lineage may differ across a family,
/// as 1 − cos.
const NORMAL_SLACK = 1e-3;
/// How far a result face's normal may be off parallel to the face its lineage names, as
/// 1 − cos: a face in a coplanar group takes the group's plane, within the angular
/// tolerance of its own.
const PARALLEL_SLACK = 1e-3;
/// How far a result face's centroid may lie off the plane of a face its lineage names, in
/// intersection tolerances: a group's plane holds its faces within the tolerance and their
/// points' gaps.
const PLANE_SLACK_XSECTS = 4;
/// How near two results' faces (their centroids) and edges (their ends) must lie, and how
/// alike their normals (1 − cos), to be one across an order: the operands are the same
/// points, so the results are the same to rounding, far under the zone.
const SAME_PLACE = 1e-9;
const SAME_TURN = 1e-12;

/// Sizes of the second box over the first's corner, and widths of a box flush with
/// another's top and bottom.
const SIZES = [_]f64{ 1.5, 2, 3, 5 };
const WIDTHS = [_]f64{ 1.5, 2, 3 };
/// Nudges in intersection tolerances (the edge matrix's ladder): within the reach either
/// way (one plane), and past it into the other solid.
const WITHIN = [_]f64{ -0.9, -0.5, 0, 0.5, 0.9 };
const SUNK = [_]f64{ -2.1, -2.5, -3, -5 };
/// How far an edge lies past another's, sideways, in intersection tolerances.
const OVERLAPS = [_]f64{ 2.1, 2.5, 3, 5 };
/// How deep an apex lies inside a box, in intersection tolerances.
const APEX_DEPTHS = [_]f64{ -3, -5, -10, -20 };
/// A top's corners' gaps, in zones (the edge matrix's `gapped`), and how far into that top
/// a box is sunk, in intersection tolerances.
const MISSES = [_]f64{ 0, 0.5, 0.9 };
const GAPPED_SINK = -3;
/// The heights the notched profile is extruded to (its faces keep their ways, their places
/// move).
const HEIGHTS = [_]f64{ 3, 4, 5, 8 };

/// The box (0,0,0)–(1,1,1)'s corners, corner `i` at bit 0 in x, bit 1 in y, bit 2 in z,
/// and its twelve triangles counter-clockwise from outside: -z, +z, -y, +y, -x, +x.
const BOX_TRIANGLES = [12][3]u32{ .{ 0, 2, 3 }, .{ 0, 3, 1 }, .{ 4, 5, 7 }, .{ 4, 7, 6 }, .{ 0, 1, 5 }, .{ 0, 5, 4 }, .{ 2, 6, 7 }, .{ 2, 7, 3 }, .{ 0, 4, 6 }, .{ 0, 6, 2 }, .{ 1, 3, 7 }, .{ 1, 7, 5 } };
/// The orders the box's triangles are listed in (a permutation of their indices), and
/// whether each triangle's corners start at its second.
const TRIANGLE_ORDERS = [_]struct { order: [12]u32, turn_corners: bool }{
    .{ .order = .{ 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0 }, .turn_corners = false },
    .{ .order = .{ 5, 6, 7, 8, 9, 10, 11, 0, 1, 2, 3, 4 }, .turn_corners = true },
    .{ .order = .{ 0, 5, 10, 3, 8, 1, 6, 11, 4, 9, 2, 7 }, .turn_corners = false },
    .{ .order = .{ 7, 2, 9, 4, 11, 6, 1, 8, 3, 10, 5, 0 }, .turn_corners = true },
};
/// The boxes the triangulated box meets: flush with its top and bottom, and through its top.
const POLYHEDRON_BOXES = [_][2]Vec3{ .{ .{ 1, 1, 0 }, .{ 3, 3, 1 } }, .{ .{ 1, 1, 0.5 }, .{ 3, 3, 2 } } };
/// A house: a box's eight corners and a ridge over its top, whose hull has a bottom, four
/// walls, two roof planes and two gables. The orders its points are listed in.
const HOUSE = [_]Vec3{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 0, 2, 0 }, .{ 2, 2, 0 }, .{ 0, 0, 1 }, .{ 2, 0, 1 }, .{ 0, 2, 1 }, .{ 2, 2, 1 }, .{ 0.5, 1, 2 }, .{ 1.5, 1, 2 } };
/// The boxes the house meets: through its roof and a wall, and flush with its bottom
/// (coincident faces, merged across the operands) out through a wall.
const HOUSE_BOXES = [_][2]Vec3{ .{ .{ 1, 0.5, 0.5 }, .{ 3, 1.5, 3 } }, .{ .{ 1, 0.5, 0 }, .{ 3, 1.5, 0.5 } } };
const HOUSE_ORDERS = [_][HOUSE.len]u32{
    .{ 9, 8, 7, 6, 5, 4, 3, 2, 1, 0 },
    .{ 8, 9, 0, 1, 2, 3, 4, 5, 6, 7 },
    .{ 3, 6, 9, 2, 5, 8, 1, 4, 7, 0 },
    .{ 7, 1, 8, 4, 0, 9, 5, 3, 6, 2 },
};
/// An L-shaped profile, counter-clockwise, extruded `L_HEIGHT` up, listed from each of its
/// corners in turn and clockwise.
const L_PROFILE = [_]Vec2{ .{ 0, 0 }, .{ 3, 0 }, .{ 3, 1 }, .{ 1, 1 }, .{ 1, 3 }, .{ 0, 3 } };
const L_HEIGHT = 2;
/// The boxes the L meets: through its top, and flush with its bottom and a side out past
/// its inner corner.
const L_BOXES = [_][2]Vec3{ .{ .{ 0.5, 0.5, 1 }, .{ 2, 2, 3 } }, .{ .{ 0, 0.5, 0 }, .{ 2, 2, 1 } } };
/// The square the sweeps' own tags are tested on (beside the y axis it is turned about),
/// the name its face is given, the partial turn, and the box a prism of it meets, over
/// a corner of it clear of its bottom cap.
const SWEPT_SQUARE = [_]Vec2{ .{ 1, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 } };
const SHEET_NAME: u32 = 300;
const SWEPT_TURN = std.math.pi / 2.0;
const SWEPT_BOX = [2]Vec3{ .{ 1.5, 0.5, 0.5 }, .{ 3, 2, 2 } };

/// How a tag's own row came: the entity named, split, merged or made from a pair.
const Kind = enum(u8) { untagged, named, split, merged, pair };

/// A tag's lineage: its row's kind and the host names at its roots, sorted, each once.
const Lineage = struct {
    kind: Kind = .untagged,
    roots: [MAX_ROOTS]u32 = undefined,
    count: usize = 0,

    fn of(table: *const tags.Table, tag: types.Tag) !Lineage {
        var out: Lineage = .{};
        const top = table.row(tag) orelse return out;
        out.kind = switch (top.source) {
            .named => .named,
            .split => .split,
            .merged => .merged,
            .pair => .pair,
        };
        // Every row the tag descends from, marked from it down: a row's parents come
        // before it (`tags.Row.parentsBefore`)
        const n = @backingInt(tag);
        var marked = try std.DynamicBitSetUnmanaged.initEmpty(talloc.allocator(), n + 1);
        defer marked.deinit(talloc.allocator());
        marked.set(n);
        var i = n;
        while (i > 0) : (i -= 1) {
            if (!marked.isSet(i)) continue;
            switch (table.rows.items[i - 1].source) {
                .named => |name| try out.add(name),
                .split => |parent| if (parent != .untagged) marked.set(@backingInt(parent)),
                .merged, .pair => |parents| for (parents) |p| {
                    if (p != .untagged) marked.set(@backingInt(p));
                },
            }
        }
        return out;
    }

    fn add(self: *Lineage, name: u32) !void {
        if (self.has(name)) return;
        if (self.count == MAX_ROOTS) return error.TooManyRoots;
        var at = self.count;
        while (at > 0 and self.roots[at - 1] > name) : (at -= 1) self.roots[at] = self.roots[at - 1];
        self.roots[at] = name;
        self.count += 1;
    }

    fn has(self: *const Lineage, name: u32) bool {
        return std.mem.indexOfScalar(u32, self.roots[0..self.count], name) != null;
    }

    fn names(self: *const Lineage) []const u32 {
        return self.roots[0..self.count];
    }

    fn order(a: Lineage, b: Lineage) std.math.Order {
        if (a.kind != b.kind) return std.math.order(@backingInt(a.kind), @backingInt(b.kind));
        return std.mem.order(u32, a.names(), b.names());
    }

    fn eql(a: Lineage, b: Lineage) bool {
        return a.order(b) == .eq;
    }

    pub fn format(self: Lineage, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{t} {any}", .{ self.kind, self.names() });
    }
};

/// A live planar face: its index, outward normal, area centroid and area, and lineage.
const FaceRecord = struct {
    face: u32,
    normal: Vec3,
    centroid: Vec3,
    area: f64,
    lineage: Lineage,

    fn lessThan(_: void, a: FaceRecord, b: FaceRecord) bool {
        switch (a.lineage.order(b.lineage)) {
            .lt => return true,
            .gt => return false,
            .eq => return std.mem.order(f64, &a.normal, &b.normal) == .lt,
        }
    }
};

/// A live edge: its ends and lineage.
const EdgeRecord = struct {
    ends: [2]Vec3,
    lineage: Lineage,

    fn lessThan(_: void, a: EdgeRecord, b: EdgeRecord) bool {
        return a.lineage.order(b.lineage) == .lt;
    }

    fn at(self: EdgeRecord, other: EdgeRecord) bool {
        const near = struct {
            fn f(p: Vec3, q: Vec3) bool {
                return vec.distance(p, q) <= SAME_PLACE;
            }
        }.f;
        return (near(self.ends[0], other.ends[0]) and near(self.ends[1], other.ends[1])) or (near(self.ends[0], other.ends[1]) and near(self.ends[1], other.ends[0]));
    }
};

/// Every live face of `body` measured, in index order; owned by the test allocator. A face
/// the faces query does not measure (curved, or of no area) fails: the tests' are planar.
fn faceRecords(body: *const Body) ![]FaceRecord {
    const allocator = talloc.allocator();
    var out: std.ArrayList(FaceRecord) = .empty;
    errdefer out.deinit(allocator);
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    for (body.faces.items, 0..) |face, i| {
        if (face.flags.tombstone) continue;
        const f = types.FaceIndex.of(i);
        const matches = try faces_query.byDirection(allocator, body, in_face.outwardNormal(body, f, .{ 0, 0 }), &diag);
        defer allocator.free(matches);
        const m = for (matches) |m| {
            if (m.face == f) break m;
        } else return error.FaceNotMeasured;
        try out.append(allocator, .{ .face = @intCast(i), .normal = m.normal, .centroid = m.centroid, .area = m.area, .lineage = try Lineage.of(&body.tags, face.tag) });
    }
    return out.toOwnedSlice(allocator);
}

/// Every live edge of `body` with its lineage; owned by the test allocator.
fn edgeRecords(body: *const Body) ![]EdgeRecord {
    const allocator = talloc.allocator();
    var out: std.ArrayList(EdgeRecord) = .empty;
    errdefer out.deinit(allocator);
    for (body.edges.items) |e| {
        if (e.flags.tombstone) continue;
        try out.append(allocator, .{ .ends = .{ body.point(e.start), body.point(e.end) }, .lineage = try Lineage.of(&body.tags, e.tag) });
    }
    return out.toOwnedSlice(allocator);
}

/// Names each live face of `body` `base` plus the index of the face of `reference` it is:
/// the one facing its way (within `NAME_TURN`) whose centroid is nearest its own. Every
/// name once, or the bodies are not alike and the test is wrong.
fn nameLike(body: *Body, reference: *const Body, base: u32) !void {
    const allocator = talloc.allocator();
    const want = try faceRecords(reference);
    defer allocator.free(want);
    const own = try faceRecords(body);
    defer allocator.free(own);
    const names = try allocator.alloc(u32, own.len);
    defer allocator.free(names);
    for (own, names) |r, *name| {
        var best: ?FaceRecord = null;
        for (want) |w| {
            if (1 - vec.dot(w.normal, r.normal) > NAME_TURN) continue;
            if (best == null or vec.distance(w.centroid, r.centroid) < vec.distance(best.?.centroid, r.centroid)) best = w;
        }
        name.* = base + (best orelse {
            std.debug.print("naming: no face of the reference faces {any}\n", .{r.normal});
            return error.NoFaceAlike;
        }).face;
    }
    const sorted = try allocator.dupe(u32, names);
    defer allocator.free(sorted);
    std.mem.sort(u32, sorted, {}, std.sort.asc(u32));
    for (sorted[1..], sorted[0 .. sorted.len - 1]) |x, y| if (x == y) {
        std.debug.print("naming: two faces take the name {d}\n", .{x});
        return error.NameTakenTwice;
    };
    for (own, names) |r, name| body.faces.items[r.face].tag = try body.tags.named(body.allocator, NAMING_OP, name);
}

/// Each root of each face of `result` names a face of an operand whose plane holds it: its
/// normal parallel (either way: a difference turns the second's) and its centroid within
/// `slack` of the plane. With `all_tagged`, no face of it is untagged.
fn expectInPlace(what: []const u8, result: []const FaceRecord, operands: [2]*const Body, slack: f64, all_tagged: bool) !void {
    const allocator = talloc.allocator();
    var sources: [2][]FaceRecord = undefined;
    sources[0] = try faceRecords(operands[0]);
    defer allocator.free(sources[0]);
    sources[1] = try faceRecords(operands[1]);
    defer allocator.free(sources[1]);
    for (result) |r| {
        if (r.lineage.count == 0 and all_tagged) {
            std.debug.print("{s}: a face facing {any} at {any} is untagged\n", .{ what, r.normal, r.centroid });
            return error.LineageLost;
        }
        for (r.lineage.names()) |name| {
            var named = false;
            const holds = found: for (sources) |faces| {
                for (faces) |s| {
                    if (!s.lineage.has(name)) continue;
                    named = true;
                    if (1 - @abs(vec.dot(s.normal, r.normal)) > PARALLEL_SLACK) continue;
                    if (@abs(vec.dot(vec.sub(r.centroid, s.centroid), s.normal)) > slack) continue;
                    break :found true;
                }
            } else false;
            if (!holds) {
                std.debug.print("{s}: the face facing {any} at {any} ({f}) names {d}, {s}\n", .{ what, r.normal, r.centroid, r.lineage, name, if (named) "whose plane does not hold it" else "which no operand face has" });
                return error.LineageMisplaced;
            }
        }
    }
}

/// `first` and `other`, two members' faces: the same lineages, sorted, and within each run
/// of one lineage normals that pair up within `NORMAL_SLACK`. Both are sorted here.
fn expectSameLineages(what: []const u8, first: []FaceRecord, other: []FaceRecord) !void {
    std.mem.sort(FaceRecord, first, {}, FaceRecord.lessThan);
    std.mem.sort(FaceRecord, other, {}, FaceRecord.lessThan);
    if (first.len != other.len) {
        std.debug.print("{s}: {d} faces against {d}\n", .{ what, other.len, first.len });
        return error.TopologyChanged;
    }
    for (first, other) |x, y| if (!x.lineage.eql(y.lineage)) {
        std.debug.print("{s}: lineage {f} (facing {any}) where the first member has {f} (facing {any})\n", .{ what, y.lineage, y.normal, x.lineage, x.normal });
        return error.LineageChanged;
    };
    var start: usize = 0;
    while (start < first.len) {
        var end = start + 1;
        while (end < first.len and first[end].lineage.eql(first[start].lineage)) end += 1;
        var used: [MAX_ROOTS]bool = @splat(false);
        if (end - start > used.len) return error.RunTooLong;
        for (other[start..end]) |y| {
            const k = for (first[start..end], 0..) |x, k| {
                if (!used[k] and 1 - vec.dot(x.normal, y.normal) <= NORMAL_SLACK) break k;
            } else {
                std.debug.print("{s}: a face of lineage {f} faces {any}, which no face of it in the first member does\n", .{ what, y.lineage, y.normal });
                return error.LineageMoved;
            };
            used[k] = true;
        }
        start = end;
    }
}

/// `first` and `other`, two members' edges: the same lineages, sorted. Both are sorted here.
fn expectSameEdgeLineages(what: []const u8, first: []EdgeRecord, other: []EdgeRecord) !void {
    std.mem.sort(EdgeRecord, first, {}, EdgeRecord.lessThan);
    std.mem.sort(EdgeRecord, other, {}, EdgeRecord.lessThan);
    if (first.len != other.len) {
        std.debug.print("{s}: {d} edges against {d}\n", .{ what, other.len, first.len });
        return error.TopologyChanged;
    }
    for (first, other) |x, y| if (!x.lineage.eql(y.lineage)) {
        std.debug.print("{s}: an edge's lineage {f} where the first member's is {f}\n", .{ what, y.lineage, x.lineage });
        return error.LineageChanged;
    };
}

/// `x` and `y` the same body to rounding (each face and edge of one at the place of one of
/// the other's), each face and edge with the same lineage as its counterpart.
fn expectSameByPlace(what: []const u8, x: *const Body, y: *const Body) !void {
    const allocator = talloc.allocator();
    const fx = try faceRecords(x);
    defer allocator.free(fx);
    const fy = try faceRecords(y);
    defer allocator.free(fy);
    if (fx.len != fy.len) {
        std.debug.print("{s}: {d} faces against {d}\n", .{ what, fy.len, fx.len });
        return error.TopologyChanged;
    }
    const used = try allocator.alloc(bool, fy.len);
    defer allocator.free(used);
    @memset(used, false);
    for (fx) |a| {
        const k = for (fy, 0..) |b, k| {
            if (!used[k] and 1 - vec.dot(a.normal, b.normal) <= SAME_TURN and vec.distance(a.centroid, b.centroid) <= SAME_PLACE) break k;
        } else {
            std.debug.print("{s}: no face facing {any} at {any}\n", .{ what, a.normal, a.centroid });
            return error.GeometryChanged;
        };
        used[k] = true;
        if (!a.lineage.eql(fy[k].lineage)) {
            std.debug.print("{s}: the face facing {any} at {any} has lineage {f} against {f}\n", .{ what, a.normal, a.centroid, fy[k].lineage, a.lineage });
            return error.LineageChanged;
        }
    }
    const ex = try edgeRecords(x);
    defer allocator.free(ex);
    const ey = try edgeRecords(y);
    defer allocator.free(ey);
    if (ex.len != ey.len) {
        std.debug.print("{s}: {d} edges against {d}\n", .{ what, ey.len, ex.len });
        return error.TopologyChanged;
    }
    const taken = try allocator.alloc(bool, ey.len);
    defer allocator.free(taken);
    @memset(taken, false);
    for (ex) |a| {
        const k = for (ey, 0..) |b, k| {
            if (!taken[k] and a.at(b)) break k;
        } else {
            std.debug.print("{s}: no edge from {any} to {any}\n", .{ what, a.ends[0], a.ends[1] });
            return error.GeometryChanged;
        };
        taken[k] = true;
        if (!a.lineage.eql(ey[k].lineage)) {
            std.debug.print("{s}: the edge from {any} to {any} has lineage {f} against {f}\n", .{ what, a.ends[0], a.ends[1], ey[k].lineage, a.lineage });
            return error.LineageChanged;
        }
    }
}

/// `a op b` under the host's operation `TAG_OP`, or the refusal printed with `what`.
fn operate(what: []const u8, a: *const Body, b: *const Body, op: Op) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return pipeline.boolean(talloc.allocator(), a, b, op, .{ .tag_op = TAG_OP }, &diag, null) catch |err| {
        std.debug.print("{s}, the {t}: refused: {f}\n", .{ what, op, diag });
        return err;
    };
}

/// A family: pairs of operands one parameter apart, each operand's faces named like the
/// first member's (`nameLike`), and their booleans compared member for member.
const Family = struct {
    name: []const u8,
    /// Each member's parameter, for the messages.
    values: std.ArrayList(f64) = .empty,
    members: std.ArrayList([2]Body) = .empty,
    /// Whether the first operand's faces are named here; false keeps the tags it was built
    /// with (an extrusion's).
    name_first: bool = true,
    /// Whether every operand face is tagged, so no result face may be untagged.
    all_tagged: bool = true,

    fn deinit(self: *Family) void {
        for (self.members.items) |*m| for (m) |*body| body.deinit();
        self.members.deinit(talloc.allocator());
        self.values.deinit(talloc.allocator());
    }

    /// The member at `value`: `a` and `b`, named like the first member's (itself, for the
    /// first).
    fn add(self: *Family, value: f64, a: anyerror!Body, b: anyerror!Body) !void {
        var pair: [2]Body = undefined;
        pair[0] = a catch |err| {
            if (b) |built| {
                var second = built;
                second.deinit();
            } else |_| {}
            return err;
        };
        pair[1] = b catch |err| {
            pair[0].deinit();
            return err;
        };
        errdefer for (&pair) |*body| body.deinit();
        const reference = if (self.members.items.len > 0) self.members.items[0] else pair;
        if (self.name_first) try nameLike(&pair[0], &reference[0], A_NAMES);
        try nameLike(&pair[1], &reference[1], B_NAMES);
        try self.values.append(talloc.allocator(), value);
        try self.members.append(talloc.allocator(), pair);
    }

    /// Each operation on each member made, its lineages in place, and the same map as the
    /// first member's: the counts of entities, the faces' lineages with their normals, the
    /// edges' lineages.
    fn expect(self: *const Family) !void {
        const allocator = talloc.allocator();
        try testing.expect(self.members.items.len > 1);
        for (OPS) |op| {
            var first_faces: []FaceRecord = &.{};
            defer allocator.free(first_faces);
            var first_edges: []EdgeRecord = &.{};
            defer allocator.free(first_edges);
            var first_counts: Body.Counts = .{};
            for (self.members.items, self.values.items, 0..) |*m, value, i| {
                var buf: [160]u8 = undefined;
                const what = try std.fmt.bufPrint(&buf, "{s}, at {d}, the {t}", .{ self.name, value, op });
                var result = try operate(what, &m[0], &m[1], op);
                defer result.deinit();
                const faces = try faceRecords(&result);
                const edges = edgeRecords(&result) catch |err| {
                    allocator.free(faces);
                    return err;
                };
                const slack = PLANE_SLACK_XSECTS * Tolerance.merge(m[0].tol, m[1].tol).xsect;
                if (i == 0) {
                    first_faces = faces;
                    first_edges = edges;
                    first_counts = result.counts();
                    try expectInPlace(what, faces, .{ &m[0], &m[1] }, slack, self.all_tagged);
                    continue;
                }
                defer allocator.free(faces);
                defer allocator.free(edges);
                try expectInPlace(what, faces, .{ &m[0], &m[1] }, slack, self.all_tagged);
                const counts = result.counts();
                if (!std.meta.eql(counts, first_counts)) {
                    std.debug.print("{s}: {any} where the first member has {any}\n", .{ what, counts, first_counts });
                    return error.TopologyChanged;
                }
                try expectSameLineages(what, first_faces, faces);
                try expectSameEdgeLineages(what, first_edges, edges);
            }
        }
    }
};

/// The box from `lo` to `hi` at `zone`.
fn boxAt(zone: f64, lo: Vec3, hi: Vec3) !Body {
    return helpers.boxAt(Tolerance.fromZone(zone), lo, hi);
}

/// The intersection tolerance of operands at zones `ZONE` and `ZONE · ratio`.
fn xsectOf(ratio: f64) f64 {
    return Tolerance.merge(Tolerance.fromZone(ZONE), Tolerance.fromZone(ZONE * ratio)).xsect;
}

fn hullOf(zone: f64, points: []const Vec3) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return hull_mod.hull(talloc.allocator(), Tolerance.fromZone(zone), points, &diag);
}

/// The box from `lo` to `hi` as twelve triangles (`BOX_TRIANGLES`), listed in `order` (the
/// listed order when null), each one's corners from its second with `turn_corners`.
fn triangulatedBox(lo: Vec3, hi: Vec3, order: ?[12]u32, turn_corners: bool) !Body {
    var points: [8]Vec3 = undefined;
    for (&points, 0..) |*p, i| {
        for (0..3) |k| p[k] = if ((i >> @intCast(k)) & 1 == 1) hi[k] else lo[k];
    }
    var triangles: [12][3]u32 = undefined;
    for (&triangles, 0..) |*t, i| {
        const source = BOX_TRIANGLES[if (order) |o| o[i] else i];
        t.* = if (turn_corners) .{ source[1], source[2], source[0] } else source;
    }
    return helpers.polyhedron(&points, &triangles);
}

/// The L profile listed from corner `start`, counter-clockwise or not, extruded
/// `L_HEIGHT`.
fn extrudedL(start: usize, clockwise: bool) !Body {
    var points: [L_PROFILE.len]Vec2 = undefined;
    for (&points, 0..) |*p, i| {
        const k = (start + i) % L_PROFILE.len;
        p.* = L_PROFILE[if (clockwise) (L_PROFILE.len - k) % L_PROFILE.len else k];
    }
    return extruded(&points, .{ 0, 0, L_HEIGHT });
}

/// The polygon `points` as a sheet, swept along `along`.
fn extruded(points: []const Vec2, along: Vec3) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try primitives.polygon(talloc.allocator(), Tolerance.fromZone(ZONE), points, &diag);
    defer sheet.deinit();
    return sweep.extrude(talloc.allocator(), &sheet, along, .{}, &diag);
}

/// Whether `x` and `y` list their faces alike: their live faces' outward normals the same
/// in index order (the order tests' premise, that some order lists them otherwise).
fn sameFaceOrder(x: *const Body, y: *const Body) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (true) : ({
        i += 1;
        j += 1;
    }) {
        while (i < x.faces.items.len and x.faces.items[i].flags.tombstone) i += 1;
        while (j < y.faces.items.len and y.faces.items[j].flags.tombstone) j += 1;
        if (i == x.faces.items.len or j == y.faces.items.len) return i == x.faces.items.len and j == y.faces.items.len;
        const nx = in_face.outwardNormal(x, types.FaceIndex.of(i), .{ 0, 0 });
        const ny = in_face.outwardNormal(y, types.FaceIndex.of(j), .{ 0, 0 });
        if (1 - vec.dot(nx, ny) > NAME_TURN) return false;
    }
}

/// Each operation on `a` and `b` (as given, and with `b` first) the same by place as on
/// `x` and `y`: one operand rebuilt with its faces listed in another order, named like
/// the original.
fn expectOrderFree(what: []const u8, a: *const Body, b: *const Body, x: *const Body, y: *const Body) !void {
    for (OPS) |op| for ([_]bool{ false, true }) |swap| {
        var buf: [160]u8 = undefined;
        const label = try std.fmt.bufPrint(&buf, "{s}, the {t}{s}", .{ what, op, if (swap) ", the second operand first" else "" });
        var original = try if (swap) operate(label, b, a, op) else operate(label, a, b, op);
        defer original.deinit();
        var reordered = try if (swap) operate(label, y, x, op) else operate(label, x, y, op);
        defer reordered.deinit();
        try expectSameByPlace(label, &original, &reordered);
    };
}

test "Tag stability: a box over another's corner, its size a ladder" {
    talloc.begin();
    defer talloc.end();
    var family: Family = .{ .name = "a box over a corner" };
    defer family.deinit();
    for (SIZES) |s| try family.add(s, boxAt(ZONE, .{ 0, 0, 0 }, .{ 2, 2, 2 }), boxAt(ZONE, .{ 1, 1, 1 }, .{ 1 + s, 1 + s, 1 + s }));
    try family.expect();
}

test "Tag stability: a box flush with another's top and bottom, its width a ladder" {
    talloc.begin();
    defer talloc.end();
    // The tops and the bottoms in one plane: the union's and the intersection's merged
    var family: Family = .{ .name = "a box flush top and bottom" };
    defer family.deinit();
    for (WIDTHS) |w| try family.add(w, boxAt(ZONE, .{ 0, 0, 0 }, .{ 2, 2, 1 }), boxAt(ZONE, .{ 1, 1, 0 }, .{ 1 + w, 1 + w, 1 }));
    try family.expect();
}

test "Tag stability: a face along a face, nudged within the reach or sunk past it" {
    talloc.begin();
    defer talloc.end();
    // The edge matrix's first family untilted: a box's bottom on another's top, d
    // intersection tolerances over it; within the reach either way one plane, past it a
    // box sunk into the other
    const Ladder = struct { values: []const f64, label: []const u8 };
    for (RATIOS) |ratio| for ([_]Ladder{ .{ .values = &WITHIN, .label = "within the reach" }, .{ .values = &SUNK, .label = "sunk past it" } }) |ladder| {
        var name: [96]u8 = undefined;
        var family: Family = .{ .name = try std.fmt.bufPrint(&name, "a face along a face, zone ×{d}, {s}", .{ ratio, ladder.label }) };
        defer family.deinit();
        const x = xsectOf(ratio);
        for (ladder.values) |d| try family.add(d, boxAt(ZONE, .{ 0, 0, 0 }, .{ 2, 2, 1 }), boxAt(ZONE * ratio, .{ 1, 1, 1 + d * x }, .{ 3, 3, 2 }));
        try family.expect();
    };
}

test "Tag stability: an edge along an edge, the box beside it overlapping past the reach" {
    talloc.begin();
    defer talloc.end();
    // The edge matrix's second family untilted: a box on another's top, its bottom edge d
    // tolerances in from the other's top edge
    for (RATIOS) |ratio| {
        var name: [96]u8 = undefined;
        var family: Family = .{ .name = try std.fmt.bufPrint(&name, "an edge along an edge, zone ×{d}", .{ratio}) };
        defer family.deinit();
        const x = xsectOf(ratio);
        for (OVERLAPS) |d| {
            const lo: Vec3 = .{ 2 - d * x, 0.5, 1 };
            try family.add(d, boxAt(ZONE, .{ 0, 0, 0 }, .{ 2, 2, 1 }), boxAt(ZONE * ratio, lo, vec.add(lo, .{ 2, 1, 1 })));
        }
        try family.expect();
    }
}

test "Tag stability: a hull's apex sunk into a box under its face, an edge and a corner" {
    talloc.begin();
    defer talloc.end();
    // The edge matrix's apex family past the reach: the hull's faces turn with the apex's
    // depth, named like the first member's by their way and place
    for (RATIOS) |ratio| for ([_][2]f64{ .{ 1, 1 }, .{ 2, 1 }, .{ 2, 2 } }) |over| {
        var name: [96]u8 = undefined;
        var family: Family = .{ .name = try std.fmt.bufPrint(&name, "an apex sunk under ({d}, {d}), zone ×{d}", .{ over[0], over[1], ratio }) };
        defer family.deinit();
        const x = xsectOf(ratio);
        for (APEX_DEPTHS) |d| {
            const points = [_]Vec3{ .{ over[0], over[1], 2 + d * x }, .{ over[0] - 1, over[1] - 1, 3 }, .{ over[0] + 1, over[1] - 1, 3 }, .{ over[0], over[1] + 1, 3 } };
            try family.add(d, boxAt(ZONE, .{ 0, 0, 0 }, .{ 2, 2, 2 }), hullOf(ZONE * ratio, &points));
        }
        try family.expect();
    };
}

test "Tag stability: a box sunk into a top whose corners carry gaps, the gaps a ladder" {
    talloc.begin();
    defer talloc.end();
    // The edge matrix's gapped family: its top's front corners `miss` of the zone under
    // their plane
    for (RATIOS) |ratio| {
        var name: [96]u8 = undefined;
        var family: Family = .{ .name = try std.fmt.bufPrint(&name, "a box sunk into a gapped top, zone ×{d}", .{ratio}) };
        defer family.deinit();
        const h = 1 + GAPPED_SINK * xsectOf(ratio);
        for (MISSES) |miss| try family.add(miss, matrix.gapped(ZONE * ratio, miss), boxAt(ZONE, .{ 0.5, -0.5, h }, .{ 1.5, 1, h + 1 }));
        try family.expect();
    }
}

test "Tag stability: an extruded notch, its height a ladder" {
    talloc.begin();
    defer talloc.end();
    // A slab across the prism's height meets every side and neither cap. The prism's faces
    // named by the test, by place: the sweep's own tags (both caps the sheet's, the sides
    // none) would tell neither the caps nor the sides apart
    var family: Family = .{ .name = "an extruded notch" };
    defer family.deinit();
    const outline = [_]Vec2{ .{ 2, 0 }, .{ 8, 0 }, .{ 8, 3 }, .{ 6, 3 }, .{ 5, 1.5 }, .{ 4, 3 }, .{ 2, 3 } };
    for (HEIGHTS) |h| try family.add(h, extruded(&outline, .{ 0, 0, h }), boxAt(ZONE, .{ 1, -1, 1 }, .{ 9, 4, 2 }));
    try family.expect();
}

test "Tag stability: a polyhedron's triangles listed in other orders" {
    talloc.begin();
    defer talloc.end();
    // The same twelve triangles listed otherwise, named by place like the original's: a
    // box flush with the other's top and bottom (faces merged across the operands and
    // within each), and one whose top the other crosses
    var a = try triangulatedBox(.{ 0, 0, 0 }, .{ 2, 2, 1 }, null, false);
    defer a.deinit();
    try nameLike(&a, &a, A_NAMES);
    for (POLYHEDRON_BOXES) |corners| {
        var b = try boxAt(ZONE, corners[0], corners[1]);
        defer b.deinit();
        try nameLike(&b, &b, B_NAMES);
        for (TRIANGLE_ORDERS, 0..) |listed, k| {
            var x = try triangulatedBox(.{ 0, 0, 0 }, .{ 2, 2, 1 }, listed.order, listed.turn_corners);
            defer x.deinit();
            try testing.expect(!sameFaceOrder(&a, &x));
            try nameLike(&x, &a, A_NAMES);
            var buf: [96]u8 = undefined;
            try expectOrderFree(try std.fmt.bufPrint(&buf, "triangles in order {d}, the box to z = {d}", .{ k, corners[1][2] }), &a, &b, &x, &b);
        }
    }
}

test "Tag stability: a hull's points listed in other orders" {
    talloc.begin();
    defer talloc.end();
    // A house's hull from its points in other orders: made the same way whichever comes
    // first (the hull's ties by place, `Quickhull.assignOutside`), its faces listed alike
    // since the rounding fixes of 2026-12-27; faces listed otherwise are the polyhedron's
    // test above and the renumbered moves
    var a = try hullOf(ZONE, &HOUSE);
    defer a.deinit();
    try nameLike(&a, &a, A_NAMES);
    for (HOUSE_BOXES) |corners| for (HOUSE_ORDERS, 0..) |order, k| {
        var b = try boxAt(ZONE, corners[0], corners[1]);
        defer b.deinit();
        try nameLike(&b, &b, B_NAMES);
        var points: [HOUSE.len]Vec3 = undefined;
        for (&points, order) |*p, i| p.* = HOUSE[i];
        var x = try hullOf(ZONE, &points);
        defer x.deinit();
        try testing.expect(sameFaceOrder(&a, &x));
        try nameLike(&x, &a, A_NAMES);
        var buf: [96]u8 = undefined;
        try expectOrderFree(try std.fmt.bufPrint(&buf, "a house's points in order {d}, the box from z = {d}", .{ k, corners[0][2] }), &a, &b, &x, &b);
    };
}

test "Tag stability: an extrusion whose profile starts at another corner or runs the other way" {
    talloc.begin();
    defer talloc.end();
    // The sides listed from another edge of the profile, named by place like the first's
    var a = try extrudedL(0, false);
    defer a.deinit();
    try nameLike(&a, &a, A_NAMES);
    var reordered: usize = 0;
    for (L_BOXES) |corners| for ([_]bool{ false, true }) |clockwise| for (0..L_PROFILE.len) |start| {
        if (start == 0 and !clockwise) continue;
        var b = try boxAt(ZONE, corners[0], corners[1]);
        defer b.deinit();
        try nameLike(&b, &b, B_NAMES);
        var x = try extrudedL(start, clockwise);
        defer x.deinit();
        if (!sameFaceOrder(&a, &x)) reordered += 1;
        var buf: [96]u8 = undefined;
        const what = try std.fmt.bufPrint(&buf, "the L from corner {d}{s}, the box from z = {d}", .{ start, if (clockwise) ", clockwise" else "", corners[0][2] });
        try nameLike(&x, &a, A_NAMES);
        try expectOrderFree(what, &a, &b, &x, &b);
    };
    try testing.expect(reordered > 0);
}

/// The square `SWEPT_SQUARE` as a sheet whose face is named `SHEET_NAME`.
fn namedSquare() !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try primitives.polygon(talloc.allocator(), Tolerance.fromZone(ZONE), &SWEPT_SQUARE, &diag);
    errdefer sheet.deinit();
    for (sheet.faces.items) |*f| {
        if (!f.flags.tombstone) f.tag = try sheet.tags.named(sheet.allocator, NAMING_OP, SHEET_NAME);
    }
    return sheet;
}

/// `body`'s caps: its two tagged faces, each resolving in its own table to `SHEET_NAME`.
fn expectCapsNamed(body: *const Body) !void {
    var caps: usize = 0;
    for (body.faces.items) |f| {
        if (f.flags.tombstone or f.tag == .untagged) continue;
        caps += 1;
        try testing.expect(@backingInt(f.tag) <= body.tags.rows.items.len);
        try testing.expectEqual(@as(?u32, SHEET_NAME), body.tags.nameOf(f.tag));
    }
    try testing.expectEqual(@as(usize, 2), caps);
}

test "Tag stability: a swept sheet's named face tags the caps through the solid's own table" {
    talloc.begin();
    defer talloc.end();
    // An extrusion and a partial revolution give both caps the sheet face's tag, a row of
    // the sheet's table, which the solid must hold: its table was left empty, the caps'
    // tag naming no row (`Table.row` indexed past it, a panic in a safe build)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try namedSquare();
    defer sheet.deinit();
    var prism = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer prism.deinit();
    var turned = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, SWEPT_TURN, .{}, &diag);
    defer turned.deinit();
    for ([_]*const Body{ &prism, &turned }) |body| try expectCapsNamed(body);
}

test "Tag stability: a named prism's caps keep the sheet's name as the first operand of a union" {
    talloc.begin();
    defer talloc.end();
    // The boolean keeps the first operand's tags as they are and moves the second's past
    // its rows: with the prism's table empty, its bottom cap's tag 1 named the box's first
    // row, a face of the box
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try namedSquare();
    defer sheet.deinit();
    var prism = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer prism.deinit();
    var b = try boxAt(ZONE, SWEPT_BOX[0], SWEPT_BOX[1]);
    defer b.deinit();
    try nameLike(&b, &b, B_NAMES);
    var u = try operate("a named prism and a box", &prism, &b, .@"union");
    defer u.deinit();
    const faces = try faceRecords(&u);
    defer talloc.allocator().free(faces);
    const bottom = for (faces) |f| {
        if (f.normal[2] < -1 + NORMAL_SLACK and f.centroid[2] < SWEPT_BOX[0][2]) break f;
    } else return error.NoBottomCap;
    try testing.expectEqualSlices(u32, &.{SHEET_NAME}, bottom.lineage.names());
    try expectInPlace("a named prism and a box, the union", faces, .{ &prism, &b }, PLANE_SLACK_XSECTS * Tolerance.fromZone(ZONE).xsect, false);
}

test "Tag stability: a swept named sheet's tags survive the body JSON" {
    talloc.begin();
    defer talloc.end();
    // The reader refuses a tag past the table: a swept named sheet was written and read
    // back as malformed
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try namedSquare();
    defer sheet.deinit();
    var prism = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer prism.deinit();
    var turned = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, SWEPT_TURN, .{}, &diag);
    defer turned.deinit();
    for ([_]*const Body{ &prism, &turned }) |body| {
        const text = try body_json.dump(talloc.allocator(), body);
        defer talloc.allocator().free(text);
        var loaded = try body_json.load(talloc.allocator(), text);
        defer loaded.deinit();
        try testing.expectEqual(body.tags.rows.items.len, loaded.tags.rows.items.len);
        try expectCapsNamed(&loaded);
    }
}
