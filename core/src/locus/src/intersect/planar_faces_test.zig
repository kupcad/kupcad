//! Where two planar faces meet (`planar_faces.meet`): the marks of the two faces' boundaries
//! within the zone of each other along the faces' line kept as one, with the vertices of
//! both (the audit of 2026-12-06/07, C7), whatever order a mirror or a move puts them in
//! along the line and either way round: two faces' corners, two corners of one face (a
//! slot in conflict), and two faces of one body (the overlap rules').

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const tolerance = @import("../tolerance.zig");
const types = @import("../topology/types.zig");
const traverse = @import("../topology/traverse.zig");
const Body = @import("../topology/body.zig").Body;
const Smooth = @import("../topology/smooth.zig").Smooth;
const Affine = @import("../math/mat.zig").Affine;
const transform = @import("../construct/transform.zig");
const canonical = @import("../geometry/canonical.zig");
const helpers = @import("../boolean/pipeline_test.zig");
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const geometry = @import("../geometry/types.zig");
const incidence = @import("../geometry/incidence.zig");
const overlay_mod = @import("../sketch/overlay.zig");
const overlap = @import("../query/overlap.zig");
const test_moves = @import("../test_moves.zig");
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const face_edges = @import("../query/face_edges.zig");
const in_face = @import("../query/in_face.zig");
const planar_faces = @import("planar_faces.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Vertices = planar_faces.Vertices;

const tol = tolerance.Tolerance.fromZone(1e-5);
/// The far reach of a face's edge past the origin, and how far past the tolerance of it another
/// face crosses its plane, in the edge's bands.
const LONG_EDGE: f64 = 1e5;
const GAP_SHARES = [_]f64{ -0.5, 0, 0.5 };
/// The teeth of the combs and gears whose boundaries are read in trees.
const TEETH = 12;
/// How far, in zones, a circle drawn in a plane it leans to may be from what it is seen as there.
const SEEN_WITHIN: f64 = 0.01;
/// How many places of each piece of it are looked at.
const SEEN_PLACES = 64;
/// Fronts of a sheet, `x` and tolerances up, the sheet over them, whose corners are the points two
/// faces share; the gaps of the corners, in tolerances; and the segments past the neighbours the two
/// lie on each other along, by the corners' places and whether at a limit to rounding.
const Segment = struct { ends: [2]usize, at_limit: bool = false };
const ACROSS_BACK: f64 = 1;
const ACROSS = [_]struct { front: []const Vec2, gap: f64 = 0, rules: []const Segment, cut: ?[]const Segment = null }{
    // A bend past the tolerance and within it, or within it and the ends' gaps
    .{ .front = &.{ .{ 0, 0 }, .{ 1, -1.3 }, .{ 2, 0 } }, .rules = &.{.{ .ends = .{ 0, 2 } }} },
    .{ .front = &.{ .{ 0, 0 }, .{ 1, -0.9 }, .{ 2, 0 } }, .rules = &.{} },
    .{ .front = &.{ .{ 0, 0 }, .{ 1, -1.3 }, .{ 2, 0 } }, .gap = 0.5, .rules = &.{} },
    // The segment over the second corner at the tolerance from it, the shorter one before it clear
    .{ .front = &.{ .{ 0, 0 }, .{ 1, -6 }, .{ 2, 0 }, .{ 3, -6 }, .{ 4, 2 } }, .rules = &.{ .{ .ends = .{ 0, 2 } }, .{ .ends = .{ 0, 4 }, .at_limit = true }, .{ .ends = .{ 2, 4 } } } },
    // Between the two corners in the valley the middle of all the corners' heights is under the
    // sheet, and the segment over the valley in it
    .{ .front = &.{ .{ 0, 30 }, .{ 1, 0 }, .{ 2, 0 }, .{ 3, 30 }, .{ 4, -40 }, .{ 5, 30 } }, .rules = &.{.{ .ends = .{ 0, 5 } }}, .cut = &.{ .{ .ends = .{ 0, 3 } }, .{ .ends = .{ 3, 5 } } } },
};

/// The first tetrahedron: its face `MEET_FIRST_FACE` in z = 0, its apex under it.
const MEET_FIRST_APEX: Vec3 = .{ 0, 0, -1 };
const MEET_FIRST_FACE = [3]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } };
/// How far along x the second face's corner lies from the first's: within the zone, so
/// the two corners' marks along the faces' line (the x axis) are one.
const MEET_CORNER_OFF: f64 = 4e-6;
/// The second tetrahedron: its face `MEET_SECOND_FACE` in y = z, two corners on the x axis
/// (the first `MEET_CORNER_OFF` from the first face's corner), its apex off that plane.
const MEET_SECOND_APEX: Vec3 = .{ 0.3, -0.5, 0.5 };
const MEET_SECOND_FACE = [3]Vec3{ .{ MEET_CORNER_OFF, 0, 0 }, .{ 0.6, 0, 0 }, .{ 0.3, 0.5, 0.5 } };
/// How near a moved corner must lie to a body's vertex to be it, relative past 1: past the
/// moves' rounding far out, under the short edge's length there.
const MEET_NEAR: f64 = 1e-12;
/// The test of two vertices of one face within the zone along the line: a tetrahedron built
/// at `SHORT_TOL` (fine enough to hold it) on the triangle `SHORT_FACE` in z = 0, its
/// first two corners on the x axis `SHORT_EDGE` apart, under the zone of `tol` its faces
/// are met at; its apex `SHORT_APEX`. The other face is `MEET_SECOND_FACE`'s plane's,
/// `SHORT_OTHER_FACE`, its corners on the x axis far from the short edge.
const SHORT_TOL = tolerance.Tolerance.fromZone(1e-7);
const SHORT_EDGE: f64 = 5e-6;
const SHORT_FACE = [3]Vec3{ .{ 0, 0, 0 }, .{ SHORT_EDGE, 0, 0 }, .{ 0, 1, 0 } };
const SHORT_APEX: Vec3 = .{ 0.1, 0.3, -1 };
const SHORT_TRIANGLES = [_][3]u32{ .{ 0, 1, 2 }, .{ 1, 0, 3 }, .{ 2, 1, 3 }, .{ 0, 2, 3 } };
/// Where its far moves take it: 1e3 out, as far as a model held to `SHORT_TOL` reaches (at
/// 3e5 the move refuses its tolerance as finer than the coordinates' rounding).
const SHORT_FAR: Vec3 = .{ 1e3, -1e3, 1e3 };
const SHORT_OTHER_APEX: Vec3 = .{ 0.3, -0.5, 0.5 };
const SHORT_OTHER_FACE = [3]Vec3{ .{ -0.5, 0, 0 }, .{ 0.6, 0, 0 }, .{ 0, 0.5, 0.5 } };
/// The square pyramid of the test of one body's faces (the overlap rules'): its base
/// corners and apex, the two side faces over `PYRAMID_BASE[0..2]` and `PYRAMID_BASE[2..4]`
/// sharing the apex alone.
const PYRAMID_BASE = [4]Vec3{ .{ -1, -1, 0 }, .{ 1, -1, 0 }, .{ 1, 1, 0 }, .{ -1, 1, 0 } };
const PYRAMID_APEX: Vec3 = .{ 0, 0, 1 };

