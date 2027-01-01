//! Simplification alone, and Mäntylä's table: a box whose top is two faces on one plane
//! becomes a box of six faces; one whose top's two halves differ in attribute stays in
//! seven; an edge split at a vertex on its line is one edge again; the selection table row
//! by row.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const Body = @import("../topology/body.zig").Body;
const check = @import("../topology/check.zig");
const cover = @import("../topology/cover.zig");
const primitives = @import("../construct/primitives.zig");
const sew = @import("../construct/sew.zig");
const simplify = @import("simplify.zig");
const euler = @import("../topology/euler.zig");
const traverse = @import("../topology/traverse.zig");
const curves = @import("../geometry/curves.zig");
const canonical = @import("../geometry/canonical.zig");
const select = @import("select.zig");
const Affine = @import("../math/mat.zig").Affine;
const test_helpers = @import("../test_helpers.zig");
const test_renumber = @import("../test_renumber.zig");
const expectValidAt = test_helpers.expectValidAt;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;

const tol = Tolerance.fromZone(1e-5);
/// The gap the builder's cover leaves on an edge whose line runs off its faces' planes, and
/// on its ends (`simplify.coverEdge`): what the tests of a later edit carry over.
const COVERED_GAP: f64 = 3e-6;
/// The length of the short edge the tests leave at a box's corner: under the checker's
/// minimum, two zones.
const SHORT_PIECE: f64 = 1e-5;
/// The test of which end a short edge collapses into: the new vertex the corner's edge up
/// moves to, 1.96e-5 from the corner (`SHORT_FAR`, under the minimum), and the foot of that
/// edge's line at the box's bottom (`SHORT_FOOT`): the line off the box's two side planes
/// by 2.8e-5 each, within the tolerance and the edge's gap (`SHORT_LINE_GAP`), off the
/// corner by 3.96e-5 (a gap past the zone to hold it) and off the new vertex by 2.47e-5
/// (a gap within the zone).
const SHORT_FAR: Vec3 = .{ 1.9e-5, 0.5e-5, 0 };
const SHORT_FOOT: Vec3 = .{ 2.8e-5, 2.8e-5, 0 };
const SHORT_LINE_GAP: f64 = 1e-5;
/// The tests of a short edge whose two ends lie as far from the lines moved to them
/// (`simplify.settle`'s tie, audit A's site 33): the corner split off by an edge to
/// `SHORT_FAR`, the edge up moved there on the upright line through (x, 0, 0), x each of
/// `TIED_UP_XS`. Kept, the corner lies x from that line and the new vertex 1.9e-5 from the
/// corner's edge along y: x = 1.9e-5 a tie, the middle (`TIED_MIDDLE`) kept; less, the
/// corner; more, the new vertex.
const TIED_UP_XS = [_]f64{ 1.9e-5, 1.85e-5, 1.95e-5 };
const TIED_MIDDLE: Vec3 = .{ 0.95e-5, 0.25e-5, 0 };
/// How near the kept vertex, moved back, lies to where it is wanted: the rounding of a
/// move out to 3e5 and back (the ends 1.9e-5 apart, a tie broken by an end is 1e-5 off).
const TIED_SAME_POINT: f64 = 1e-9;
/// What the short edge's far end was computed at, the box's corner at half as much.
const TIED_FAR_AT: f64 = 2e3;
/// How much farther the edge up lies from the corner than the new vertex from the corner's
/// edge, each a hair from the tie: past D27's band at the edge's coordinates in place
/// (2.7e-19 at 1.9e-5) and within it 3e5 out (4e-9).
const TIED_HAIRS = [_]f64{ 1e-12, -1e-12, 1e-11, 1e-10, -1e-10 };
/// How far past the minimum feature size (2 zones) the edge splitting a box's corner runs:
/// past D27's band at its coordinates in place (3e-21) and within it 3e5 out (4.3e-9), and
/// either side of the largest band (1.4e-7 at the tests' zone).
const PAST_SHORTEST = [_]f64{ 1e-12, 1e-10, 1e-9, 5e-8, 3e-7, 1e-6 };
/// How far past the margin (`canonical.largestBand` past the minimum feature size) the
/// edge of the test of the margin's limit is: within it and past it by more than the band
/// 3.7e5 out (5e-9), and at it.
const MARGIN_NUDGES = [_]f64{ -1e-8, 0, 1e-8 };

/// The tests of a chain's runs (`simplify.decide`): a unit cube's front top edge split at
/// a vertex lifted `TIE_LIFT` and more over the top at x = 0.4 and one `TIE_LIFT` in from
/// the front at x = 0.8, the two as far from the chord to within `TIE_FARTHER`. No line of
/// the chain holds all four of its vertices (the first edge's runs 2.2e-5 past the second
/// and 2.5e-5 past the far corner, the middle's 2.2e-5 past the near corner), the middle
/// edge's holds the last three (the far corner 1.57e-5 off it): two edges at fewest, the
/// lifted vertex kept, and with the other gone no line holds the rest. Lifts from where
/// the middle line first leaves the near corner to the find's 0.99 of the zone.
const TIE_LIFT: f64 = 0.99e-5;
const TIE_LIFTS = [_]f64{ 0.92e-5, 0.95e-5, 0.99e-5 };
/// How much farther from the chord the first vertex lies than the second: an exact tie
/// (find cd), a difference the rounding at the cube's place resolves and the rounding 3e5
/// out does not (find cm: 2.9e-11), one either side of that, and the second the farther.
const TIE_FARTHER = [_]f64{ 0, 1e-11, 2.9e-11, 1e-10, 1e-9, -2.9e-11 };
/// How the cube is moved whole: in place, the solids fuzzer's turn of cm (an eighth about
/// (1, 2, 3)) and its shift (1e5, -2e5, 3e5), and a turn of 0.3 about x a step out.
const TIE_TURN_AXIS: Vec3 = .{ 1, 2, 3 };
const TIE_SHIFT: Vec3 = .{ 1e5, -2e5, 3e5 };
const TIE_NEAR_SHIFT: Vec3 = .{ 3, -1, 2 };

/// The tests of a chain joined as few either way (`simplify.decide`, the sweep of ties,
/// 2026-11-30): the cube's front top edge split at x = 0.45, lifted `h[0]` over the top,
/// and at x = 0.55, pushed `h[1]` in from the front. The first piece's line holds the first
/// three vertices (the second split 1.8e-5 off it), the last piece's the last three (the
/// first split as far), the middle piece's neither end and no line all four: two edges
/// either way, the one split kept or the other. The pairs of `TWO_WAY_SPLITS`: the second
/// split's way nearer (the last piece's line 1.80e-5 from the first split, the first's
/// 1.83e-5 from the second), the first's, and the two as near (each 1.90e-5: a tie).
const TWO_WAY_XS = [2]f64{ 0.45, 0.55 };
const TWO_WAY_SPLITS = [_][2]f64{ .{ 1.2e-5, 1.1e-5 }, .{ 1.1e-5, 1.2e-5 }, .{ 1.2e-5, 1.2e-5 } };

/// The tests of a record at the tolerance beside the records that hold a run
/// (`simplify.hold`, find kf's review): the cube's front top edge from (0, 0, 1) to
/// (1, 0, 1) split on its line at `UNDECIDED_SPLITS`, each piece given a record. A record
/// known along `UNDECIDED_SPAN` alone holds the run only at the tolerance (its lever,
/// some 1e10 at the run's far vertices, makes its band past the distance to the limit).
const UNDECIDED_SPLITS = [2]Vec3{ .{ 0.4, 0, 1 }, .{ 0.8, 0, 1 } };
const UNDECIDED_SPAN: f64 = 1e-10;
/// Scenario B: two records mirror images about the top's plane, `UNDECIDED_TILT` over it
/// at one end and under it at the other (one line to the largest band, 1.42e-7 here), and
/// the record at the tolerance the first lifted `UNDECIDED_LIFT`: one line to that band
/// with the first and not with the second, as near the faces to rounding.
const UNDECIDED_TILT: f64 = 3e-8;
const UNDECIDED_LIFT: f64 = 1e-7;

/// The test of two chains ending at one vertex (`simplify.joinEdges`, find kt): a unit
/// cube whose front top edge, from (1, 0, 1) back to (0, 0, 1), is split at x =
/// `TWO_CHAINS_SPLIT_X`, lifted `TWO_CHAINS_LIFT` over the top, each piece on a line of its
/// own, and whose front right edge is split at its middle on its own record, its far half
/// and that half's ends given the gap `TWO_CHAINS_GAP` (as the cover leaves a line whose
/// height over a face grows). Joining the upright chain raises the shared corner
/// (1, 0, 1) to that gap. The long piece's line passes the far corner (0, 0, 1) 2.29e-5
/// over the top, held by that corner's gap `TWO_CHAINS_FAR_GAP` (reach 2.5e-5); the short
/// piece's passes the shared corner 2.115e-5 over it, apart at a gap of 0 (reach 2e-5) and
/// held at 4e-6 (2.4e-5), and is then the nearer the faces. Decided before the upright
/// join, the top chain takes the long piece's line; after it, the short piece's.
const TWO_CHAINS_SPLIT_X: f64 = 0.52;
const TWO_CHAINS_LIFT: f64 = 1.1e-5;
const TWO_CHAINS_GAP: f64 = 4e-6;
const TWO_CHAINS_FAR_GAP: f64 = 5e-6;
/// The seeds the cube is renumbered by (`test_renumber.renumbered`): among them the
/// upright chain's least edge both before the top chain's and after it.
const TWO_CHAINS_SEEDS = [_]u64{ 1, 2, 3, 4, 5, 6, 7, 8 };
/// How near the joined top edge's line lies to the shared corner (through it, on the long
/// piece's record), and how near its height at the far corner is to the long piece's
/// line's there, `TWO_CHAINS_LIFT / (1 - TWO_CHAINS_SPLIT_X)`.
const TWO_CHAINS_SAME: f64 = 1e-12;

