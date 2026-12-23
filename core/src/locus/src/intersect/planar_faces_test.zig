//! Where two planar faces meet (`planar_faces.meet`): the marks of the two faces' boundaries
//! within the zone of each other along the faces' line kept as one, with the vertices of
//! both (the audit of 2026-12-06/07, C7), whatever order a mirror or a move puts them in
//! along the line and either way round.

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
const helpers = @import("../boolean/pipeline_test.zig");
const test_moves = @import("../test_moves.zig");
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const planar_faces = @import("planar_faces.zig");
const Vec3 = vec.Vec3;

const tol = tolerance.Tolerance.fromZone(1e-5);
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
/// How near a point moved back must lie to where it stood (the moves' rounding far out).
const MEET_NEAR: f64 = 1e-6;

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
    var band: planar_faces.Band = .{ .world = .boundary };
    try testing.expectEqual(planar_faces.Relation.crossing, try planar_faces.meet(talloc.allocator(), a, &smooth_a, fa, b, &smooth_b, fb, tol, &band, &out, diag));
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
    var frames: [test_moves.MIRRORS.len + test_moves.MOVES.len]Affine = undefined;
    for (test_moves.MIRRORS, 0..) |m, i| frames[i] = m;
    for (test_moves.MOVES, 0..) |m, i| frames[test_moves.MIRRORS.len + i] = m.affine;
    for (frames, 0..) |frame, k| {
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
                    try testing.expect(vertices.of[0].body == x and vertices.of[0].v != .none);
                    try testing.expect(vertices.of[1].body == y and vertices.of[1].v != .none);
                }
            }
            try testing.expect(ends > 0);
        }
    }
}