/// The face of `body` whose vertices are `corners` (to `MEET_NEAR`, each moved by `move`).
fn faceWith(body: *const Body, corners: []const Vec3, move: *const Affine) !types.FaceIndex {
    for (0..body.faces.items.len) |f| {
        const face: types.FaceIndex = .of(f);
        var found: usize = 0;
        var loops = traverse.Loops.init(body, face);
        while (try loops.next()) |l| {
            var it = traverse.Coedges.init(body, l);
            while (try it.next()) |c| {
                const p = body.point(body.coedgeStart(c));
                for (corners) |q| {
                    if (vec.distance(p, move.point(q)) <= MEET_NEAR * @max(1, vec.length(p))) found += 1;
                }
            }
        }
        if (found == corners.len) return face;
    }
    return error.NoSuchFace;
}

/// The pieces faces `fa` of `a` and `fb` of `b` share; the caller frees them.
fn pieces(a: *const Body, fa: types.FaceIndex, b: *const Body, fb: types.FaceIndex, diag: *Diagnostics) !std.ArrayList(planar_faces.Piece) {
    var smooth_a = try Smooth.init(talloc.allocator(), a);
    defer smooth_a.deinit(talloc.allocator());
    var smooth_b = try Smooth.init(talloc.allocator(), b);
    defer smooth_b.deinit(talloc.allocator());
    var out: std.ArrayList(planar_faces.Piece) = .empty;
    errdefer out.deinit(talloc.allocator());
    var band: planar_faces.Band = .{};
    try testing.expectEqual(planar_faces.Relation.crossing, try planar_faces.meet(talloc.allocator(), a, &smooth_a, fa, b, &smooth_b, fb, .{ null, null }, tol, &band, &out, diag));
    return out;
}

test "planar faces: two faces' corners within the zone along their line are one mark with both vertices, mirrored, moved and either way round (C7)" {
    // `meet` keeps one mark of the first face's corner and the second's 4e-6 along the
    // x axis. Keeping the first mark's vertex alone, the order along the line picked which
    // face's corner was read by record, and a mirror in x, which turns that order over,
    // picked the other: the kept mark carries both (`planar_faces.Vertices`), the first
    // face's in its first slot. In place, mirrored in each axis and under each of the
    // moves, with the faces either way round, the piece's end at the corners has both
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first = try helpers.tetrahedron(MEET_FIRST_APEX, MEET_FIRST_FACE[0], MEET_FIRST_FACE[1], MEET_FIRST_FACE[2]);
    defer first.deinit();
    var second = try helpers.tetrahedron(MEET_SECOND_APEX, MEET_SECOND_FACE[0], MEET_SECOND_FACE[1], MEET_SECOND_FACE[2]);
    defer second.deinit();
    for (frames(test_moves.FAR), 0..) |frame, k| {
        errdefer std.debug.print("frame {d}\n", .{k});
        var a = try transform.transform(talloc.allocator(), &first, &frame, .{}, &diag);
        defer a.deinit();
        var b = try transform.transform(talloc.allocator(), &second, &frame, .{}, &diag);
        defer b.deinit();
        const fa = try faceWith(&a, &MEET_FIRST_FACE, &frame);
        const fb = try faceWith(&b, &MEET_SECOND_FACE, &frame);
        const corner = frame.point(MEET_FIRST_FACE[0]);
        for ([2]bool{ false, true }) |swapped| {
            errdefer std.debug.print("swapped {}\n", .{swapped});
            const x: *const Body = if (swapped) &b else &a;
            const y: *const Body = if (swapped) &a else &b;
            var got = try pieces(x, if (swapped) fb else fa, y, if (swapped) fa else fb, &diag);
            defer got.deinit(talloc.allocator());
            var ends: usize = 0;
            for (got.items) |piece| {
                for ([2]Vec3{ piece.a, piece.b }, [2]planar_faces.Vertices{ piece.vertex_a, piece.vertex_b }) |p, vertices| {
                    if (vec.distance(p, corner) > 2 * MEET_CORNER_OFF) continue;
                    ends += 1;
                    try testing.expect(vertices.of[0].read().?.body == x);
                    try testing.expect(vertices.of[1].read().?.body == y);
                }
            }
            try testing.expect(ends > 0);
        }
    }
}