/// A unit cube whose top is split along x = 0.5 into two faces on one plane, of
/// attributes `left` and `right`; the front's top edge split there too, at a vertex of
/// the split.
fn splitTop(left: u32, right: u32) !Body {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.Builder.init(testing.allocator, tol, .solid, &diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const corners = [_]Vec3{
        .{ 0, 0, 0 },   .{ 1, 0, 0 },   .{ 1, 1, 0 }, .{ 0, 1, 0 },
        .{ 0, 0, 1 },   .{ 1, 0, 1 },   .{ 1, 1, 1 }, .{ 0, 1, 1 },
        .{ 0.5, 0, 1 }, .{ 0.5, 1, 1 },
    };
    var v: [10]types.VertexIndex = undefined;
    for (corners, 0..) |p, i| v[i] = try b.vertex(p);
    // Faces as corner cycles counter-clockwise about their outward normals
    const cycles = [_][]const u8{
        &.{ 0, 3, 2, 1 }, // bottom
        &.{ 4, 8, 9, 7 }, // top left
        &.{ 8, 5, 6, 9 }, // top right
        &.{ 0, 1, 5, 8, 4 }, // front
        &.{ 1, 2, 6, 5 }, // right
        &.{ 2, 3, 7, 9, 6 }, // back
        &.{ 3, 0, 4, 7 }, // left
    };
    const normals = [_]Vec3{ vec.neg(vec.Z3), vec.Z3, vec.Z3, vec.neg(vec.Y3), vec.X3, vec.Y3, vec.neg(vec.X3) };
    const attributes = [_]u32{ 0, left, right, 0, 0, 0, 0 };
    var edges: [7][5]sew.EdgeSpec = undefined;
    var loops: [7][1]sew.LoopSpec = undefined;
    var faces: [7]sew.FaceSpec = undefined;
    for (cycles, normals, attributes, 0..) |cycle, n, attribute, f| {
        for (cycle, 0..) |c, k| edges[f][k] = try b.straight(v[c], v[cycle[(k + 1) % cycle.len]]);
        loops[f] = .{.{ .edges = edges[f][0..cycle.len] }};
        const x = vec.normalized(vec.sub(corners[cycle[1]], corners[cycle[0]])).?;
        var holds: [5]vec.Vec3 = undefined;
        for (cycle, 0..) |c, k| holds[k] = corners[c];
        const plane = try b.facingPlane(geometry.Frame.init(corners[cycle[0]], x, n), holds[0..cycle.len]);
        const frame = b.body.geometry.planes.items[plane.surface.index].frame;
        var uv = geometry.Box2.empty;
        for (cycle) |c| {
            const l = frame.toLocal(corners[c]);
            uv.grow(.{ l[0], l[1] });
        }
        faces[f] = .{ .surface = plane.surface, .same_sense = plane.same_sense, .loops = &loops[f], .uv_box = uv, .attribute = attribute };
    }
    return b.finish(&faces, .outer);
}

/// The cube of the chain's tests: its front top edge split at (0.4, 0, 1 + `lift` +
/// `farther`) and (0.8, `lift`, 1), mirrored in x = 0 when `mirrored`, its top face built
/// before its front when `top_first` (the chain then walked the other way round).
fn tiedChain(lift: f64, farther: f64, mirrored: bool, top_first: bool) !Body {
    return chainCube(.{ .{ 0.4, 0, 1 + lift + farther }, .{ 0.8, lift, 1 } }, mirrored, top_first);
}

/// A unit cube whose front top edge, from (0, 0, 1) to (1, 0, 1), is split at `splits`,
/// each piece on a line of its own, mirrored in x = 0 when `mirrored`, its top face built
/// before its front when `top_first` (the chain then walked the other way round).
fn chainCube(splits: [2]Vec3, mirrored: bool, top_first: bool) !Body {
    return chainCubeOn(splits, null, mirrored, top_first);
}

/// `chainCube`, its front top edge's three pieces, from (0, 0, 1), on `records` when given.
fn chainCubeOn(splits: [2]Vec3, records: ?[3]curves.Line, mirrored: bool, top_first: bool) !Body {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.Builder.init(testing.allocator, tol, .solid, &diag);
    defer b.deinit();
    errdefer b.body.deinit();
    var corners = [_]Vec3{
        .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 },
        .{ 0, 0, 1 }, .{ 1, 0, 1 }, .{ 1, 1, 1 }, .{ 0, 1, 1 },
        splits[0],    splits[1],
    };
    if (mirrored) for (&corners) |*p| {
        p[0] = -p[0];
    };
    var v: [10]types.VertexIndex = undefined;
    for (corners, 0..) |p, i| v[i] = try b.vertex(p);
    // Faces as corner cycles counter-clockwise about their outward normals
    const front = [_]u8{ 0, 1, 5, 9, 8, 4 };
    const top = [_]u8{ 4, 8, 9, 5, 6, 7 };
    const rest = [_][]const u8{ &.{ 0, 3, 2, 1 }, &.{ 1, 2, 6, 5 }, &.{ 2, 3, 7, 6 }, &.{ 3, 0, 4, 7 } };
    const cycles = if (top_first) [_][]const u8{ &top, &front } ++ rest else [_][]const u8{ &front, &top } ++ rest;
    const fronts = [_]Vec3{ vec.neg(vec.Y3), vec.Z3 };
    const normals = (if (top_first) [_]Vec3{ fronts[1], fronts[0] } else fronts) ++ [_]Vec3{ vec.neg(vec.Z3), vec.X3, vec.Y3, vec.neg(vec.X3) };
    var edges: [6][6]sew.EdgeSpec = undefined;
    var loops: [6][1]sew.LoopSpec = undefined;
    var faces: [6]sew.FaceSpec = undefined;
    var reversed: [6][6]u8 = undefined;
    // Each edge's line made once for both its faces, none interned: the chain's pieces
    // apart, as a boolean's result keeps them from different operands
    var own: std.AutoHashMapUnmanaged([2]u32, geometry.CurveRef) = .empty;
    defer own.deinit(testing.allocator);
    if (records) |given| for ([3][2]u32{ .{ 4, 8 }, .{ 8, 9 }, .{ 5, 9 } }, given) |key, line| {
        try own.put(testing.allocator, key, try b.body.geometry.addLine(b.body.allocator, line));
    };
    for (cycles, normals, 0..) |drawn, drawn_n, f| {
        // Mirrored, a cycle runs the other way about its normal mirrored
        var cycle = drawn;
        var n = drawn_n;
        if (mirrored) {
            for (drawn, 0..) |c, k| reversed[f][drawn.len - 1 - k] = c;
            cycle = reversed[f][0..drawn.len];
            n[0] = -n[0];
        }
        for (cycle, 0..) |c, k| {
            const next = cycle[(k + 1) % cycle.len];
            edges[f][k] = try ownLine(&b, &own, v[c], v[next]);
        }
        loops[f] = .{.{ .edges = edges[f][0..cycle.len] }};
        // The plane through the face's first corner, a corner of the cube on it
        const x = vec.normalized(vec.sub(corners[cycle[1]], corners[cycle[0]])).?;
        var holds: [6]Vec3 = undefined;
        for (cycle, 0..) |c, k| holds[k] = corners[c];
        const plane = try b.facingPlane(geometry.Frame.init(corners[cycle[0]], vec.normalized(vec.sub(x, vec.scale(n, vec.dot(x, n)))).?, n), holds[0..cycle.len]);
        const frame = b.body.geometry.planes.items[plane.surface.index].frame;
        var uv = geometry.Box2.empty;
        for (cycle) |c| {
            const l = frame.toLocal(corners[c]);
            uv.grow(.{ l[0], l[1] });
        }
        faces[f] = .{ .surface = plane.surface, .same_sense = plane.same_sense, .loops = &loops[f], .uv_box = uv, .off = plane.off };
    }
    return b.finish(&faces, .outer);
}

/// The straight edge from `a` to `z` on a line record of its own, not interned, made once
/// for both faces of the edge (`own`): the pieces of a chain the boolean's result keeps
/// from different operands are each its source's line (D28), which the builder's
/// interner would make one record. A body built so takes no line from the interner.
fn ownLine(b: *primitives.Builder, own: *std.AutoHashMapUnmanaged([2]u32, geometry.CurveRef), a: types.VertexIndex, z: types.VertexIndex) !sew.EdgeSpec {
    const lo = @min(@backingInt(a), @backingInt(z));
    const hi = @max(@backingInt(a), @backingInt(z));
    const p_lo = b.body.point(types.VertexIndex.of(lo));
    const p_hi = b.body.point(types.VertexIndex.of(hi));
    const entry = try own.getOrPut(testing.allocator, .{ lo, hi });
    if (!entry.found_existing) entry.value_ptr.* = try b.body.geometry.addLine(b.body.allocator, curves.Line.through(p_lo, p_hi).?);
    // Its range by projection, as the builder's `straight` and simplify's rebase take it;
    // a record given running from the higher vertex to the lower, the range that way
    const l = b.body.geometry.curve(entry.value_ptr.*).line;
    const t_lo = l.project(p_lo);
    const t_hi = l.project(p_hi);
    const off = @max(vec.distance(l.eval(t_lo), p_lo), vec.distance(l.eval(t_hi), p_hi));
    if (t_lo > t_hi) return .{ .start = a, .end = z, .curve = entry.value_ptr.*, .t0 = t_hi, .t1 = t_lo, .forward = @backingInt(a) == hi, .off = off };
    return .{ .start = a, .end = z, .curve = entry.value_ptr.*, .t0 = t_lo, .t1 = t_hi, .forward = @backingInt(a) == lo, .off = off };
}

/// The chain's cube simplified in place and moved whole: the same counts, its edges two
/// fewer than its chain's three pieces and the cube's nine others.
fn expectTiedChain(lift: f64, farther: f64, mirrored: bool, top_first: bool) !void {
    const transform = @import("../construct/transform.zig");
    const moves = [_]Affine{
        Affine.translate(.{ 0, 0, 0 }),
        Affine.translate(TIE_SHIFT).compose(&Affine.rotate(vec.normalized(TIE_TURN_AXIS).?, std.math.pi / 4.0)),
        Affine.translate(TIE_NEAR_SHIFT).compose(&Affine.rotate(vec.X3, 0.3)),
    };
    var drawn = try tiedChain(lift, farther, mirrored, top_first);
    defer drawn.deinit();
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (moves, 0..) |move, m| {
        errdefer std.debug.print("lift {e}, farther {e}, mirrored {}, top first {}, move {d}\n", .{ lift, farther, mirrored, top_first, m });
        var body = try transform.transform(testing.allocator, &drawn, &move, .{}, &diag);
        defer body.deinit();
        var log: simplify.Log = .{};
        defer log.deinit(testing.allocator);
        try simplify.run(&body, &diag, &log);
        try expectValidAt(&body, .global);
        try testing.expectEqual(@as(usize, 13), body.counts().edges);
        try testing.expectEqual(@as(usize, 9), body.counts().vertices);
    }
}