test "planar faces: merged marks' vertices are the same in any order, a slot with two vertices in conflict whatever comes after (C7)" {
    // `Vertices.merged` folds the marks `meet` keeps as one: with an empty slot standing
    // both for none and for two that differ, three different vertices folded one way kept
    // the last and the other way the first. A conflict now stays one: the three in all six
    // orders give a conflict, and none with a vertex gives the vertex
    talloc.begin();
    defer talloc.end();
    var body = try helpers.tetrahedron(MEET_FIRST_APEX, MEET_FIRST_FACE[0], MEET_FIRST_FACE[1], MEET_FIRST_FACE[2]);
    defer body.deinit();
    var marks: [3]Vertices = undefined;
    for (&marks, 0..) |*m, i| m.* = .one(0, .{ .body = &body, .v = .of(i) });
    const orders = [6][3]usize{ .{ 0, 1, 2 }, .{ 0, 2, 1 }, .{ 1, 0, 2 }, .{ 1, 2, 0 }, .{ 2, 0, 1 }, .{ 2, 1, 0 } };
    for (orders) |order| {
        const left = marks[order[0]].merged(marks[order[1]]).merged(marks[order[2]]);
        const right = marks[order[0]].merged(marks[order[1]].merged(marks[order[2]]));
        for ([2]Vertices{ left, right }) |got| {
            try testing.expect(got.of[0] == .conflict);
            try testing.expect(got.of[1] == .none);
        }
    }
    const none: Vertices = .{};
    for (marks) |m| {
        try testing.expectEqual(m.of[0].read().?.v, none.merged(m).of[0].read().?.v);
        try testing.expectEqual(m.of[0].read().?.v, m.merged(none).of[0].read().?.v);
        try testing.expectEqual(m.of[0].read().?.v, m.merged(m).of[0].read().?.v);
    }
}

test "planar faces: two vertices of one face within the zone along the line put its slot in conflict, mirrored, moved and either way round (C7)" {
    // A face's two corners `SHORT_EDGE` apart on the faces' line, under the zone `meet` is
    // asked at: one mark, its slot for that face in conflict (neither corner read by
    // record), the other face's none, in every frame and either way round
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const corners = SHORT_FACE ++ [1]Vec3{SHORT_APEX};
    var first = try primitives.polyhedron(talloc.allocator(), SHORT_TOL, &corners, &SHORT_TRIANGLES, &diag);
    defer first.deinit();
    var second = try helpers.tetrahedron(SHORT_OTHER_APEX, SHORT_OTHER_FACE[0], SHORT_OTHER_FACE[1], SHORT_OTHER_FACE[2]);
    defer second.deinit();
    for (frames(SHORT_FAR), 0..) |frame, k| {
        errdefer std.debug.print("frame {d}\n", .{k});
        var a = try transform.transform(talloc.allocator(), &first, &frame, .{}, &diag);
        defer a.deinit();
        var b = try transform.transform(talloc.allocator(), &second, &frame, .{}, &diag);
        defer b.deinit();
        const fa = try faceWith(&a, &SHORT_FACE, &frame);
        const fb = try faceWith(&b, &SHORT_OTHER_FACE, &frame);
        const corner = frame.point(SHORT_FACE[0]);
        for ([2]bool{ false, true }) |swapped| {
            errdefer std.debug.print("swapped {}\n", .{swapped});
            const x: *const Body = if (swapped) &b else &a;
            const y: *const Body = if (swapped) &a else &b;
            var got = try pieces(x, if (swapped) fb else fa, y, if (swapped) fa else fb, &diag);
            defer got.deinit(talloc.allocator());
            var ends: usize = 0;
            for (got.items) |piece| {
                for ([2]Vec3{ piece.a, piece.b }, [2]Vertices{ piece.vertex_a, piece.vertex_b }) |p, vertices| {
                    if (vec.distance(p, corner) > 2 * SHORT_EDGE) continue;
                    ends += 1;
                    const short: u1 = @intFromBool(swapped);
                    try testing.expect(vertices.of[short] == .conflict);
                    try testing.expect(vertices.of[1 - short] == .none);
                }
            }
            try testing.expect(ends > 0);
        }
    }
}

test "planar faces: two faces of one body sharing a vertex alone meet there, its vertex in both slots, mirrored, moved and either way round; the body passes the overlap rules (C7)" {
    // The overlap rules' path (`meet` with one body): a square pyramid's opposite side
    // faces share the apex alone, a mark from each face's boundary, one vertex: the piece
    // at the apex has it in both slots, in every frame and either way round, and the
    // pyramid passes the overlap rules (`overlap.check`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const corners = PYRAMID_BASE ++ [1]Vec3{PYRAMID_APEX};
    const triangles = [_][3]u32{ .{ 0, 3, 2 }, .{ 0, 2, 1 }, .{ 0, 1, 4 }, .{ 1, 2, 4 }, .{ 2, 3, 4 }, .{ 3, 0, 4 } };
    var pyramid = try helpers.polyhedron(&corners, &triangles);
    defer pyramid.deinit();
    for (frames(test_moves.FAR), 0..) |frame, k| {
        errdefer std.debug.print("frame {d}\n", .{k});
        var body = try transform.transform(talloc.allocator(), &pyramid, &frame, .{}, &diag);
        defer body.deinit();
        try overlap.check(talloc.allocator(), &body, .{}, &diag);
        const f = try faceWith(&body, &.{ PYRAMID_BASE[0], PYRAMID_BASE[1], PYRAMID_APEX }, &frame);
        const g = try faceWith(&body, &.{ PYRAMID_BASE[2], PYRAMID_BASE[3], PYRAMID_APEX }, &frame);
        const apex = frame.point(PYRAMID_APEX);
        for ([2][2]types.FaceIndex{ .{ f, g }, .{ g, f } }) |pair| {
            var got = try pieces(&body, pair[0], &body, pair[1], &diag);
            defer got.deinit(talloc.allocator());
            var ends: usize = 0;
            for (got.items) |piece| {
                for ([2]Vec3{ piece.a, piece.b }, [2]Vertices{ piece.vertex_a, piece.vertex_b }) |p, vertices| {
                    if (vec.distance(p, apex) > MEET_NEAR * @max(1, vec.length(apex))) continue;
                    ends += 1;
                    const x = vertices.of[0].read().?;
                    const y = vertices.of[1].read().?;
                    try testing.expect(x.body == &body and y.body == &body and x.v == y.v);
                    try testing.expect(vec.distance(body.point(x.v), apex) <= MEET_NEAR * @max(1, vec.length(apex)));
                }
            }
            try testing.expect(ends > 0);
        }
    }
}

/// The frames the tests meet faces in: in place and mirrored in each axis, and each of the
/// moves, its far ones to `far`.
fn frames(far: Vec3) [test_moves.MIRRORS.len + test_moves.MOVES.len]Affine {
    var out: [test_moves.MIRRORS.len + test_moves.MOVES.len]Affine = undefined;
    for (test_moves.MIRRORS, 0..) |m, i| out[i] = m;
    for (test_moves.affinesAt(far), 0..) |m, i| out[test_moves.MIRRORS.len + i] = m;
    return out;
}

test "planar faces: a gap along a long edge near the origin, at the tolerance of it to the edge's rounding, is a piece whichever way the edge is turned (D10)" {
    // `keepsWithin` at the gap's own size read the edge's rounding: the gap's ends on the
    // boundary to rounding and the gap between them beyond it, two points and no piece
    talloc.begin();
    defer talloc.end();
    for (GAP_SHARES) |share| for (0..16) |k| {
        errdefer std.debug.print("{d} bands past the tolerance, turned {d}\n", .{ share, k });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const turn = Affine.rotate(.{ 0, 0, 1 }, 0.37 * @as(f64, @floatFromInt(k)));
        const d = tol.xsect + share * canonical.roundingAt(LONG_EDGE);
        const floor = [3]Vec3{ .{ -0.4 * LONG_EDGE, 0, 0 }, .{ LONG_EDGE, 0, 0 }, .{ 0, LONG_EDGE, 0 } };
        const wall = [3]Vec3{ .{ -1, -d, 1 }, .{ 1, -d, 1 }, .{ 0, -d, -1 } };
        var a = try helpers.tetrahedron(turn.point(.{ 0, 1, -LONG_EDGE }), turn.point(floor[0]), turn.point(floor[1]), turn.point(floor[2]));
        defer a.deinit();
        var b = try helpers.tetrahedron(turn.point(.{ 0, -1, 0 }), turn.point(wall[0]), turn.point(wall[1]), turn.point(wall[2]));
        defer b.deinit();
        var got = pieces(&a, try faceWith(&a, &floor, &turn), &b, try faceWith(&b, &wall, &turn), &diag) catch {
            // At the tolerance to the rounding of the place itself, the floor's edge passes over
            // the wall's sides there (`passings`): said so (D27)
            try testing.expectEqual(0, share);
            try testing.expectEqual(.at_tolerance, diag.first().?.code);
            continue;
        };
        defer got.deinit(talloc.allocator());
        // The floor's edge passes over the wall's two sides as well, each place a mark of its own
        // beside the wall's (`passings`): a piece from each to each
        var long: usize = 0;
        for (got.items) |piece| long += @intFromBool(vec.distance(piece.a, piece.b) > 0.5);
        try testing.expect(long > 0);
    };
}

test "planar faces: a small disc's circle read in a plane it leans to is drawn within a hundredth of the zone of the ellipse it is seen as, leaning a little or nearly edge on, its pieces end to end" {
    for ([_]f64{ 2, 5, 20, 100 }) |zones| for ([_]f64{ 0.02, 0.1, 0.3, 1, 1.5, 1.57 }) |lean| {
        const radius = zones * tol.zone;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} zones in radius, leaning {d}: {f}\n", .{ zones, lean, diag });
        var disc = try primitives.circle(talloc.allocator(), tol, radius, &diag);
        defer disc.deinit();
        var o = overlay_mod.Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        // About x, so the ellipse's place at angle t is (r cos t, r cos(lean) sin t)
        try planar_faces.addFace(&o, &disc, .of(0), geometry.Frame.init(vec.ZERO3, vec.X3, .{ 0, -@sin(lean), @cos(lean) }), &diag);
        const narrow = @cos(lean);
        const added = o.added.items;
        try testing.expect(added.len >= 2);
        var turned: f64 = 0;
        for (added, 0..) |piece, k| {
            const e = piece.edge;
            try testing.expectEqual(e.b, added[(k + 1) % added.len].edge.a);
            const from = std.math.atan2(e.a[1] / narrow, e.a[0]);
            const to = geometry.atOrAfter(std.math.atan2(e.b[1] / narrow, e.b[0]), from);
            turned += to - from;
            for (0..SEEN_PLACES + 1) |i| {
                const t = from + (to - from) * @as(f64, @floatFromInt(i)) / SEEN_PLACES;
                const q = Vec2{ radius * @cos(t), radius * narrow * @sin(t) };
                const off = if (e.arc) |arc|
                    @abs(vec.length2(vec.sub2(q, arc.c)) - arc.r)
                else
                    incidence.segmentDistance(.{ e.a[0], e.a[1], 0 }, .{ e.b[0], e.b[1], 0 }, .{ q[0], q[1], 0 });
                try testing.expect(off <= SEEN_WITHIN * tol.zone);
            }
        }
        try testing.expectApproxEqAbs(2 * std.math.pi, turned, 1e-9);
    };
}

test "planar faces: the segments two faces lie on each other along past their neighbours, by the bend, the ends' gaps, one at its limit beside a shorter clear one, and over a valley, mirrored and far (the review of find vc)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    for (ACROSS) |case| for (test_moves.MOVES) |move| for ([_]planar_faces.Room{ .shared, .cut }) |room| {
        errdefer std.debug.print("{any}, {s}, {t}\n", .{ case.front, move.name, room });
        var outline: std.ArrayList(Vec2) = .empty;
        defer outline.deinit(allocator);
        for (case.front) |c| try outline.append(allocator, .{ c[0], c[1] * tol.xsect });
        const long = case.front[case.front.len - 1][0];
        try outline.appendSlice(allocator, &.{ .{ long, ACROSS_BACK }, .{ 0, ACROSS_BACK } });
        var drawn = try primitives.polygon(allocator, tol, outline.items, &diag);
        defer drawn.deinit();
        var sheet = try transform.transform(allocator, &drawn, &move.affine, .{}, &diag);
        defer sheet.deinit();
        var points: std.ArrayList(planar_faces.Mark) = .empty;
        defer points.deinit(allocator);
        for (outline.items[0..case.front.len]) |c| try points.append(allocator, .{ .p = move.affine.point(.{ c[0], c[1], 0 }), .gap = case.gap * tol.xsect, .in_both = true });
        const from = move.affine.point(vec.ZERO3);
        const line = vec.normalized(vec.sub(move.affine.point(vec.X3), from)).?;
        var starts: [8]usize = undefined;
        for (&starts, 0..) |*s, i| s.* = i;
        const side: planar_faces.Side = .{ .body = &sheet, .f = .of(0) };
        var found: std.ArrayList(planar_faces.Across) = .empty;
        defer found.deinit(allocator);
        try planar_faces.acrossPlaces(allocator, .{ side, side }, line, points.items, starts[0 .. points.items.len + 1], room, tol, &found, &diag);
        const want = if (room == .cut) case.cut orelse case.rules else case.rules;
        errdefer for (found.items) |f| std.debug.print("  {any} {}\n", .{ f.ends, f.at != null });
        try testing.expectEqual(want.len, found.items.len);
        for (want) |w| for (found.items) |f| {
            if (f.ends[0] == w.ends[0] and f.ends[1] == w.ends[1] and (f.at != null) == w.at_limit) break;
        } else return error.TestUnexpectedResult;
    };
}