/// The edge of `body` between the vertices at `p` and `q`, either way round.
fn edgeBetween(body: *const Body, p: Vec3, q: Vec3) types.EdgeIndex {
    for (body.edges.items, 0..) |e, i| {
        if (e.flags.tombstone) continue;
        const a = body.point(e.start);
        const b = body.point(e.end);
        if ((vec.distance(a, p) == 0 and vec.distance(b, q) == 0) or (vec.distance(a, q) == 0 and vec.distance(b, p) == 0)) return types.EdgeIndex.of(i);
    }
    unreachable;
}

/// The vertex of `body` at `p`.
fn vertexAt(body: *const Body, p: Vec3) types.VertexIndex {
    for (body.vertices.items, 0..) |v, i| {
        if (!v.tombstone and vec.distance(body.point(types.VertexIndex.of(i)), p) == 0) return types.VertexIndex.of(i);
    }
    unreachable;
}

test "simplify: two faces on one plane become one, and the vertices left on straight edges go" {
    var body = try splitTop(0, 0);
    defer body.deinit();
    try testing.expectEqual(@as(usize, 7), body.counts().faces);
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var log: simplify.Log = .{};
    defer log.deinit(testing.allocator);
    try simplify.run(&body, &diag, &log);
    // One merge, of the two halves of the top (faces 1 and 2, built in that order); the
    // face merged away gone in the renumbering, the other six kept in their order
    try testing.expectEqual(@as(usize, 1), log.merged.items.len);
    const merge = log.merged.items[0];
    try testing.expect((merge[0] == 1 and merge[1] == 2) or (merge[0] == 2 and merge[1] == 1));
    try testing.expectEqual(@as(usize, 7), log.faces.len);
    try testing.expectEqual(@import("../topology/body.zig").Body.Remap.NONE, log.faces[merge[0]]);
    try expectValidAt(&body, .global);
    // A cube: the split's edge and its two vertices gone
    const counts = body.counts();
    try testing.expectEqual(@as(usize, 6), counts.faces);
    try testing.expectEqual(@as(usize, 12), counts.edges);
    try testing.expectEqual(@as(usize, 8), counts.vertices);
}

test "simplify: two faces on one plane of different attributes stay two" {
    var body = try splitTop(1, 2);
    defer body.deinit();
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    try simplify.run(&body, &diag, null);
    try expectValidAt(&body, .global);
    const counts = body.counts();
    try testing.expectEqual(@as(usize, 7), counts.faces);
    try testing.expectEqual(@as(usize, 10), counts.vertices);
}

test "select: Mäntylä's table, a coincident face kept once, from the first operand" {
    const rows = [_]struct { op: select.Op, operand: u1, class: @import("classify.zig").Class, want: select.Keep }{
        .{ .op = .@"union", .operand = 0, .class = .outside, .want = .keep },
        .{ .op = .@"union", .operand = 0, .class = .inside, .want = .drop },
        .{ .op = .@"union", .operand = 0, .class = .on_same, .want = .keep },
        .{ .op = .@"union", .operand = 0, .class = .on_opposite, .want = .drop },
        .{ .op = .@"union", .operand = 1, .class = .outside, .want = .keep },
        .{ .op = .@"union", .operand = 1, .class = .on_same, .want = .drop },
        .{ .op = .difference, .operand = 0, .class = .outside, .want = .keep },
        .{ .op = .difference, .operand = 0, .class = .on_same, .want = .drop },
        .{ .op = .difference, .operand = 0, .class = .on_opposite, .want = .keep },
        .{ .op = .difference, .operand = 1, .class = .inside, .want = .flip },
        .{ .op = .difference, .operand = 1, .class = .outside, .want = .drop },
        .{ .op = .difference, .operand = 1, .class = .on_opposite, .want = .drop },
        .{ .op = .intersection, .operand = 0, .class = .inside, .want = .keep },
        .{ .op = .intersection, .operand = 0, .class = .on_same, .want = .keep },
        .{ .op = .intersection, .operand = 0, .class = .on_opposite, .want = .drop },
        .{ .op = .intersection, .operand = 1, .class = .inside, .want = .keep },
        .{ .op = .intersection, .operand = 1, .class = .on_same, .want = .drop },
    };
    for (rows) |row| try testing.expectEqual(row.want, select.keep(row.op, row.operand, row.class));
}

test "simplify: an edge shorter than the minimum feature size collapses into its start" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var body = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
    defer body.deinit();
    // The corner at the origin split: its edge up moved onto a vertex 1.4 zones off, an
    // edge that short between them (what two vertices of an operand merged toward each
    // other leave)
    const corner = for (body.vertices.items, 0..) |_, i| {
        if (vec.length(body.point(types.VertexIndex.of(i))) == 0) break types.VertexIndex.of(i);
    } else unreachable;
    var up: types.CoedgeIndex = .none;
    var around = traverse.Umbrella.init(&body, corner);
    while (try around.next()) |c| {
        if (body.point(body.coedgeEnd(c))[2] == 1) up = c;
    }
    var from_up = traverse.Umbrella.initFrom(&body, up);
    _ = try from_up.next();
    const next_around = (try from_up.next()).?;
    const off: Vec3 = .{ 1e-5, 1e-5, 0 };
    const point = try body.geometry.addPoint(testing.allocator, off);
    const line = try body.geometry.addLine(testing.allocator, curves.Line.through(.{ 0, 0, 0 }, off).?);
    _ = try euler.mevSplitVertex(&body, up, next_around, point, .{ .curve = line, .t0 = 0, .t1 = vec.length(off) });
    var before = try check.run(testing.allocator, &body, .geometric);
    defer before.deinit(testing.allocator);
    try testing.expectEqual(diagnostics.Code.edge_too_short, before.first().?.code);
    try simplify.run(&body, &diag, null);
    try expectValidAt(&body, .global);
    const counts = body.counts();
    try testing.expectEqual(@as(usize, 6), counts.faces);
    try testing.expectEqual(@as(usize, 12), counts.edges);
    try testing.expectEqual(@as(usize, 8), counts.vertices);
}

test "simplify: an edge the checker finds too short by its chord collapses, though its ends are further apart" {
    // The checker measures an edge by its curve's chord over its range, simplify measured
    // the distance between its vertices: a vertex off its line by 1.05e-5 (within the
    // tolerance) made an edge whose ends are 2.06e-5 apart and whose chord is 1.77e-5, at
    // a minimum of 2e-5. The checker found it too short and simplify left it, so a
    // boolean's result failed its own check. One measure, the checker's
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var body = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
    defer body.deinit();
    const corner = for (body.vertices.items, 0..) |_, i| {
        if (vec.length(body.point(types.VertexIndex.of(i))) == 0) break types.VertexIndex.of(i);
    } else unreachable;
    var up: types.CoedgeIndex = .none;
    var around = traverse.Umbrella.init(&body, corner);
    while (try around.next()) |c| {
        if (body.point(body.coedgeEnd(c))[2] == 1) up = c;
    }
    var from_up = traverse.Umbrella.initFrom(&body, up);
    _ = try from_up.next();
    const next_around = (try from_up.next()).?;
    // The new vertex 2.06e-5 from the corner, within the tolerance of the box's edges and
    // faces there; the edge to it along (1, 1, 0), its chord 1.77e-5
    const p: Vec3 = .{ 1.25e-5, 1.25e-5, 1.05e-5 };
    const ends_apart = vec.length(p);
    const along = vec.dot(p, vec.normalized(.{ 1, 1, 0 }).?);
    const point = try body.geometry.addPoint(testing.allocator, p);
    const line = try body.geometry.addLine(testing.allocator, curves.Line.through(.{ 0, 0, 0 }, .{ 1, 1, 0 }).?);
    _ = try euler.mevSplitVertex(&body, up, next_around, point, .{ .curve = line, .t0 = 0, .t1 = along });
    // The edge up, moved onto the new vertex: its range from where the vertex projects
    const up_edge = &body.edges.items[@backingInt(body.coedge(up).edge)];
    const up_line = body.geometry.curve(up_edge.curve).line;
    if (up_edge.start == body.coedgeStart(up)) up_edge.t0 = up_line.project(p) else up_edge.t1 = up_line.project(p);
    var before = try check.run(testing.allocator, &body, .geometric);
    defer before.deinit(testing.allocator);
    try testing.expectEqual(diagnostics.Code.edge_too_short, before.first().?.code);
    try testing.expect(ends_apart > 2 * tol.zone and along < 2 * tol.zone);
    try simplify.run(&body, &diag, null);
    try expectValidAt(&body, .global);
    try testing.expectEqual(@as(usize, 8), body.counts().vertices);
}

test "simplify: a short edge collapses into the end nearer the line moved to it, and the result holds its lines" {
    // The 10K session on 6007ab01 (2026-11-18): an edge the minimum feature size long
    // collapsed into a box's corner, and an edge moved there ended 2.0138e-5 off its line,
    // past the tolerance of 2e-5, with no gap; the checker refused the result
    // (`vertex_off_curve`). A box's corner split off by an edge 1.41e-5 long, the edge up
    // moved to the new vertex on a line of its own, 7.1e-6 from that vertex and 2.12e-5
    // from the corner (within the tolerance of both faces about it). Collapsed into the
    // corner, the edge up starts there and the corner's gap must hold it, as the builder
    // gives a vertex it puts on an edge (`simplify.coverLine`); the collapse keeps the end
    // nearer the lines moved to it (`settle`, the audit of 2026-11-22), here the new
    // vertex, 1e-5 from the corner's two edges' lines and holding them with no gap
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var body = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
    defer body.deinit();
    const corner = for (body.vertices.items, 0..) |_, i| {
        if (vec.length(body.point(types.VertexIndex.of(i))) == 0) break types.VertexIndex.of(i);
    } else unreachable;
    var up: types.CoedgeIndex = .none;
    var around = traverse.Umbrella.init(&body, corner);
    while (try around.next()) |c| {
        if (body.point(body.coedgeEnd(c))[2] == 1) up = c;
    }
    var from_up = traverse.Umbrella.initFrom(&body, up);
    _ = try from_up.next();
    const next_around = (try from_up.next()).?;
    const q: Vec3 = .{ 1e-5, 1e-5, 0 };
    const point = try body.geometry.addPoint(testing.allocator, q);
    const short = try body.geometry.addLine(testing.allocator, curves.Line.through(.{ 0, 0, 0 }, q).?);
    _ = try euler.mevSplitVertex(&body, up, next_around, point, .{ .curve = short, .t0 = 0, .t1 = vec.length(q) });
    // The edge up on its own line, from 1.5e-5 along x and y at the bottom to the top corner
    const foot: Vec3 = .{ 1.5e-5, 1.5e-5, 0 };
    const top: Vec3 = .{ 0, 0, 1 };
    const from_q = body.edges.items[@backingInt(body.coedge(up).edge)].start == body.coedgeStart(up);
    const line = if (from_q) curves.Line.through(foot, top).? else curves.Line.through(top, foot).?;
    const curve = try body.geometry.addLine(testing.allocator, line);
    const up_edge = &body.edges.items[@backingInt(body.coedge(up).edge)];
    up_edge.curve = curve;
    up_edge.t0 = line.project(if (from_q) q else top);
    up_edge.t1 = line.project(if (from_q) top else q);
    try testing.expect(canonical.lineOffset(line, q) < tol.xsect and canonical.lineOffset(line, .{ 0, 0, 0 }) > tol.xsect);
    var before = try check.run(testing.allocator, &body, .geometric);
    defer before.deinit(testing.allocator);
    try testing.expectEqual(diagnostics.Code.edge_too_short, before.first().?.code);
    try simplify.run(&body, &diag, null);
    try expectValidAt(&body, .global);
    try testing.expectEqual(@as(usize, 8), body.counts().vertices);
    // The new vertex kept, the corner gone (by their points: simplify renumbers)
    var at_q = false;
    for (body.vertices.items, 0..) |v, i| {
        if (v.tombstone) continue;
        const p = body.point(types.VertexIndex.of(i));
        try testing.expect(vec.length(p) != 0);
        at_q = at_q or vec.distance(p, q) == 0;
    }
    try testing.expect(at_q);
}

test "simplify: two faces on planes the same within the tolerance, of two records, stay two" {
    // One record is one plane as the paves decided it (D28: a face's fragments share its
    // record, and the faces the paves found in one plane share their group's), and
    // simplify decides nothing again by geometry. It merged faces of two records on planes
    // the same within the tolerance, and so made one face of two faces of one operand
    // where a cut left little of them (the locus session on 5c1e164e, br). The top's right
    // half given its own record 1e-9 above the left's: two faces, the edge between them
    // and its vertices kept
    var body = try splitTop(0, 0);
    defer body.deinit();
    var tops: [2]types.FaceIndex = undefined;
    var n: usize = 0;
    for (body.faces.items, 0..) |face, i| {
        if (face.surface.kind != .plane) continue;
        const plane = body.geometry.planes.items[face.surface.index];
        if (@abs(plane.frame.z[2]) == 1 and plane.frame.origin[2] == 1) {
            tops[n] = types.FaceIndex.of(i);
            n += 1;
        }
    }
    try testing.expectEqual(@as(usize, 2), n);
    var lifted = body.geometry.planes.items[body.face(tops[1]).surface.index];
    lifted.frame.origin[2] += 1e-9;
    try body.geometry.planes.append(testing.allocator, lifted);
    body.face(tops[1]).surface.index = @intCast(body.geometry.planes.items.len - 1);
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    try simplify.run(&body, &diag, null);
    try expectValidAt(&body, .global);
    const counts = body.counts();
    try testing.expectEqual(@as(usize, 7), counts.faces);
    try testing.expectEqual(@as(usize, 10), counts.vertices);
}

test "simplify: coverLine's gap holds a vertex to the line as the checker measures it, the line at the vertex's projection" {
    // The 10K session on 6007ab01 (2026-11-18): a vertex an edge was moved to, 2.0138e-5
    // off the edge's line at a tolerance of 2e-5. The checker measures from the line at the
    // vertex's projection, which differs from `canonical.lineOffset` by a rounding at the
    // coordinates' size, and a gap of the offset's excess alone fell 9e-17 short of it.
    // Vertices just past the tolerance off that line, all round it and along it
    var body = Body.init(testing.allocator, tol);
    defer body.deinit();
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const line: curves.Line = .{ .o = .{ 1.000005, 3, -0.000005 }, .d = .{ 2.0 / 3.0, 1.0 / 3.0, 2.0 / 3.0 } };
    const across = vec.normalized(vec.cross(line.d, .{ 0, 0, 1 })).?;
    const up = vec.cross(line.d, across);
    for (0..400) |i| {
        const k: f64 = @floatFromInt(i);
        const round = vec.add(vec.scale(across, @cos(k * 0.37)), vec.scale(up, @sin(k * 0.37)));
        const p = vec.addScaled(line.eval(0.5 + k * 0.01), round, tol.xsect * (1 + k * 1e-4));
        const v = try body.addVertex(.{ .point = try body.geometry.addPoint(testing.allocator, p) });
        try cover.coverLine(&body, v, line, .of(.vertex, @backingInt(v)), "the test's vertex", &diag);
        // As `vertex_off_curve` measures and sums it, for an edge with no gap
        try testing.expect(vec.distance(line.eval(line.project(p)), p) <= tol.xsect + 0 + body.vertex(v).gap);
    }
}

test "simplify: a run joined into one edge gives the run's ends the joined edge's gap" {
    // The audit of 2026-11-22: `joinRun` gave the joined edge the largest of its pieces'
    // gaps, and the run's ends kept their own. Along a line whose height over a face grows
    // past the intersection tolerance, the builder's cover gives the far piece and its ends
    // a gap and the near piece none; joined, the edge's gap passed its near end's, and the
    // checker refused the boolean's own result (`gap_order`). A box's bottom edge split at
    // its middle, as the cover leaves such a line: the far half and both its ends covered,
    // the near half and its start not
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var body = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
    defer body.deinit();
    const near: Vec3 = .{ 0, 0, 0 };
    const far: Vec3 = .{ 1, 0, 0 };
    const e = edgeBetween(&body, near, far);
    const line = body.geometry.curve(body.edge(e).curve).line;
    const t = (body.edge(e).t0 + body.edge(e).t1) / 2;
    const middle = try body.geometry.addPoint(testing.allocator, line.eval(t));
    const split = try euler.mevSplitEdge(&body, body.edge(e).coedge, t, middle);
    const far_piece = if (body.edge(split.edge).end == vertexAt(&body, far) or body.edge(split.edge).start == vertexAt(&body, far)) split.edge else e;
    body.edge(far_piece).gap = COVERED_GAP;
    body.vertex(split.vertex).gap = COVERED_GAP;
    body.vertex(vertexAt(&body, far)).gap = COVERED_GAP;
    try expectValidAt(&body, .global);
    try simplify.run(&body, &diag, null);
    try expectValidAt(&body, .global);
    try testing.expectEqual(@as(usize, 8), body.counts().vertices);
    try testing.expect(body.vertex(vertexAt(&body, near)).gap >= COVERED_GAP);
}

test "simplify: a short edge collapsed gives the vertex kept the gaps of the edges moved to it" {
    // The audit of 2026-11-22: `kevMerge` moves the edges of the vertex gone to the vertex
    // kept and leaves their gaps; the collapse grew the kept vertex's gap only to its
    // offsets from their lines (`coverLine`), and an edge moved over with a gap larger
    // than the kept vertex's left the result refused (`gap_order`). A box's corner split
    // off by an edge `SHORT_PIECE` long, the edge up moved to the new vertex (the collapse
    // keeps the corner, the short edge's start), the cover's gap on the edge moved, on the
    // edges staying, or on both
    const Covered = enum { moved, staying, both };
    for ([_]Covered{ .moved, .staying, .both }) |covered| {
        errdefer std.debug.print("the gap on the edges {s}\n", .{@tagName(covered)});
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var body = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
        defer body.deinit();
        const origin: Vec3 = .{ 0, 0, 0 };
        const corner = vertexAt(&body, origin);
        if (covered != .moved) {
            for ([_]Vec3{ .{ 1, 0, 0 }, .{ 0, 1, 0 } }) |q| {
                body.edge(edgeBetween(&body, origin, q)).gap = COVERED_GAP;
                body.vertex(vertexAt(&body, q)).gap = COVERED_GAP;
            }
            body.vertex(corner).gap = COVERED_GAP;
        }
        var up: types.CoedgeIndex = .none;
        var around = traverse.Umbrella.init(&body, corner);
        while (try around.next()) |c| {
            if (body.point(body.coedgeEnd(c))[2] == 1) up = c;
        }
        var from_up = traverse.Umbrella.initFrom(&body, up);
        _ = try from_up.next();
        const next_around = (try from_up.next()).?;
        const q = vec.scale(vec.normalized(.{ 1, 1, 0 }).?, SHORT_PIECE);
        const point = try body.geometry.addPoint(testing.allocator, q);
        const short = try body.geometry.addLine(testing.allocator, curves.Line.through(origin, q).?);
        const made = try euler.mevSplitVertex(&body, up, next_around, point, .{ .curve = short, .t0 = 0, .t1 = SHORT_PIECE });
        if (covered != .staying) {
            body.edge(body.coedge(up).edge).gap = COVERED_GAP;
            body.vertex(made.vertex).gap = COVERED_GAP;
            body.vertex(vertexAt(&body, .{ 0, 0, 1 })).gap = COVERED_GAP;
        }
        var before = try check.run(testing.allocator, &body, .geometric);
        defer before.deinit(testing.allocator);
        try testing.expectEqual(diagnostics.Code.edge_too_short, before.first().?.code);
        try simplify.run(&body, &diag, null);
        try expectValidAt(&body, .global);
        try testing.expectEqual(@as(usize, 8), body.counts().vertices);
        // The corner kept (the end nearer the line moved to it, which runs through it),
        // with the gap of the edge moved to it
        try testing.expect(body.vertex(vertexAt(&body, origin)).gap >= COVERED_GAP);
    }
}

/// Edge `e` run the other way: its ends swapped, its line through them the other way, its
/// coedges' senses turned, so each still leaves the vertex it left, and the edge's own
/// coedge the one leaving its new start.
fn reverseEdge(body: *Body, e: types.EdgeIndex) !void {
    const edge = body.edge(e);
    const from = body.point(edge.end);
    const to = body.point(edge.start);
    const line = curves.Line.through(from, to).?;
    const curve = try body.geometry.addLine(testing.allocator, line);
    std.mem.swap(types.VertexIndex, &edge.start, &edge.end);
    edge.curve = curve;
    edge.t0 = line.project(from);
    edge.t1 = line.project(to);
    for (traverse.coedgesOfEdge(body, e)) |c| {
        if (c != .none) body.coedge(c).same_sense = !body.coedge(c).same_sense;
    }
    // The edge's own coedge its partner: the one leaving its new start, as a builder
    // making the edge from that end would record it
    edge.coedge = body.coedge(edge.coedge).partner;
}