test "planar faces: a box's top in two triangles read as one face: a point in either or on the edge between them is inside, one past the outline outside, one on it on the boundary, indexed or not, mirrored and far (the condition sweep)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const corners = [8]Vec3{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 2, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ 2, 0, 1 }, .{ 2, 1, 1 }, .{ 0, 1, 1 } };
    const triangles = [12][3]u32{ .{ 4, 5, 6 }, .{ 4, 6, 7 }, .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 5 }, .{ 0, 5, 4 }, .{ 1, 2, 6 }, .{ 1, 6, 5 }, .{ 2, 3, 7 }, .{ 2, 7, 6 }, .{ 3, 0, 4 }, .{ 3, 4, 7 } };
    // Places on the top, whether each is in it, and how far its outline is
    const asked = [_]struct { at: Vec2, place: std.meta.Tag(in_face.Placed), off: f64 }{
        .{ .at = .{ 1.5, 0.25 }, .place = .inside, .off = 0.25 },
        .{ .at = .{ 0.5, 0.75 }, .place = .inside, .off = 0.25 },
        .{ .at = .{ 1, 0.5 }, .place = .inside, .off = 0.5 },
        .{ .at = .{ 2.5, 0.5 }, .place = .outside, .off = 0.5 },
        .{ .at = .{ -0.25, 0.5 }, .place = .outside, .off = 0.25 },
        .{ .at = .{ 1, 1.25 }, .place = .outside, .off = 0.25 },
        .{ .at = .{ 1, 0 }, .place = .boundary, .off = 0 },
        .{ .at = .{ 0, 0.5 }, .place = .boundary, .off = 0 },
    };
    for (test_moves.MOVES) |move| {
        errdefer std.debug.print("{s}\n", .{move.name});
        var drawn = try primitives.polyhedron(allocator, tol, &corners, &triangles, &diag);
        defer drawn.deinit();
        var solid = try transform.transform(allocator, &drawn, &move.affine, .{}, &diag);
        defer solid.deinit();
        const up = vec.normalized(vec.sub(move.affine.point(vec.Z3), move.affine.point(vec.ZERO3))).?;
        var faces: std.ArrayList(types.FaceIndex) = .empty;
        defer faces.deinit(allocator);
        var set = try std.DynamicBitSetUnmanaged.initEmpty(allocator, solid.faces.items.len);
        defer set.deinit(allocator);
        for (0..solid.faces.items.len) |i| if (vec.dot(planar_faces.outward(&solid, .of(i)), up) > 0.5) {
            try faces.append(allocator, .of(i));
            set.set(i);
        };
        try testing.expectEqual(2, faces.items.len);
        var index = try face_edges.FaceEdges.buildJoined(allocator, &solid, faces.items, &set, tol.xsect, &diag);
        defer index.deinit(allocator);
        const scale = canonical.magnitude(&.{ move.affine.point(corners[0]), move.affine.point(corners[6]) });
        const decide: incidence.Decider = .{ .tol = solid.tol, .scale = scale };
        for ([_]?*const face_edges.FaceEdges{ null, &index }) |indexed| for (asked) |q| {
            errdefer std.debug.print("  {any}, indexed {}\n", .{ q.at, indexed != null });
            const side: planar_faces.Side = .{ .body = &solid, .f = faces.items[0], .index = indexed, .joined = .{ .faces = faces.items, .set = &set } };
            const p = move.affine.point(.{ q.at[0], q.at[1], 1 });
            try testing.expectEqual(q.place, std.meta.activeTag(try side.placeWithin(decide, p, 0, &diag)));
            try testing.expectApproxEqAbs(q.off, try side.fromBoundary(p, &diag), tol.zone);
        };
    }
}

test "planar faces: a mark's vertices are of the bodies they name: one number in two bodies is two vertices, and no vertex is none of a body's (the condition sweep)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var a = try primitives.box(allocator, tol, 1, 1, 1, false, &diag);
    defer a.deinit();
    var b = try primitives.box(allocator, tol, 2, 2, 2, false, &diag);
    defer b.deinit();
    const of_a: Vertices = .one(0, .{ .body = &a, .v = .of(3) });
    const of_b: Vertices = .one(0, .{ .body = &b, .v = .of(3) });
    const other: Vertices = .one(0, .{ .body = &a, .v = .of(4) });
    for ([_]Vertices{ .one(0, .{ .body = null, .v = .of(3) }), .one(0, .{ .body = &a, .v = .none }) }) |none| {
        try testing.expect(none.of[0] == .none and none.of[1] == .none);
        try testing.expect(none.merged(of_a).of[0] == .vertex and of_a.merged(none).of[0] == .vertex);
        try testing.expect(!none.isOf(&a) and !none.isOf(&b));
    }
    try testing.expect(of_a.merged(of_a).of[0] == .vertex);
    for ([_][2]Vertices{ .{ of_a, of_b }, .{ of_b, of_a }, .{ of_a, other }, .{ other, of_a } }) |pair| {
        try testing.expect(pair[0].merged(pair[1]).of[0] == .conflict);
    }
    try testing.expect(of_a.isOf(&a) and !of_a.isOf(&b));
    try testing.expect(of_b.isOf(&b) and !of_b.isOf(&a));
}