test "simplify: a short edge collapses into the same end whichever way it runs" {
    // The audit of 2026-11-22: a short edge collapsed into its start, and which end is its
    // start goes by its source edge's direction (or a section line's sign), which follows
    // the operands' order and placement. The gap the kept vertex needs to hold the lines
    // moved to it, and with it made against refused (`gap_too_large`), goes by the end
    // kept. A box's corner split off by an edge to a vertex 1.96e-5 from it, the edge up
    // moved to that vertex on a line whose foot is off the corner by 3.96e-5: kept, the
    // corner needs a gap past the zone to hold that line, the new vertex none for the
    // corner's two edges. The short edge run each way, the same result either way
    var results: [2]struct { refused: bool, vertices: usize, kept: ?Vec3 } = undefined;
    for ([_]bool{ false, true }) |reversed| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var body = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
        defer body.deinit();
        const origin: Vec3 = .{ 0, 0, 0 };
        const top: Vec3 = .{ 0, 0, 1 };
        const corner = vertexAt(&body, origin);
        var up: types.CoedgeIndex = .none;
        var around = traverse.Umbrella.init(&body, corner);
        while (try around.next()) |c| {
            if (body.point(body.coedgeEnd(c))[2] == 1) up = c;
        }
        var from_up = traverse.Umbrella.initFrom(&body, up);
        _ = try from_up.next();
        const next_around = (try from_up.next()).?;
        const point = try body.geometry.addPoint(testing.allocator, SHORT_FAR);
        const short = try body.geometry.addLine(testing.allocator, curves.Line.through(origin, SHORT_FAR).?);
        const made = try euler.mevSplitVertex(&body, up, next_around, point, .{ .curve = short, .t0 = 0, .t1 = vec.length(SHORT_FAR) });
        // The edge up on the line from its foot to the top corner, with the gap that holds
        // it to the box's sides, and its ends' gaps the same
        const up_edge = body.coedge(up).edge;
        const from_far = body.edge(up_edge).start == made.vertex;
        const line = if (from_far) curves.Line.through(SHORT_FOOT, top).? else curves.Line.through(top, SHORT_FOOT).?;
        body.edge(up_edge).curve = try body.geometry.addLine(testing.allocator, line);
        body.edge(up_edge).t0 = line.project(if (from_far) SHORT_FAR else top);
        body.edge(up_edge).t1 = line.project(if (from_far) top else SHORT_FAR);
        body.edge(up_edge).gap = SHORT_LINE_GAP;
        body.vertex(made.vertex).gap = SHORT_LINE_GAP;
        body.vertex(vertexAt(&body, top)).gap = SHORT_LINE_GAP;
        if (reversed) try reverseEdge(&body, made.edge);
        var before = try check.run(testing.allocator, &body, .geometric);
        defer before.deinit(testing.allocator);
        try testing.expectEqual(diagnostics.Code.edge_too_short, before.first().?.code);
        const i: usize = @intFromBool(reversed);
        simplify.run(&body, &diag, null) catch |err| {
            try testing.expectEqual(error.Degenerate, err);
            results[i] = .{ .refused = true, .vertices = 0, .kept = null };
            continue;
        };
        try expectValidAt(&body, .global);
        const kept: ?Vec3 = for (body.vertices.items, 0..) |v, k| {
            const p = body.point(types.VertexIndex.of(k));
            if (!v.tombstone and p[2] == 0 and vec.length(p) < 1e-3) break p;
        } else null;
        results[i] = .{ .refused = false, .vertices = body.counts().vertices, .kept = kept };
    }
    errdefer std.debug.print("start kept: {any}\nend kept: {any}\n", .{ results[0], results[1] });
    try testing.expectEqual(results[0].refused, results[1].refused);
    try testing.expectEqual(results[0].vertices, results[1].vertices);
    try testing.expectEqual(results[0].kept, results[1].kept);
}

test "simplify: a short edge whose ends lie as far from the lines moved to them collapses into their middle, whichever way it runs, mirrored in each axis plane and moved far" {
    // Audit A's site 33 (the sweep of ties, 2026-11-30): the two ends as far to rounding
    // kept the short edge's start, which goes by the way the edge runs, and a mirror or the
    // operands' order turns it: kept 0 from the corner one way and 1.96e-5 the other. Now
    // their middle, which holds every line moved to it (Leo, 2026-12-02); either side of
    // the tie the nearer end, as before. The case run each way, mirrored in each axis plane
    // and turned and moved 3e5 out, the vertex kept the same moved back
    const moves = [_]Affine{
        Affine.translate(.{ 0, 0, 0 }),
        Affine.mirror(vec.X3),
        Affine.mirror(vec.Y3),
        Affine.mirror(vec.Z3),
        Affine.translate(TIE_SHIFT).compose(&Affine.rotate(vec.normalized(TIE_TURN_AXIS).?, std.math.pi / 4.0)),
    };
    for (TIED_UP_XS, [_]Vec3{ TIED_MIDDLE, .{ 0, 0, 0 }, SHORT_FAR }) |up_x, want| for ([_]bool{ false, true }) |reversed| for (moves, 0..) |move, m| {
        errdefer std.debug.print("the edge up at x = {e}, the short edge reversed {}, move {d}\n", .{ up_x, reversed, m });
        var body = try tiedShortBox(up_x, reversed, &move);
        defer body.deinit();
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const back = move.inverse().?;
        // What the two ends were computed at: the vertex kept has its own, the middle the larger
        const by_far = vec.length(want) != 0;
        for (body.vertices.items) |*v| {
            const p = back.point(body.geometry.point(v.point));
            if (vec.length(p) < 1e-3) v.computed_at = if (vec.distance(p, SHORT_FAR) < TIED_SAME_POINT) TIED_FAR_AT else TIED_FAR_AT / 2;
        }
        try simplify.run(&body, &diag, null);
        try expectValidAt(&body, .global);
        try testing.expectEqual(@as(usize, 8), body.counts().vertices);
        const kept: Vec3 = for (body.vertices.items, 0..) |v, k| {
            const p = back.point(body.point(types.VertexIndex.of(k)));
            if (v.tombstone or vec.length(p) >= 1e-3) continue;
            try testing.expectEqual(if (by_far) TIED_FAR_AT else TIED_FAR_AT / 2, v.computed_at);
            break p;
        } else unreachable;
        errdefer std.debug.print("kept {any}, wanted {any}\n", .{ kept, want });
        try testing.expect(vec.distance(kept, want) <= TIED_SAME_POINT);
    };
}

/// The unit box whose corner at the origin a short edge to `SHORT_FAR` splits off, the
/// edge up moved to it on the upright line through (`up_x`, 0, 0) (`TIED_UP_XS`), the
/// short edge run from the corner, or the other way (`reversed`); all of it under `move`
/// (the box moved, then split where the move takes the points: a body with a short edge
/// is refused a map, which checks what it makes).
fn tiedShortBox(up_x: f64, reversed: bool, move: *const Affine) !Body {
    const transform = @import("../construct/transform.zig");
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var drawn = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
    defer drawn.deinit();
    var body = try transform.transform(testing.allocator, &drawn, move, .{}, &diag);
    errdefer body.deinit();
    const origin = move.point(.{ 0, 0, 0 });
    const top = move.point(.{ 0, 0, 1 });
    const far = move.point(SHORT_FAR);
    const corner = vertexAt(&body, origin);
    var up: types.CoedgeIndex = .none;
    var around = traverse.Umbrella.init(&body, corner);
    while (try around.next()) |c| {
        if (vec.distance(body.point(body.coedgeEnd(c)), top) == 0) up = c;
    }
    var from_up = traverse.Umbrella.initFrom(&body, up);
    _ = try from_up.next();
    const next_around = (try from_up.next()).?;
    const point = try body.geometry.addPoint(testing.allocator, far);
    const short = try body.geometry.addLine(testing.allocator, curves.Line.through(origin, far).?);
    const made = try euler.mevSplitVertex(&body, up, next_around, point, .{ .curve = short, .t0 = 0, .t1 = vec.distance(origin, far) });
    const up_edge = body.coedge(up).edge;
    const from_far = body.edge(up_edge).start == made.vertex;
    const foot = move.point(.{ up_x, 0, 0 });
    const head = move.point(.{ up_x, 0, 1 });
    const line = if (from_far) curves.Line.through(foot, head).? else curves.Line.through(head, foot).?;
    body.edge(up_edge).curve = try body.geometry.addLine(testing.allocator, line);
    body.edge(up_edge).t0 = line.project(if (from_far) far else top);
    body.edge(up_edge).t1 = line.project(if (from_far) top else far);
    if (reversed) try reverseEdge(&body, made.edge);
    var before = try check.run(testing.allocator, &body, .geometric);
    defer before.deinit(testing.allocator);
    try testing.expectEqual(diagnostics.Code.edge_too_short, before.first().?.code);
    return body;
}

test "simplify: a chain's runs are the fewest its lines hold, wherever the chain is placed" {
    // The solids fuzzer's find (2026-11-22, cm): a chain of four vertices along a line
    // and off it by 5.135159e-6 and 5.135130e-6 from its chord, 2.9e-11 apart; split at the
    // farther (Douglas–Peucker), in place the last three joined, moved whole 3e5 out the
    // two tied to the rounding there and none joined: 155 vertices against 156
    try expectTiedChain(TIE_LIFT, 2.9e-11, false, false);
}

test "simplify: a chain's runs keep their count for a tie, a near tie and a clear lead, mirrored and walked either way" {
    for (TIE_LIFTS) |lift| for (TIE_FARTHER) |farther| for ([_]bool{ false, true }) |mirrored| for ([_]bool{ false, true }) |top_first| {
        try expectTiedChain(lift, farther, mirrored, top_first);
    };
}

test "simplify: a chain joined as few either way keeps the vertex whose way lies nearer, mirrored and walked either way" {
    // The replay of dj under the sweep of ties (2026-11-30): of runs as few, the last run
    // the longest took the chain's own order, which the operands' order and a mirror's
    // reversed loops change: a union kept a vertex 0.11 along a hull's edge one way round
    // and another the other way and mirrored. Now the way whose lines lie nearest the
    // points they hold; two as near to rounding are refused alike
    const transform = @import("../construct/transform.zig");
    const moves = [_]Affine{
        Affine.translate(.{ 0, 0, 0 }),
        Affine.translate(TIE_NEAR_SHIFT).compose(&Affine.rotate(vec.X3, 0.3)),
    };
    for (TWO_WAY_SPLITS) |h| {
        const splits = [2]Vec3{ .{ TWO_WAY_XS[0], 0, 1 + h[0] }, .{ TWO_WAY_XS[1], h[1], 1 } };
        // The split kept, as drawn unmirrored and in place; null when refused
        var want: ?Vec3 = undefined;
        var first = true;
        for ([_]bool{ false, true }) |mirrored| for ([_]bool{ false, true }) |top_first| for (moves, 0..) |move, m| {
            errdefer std.debug.print("splits lifted {any}, mirrored {}, top first {}, move {d}\n", .{ h, mirrored, top_first, m });
            var drawn = try chainCube(splits, mirrored, top_first);
            defer drawn.deinit();
            var diag = Diagnostics.init(testing.allocator);
            defer diag.deinit();
            var body = try transform.transform(testing.allocator, &drawn, &move, .{}, &diag);
            defer body.deinit();
            const got: ?Vec3 = if (simplify.run(&body, &diag, null)) kept: {
                try expectValidAt(&body, .global);
                try testing.expectEqual(@as(usize, 13), body.counts().edges);
                try testing.expectEqual(@as(usize, 9), body.counts().vertices);
                const back = move.inverse().?;
                for (body.vertices.items, 0..) |v, i| {
                    if (v.tombstone) continue;
                    var p = back.point(body.point(types.VertexIndex.of(i)));
                    if (mirrored) p[0] = -p[0];
                    if (p[0] > 0.1 and p[0] < 0.9) break :kept p;
                }
                unreachable;
            } else |err| refused: {
                try testing.expectEqual(error.Degenerate, err);
                try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
                break :refused null;
            };
            if (first) {
                want = got;
                first = false;
                continue;
            }
            try testing.expectEqual(want == null, got == null);
            if (got) |p| try testing.expect(vec.distance(p, want.?) < 1e-9);
        };
        // The way nearer kept: the first split where the last piece's line lies nearer it
        const nearer_first = h[0] > h[1];
        if (h[0] == h[1]) try testing.expect(want == null) else try testing.expect(vec.distance(want.?, splits[if (nearer_first) 0 else 1]) < 1e-9);
    }
}

test "simplify: a short edge whose ends lie a hair from as far from the lines moved to them collapses into their middle wherever it lies, whichever way it runs and mirrored" {
    // The audit of 2026-12-06, C3: the tie of `settle` (then `cheaperEnd`) was judged at the rounding of
    // the edge's own coordinates, so reaches 1e-12 apart were told apart in place, the
    // new vertex kept, and tied 3e5 out, the middle kept, 1e-5 away. To the largest band,
    // a tie wherever the box lies: the middle
    const moves = [_]Affine{
        Affine.translate(.{ 0, 0, 0 }),
        Affine.mirror(vec.X3),
        Affine.mirror(vec.Y3),
        Affine.mirror(vec.Z3),
        Affine.translate(TIE_SHIFT).compose(&Affine.rotate(vec.normalized(TIE_TURN_AXIS).?, std.math.pi / 4.0)),
        Affine.translate(TIE_SHIFT).compose(&Affine.mirror(vec.X3)),
    };
    for (TIED_HAIRS) |hair| for ([_]bool{ false, true }) |reversed| for (moves, 0..) |move, m| {
        errdefer std.debug.print("the edge up at x = 1.9e-5 + {e}, the short edge reversed {}, move {d}\n", .{ hair, reversed, m });
        var body = try tiedShortBox(1.9e-5 + hair, reversed, &move);
        defer body.deinit();
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        try simplify.run(&body, &diag, null);
        try expectValidAt(&body, .global);
        try testing.expectEqual(@as(usize, 8), body.counts().vertices);
        const back = move.inverse().?;
        const kept: Vec3 = for (body.vertices.items, 0..) |v, k| {
            const p = back.point(body.point(types.VertexIndex.of(k)));
            if (!v.tombstone and vec.length(p) < 1e-3) break p;
        } else unreachable;
        errdefer std.debug.print("kept {any}, wanted {any}\n", .{ kept, TIED_MIDDLE });
        try testing.expect(vec.distance(kept, TIED_MIDDLE) <= TIED_SAME_POINT);
    };
}

/// The unit box with its corner at the origin split by an edge along (1, 1, 0), `length`
/// long, its far end on the box's bottom 1.41e-5 off the two side planes, the edge up moved
/// onto the new vertex and covered; all of it under `move` (the box moved, then split where
/// the move takes the points: a body with an edge that rounds to the minimum is refused a
/// map, which checks what it makes).
fn shortCornerBox(length: f64, move: *const Affine) !Body {
    const transform = @import("../construct/transform.zig");
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var drawn = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
    defer drawn.deinit();
    var body = try transform.transform(testing.allocator, &drawn, move, .{}, &diag);
    errdefer body.deinit();
    const origin = move.point(.{ 0, 0, 0 });
    const top = move.point(.{ 0, 0, 1 });
    const s = length / @sqrt(2.0);
    const p = move.point(.{ s, s, 0 });
    const corner = vertexAt(&body, origin);
    var up: types.CoedgeIndex = .none;
    var around = traverse.Umbrella.init(&body, corner);
    while (try around.next()) |c| {
        if (vec.distance(body.point(body.coedgeEnd(c)), top) == 0) up = c;
    }
    var from_up = traverse.Umbrella.initFrom(&body, up);
    _ = try from_up.next();
    const next_around = (try from_up.next()).?;
    const point = try body.geometry.addPoint(testing.allocator, p);
    const line = try body.geometry.addLine(testing.allocator, curves.Line.through(origin, p).?);
    _ = try euler.mevSplitVertex(&body, up, next_around, point, .{ .curve = line, .t0 = 0, .t1 = vec.distance(origin, p) });
    // The edge up, moved onto the new vertex: its line on the new vertex too, the vertex
    // given the gap that holds the old line
    const up_edge = &body.edges.items[@backingInt(body.coedge(up).edge)];
    const up_line = body.geometry.curve(up_edge.curve).line;
    const new_vertex = body.coedgeStart(up);
    if (up_edge.start == new_vertex) up_edge.t0 = up_line.project(p) else up_edge.t1 = up_line.project(p);
    try cover.coverLine(&body, new_vertex, up_line, .of(.vertex, @backingInt(new_vertex)), "the test's", &diag);
    try cover.coverEdge(&body, body.coedge(up).edge, .accepted, &diag);
    cover.tests.recordOff(&body);
    return body;
}

test "simplify: an edge a hair past the minimum feature size is kept or collapsed alike wherever the box lies, turned and mirrored" {
    // The audit of 2026-12-06, F1: the margin past the minimum (2 zones) was D27's band
    // at the edge's own coordinates, a choice that refuses nothing: an edge 1e-9 past it
    // was kept at the origin (band 3e-21) and collapsed 3e5 out (band 4.3e-9), a vertex
    // fewer. To the largest band, alike wherever the box lies: collapsed within it, kept
    // past it
    const moves = [_]Affine{
        Affine.translate(.{ 0, 0, 0 }),
        Affine.translate(.{ 3e5, 0, 0 }),
        Affine.mirror(vec.X3),
        Affine.mirror(vec.Y3),
        Affine.mirror(vec.Z3),
        Affine.translate(TIE_SHIFT).compose(&Affine.rotate(vec.normalized(TIE_TURN_AXIS).?, std.math.pi / 4.0)),
        Affine.translate(TIE_SHIFT).compose(&Affine.mirror(vec.X3)),
    };
    for (PAST_SHORTEST) |past| for (moves, 0..) |move, m| {
        errdefer std.debug.print("the edge {e} past the minimum, move {d}\n", .{ past, m });
        var body = try shortCornerBox(2 * tol.zone + past, &move);
        defer body.deinit();
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        try simplify.run(&body, &diag, null);
        try expectValidAt(&body, .global);
        const within = past <= canonical.largestBand(tol);
        try testing.expectEqual(@as(usize, if (within) 8 else 9), body.counts().vertices);
    };
}

test "simplify: an edge the minimum feature size and the margin past it long to rounding is refused at_tolerance wherever the box lies, turned and mirrored; either side collapsed or kept alike (the audit of tolerance semantics)" {
    // The margin's own limit was a plain comparison: two boxes stacked 2·zone + the largest
    // band apart sideways, their union's two slivers each with a short edge at each end,
    // kept 16 vertices 3e5 out, 15 in place and 14 turned 0.3 about z, the edges of one
    // length to rounding taken short one by one. At the limit to rounding refused (D27);
    // either side, past the far band, decided alike
    const moves = [_]Affine{
        Affine.translate(.{ 0, 0, 0 }),
        Affine.translate(.{ 3e5, 0, 0 }),
        Affine.mirror(vec.X3),
        Affine.mirror(vec.Y3),
        Affine.mirror(vec.Z3),
        Affine.translate(TIE_SHIFT).compose(&Affine.rotate(vec.normalized(TIE_TURN_AXIS).?, std.math.pi / 4.0)),
        Affine.translate(TIE_SHIFT).compose(&Affine.mirror(vec.X3)),
    };
    for (MARGIN_NUDGES) |nudge| for (moves, 0..) |move, m| {
        errdefer std.debug.print("the edge {e} past the margin, move {d}\n", .{ nudge, m });
        var body = try shortCornerBox(check.shortest(tol) + canonical.largestBand(tol) + nudge, &move);
        defer body.deinit();
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        if (nudge == 0) {
            try testing.expectError(error.Degenerate, simplify.run(&body, &diag, null));
            try testing.expectEqual(.at_tolerance, diag.first().?.code);
            continue;
        }
        try simplify.run(&body, &diag, null);
        try expectValidAt(&body, .global);
        try testing.expectEqual(@as(usize, if (nudge < 0) 8 else 9), body.counts().vertices);
    };
}