test "planar faces: two faces in one plane asked along a segment the tolerance from the boundary of both to rounding: outside it they do not lie on each other, inside it is at the limit, mirrored and far (the condition sweep)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    for (test_moves.MOVES) |move| {
        errdefer std.debug.print("{s}\n", .{move.name});
        var drawn = try primitives.polygon(allocator, tol, &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 0, 1 } }, &diag);
        defer drawn.deinit();
        var sheet = try transform.transform(allocator, &drawn, &move.affine, .{}, &diag);
        defer sheet.deinit();
        const side: planar_faces.Side = .{ .body = &sheet, .f = .of(0) };
        // How far inside the sheet's front the segment is, in tolerances, and what is said of it
        const cases = [_]struct { f64, std.meta.Tag(canonical.Verdict) }{ .{ -3, .apart }, .{ -1, .apart }, .{ 0, .apart }, .{ 1, .at_tolerance }, .{ 3, .same } };
        for (cases) |case| {
            errdefer std.debug.print("  {d}\n", .{case[0]});
            const y = case[0] * tol.xsect;
            var points = [2]planar_faces.Mark{
                .{ .p = move.affine.point(.{ 0.5, y, 0 }), .gap = 0, .in_both = true },
                .{ .p = move.affine.point(.{ 1.5, y, 0 }), .gap = 0, .in_both = true },
            };
            const said = try planar_faces.liesOver(allocator, .{ side, side }, &points, sheet.tol, &diag);
            try testing.expectEqual(case[1], std.meta.activeTag(said));
        }
    }
}

test "planar faces: a segment past a bend of two faces' front, over a shallow round bite of it, is theirs where the bite's crown is under the tolerance past the segment and not where it is over, mirrored and far (the condition sweep)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    // The front dips 12 tolerances from (0, 0) to (1, -12) and comes back at (2, 0), and has a bite
    // in its first half between 0.3 and 0.6, along a circle that passes the segment from end to end
    // on both its sides: its own ends are on one side of it, its crown on the other
    const dip = 12 * tol.xsect;
    const p: Vec2 = .{ 0.3, -0.3 * dip };
    const q: Vec2 = .{ 0.6, -0.6 * dip };
    for (test_moves.MOVES) |move| for ([_]f64{ 0.5, 1.25 }) |over| {
        errdefer std.debug.print("{s}, {d}\n", .{ move.name, over });
        const crown = over * tol.xsect;
        // The parabola with that crown through both, and the circle that is it to rounding
        const halves = [2]f64{ @sqrt(crown - p[1]), @sqrt(crown - q[1]) };
        const steep = (halves[0] + halves[1]) / (q[0] - p[0]);
        const r = 1 / (2 * steep * steep);
        const arc: primitives.OutlineArc = .{ .c = .{ p[0] + halves[0] / steep, crown - r }, .r = r, .ccw = false };
        var drawn = try primitives.outlines(allocator, tol, &.{&.{
            .{ .a = .{ 0, 0 }, .b = p },
            .{ .a = p, .b = q, .arc = arc },
            .{ .a = q, .b = .{ 1, -dip } },
            .{ .a = .{ 1, -dip }, .b = .{ 2, 0 } },
            .{ .a = .{ 2, 0 }, .b = .{ 2, 1 } },
            .{ .a = .{ 2, 1 }, .b = .{ 0, 1 } },
            .{ .a = .{ 0, 1 }, .b = .{ 0, 0 } },
        }}, &diag);
        defer drawn.deinit();
        var sheet = try transform.transform(allocator, &drawn, &move.affine, .{}, &diag);
        defer sheet.deinit();
        const from = move.affine.point(vec.ZERO3);
        const line = vec.normalized(vec.sub(move.affine.point(vec.X3), from)).?;
        var points: [3]planar_faces.Mark = undefined;
        for (&points, [3]Vec2{ .{ 0, 0 }, .{ 1, -dip }, .{ 2, 0 } }) |*m, c| m.* = .{ .p = move.affine.point(.{ c[0], c[1], 0 }), .gap = 0, .in_both = true };
        const side: planar_faces.Side = .{ .body = &sheet, .f = .of(0) };
        var found: std.ArrayList(planar_faces.Across) = .empty;
        defer found.deinit(allocator);
        try planar_faces.acrossPlaces(allocator, .{ side, side }, line, &points, &.{ 0, 1, 2, 3 }, .shared, tol, &found, &diag);
        try testing.expectEqual(@as(usize, if (over < 1) 1 else 0), found.items.len);
        if (over < 1) try testing.expectEqual([2]usize{ 0, 2 }, found.items[0].ends);
    };
}

/// A comb's or a gear's outline of `TEETH` teeth, each `part` of its pitch wide, every third a little
/// off the others.
fn toothed(round: bool, part: f64, off: f64, out: *[4 * TEETH + 2]primitives.OutlineEdge) []const primitives.OutlineEdge {
    const pitch = 2 * std.math.pi / @as(f64, TEETH);
    var at: [4 * TEETH + 2]Vec2 = undefined;
    for (0..TEETH) |i| {
        const from = pitch * @as(f64, @floatFromInt(i));
        for (at[4 * i ..][0..4], [4]f64{ 0, part, part, 1 }, [4]f64{ 2, 2, 1, 1 }) |*p, along, height| {
            const h = height + if (!round and i % 3 == 1) off else 0;
            p.* = if (round) .{ h * @cos(from + along * pitch), h * @sin(from + along * pitch) } else .{ -from - along * pitch, h };
        }
    }
    const n: usize = if (round) 4 * TEETH else corners: {
        at[4 * TEETH ..].* = .{ .{ -2 * std.math.pi, 0 }, .{ 0, 0 } };
        break :corners at.len;
    };
    for (out[0..n], 0..) |*e, k| {
        const arc = round and k % 2 == 0;
        e.* = .{ .a = at[k], .b = at[(k + 1) % n], .arc = if (arc) .{ .c = .{ 0, 0 }, .r = if (k % 4 == 0) 2 else 1, .ccw = true } else null };
    }
    return out[0..n];
}

/// The comb's hole, a round one in two arcs, and its side given in two arcs of one circle: runs
/// across vertices that decide nothing (`topology/smooth.zig`).
const BORE = [_]primitives.OutlineEdge{
    .{ .a = .{ -3.5, 0.5 }, .b = .{ -4, 0.5 }, .arc = .{ .c = .{ -3.75, 0.5 }, .r = 0.25, .ccw = true } },
    .{ .a = .{ -4, 0.5 }, .b = .{ -3.5, 0.5 }, .arc = .{ .c = .{ -3.75, 0.5 }, .r = 0.25, .ccw = true } },
};

test "planar faces: a face's boundary in trees, its arcs cut in two at vertices that decide nothing, gives what scans do and is crossed at the arcs" {
    // A comb with a round hole and a bulging side, met with every face of boxes through the hole,
    // the bulge and the teeth
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var held: [4 * TEETH + 2]primitives.OutlineEdge = undefined;
    const comb = toothed(false, 0.5, 0, &held);
    var outline: [4 * TEETH + 3]primitives.OutlineEdge = undefined;
    @memcpy(outline[0..comb.len], comb);
    // Its bottom a shallow arc, in two pieces
    const from = comb[comb.len - 2].a;
    const long: f64 = -2.0 * std.math.pi;
    const r = 10;
    const centre: Vec2 = .{ long / 2, from[1] + @sqrt(r * r - long * long / 4) };
    const low: Vec2 = .{ centre[0] + r * @cos(-1.5), centre[1] + r * @sin(-1.5) };
    outline[comb.len - 2] = .{ .a = from, .b = low, .arc = .{ .c = centre, .r = r, .ccw = true } };
    outline[comb.len - 1] = .{ .a = low, .b = .{ 0, 0 }, .arc = .{ .c = centre, .r = r, .ccw = true } };
    outline[comb.len] = comb[comb.len - 1];
    outline[comb.len].a = .{ 0, 0 };
    var sheet = try primitives.outlines(allocator, tol, &.{ outline[0 .. comb.len + 1], &BORE }, &diag);
    defer sheet.deinit();
    var plate = try sweep.extrude(allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer plate.deinit();
    var plate_smooth = try Smooth.init(allocator, &plate);
    defer plate_smooth.deinit(allocator);
    var in_hole: usize = 0;
    var in_bulge: usize = 0;
    for ([_]Vec3{ .{ -3.9, 0.4, -1 }, .{ -3.6, 0.3, -1 }, .{ -2, -2, -1 }, .{ -5, -0.45, -1 } }) |corner| {
        const small = corner[1] > 0;
        const size: f64 = if (small) 0.2 else 1.9;
        var cutter = try primitives.box(allocator, tol, size, size, 3, false, &diag);
        defer cutter.deinit();
        for (cutter.geometry.points.items) |*p| p.* = vec.add(p.*, corner);
        for (cutter.geometry.lines.items) |*line| line.o = vec.add(line.o, corner);
        for (cutter.geometry.planes.items) |*plane| plane.frame.origin = vec.add(plane.frame.origin, corner);
        var smooth = try Smooth.init(allocator, &cutter);
        defer smooth.deinit(allocator);
        for (0..plate.faces.items.len) |i| {
            var known = try planar_faces.Known.of(allocator, &plate, &plate_smooth, .of(i), planar_faces.Known.largestGap(&plate), tol, &diag) orelse continue;
            defer known.deinit(allocator);
            for (0..cutter.faces.items.len) |j| {
                var got: [2]?planar_faces.Relation = undefined;
                var lists: [2]std.ArrayList(planar_faces.Piece) = .{ .empty, .empty };
                defer for (&lists) |*list| list.deinit(allocator);
                for (&got, &lists, [2]?*const planar_faces.Known{ null, &known }) |*g, *list, k| {
                    var of_pair = Diagnostics.init(allocator);
                    defer of_pair.deinit();
                    var band: planar_faces.Band = .{};
                    g.* = planar_faces.meet(allocator, &plate, &plate_smooth, .of(i), &cutter, &smooth, .of(j), .{ k, null }, tol, &band, list, &of_pair) catch |err| switch (err) {
                        error.OutOfMemory => return err,
                        else => null,
                    };
                }
                try testing.expect(std.meta.eql(got[0], got[1]));
                try testing.expectEqual(lists[0].items.len, lists[1].items.len);
                for (lists[0].items, lists[1].items) |x, y| {
                    try testing.expect(std.meta.eql(x, y));
                    for ([2]Vec3{ x.a, x.b }) |p| {
                        // An end of a piece on the hole's rim, or on the bulge
                        if (@abs(std.math.hypot(p[0] + 3.75, p[1] - 0.5) - 0.25) < 1e-9) in_hole += 1;
                        if (p[1] < 0 and @abs(std.math.hypot(p[0] - centre[0], p[1] - centre[1]) - r) < 1e-9) in_bulge += 1;
                    }
                }
            }
        }
    }
    try testing.expect(in_hole > 0 and in_bulge > 0);
}

test "planar faces: a face's boundary in trees gives every pair of faces what scans of its edges do" {
    // Combs and gears made at a fine tolerance, their teeth and their height about the limits of the
    // one they are asked at: faces clear of each other, along each other's edges, in one plane and at
    // the tolerance to rounding, in every world of `Band`
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const fine = tolerance.Tolerance.fromZone(1e-7);
    const Seen = struct { relation: ?planar_faces.Relation, code: ?diagnostics.Code, pieces: []const planar_faces.Piece, band: planar_faces.Band };
    var seen: [4]usize = @splat(0);
    for ([_]bool{ false, true }) |round| for ([_]f64{ 0.5, 1.5e-5, 2e-5, 3e-5 }, [_]f64{ 0, 1e-5, 2e-5, 0.1 }) |wide, off| for ([_]f64{ 1, 1e-5, 2e-5 }) |high| {
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        var held: [4 * TEETH + 2]primitives.OutlineEdge = undefined;
        const part = if (wide == 0.5) wide else wide / (2 * std.math.pi / @as(f64, TEETH));
        var sheet = try primitives.outlines(allocator, fine, &.{toothed(round, part, off, &held)}, &diag);
        defer sheet.deinit();
        var body = try sweep.extrude(allocator, &sheet, .{ 0.1 * high, 0, high }, .{}, &diag);
        defer body.deinit();
        var smooth = try Smooth.init(allocator, &body);
        defer smooth.deinit(allocator);
        for (0..body.faces.items.len) |i| {
            if (planar_faces.frameOf(&body, .of(i)) == null) continue;
            var known = try planar_faces.Known.of(allocator, &body, &smooth, .of(i), planar_faces.Known.largestGap(&body), tol, &diag) orelse continue;
            defer known.deinit(allocator);
            // The face's own vertices by record, which a measure only mostly tells
            for (0..body.vertices.items.len) |v| {
                const of: planar_faces.VertexOf = .{ .body = &body, .v = .of(v) };
                try testing.expectEqual(try of.bounds(&body, .of(i), &diag), known.corners.contains(.of(v)));
            }
            for (0..body.faces.items.len) |j| {
                if (i == j or planar_faces.frameOf(&body, .of(j)) == null) continue;
                for ([_]planar_faces.Band{ .{}, .{ .points = .loops }, .{ .angle = .apart } }) |world| for ([2]bool{ false, true }) |second| {
                    const faces = if (second) [2]types.FaceIndex{ .of(j), .of(i) } else [2]types.FaceIndex{ .of(i), .of(j) };
                    var got: [2]Seen = undefined;
                    var lists: [2]std.ArrayList(planar_faces.Piece) = .{ .empty, .empty };
                    defer for (&lists) |*list| list.deinit(allocator);
                    for (&got, &lists, [2]?*const planar_faces.Known{ null, &known }) |*g, *list, k| {
                        var of_pair = Diagnostics.init(allocator);
                        defer of_pair.deinit();
                        var band = world;
                        const both: [2]?*const planar_faces.Known = if (second) .{ null, k } else .{ k, null };
                        const relation: ?planar_faces.Relation = planar_faces.meet(allocator, &body, &smooth, faces[0], &body, &smooth, faces[1], both, tol, &band, list, &of_pair) catch |err| switch (err) {
                            error.OutOfMemory => return err,
                            else => null,
                        };
                        g.* = .{ .relation = relation, .code = if (of_pair.first()) |f| f.code else null, .pieces = list.items, .band = band };
                    }
                    seen[if (got[0].relation) |r| @backingInt(@as(std.meta.Tag(planar_faces.Relation), r)) else 3] += 1;
                    try testing.expect(std.meta.eql(got[0].relation, got[1].relation) and got[0].code == got[1].code and std.meta.eql(got[0].band, got[1].band));
                    try testing.expectEqual(got[0].pieces.len, got[1].pieces.len);
                    for (got[0].pieces, got[1].pieces) |x, y| try testing.expect(std.meta.eql(x, y));
                };
            }
        }
    };
    for (seen) |n| try testing.expect(n > 0);
}

/// A point of two faces' line for `Along.places`: where, and whether both faces hold it.
const Placed = struct { p: Vec3, both: bool };

fn placedPoint(_: void, x: Placed) Vec3 {
    return x.p;
}

fn placedBoth(_: void, x: Placed) bool {
    return x.both;
}

test "Planar faces: two points at one place by the angular tolerance to rounding are refused where points both faces hold are asked together one way and not the other, those of one face alone parting none" {
    const across = 1e-4;
    const beside: Vec3 = .{ tol.angleSine() * across, across, 0 };
    const order: planar_faces.Along = .{ .line = vec.X3, .opposite = false, .one = tol.zone };
    const Case = struct { points: []const Placed, refused: bool };
    for ([_]Case{
        // The point beside the first is one face's: the two both hold are next to each other
        .{ .points = &.{ .{ .p = vec.ZERO3, .both = true }, .{ .p = beside, .both = false }, .{ .p = vec.X3, .both = true } }, .refused = false },
        // Both faces': the first and the last are asked together where the two are one place
        .{ .points = &.{ .{ .p = vec.ZERO3, .both = true }, .{ .p = beside, .both = true }, .{ .p = vec.X3, .both = true } }, .refused = true },
        // The same with one face's points between the places, which hide it not
        .{ .points = &.{ .{ .p = vec.ZERO3, .both = true }, .{ .p = beside, .both = true }, .{ .p = .{ 0.5, 0, 0 }, .both = false }, .{ .p = .{ 0.7, 0, 0 }, .both = false }, .{ .p = vec.X3, .both = true } }, .refused = true },
        // No point past the two: they are asked together either way
        .{ .points = &.{ .{ .p = vec.ZERO3, .both = true }, .{ .p = beside, .both = true }, .{ .p = vec.X3, .both = false } }, .refused = false },
        // Two of one face alone, between those both hold
        .{ .points = &.{ .{ .p = .{ -1, 0, 0 }, .both = true }, .{ .p = vec.ZERO3, .both = false }, .{ .p = beside, .both = false }, .{ .p = vec.X3, .both = true } }, .refused = false },
        // And past more that both hold, which are asked together with their neighbours alone
        .{ .points = &.{ .{ .p = .{ -2, 0, 0 }, .both = true }, .{ .p = .{ -1, 0, 0 }, .both = true }, .{ .p = vec.ZERO3, .both = false }, .{ .p = beside, .both = false }, .{ .p = vec.X3, .both = true } }, .refused = false },
    }, 0..) |case, k| for (test_moves.MOVES) |move| {
        errdefer std.debug.print("case {d}, {s}\n", .{ k, move.name });
        var items: [5]Placed = undefined;
        for (case.points, items[0..case.points.len]) |x, *y| y.* = .{ .p = move.affine.point(x.p), .both = x.both };
        var moved = order;
        moved.line = planar_faces.lineDirection(move.affine.vector(vec.X3));
        var starts: [2 * items.len + 1]usize = undefined;
        const found = moved.places(Placed, items[0..case.points.len], {}, placedPoint, placedBoth, tol.angleSine(), &starts);
        try testing.expectEqual(case.refused, found == .refused);
    };
}