/// The test of a closed chain (audit W, W4's family in 3D): an inset face of another
/// attribute on a cube's top, every vertex of its loop inside a chain. Its left side runs
/// down from y = `INSET_TOP` to `-INSET_TOP` in six pieces, its points off x =
/// `-INSET_TOP` by these many zones (audit W's W1 side: their least point in x is a vertex
/// a run may pass); its other three sides are straight.
const INSET_OFF = [_]f64{ 0, 0.3, -0.9, -0.3, -0.9, 0 };
const INSET_TOP: f64 = 0.3;
/// The test of a run whose ends turn from its middle piece either way: an inset with a side of
/// three pieces this long, and the turns, in the angular tolerance, with the edges the inset keeps.
const BOWED_PIECE: f64 = 1e-3;
const BOWED_TURNS = [_]struct { turn: f64, edges: usize }{ .{ .turn = 0.6, .edges = 4 }, .{ .turn = 0.99, .edges = 4 }, .{ .turn = 1.01, .edges = 6 } };

/// The inset's loop counter-clockwise about +z, from its point `start`, turned a quarter
/// `quarter` times about the z axis (exactly), mirrored in x when `mirrored`.
fn insetLoop(start: usize, quarter: usize, mirrored: bool) [INSET_OFF.len + 3]Vec3 {
    var base: [INSET_OFF.len + 3]Vec3 = undefined;
    base[0] = .{ -INSET_TOP, -INSET_TOP, 1 };
    base[1] = .{ INSET_TOP, -INSET_TOP, 1 };
    base[2] = .{ INSET_TOP, INSET_TOP, 1 };
    // Down the left side, from its top
    for (INSET_OFF, 0..) |off, k| {
        const y = INSET_TOP - 2 * INSET_TOP * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(INSET_OFF.len));
        base[3 + k] = .{ -INSET_TOP + off * tol.xsect, y, 1 };
    }
    var out: [INSET_OFF.len + 3]Vec3 = undefined;
    for (&out, 0..) |*p, i| {
        // Mirrored, the loop runs the other way to stay counter-clockwise
        const k = if (mirrored) (start + base.len - i) % base.len else (start + i) % base.len;
        var q = base[k];
        if (mirrored) q[0] = -q[0];
        for (0..quarter) |_| {
            const was = q;
            q = .{ -was[1], was[0], was[2] };
        }
        p.* = q;
    }
    return out;
}

/// The cube from (-0.5, -0.5, 0) to (0.5, 0.5, 1) with the inset `inner` on its top, of
/// attribute 1; every edge on a line of its own.
fn insetCube(inner: []const Vec3) !Body {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.Builder.init(testing.allocator, tol, .solid, &diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const corners = [_]Vec3{
        .{ -0.5, -0.5, 0 }, .{ 0.5, -0.5, 0 }, .{ 0.5, 0.5, 0 }, .{ -0.5, 0.5, 0 },
        .{ -0.5, -0.5, 1 }, .{ 0.5, -0.5, 1 }, .{ 0.5, 0.5, 1 }, .{ -0.5, 0.5, 1 },
    };
    var v: [8 + INSET_OFF.len + 3]types.VertexIndex = undefined;
    for (corners, 0..) |p, i| v[i] = try b.vertex(p);
    for (inner, 0..) |p, i| v[8 + i] = try b.vertex(p);
    var own: std.AutoHashMapUnmanaged([2]u32, geometry.CurveRef) = .empty;
    defer own.deinit(testing.allocator);
    // The five faces about the top, counter-clockwise about their outward normals
    const cycles = [_][4]u8{ .{ 0, 3, 2, 1 }, .{ 0, 1, 5, 4 }, .{ 1, 2, 6, 5 }, .{ 2, 3, 7, 6 }, .{ 3, 0, 4, 7 } };
    const normals = [_]Vec3{ vec.neg(vec.Z3), vec.neg(vec.Y3), vec.X3, vec.Y3, vec.neg(vec.X3) };
    var side_edges: [5][4]sew.EdgeSpec = undefined;
    var top_outer: [4]sew.EdgeSpec = undefined;
    var top_hole: [INSET_OFF.len + 3]sew.EdgeSpec = undefined;
    var inset_edges: [INSET_OFF.len + 3]sew.EdgeSpec = undefined;
    var side_loops: [5][1]sew.LoopSpec = undefined;
    var faces: [7]sew.FaceSpec = undefined;
    for (cycles, normals, 0..) |cycle, n, f| {
        for (cycle, 0..) |c, k| side_edges[f][k] = try ownLine(&b, &own, v[c], v[cycle[(k + 1) % 4]]);
        side_loops[f] = .{.{ .edges = &side_edges[f] }};
        faces[f] = try planeFace(&b, corners[cycle[0]], corners[cycle[1]], n, &side_loops[f]);
    }
    const m = inner.len;
    for ([4]u8{ 4, 5, 6, 7 }, 0..) |c, k| top_outer[k] = try ownLine(&b, &own, v[c], v[4 + (k + 1) % 4]);
    for (0..m) |k| {
        inset_edges[k] = try ownLine(&b, &own, v[8 + k], v[8 + (k + 1) % m]);
        top_hole[k] = try ownLine(&b, &own, v[8 + (m - k) % m], v[8 + (2 * m - k - 1) % m]);
    }
    const top_loops = [_]sew.LoopSpec{ .{ .edges = &top_outer }, .{ .edges = top_hole[0..m] } };
    const inset_loops = [_]sew.LoopSpec{.{ .edges = inset_edges[0..m] }};
    faces[5] = try planeFace(&b, corners[4], corners[5], vec.Z3, &top_loops);
    faces[6] = try planeFace(&b, corners[4], corners[5], vec.Z3, &inset_loops);
    faces[6].attribute = 1;
    return b.finish(&faces, .outer);
}

/// A face on the plane through `o` with x toward `x_to` and normal `n`, its loops `loops`,
/// its UV box their points'.
fn planeFace(b: *primitives.Builder, o: Vec3, x_to: Vec3, n: Vec3, loops: []const sew.LoopSpec) !sew.FaceSpec {
    var holds: std.ArrayList(Vec3) = .empty;
    defer holds.deinit(testing.allocator);
    for (loops) |l| for (l.edges) |e| try holds.append(testing.allocator, b.body.point(e.start));
    const plane = try b.facingPlane(geometry.Frame.init(o, vec.normalized(vec.sub(x_to, o)).?, n), holds.items);
    const frame = b.body.geometry.planes.items[plane.surface.index].frame;
    var uv = geometry.Box2.empty;
    for (holds.items) |p| {
        const l = frame.toLocal(p);
        uv.grow(.{ l[0], l[1] });
    }
    return .{ .surface = plane.surface, .same_sense = plane.same_sense, .loops = loops, .uv_box = uv, .off = plane.off };
}

test "simplify: a closed chain's runs are decided over every start, not from its least vertex: the same count started anywhere, turned a quarter and mirrored (audit W, W4)" {
    // The inset's loop is a closed chain (every vertex has its two edges): walked from its
    // least vertex in coordinates, the start was a vertex of the wavy side a run passes
    // in one frame and a corner in another, and the count followed (audit W's W1 side)
    var want: ?usize = null;
    for (0..INSET_OFF.len + 3) |start| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("start {d}, quarter {d}, mirrored {}\n", .{ start, quarter, mirrored });
        const inner = insetLoop(start, quarter, mirrored);
        var body = try insetCube(&inner);
        defer body.deinit();
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        try simplify.run(&body, &diag, null);
        try expectValidAt(&body, .global);
        const edges = body.counts().edges;
        if (want) |w| try testing.expectEqual(w, edges) else want = edges;
    };
    // The cube's 12 edges and the inset's four: its left side one edge, every point
    // within the tolerance of the line between its ends
    try testing.expectEqual(@as(usize, 12 + 4), want.?);
}

test "simplify: a run is held on its middle piece's line while its ends turn from it by less than the angular tolerance, twice that from each other" {
    // No line holds two edges more than twice the tolerance apart (`simplify.bends`); nearer, the
    // middle piece's holds all three
    for (BOWED_TURNS) |case| {
        errdefer std.debug.print("turned {d}\n", .{case.turn});
        const angle = case.turn * std.math.acos(1.0 - tol.angle);
        const in = BOWED_PIECE * @sin(angle);
        const up = BOWED_PIECE * (0.5 + @cos(angle));
        const wide = 4 * BOWED_PIECE;
        const inner = [_]Vec3{
            .{ wide, -up, 1 },           .{ wide, up, 1 }, .{ in, up, 1 }, .{ 0, BOWED_PIECE / 2, 1 },
            .{ 0, -BOWED_PIECE / 2, 1 }, .{ in, -up, 1 },
        };
        for (0..inner.len) |start| {
            var loop = inner;
            std.mem.rotate(Vec3, &loop, start);
            var body = try insetCube(&loop);
            defer body.deinit();
            var diag = Diagnostics.init(testing.allocator);
            defer diag.deinit();
            try simplify.run(&body, &diag, null);
            try expectValidAt(&body, .global);
            try testing.expectEqual(12 + case.edges, body.counts().edges);
        }
    }
}

/// The cube of `UNDECIDED_SPLITS` on `records`, simplified in every frame of `test_moves`,
/// mirrored in x, y and z, and walked either way round: refused `at_tolerance` in every one.
fn expectUndecidedRefused(records: [3]curves.Line) !void {
    const transform = @import("../construct/transform.zig");
    const test_moves = @import("../test_moves.zig");
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for ([_]bool{ false, true }) |top_first| {
        var drawn = try chainCubeOn(UNDECIDED_SPLITS, records, false, top_first);
        defer drawn.deinit();
        for (test_moves.MOVES) |move| for (test_moves.MIRRORS) |mirror| {
            errdefer std.debug.print("{s}, mirrored by {any}, top first {}\n", .{ move.name, mirror, top_first });
            const m = move.affine.compose(&mirror);
            var body = try transform.transform(testing.allocator, &drawn, &m, .{}, &diag);
            defer body.deinit();
            var log: simplify.Log = .{};
            defer log.deinit(testing.allocator);
            diag.clear();
            const made = if (simplify.run(&body, &diag, &log)) true else |err| if (err == error.OutOfMemory) return err else false;
            errdefer std.debug.print("made {}, {any}, {d} edges\n", .{ made, diag.first(), body.counts().edges });
            try testing.expect(!made);
            try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
        };
    }
}

test "simplify: a record of the run's line from another origin, holding it only at the tolerance, refuses the run, never skipped as one line with the record that holds (find kf's review, scenario A)" {
    // The run's line given as two records: the first piece's and the last's from the near
    // corner, the middle piece's from the middle, known along 1e-10 alone, so it holds the
    // run only at the tolerance. Holding, it would be a second record as near and the run a
    // tie, the line through its ends; skipped as one line with the first (`sameLine`), the
    // run kept the first's record in a frame where the other was at the tolerance and took
    // the line through its ends where it held: the run's line hung on that rounding (D27)
    const line: curves.Line = .{ .o = .{ 0, 0, 1 }, .d = vec.X3 };
    const other: curves.Line = .{ .o = .{ 0.5, 0, 1 }, .d = vec.X3, .known = .{ 0, UNDECIDED_SPAN } };
    try expectUndecidedRefused(.{ line, other, line });
}

test "simplify: a record at the tolerance one line with one of two records tied and not with the other refuses the run whichever stands for the tie (find kf's review, scenario B)" {
    // The first and last pieces' records mirror images about the top's plane, as near the
    // faces: a tie, the line through the run's ends. The middle piece's record, the first
    // lifted, known along 1e-10 alone, holds only at the tolerance and is as near: one line
    // with the first to the largest band, not with the second, so skipping it as one line
    // with the tie's representative made the run where the first stood for the tie and
    // refused it where the second did, by the coordinates' last bits
    const up = vec.normalized(.{ 1, 0, -2 * UNDECIDED_TILT }).?;
    const down = vec.normalized(.{ 1, 0, 2 * UNDECIDED_TILT }).?;
    const first: curves.Line = .{ .o = .{ 0, 0, 1 + UNDECIDED_TILT }, .d = up };
    const last: curves.Line = .{ .o = .{ 0, 0, 1 - UNDECIDED_TILT }, .d = down };
    const lifted: curves.Line = .{ .o = .{ 0, 0, 1 + UNDECIDED_TILT + UNDECIDED_LIFT }, .d = up, .known = .{ 0, UNDECIDED_SPAN } };
    try expectUndecidedRefused(.{ first, lifted, last });
}

/// The cube of `TWO_CHAINS_SPLIT_X` (see there): its corners, then the top split (8) and
/// the upright split (9).
fn twoChainsCube() !Body {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.Builder.init(testing.allocator, tol, .solid, &diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const corners = [_]Vec3{
        .{ 0, 0, 0 },                                    .{ 1, 0, 0 },   .{ 1, 1, 0 }, .{ 0, 1, 0 },
        .{ 0, 0, 1 },                                    .{ 1, 0, 1 },   .{ 1, 1, 1 }, .{ 0, 1, 1 },
        .{ TWO_CHAINS_SPLIT_X, 0, 1 + TWO_CHAINS_LIFT }, .{ 1, 0, 0.5 },
    };
    var v: [10]types.VertexIndex = undefined;
    for (corners, 0..) |p, i| v[i] = try b.vertex(p);
    // Faces as corner cycles counter-clockwise about their outward normals
    const cycles = [_][]const u8{
        &.{ 0, 1, 9, 5, 8, 4 }, // front
        &.{ 4, 8, 5, 6, 7 }, // top
        &.{ 0, 3, 2, 1 }, // bottom
        &.{ 1, 2, 6, 5, 9 }, // right
        &.{ 2, 3, 7, 6 }, // back
        &.{ 3, 0, 4, 7 }, // left
    };
    const normals = [_]Vec3{ vec.neg(vec.Y3), vec.Z3, vec.neg(vec.Z3), vec.X3, vec.Y3, vec.neg(vec.X3) };
    // Each edge on a line of its own (`ownLine`), the upright chain's two pieces on one
    var own: std.AutoHashMapUnmanaged([2]u32, geometry.CurveRef) = .empty;
    defer own.deinit(testing.allocator);
    const upright = try b.body.geometry.addLine(b.body.allocator, curves.Line.through(corners[1], corners[5]).?);
    try own.put(testing.allocator, .{ 1, 9 }, upright);
    try own.put(testing.allocator, .{ 5, 9 }, upright);
    var edges: [6][6]sew.EdgeSpec = undefined;
    var loops: [6][1]sew.LoopSpec = undefined;
    var faces: [6]sew.FaceSpec = undefined;
    for (cycles, normals, 0..) |cycle, n, f| {
        for (cycle, 0..) |c, k| edges[f][k] = try ownLine(&b, &own, v[c], v[cycle[(k + 1) % cycle.len]]);
        loops[f] = .{.{ .edges = edges[f][0..cycle.len] }};
        const x = vec.normalized(vec.sub(corners[cycle[1]], corners[cycle[0]])).?;
        var holds: [6]Vec3 = undefined;
        for (cycle, 0..) |c, k| holds[k] = corners[c];
        const plane = try b.facingPlane(geometry.Frame.init(corners[cycle[0]], vec.normalized(vec.sub(x, vec.scale(n, vec.dot(x, n)))).?, n), holds[0..cycle.len]);
        const frame = b.body.geometry.planes.items[plane.surface.index].frame;
        var uv = geometry.Box2.empty;
        for (cycle) |c| {
            const l = frame.toLocal(corners[c]);
            uv.grow(.{ l[0], l[1] });
        }
        faces[f] = .{ .surface = plane.surface, .same_sense = plane.same_sense, .loops = &loops[f], .uv_box = uv, .off = plane.off };
    }
    var body = try b.finish(&faces, .outer);
    errdefer body.deinit();
    // The upright chain's far half and its ends covered, the shared corner not; the far
    // corner given the gap that holds it to the long piece's line
    body.edge(edgeBetween(&body, corners[1], corners[9])).gap = TWO_CHAINS_GAP;
    body.vertex(vertexAt(&body, corners[1])).gap = TWO_CHAINS_GAP;
    body.vertex(vertexAt(&body, corners[9])).gap = TWO_CHAINS_GAP;
    body.vertex(vertexAt(&body, corners[4])).gap = TWO_CHAINS_FAR_GAP;
    return body;
}

/// The least index of an edge of `body` between consecutive points of `chain`.
fn leastEdge(body: *const Body, chain: []const Vec3) u32 {
    var least: u32 = std.math.maxInt(u32);
    for (chain[0 .. chain.len - 1], chain[1..]) |p, q| least = @min(least, @backingInt(edgeBetween(body, p, q)));
    return least;
}

test "simplify: two chains ending at one vertex, one's join raising that vertex's gap, are each decided before either is joined, the same whichever is numbered first (find kt)" {
    // Find kt: two chains of a pass ended at one vertex, and joining one covered its edge
    // again (`cover.coverEdge`) and raised that vertex's gap. Decided and joined chain by
    // chain in the order of their least edges, the other chain, decided after the join,
    // read the vertex's reach the larger and took another line than it took decided before
    // it: the run's line hung on how the body numbered its edges. Every chain of a pass is
    // now decided before any is joined (`simplify.joinEdges`). Here the top chain's short
    // piece's line holds the shared corner only at the gap the upright chain's join gives
    // it, and is then the nearer the faces: the top edge took that line where the upright
    // chain came first, the long piece's where the top chain did. Now the long piece's,
    // as stored and renumbered by each seed, both orders among them
    var drawn = try twoChainsCube();
    defer drawn.deinit();
    try expectValidAt(&drawn, .global);
    const shared: Vec3 = .{ 1, 0, 1 };
    const far: Vec3 = .{ 0, 0, 1 };
    const split: Vec3 = .{ TWO_CHAINS_SPLIT_X, 0, 1 + TWO_CHAINS_LIFT };
    const upright = [_]Vec3{ .{ 1, 0, 0 }, .{ 1, 0, 0.5 }, shared };
    const top = [_]Vec3{ shared, split, far };
    const height = TWO_CHAINS_LIFT / (1 - TWO_CHAINS_SPLIT_X);
    var orders = [2]bool{ false, false };
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for ([_]?u64{null} ++ TWO_CHAINS_SEEDS) |seed| {
        errdefer std.debug.print("renumbered by seed {?d}\n", .{seed});
        var body = if (seed) |s| try test_renumber.renumbered(testing.allocator, &drawn, s) else try drawn.clone(testing.allocator);
        defer body.deinit();
        const upright_first = leastEdge(&body, &upright) < leastEdge(&body, &top);
        orders[@intFromBool(upright_first)] = true;
        errdefer std.debug.print("the upright chain first: {}\n", .{upright_first});
        try simplify.run(&body, &diag, null);
        try expectValidAt(&body, .global);
        try testing.expectEqual(@as(usize, 8), body.counts().vertices);
        const line = body.geometry.curve(body.edge(edgeBetween(&body, shared, far)).curve).line;
        errdefer std.debug.print("the top edge's line {e} off the shared corner and {e} off the far one\n", .{ canonical.lineOffset(line, shared), canonical.lineOffset(line, far) });
        try testing.expect(canonical.lineOffset(line, shared) <= TWO_CHAINS_SAME);
        try testing.expectApproxEqAbs(height, canonical.lineOffset(line, far), TWO_CHAINS_SAME);
    }
    try testing.expect(orders[0] and orders[1]);
}

test "simplify: pairs of faces that may be one are taken best in one plane first, of those as good to rounding the longest edge's, of those as long by where it is, whatever order they came in" {
    const Pair = simplify.Joining.Pair;
    // In the order wanted: the off, the length and the middle's place along x; the third and fourth
    // as good to rounding, as are the last three, two of them as long to rounding too
    const noise = 1e-15;
    const wanted = [_][3]f64{ .{ 0, 1, 9 }, .{ 1e-6, 1, 8 }, .{ 2e-6 + noise, 5, 7 }, .{ 2e-6, 3, 6 }, .{ 3e-6, 4, 5 }, .{ 3e-6 + noise, 2, 1 }, .{ 3e-6, 2 + noise, 2 } };
    var pairs: [wanted.len]Pair = undefined;
    var order: [wanted.len]usize = undefined;
    for (&order, 0..) |*o, i| o.* = i;
    var random = std.Random.DefaultPrng.init(1);
    for (0..50) |_| {
        random.random().shuffle(usize, &order);
        for (order, &pairs) |i, *pair| pair.* = .{ .faces = .{ .of(i), .of(i) }, .off = wanted[i][0], .short = -wanted[i][1], .middle = .{ wanted[i][2], 0, 0 } };
        Pair.sort(&pairs, tol);
        for (pairs, 0..) |pair, i| try testing.expectEqual(types.FaceIndex.of(i), pair.faces[0]);
    }
}
