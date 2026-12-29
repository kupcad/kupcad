//! The overlap rules on sound solids (a box, a box with a void, a solid in the void of
//! another, the bow tie's two prisms touching along a line) and one negative fixture per
//! rule, each of which every rule of the checker passes: a shell folded through itself,
//! two solids crossing, two lying on each other over part of a face, a solid inside
//! another, a void outside every solid, a void inside a void.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const Body = @import("../topology/body.zig").Body;
const check = @import("../topology/check.zig");
const traverse = @import("../topology/traverse.zig");
const integrals = @import("../topology/integrals.zig");
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const sew = @import("../construct/sew.zig");
const overlap = @import("overlap.zig");
const cover = @import("../topology/cover.zig");
const transform = @import("../construct/transform.zig");
const mat = @import("../math/mat.zig");
const index_mod = @import("index.zig");
const incidence = @import("../geometry/incidence.zig");
const canonical = @import("../geometry/canonical.zig");
const in_face = @import("in_face.zig");
const euler = @import("../topology/euler.zig");
const simplify = @import("../boolean/simplify.zig");
const hull = @import("../construct/hull.zig");
const test_moves = @import("../test_moves.zig");
const test_renumber = @import("../test_renumber.zig");
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;

const tol = Tolerance.fromZone(1e-5);
/// What the solids of the curved corners' tests are made at, features within `tol` of each
/// other among them: finer than the tolerance they are asked at.
const fine = Tolerance.fromZone(1e-7);
/// How far a curved face's corner is held from a planar face of its solid: between the zone
/// and the intersection tolerance.
const CORNER_OVER: f64 = 1.5e-5;
/// The fold's wedge (`stripWedge`): its length, and the bottom's angle to its top where
/// nothing hangs on it, at the angular tolerance to rounding and past it.
const WEDGE_LENGTH: f64 = 2;
const WEDGE_SLOPE: f64 = 0.0085;
const WEDGE_SLOPE_AT = @sqrt(1.0 / ((1.0 - tol.angle) * (1.0 - tol.angle)) - 1.0);
/// A wedge's hinge corners' distances off the line of its ends, in tolerances, at
/// `WEDGE_AT` of its length, and whether its faces are folded back for the rules to read.
const WEDGE_AT = [_]f64{ 0.3, 0.75 };
const WEDGE_CASES = [_]struct { offs: [2]f64, slope: f64 = WEDGE_SLOPE, folds: bool }{
    .{ .offs = .{ 0, 0 }, .folds = false },
    .{ .offs = .{ 0.45, -0.45 }, .folds = false },
    // Each within the tolerance of the line, on either side of it: the simplification keeps
    // both, farther than that from the line of their neighbours
    .{ .offs = .{ 0.95, -0.95 }, .folds = true },
    .{ .offs = .{ 3, 3 }, .folds = true },
    .{ .offs = .{ 3, 0 }, .slope = 1e-4, .folds = true },
    .{ .offs = .{ 3, 0 }, .slope = WEDGE_SLOPE_AT, .folds = true },
    .{ .offs = .{ 3, 0 }, .slope = 0.0142, .folds = false },
};
const WEDGE_SEEDS = [_]u64{ 1, 2, 3 };
/// A wedge's hinge corners off its line, one out and one in, that put the middle of the chord
/// from its first end to the second of them the intersection tolerance inside the hinge's edges,
/// and every other chord's nearer: 7/6 of the corners' offsets along y, and that chord's distance
/// from the edge is it by the cosine of the edge's angle.
const CHORD_OFF = 6.0 / 7.0 * @sqrt(1 + CHORD_LEAN * CHORD_LEAN);
const CHORD_LEAN = 2 * 6.0 / 7.0 * 2e-5 / ((WEDGE_AT[1] - WEDGE_AT[0]) * WEDGE_LENGTH);
/// A hull whose top and bottom, at the angular tolerance to rounding, share three corners
/// `STEEP_STEP` tolerances apart: the first piece `turn` times the angular tolerance's own angle
/// off square to the faces' line, the second `STEEP_DOWN` below the line. `STEEP_SLOPE` is the
/// bottom's, solved for the two planes as the hull builds them.
const STEEP_STEP: f64 = 2.05;
const STEEP_DOWN: f64 = std.math.pi / 6.0;
const STEEP_SLOPE: f64 = 0.014144066365972745;
const STEEP_CASES = [_]struct { turn: f64, slope: f64 = STEEP_SLOPE, refused: ?diagnostics.Code }{
    .{ .turn = 1, .refused = .at_tolerance },
    .{ .turn = 0.99, .refused = null },
    .{ .turn = 1.01, .refused = null },
    .{ .turn = 1, .slope = 0.9999 * STEEP_SLOPE, .refused = null },
};
/// A tetrahedron through the wedge's middle, crossing its top and bottom away from every corner
/// and edge, and hinge corners off a line that leave the wedge sound by itself: a pair for the
/// rule, and none.
const THROUGH_CORNERS = [_]Vec3{ .{ 0.9, 0.5, -1 }, .{ 1.1, 0.5, -1 }, .{ 1, 0.7, -1 }, .{ 1, 0.55, 1 } };
const THROUGH_TRIANGLES = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 1, 2, 3 }, .{ 2, 0, 3 } };
const THROUGH_CASES = [_]struct { offs: [2]f64, folds: bool }{
    .{ .offs = .{ 0.6, -0.6 }, .folds = true },
    .{ .offs = .{ 0.3, -0.3 }, .folds = false },
};
/// The angle and that chord each at its limit to rounding and a hair either side of it, and
/// what the wedge is refused as when it is.
const CHORD_CASES = [_]struct { chord: f64 = 1, slope: f64 = WEDGE_SLOPE_AT, refused: ?diagnostics.Code }{
    .{ .refused = .at_tolerance },
    // The chord alone decides, or the angle
    .{ .slope = 0.999 * WEDGE_SLOPE_AT, .refused = .at_tolerance },
    .{ .chord = 1.01, .refused = .at_tolerance },
    // Neither: the chord on the edges, past them, and the faces not parallel
    .{ .chord = 0.99, .refused = null },
    .{ .chord = 0.99, .slope = 0.999 * WEDGE_SLOPE_AT, .refused = null },
    .{ .chord = 1.01, .slope = 0.999 * WEDGE_SLOPE_AT, .refused = .below_feature_size },
    .{ .slope = 1.001 * WEDGE_SLOPE_AT, .refused = null },
    .{ .chord = 1.01, .slope = 1.001 * WEDGE_SLOPE_AT, .refused = null },
};
/// Two sheets whose faces cross along the x axis (the audit of order and frame,
/// 2026-11-27): one in z = 0, a square with a V notch from its top whose apex lies
/// `NOTCH_APEX` intersection tolerances over the axis; one in y = 0, drawn in (x, z), a
/// rectangle with a notch up from its bottom over x 4..6, so the gap of the faces' line
/// between that notch's sides lies outside it, its middle under the V's apex.
const NOTCH_APEX = [_]f64{ 1, 0.5, 1.5 };
const NOTCH_SHIFTS = [_]Vec3{ vec.ZERO3, .{ 1e5, -2e5, 3e5 } };
/// A corner of an extruded sheet where a narrow side face folds back over its long
/// neighbour within the zone of their shared edge: the sheet's outline, the long side
/// first, the narrow one second, its far end 1.9e-5 over the long side's line (the
/// tolerance 2e-5) and 9e-6 back along it (the zone 1e-5), 64.7° to it: the corner of the
/// nightly's sheet (2026-11-21, bu) and the same at 65° from a round corner.
const FOLDS = [_][4]vec.Vec2{
    .{ .{ 4.5, 2 }, .{ 5.000015276650916, 2 }, .{ 5.00000632455532, 2.000018973665961 }, .{ 4.6552495314720685, 2.114937904693712 } },
    .{ .{ 0, 0 }, .{ 0.5, 0 }, .{ 0.5 - FOLD_RISE / @tan(FOLD_TURN), FOLD_RISE }, .{ 0.15, 0.12 } },
};
const FOLD_RISE: f64 = 1.9e-5;
/// The interior-point tests' squares (the audit of 2026-12-06, G1): their sides, how far
/// out in their frame their corners lie, and the directions they are moved out along. About
/// the frame's origin a 1e-3 square 1.2e5 out summed to -3.8e-6 for +2e-6 and had no
/// interior point.
const INTERIOR_SIDES = [_]f64{ 1e-2, 1e-3, 1e-4 };
const INTERIOR_FAR = [_]f64{ 0, 1e3, 12345.678, 9e4, 123456.789, 3e5 };
const INTERIOR_TOWARD = [_]vec.Vec2{ .{ 1, 1 }, .{ 1, -0.7 }, .{ -0.3, 1 }, .{ -1, -0.9 } };
/// How far a face's plane's origin is moved along the plane, away from the face, in the
/// face-point tests.
const PLANE_ORIGIN_SHIFTS = [_]f64{ 0, 1e3, 1.2e5, 3e5 };
const FOLD_TURN: f64 = 65.0 * std.math.pi / 180.0;
/// Folds past the zone: a narrow side 1.9e-5 or 1.5e-5 over the long side's line at 10°,
/// 45° and 55° to it, back along it by 1.3e-5 to 1.1e-4, lying on the long face over a
/// strip wider than the zone (in degrees, and the rise).
const FOLDS_PAST = [_][2]f64{ .{ 45, 1.9e-5 }, .{ 55, 1.9e-5 }, .{ 10, 1.5e-5 } };
/// How tall the folds are extruded, as the nightly's chain extruded its sheet.
const FOLD_HEIGHT: f64 = 6;
/// The quarter turns about z the folds are tried in.
const QUARTER_TURNS = 4;
/// A box's far corner moved out along its diagonal, off its three edges' lines by these
/// distances, its gap then covering them (`cover.coverBody`): within the tolerance (no
/// gap), at it, find eh's (2.031e-5), and past it to a gap of nearly the zone.
const CORNER_OFFSETS = [_]f64{ 1.5e-5, 2e-5, 2.031e-5, 2.5e-5, 2.9e-5 };
/// The boxes whose far corner is moved: at the origin, and where eh's lay.
const CORNER_BOXES = [_]BoxSpec{ .{ .lo = .{ 0, 0, 0 }, .hi = .{ 1, 1, 1 } }, .{ .lo = .{ 1.5, -0.5, 0 }, .hi = .{ 2.335335, 0.66467, 1.00001 } } };
/// The rigid moves the moved corner is tried under besides in place: a turn and a far
/// shift (the solids fuzzer's, out to 3e5), and the mirrors in each axis.
const CORNER_TURN_AXIS: Vec3 = .{ 1, 2, 3 };
const CORNER_TURN: f64 = 0.3;
const CORNER_FAR: Vec3 = .{ 1e5, -2e5, 3e5 };
/// The test of a vertex whose foot is on a face's loops to rounding (find ku): a unit box
/// whose top's right edge, at x = 1, is lowered `TIED_EDGE_DROP` under the top's plane, and
/// a tetrahedron whose apex stands `TIED_APEX_RISE` over that plane straight over the
/// edge, `TIED_APEX_OUT` beyond it in x: within reach of the plane (2e-5), beyond reach of
/// the edge (2.2e-5 from it), its foot outside the top by the loops and on them to rounding
/// (`canonical.largestBand`, 1.4e-7 here).
const TIED_EDGE_DROP: f64 = 1e-5;
const TIED_APEX_RISE: f64 = 1.2e-5;
const TIED_APEX_OUT: f64 = 1e-8;
/// The bodies of the test of a vertex past a straight edge's end (find kz's review): a
/// box whose edge along x at y = z = 0 has its line's range run `KZ_OVERRUN` past its end
/// vertex (1, 0, 0), within the edge's gap and its vertices' together, `KZ_GAP` each, as the
/// checker allows a curve's end off its vertex along it (find sa), and a second box whose
/// corner (1.000041, -1.9e-5, -1.9e-5) lies 3.74e-5 from the line's end, within a limit of
/// 4e-5 (zone 1e-5), but 4.90e-5 from the vertex, past the edge's segment (4.8e-5, the
/// vertex's gap in it) and its line between its vertices' feet (4e-5), and as far from every
/// other feature of the first box.
const KZ_OVERRUN: f64 = 1.5e-5;
const KZ_GAP: f64 = 8e-6;
const KZ_BOXES = [_]BoxSpec{ .{ .lo = .{ 0, 0, 0 }, .hi = .{ 1, 1, 1 } }, .{ .lo = .{ 1.000041, -1, -1 }, .hi = .{ 2, -1.9e-5, -1.9e-5 } } };
/// The profile of the test of a gapped edge of an indexed face (find kz's review): a
/// regular polygon of `KZ_SIDES` sides (at least `face_edges.INDEXED_AT_LEAST`, so its
/// cap's edges are in trees) about `KZ_CENTRE`, its side nearest +x parallel to the axis
/// it turns about, and a triangle whose corner points at that side's middle from
/// `KZ_EDGE_APART` past it, turned `KZ_TURN` together. That side's cap edge lies between the
/// cap and a cylinder: of no other planar face, so beside `nearest`'s tree only the cap's
/// boundary reads it. Its two vertices and the corner given a gap of `KZ_EDGE_GAP` (the
/// zone): 5.5e-5 apart, past the reach and the corner's gap (5e-5) and within it and both
/// gaps (6e-5), the segment's limit.
const KZ_SIDES = 40;
const KZ_CENTRE: vec.Vec2 = .{ 3, 0 };
const KZ_EDGE_APART: f64 = 5.5e-5;
const KZ_EDGE_GAP: f64 = 1e-5;
const KZ_TURN: f64 = 1.5 * std.math.pi;
/// The tetrahedron's other corners, far from the box.
const TIED_TETRA = [3]Vec3{ .{ 2, 0, 1.5 }, .{ 2, 1, 1.5 }, .{ 1.5, 0.5, 2.5 } };

/// An axis-aligned box from `lo` to `hi`, a void's (faces wound into it) when `void`.
const BoxSpec = struct { lo: Vec3, hi: Vec3, void: bool = false };

/// The boxes as the shells of one body, built by hand (`polyhedron` grades each shell an
/// outer one): a shell of negative volume is a void.
fn boxes(allocator: std.mem.Allocator, specs: []const BoxSpec) !Body {
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var b = try primitives.Builder.init(allocator, tol, .solid, &diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const quads = [6][4]u8{ .{ 0, 3, 2, 1 }, .{ 4, 5, 6, 7 }, .{ 0, 1, 5, 4 }, .{ 1, 2, 6, 5 }, .{ 2, 3, 7, 6 }, .{ 3, 0, 4, 7 } };
    const normals = [6]Vec3{ vec.neg(vec.Z3), vec.Z3, vec.neg(vec.Y3), vec.X3, vec.Y3, vec.neg(vec.X3) };
    const faces = try allocator.alloc(sew.FaceSpec, 6 * specs.len);
    defer allocator.free(faces);
    const edges = try allocator.alloc([4]sew.EdgeSpec, 6 * specs.len);
    defer allocator.free(edges);
    const loops = try allocator.alloc([1]sew.LoopSpec, 6 * specs.len);
    defer allocator.free(loops);
    var vertex_at: std.AutoHashMapUnmanaged(u32, types.VertexIndex) = .empty;
    defer vertex_at.deinit(allocator);
    for (specs, 0..) |spec, k| {
        const lo = spec.lo;
        const hi = spec.hi;
        const corners = [8]Vec3{
            lo,                       .{ hi[0], lo[1], lo[2] }, .{ hi[0], hi[1], lo[2] }, .{ lo[0], hi[1], lo[2] },
            .{ lo[0], lo[1], hi[2] }, .{ hi[0], lo[1], hi[2] }, hi,                       .{ lo[0], hi[1], hi[2] },
        };
        var v: [8]types.VertexIndex = undefined;
        for (corners, 0..) |p, i| {
            // One vertex record per point: boxes sharing a corner share its vertex
            const at = try b.point(p);
            const entry = try vertex_at.getOrPut(allocator, @backingInt(at));
            if (!entry.found_existing) entry.value_ptr.* = try b.vertexAt(at);
            v[i] = entry.value_ptr.*;
        }
        for (quads, normals, 0..) |q, n, f| {
            const i = 6 * k + f;
            var order = q;
            if (spec.void) std.mem.reverse(u8, &order);
            for (0..4) |j| edges[i][j] = try b.straight(v[order[j]], v[order[(j + 1) % 4]]);
            loops[i] = .{.{ .edges = &edges[i] }};
            const out = if (spec.void) vec.neg(n) else n;
            const x = vec.normalized(vec.sub(corners[order[1]], corners[order[0]])).?;
            const facing = try b.facingPlane(geometry.Frame.init(corners[order[0]], x, out), &.{ corners[order[0]], corners[order[1]], corners[order[2]], corners[order[3]] });
            const frame = b.body.geometry.planes.items[facing.surface.index].frame;
            var uv = geometry.Box2.empty;
            for (order) |c| {
                const l = frame.toLocal(corners[c]);
                uv.grow(.{ l[0], l[1] });
            }
            faces[i] = .{ .surface = facing.surface, .same_sense = facing.same_sense, .loops = &loops[i], .uv_box = uv };
        }
    }
    _ = try sew.sew(&b.body, faces, .outer);
    var shells = traverse.Shells.init(&b.body);
    while (try shells.next()) |s| {
        if (try integrals.shellSense(&b.body, s, integrals.placeOf(&b.body), .{}, &diag) < 0) b.body.shell(s).kind = .void;
    }
    return b.body;
}

/// Every rule of the checker passes `body`.
fn expectChecked(body: *const Body) !void {
    var report = try check.run(testing.allocator, body, .global);
    defer report.deinit(testing.allocator);
    if (report.first()) |f| std.debug.print("checker: {f}\n", .{f});
    try testing.expect(report.ok());
}

fn expectSound(body: *const Body) !void {
    try expectChecked(body);
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    overlap.check(testing.allocator, body, .{}, &diag) catch |e| {
        if (diag.first()) |f| std.debug.print("overlap: {f}\n", .{f});
        return e;
    };
}

/// The checker passes `body`, the overlap rules fail it with `code` on an entity of `kind`.
fn expectOverlap(body: *const Body, code: diagnostics.Code, kind: diagnostics.EntityKind) !diagnostics.Finding {
    try expectChecked(body);
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    try testing.expectError(error.NotValid, overlap.check(testing.allocator, body, .{}, &diag));
    const f = diag.first().?;
    try testing.expectEqual(code, f.code);
    try testing.expectEqual(kind, f.entity.kind);
    return f;
}

test "overlap: sound solids pass, a box, a box with a void, a solid in another's void, prisms touching along a line" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var box = try primitives.box(testing.allocator, tol, 1, 2, 3, false, &diag);
    defer box.deinit();
    try expectSound(&box);
    var hollow = try boxes(testing.allocator, &.{ .{ .lo = .{ 0, 0, 0 }, .hi = .{ 4, 4, 4 } }, .{ .lo = .{ 1, 1, 1 }, .hi = .{ 3, 3, 3 }, .void = true } });
    defer hollow.deinit();
    try testing.expectEqual(@as(usize, 2), hollow.counts().shells);
    try expectSound(&hollow);
    // A box in the void of a hollow box, with a void of its own
    var nested = try boxes(testing.allocator, &.{
        .{ .lo = .{ 0, 0, 0 }, .hi = .{ 10, 10, 10 } },
        .{ .lo = .{ 1, 1, 1 }, .hi = .{ 9, 9, 9 }, .void = true },
        .{ .lo = .{ 2, 2, 2 }, .hi = .{ 8, 8, 8 } },
        .{ .lo = .{ 3, 3, 3 }, .hi = .{ 7, 7, 7 }, .void = true },
    });
    defer nested.deinit();
    try expectSound(&nested);
    // The bow tie's prisms: two solids, an edge each on the line they touch along, their
    // diagonal sides two faces in one plane meeting there
    var bow = try primitives.polygon(testing.allocator, tol, &.{ .{ 0, 0 }, .{ 2, 2 }, .{ 2, 0 }, .{ 0, 2 } }, &diag);
    defer bow.deinit();
    var prism = try sweep.extrude(testing.allocator, &bow, .{ 0, 0, 3 }, .{}, &diag);
    defer prism.deinit();
    try testing.expectEqual(@as(usize, 2), prism.counts().shells);
    try expectSound(&prism);
    // Two boxes touching along an edge line, apart elsewhere
    var corner = try boxes(testing.allocator, &.{ .{ .lo = .{ 0, 0, 0 }, .hi = .{ 1, 1, 1 } }, .{ .lo = .{ 1, 1, 0.25 }, .hi = .{ 2, 2, 0.75 } } });
    defer corner.deinit();
    try expectSound(&corner);
}

test "overlap: a shell folded through itself crosses its own faces, which no rule of the checker sees" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // A unit cube whose top is a pyramid with its apex pushed down through the bottom
    const points = [_]Vec3{
        .{ 0, 0, 0 },        .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 },
        .{ 0, 0, 1 },        .{ 1, 0, 1 }, .{ 1, 1, 1 }, .{ 0, 1, 1 },
        .{ 0.5, 0.5, -0.5 },
    };
    const triangles = [_][3]u32{
        .{ 0, 2, 1 }, .{ 0, 3, 2 }, // bottom
        .{ 0, 1, 5 }, .{ 0, 5, 4 }, .{ 1, 2, 6 }, .{ 1, 6, 5 }, // front, right
        .{ 2, 3, 7 }, .{ 2, 7, 6 }, .{ 3, 0, 4 }, .{ 3, 4, 7 }, // back, left
        .{ 4, 5, 8 }, .{ 5, 6, 8 }, .{ 6, 7, 8 }, .{ 7, 4, 8 }, // the roof, inverted
    };
    // The rules see it, and polyhedron, which takes a host's triangles, runs them on what it
    // made: the roof crosses the bottom on the bottom's diagonal edge, two features 0
    // apart, so the rules run where features come nearer than the minimum feature size
    // refuse it (`below_feature_size`, the face they found named); a crossing far from
    // every feature the polyhedron leaves to the caller, as OCCT's makers do
    try testing.expectError(error.Degenerate, primitives.polyhedron(testing.allocator, tol, &points, &triangles, &diag));
    try testing.expectEqual(.below_feature_size, diag.first().?.code);
    try testing.expectEqual(.face, diag.first().?.entity.kind);
}

test "overlap: two solids crossing, and two lying on each other over part of a face" {
    var crossing = try boxes(testing.allocator, &.{ .{ .lo = .{ 0, 0, 0 }, .hi = .{ 2, 2, 2 } }, .{ .lo = .{ 1, 1, 1 }, .hi = .{ 3, 3, 3 } } });
    defer crossing.deinit();
    _ = try expectOverlap(&crossing, .faces_intersect, .face);
    // Side by side, the second slid half a unit along y: the faces on x = 1 cover a region
    // together (and the second's side at y = 0.5 meets the first's face inside it)
    var lying = try boxes(testing.allocator, &.{ .{ .lo = .{ 0, 0, 0 }, .hi = .{ 1, 1, 1 } }, .{ .lo = .{ 1, 0.5, 0 }, .hi = .{ 2, 1.5, 1 } } });
    defer lying.deinit();
    _ = try expectOverlap(&lying, .faces_intersect, .face);
    // Stacked exactly, sharing a whole face but no edge record: the two faces on z = 1
    var stacked = try boxes(testing.allocator, &.{ .{ .lo = .{ 0, 0, 0 }, .hi = .{ 1, 1, 1 } }, .{ .lo = .{ 0.25, 0.25, 1 }, .hi = .{ 0.75, 0.75, 2 } } });
    defer stacked.deinit();
    _ = try expectOverlap(&stacked, .faces_intersect, .face);
}

test "overlap: a solid inside another, a void outside every solid, a void inside a void" {
    var inside = try boxes(testing.allocator, &.{ .{ .lo = .{ 0, 0, 0 }, .hi = .{ 4, 4, 4 } }, .{ .lo = .{ 1, 1, 1 }, .hi = .{ 2, 2, 2 } } });
    defer inside.deinit();
    var f = try expectOverlap(&inside, .shell_overlaps, .shell);
    try testing.expectEqual(@as(f64, 1), f.measured);
    try testing.expectEqual(@as(f64, 0), f.threshold);
    var outside = try boxes(testing.allocator, &.{ .{ .lo = .{ 0, 0, 0 }, .hi = .{ 1, 1, 1 } }, .{ .lo = .{ 3, 0, 0 }, .hi = .{ 4, 1, 1 }, .void = true } });
    defer outside.deinit();
    f = try expectOverlap(&outside, .shell_overlaps, .shell);
    try testing.expectEqual(@as(f64, 0), f.measured);
    try testing.expectEqual(@as(f64, 1), f.threshold);
    var twice = try boxes(testing.allocator, &.{
        .{ .lo = .{ 0, 0, 0 }, .hi = .{ 10, 10, 10 } },
        .{ .lo = .{ 1, 1, 1 }, .hi = .{ 9, 9, 9 }, .void = true },
        .{ .lo = .{ 2, 2, 2 }, .hi = .{ 8, 8, 8 }, .void = true },
    });
    defer twice.deinit();
    _ = try expectOverlap(&twice, .shell_overlaps, .shell);
}

test "overlap: a shell's winding number is 1 inside a solid, −1 in a void's cavity, 0 outside, a half on a face" {
    var hollow = try boxes(testing.allocator, &.{ .{ .lo = .{ 0, 0, 0 }, .hi = .{ 4, 4, 4 } }, .{ .lo = .{ 1, 1, 1 }, .hi = .{ 3, 3, 3 }, .void = true } });
    defer hollow.deinit();
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var shells: [2]types.ShellIndex = undefined;
    var it = traverse.Shells.init(&hollow);
    var n: usize = 0;
    while (try it.next()) |s| : (n += 1) shells[n] = s;
    const outer = if (hollow.shell(shells[0]).kind == .outer) shells[0] else shells[1];
    const cavity = if (outer == shells[0]) shells[1] else shells[0];
    var triangles = try overlap.FaceTriangles.build(testing.allocator, &hollow, &shells, &diag);
    defer triangles.deinit(testing.allocator);
    try testing.expectApproxEqAbs(@as(f64, 1), try overlap.winding(&hollow, &triangles, outer, .{ 2, 2, 2 }, &diag), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, -1), try overlap.winding(&hollow, &triangles, cavity, .{ 2, 2, 2 }, &diag), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 0), try overlap.winding(&hollow, &triangles, cavity, .{ 0.5, 0.5, 0.5 }, &diag), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 0), try overlap.winding(&hollow, &triangles, outer, .{ 5, 2, 2 }, &diag), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 0.5), try overlap.winding(&hollow, &triangles, outer, .{ 4, 2, 2 }, &diag), 1e-12);
}

test "overlap: a face whose loop crosses itself has no triangles for the winding number, named" {
    // A bow tie: the unit square's corners taken across, its sides crossing at the middle
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.Builder.init(testing.allocator, tol, .sheet, &diag);
    defer b.deinit();
    defer b.body.deinit();
    const corners = [4]Vec3{ .{ 0, 0, 0 }, .{ 1, 1, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } };
    var v: [4]types.VertexIndex = undefined;
    for (corners, 0..) |p, i| v[i] = try b.vertexAt(try b.point(p));
    var edges: [4]sew.EdgeSpec = undefined;
    for (0..4) |i| edges[i] = try b.straight(v[i], v[(i + 1) % 4]);
    const loops = [1]sew.LoopSpec{.{ .edges = &edges }};
    const facing = try b.facingPlane(geometry.Frame.init(corners[0], vec.X3, vec.Z3), &corners);
    const faces = [1]sew.FaceSpec{.{ .surface = facing.surface, .same_sense = facing.same_sense, .loops = &loops, .uv_box = .{ .min = .{ 0, 0 }, .max = .{ 1, 1 } } }};
    const sheet = try sew.sew(&b.body, &faces, .sheet);
    try testing.expectError(error.NotValid, overlap.FaceTriangles.build(testing.allocator, &b.body, &.{sheet}, &diag));
    try testing.expectEqual(diagnostics.Code.not_simple, diag.first().?.code);
    try testing.expectEqual(diagnostics.EntityKind.face, diag.first().?.entity.kind);
}

test "overlap: faces meeting at a merged vertex touch within its gap, its edges reaching as far as their ends' gaps" {
    // A box and a plate 1.95e-4 apart at an intersection tolerance of 2e-4 (the plate's
    // zone 1e-4), their left faces 2.05e-4 apart, united as the boolean did until it
    // refused them (2026-11-14, the merged crossing in an edge's end strip), as placed and
    // moved whole far out. A vertex merged between them has a gap of 9.75e-5: the box's
    // top edge from it lies in the plate's left plane within the tolerance and that gap,
    // and the rule measured its far end against the plate's left face's boundary with the
    // tolerance alone (2.27e-4, not near); moved, a face's edge from the vertex lies in
    // its neighbour's plane by the vertex's gap, and the rule did not give the vertex's
    // own end that gap
    for ([_][]const u8{ @embedFile("../fixtures/strip_union.json"), @embedFile("../fixtures/strip_union_moved.json") }) |text| {
        var body = try @import("../io/body_json.zig").load(testing.allocator, text);
        defer body.deinit();
        // Written before an edge's distance off its faces was recorded
        cover.tests.recordOff(&body);
        try expectSound(&body);
    }
}

test "overlap: two voids of one solid sharing a corner are a pinch; two solids sharing one pass" {
    // research/manifold-parity.md (2026-11-14): shells of one solid touch nowhere
    var voids = try boxes(testing.allocator, &.{
        .{ .lo = .{ 0, 0, 0 }, .hi = .{ 6, 6, 6 } },
        .{ .lo = .{ 1, 1, 1 }, .hi = .{ 3, 3, 3 }, .void = true },
        .{ .lo = .{ 3, 3, 3 }, .hi = .{ 5, 5, 5 }, .void = true },
    });
    defer voids.deinit();
    try expectChecked(&voids);
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    try testing.expectError(error.Degenerate, overlap.check(testing.allocator, &voids, .{}, &diag));
    try testing.expectEqual(diagnostics.Code.pinched, diag.first().?.code);
    try testing.expectEqual(diagnostics.EntityKind.shell, diag.first().?.entity.kind);
    var solids = try boxes(testing.allocator, &.{ .{ .lo = .{ 0, 0, 0 }, .hi = .{ 1, 1, 1 } }, .{ .lo = .{ 1, 1, 1 }, .hi = .{ 2, 2, 2 } } });
    defer solids.deinit();
    try expectSound(&solids);
}

test "overlap: two faces of one solid back to back in one plane over a region are a pinch; facing one way, or of two solids, they lie on each other" {
    // A void whose top lies in its outer shell's top: the floor between them no thickness,
    // the solid touching itself over an area (find dr's fin, two shells); before, the two
    // faces lay on each other (`faces_intersect`), as faces of two solids still do
    var void_on_top = try boxes(testing.allocator, &.{
        .{ .lo = .{ 0, 0, 0 }, .hi = .{ 6, 6, 6 } },
        .{ .lo = .{ 1, 1, 4 }, .hi = .{ 3, 3, 6 }, .void = true },
    });
    defer void_on_top.deinit();
    try expectChecked(&void_on_top);
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    try testing.expectError(error.Degenerate, overlap.check(testing.allocator, &void_on_top, .{}, &diag));
    try testing.expectEqual(diagnostics.Code.pinched, diag.first().?.code);
    try testing.expectEqual(diagnostics.EntityKind.shell, diag.first().?.entity.kind);
    // Two solids stacked, a face of each on the other's: back to back, of two solids
    var stacked = try boxes(testing.allocator, &.{ .{ .lo = .{ 0, 0, 0 }, .hi = .{ 2, 2, 1 } }, .{ .lo = .{ 0.5, 0.5, 1 }, .hi = .{ 1.5, 1.5, 2 } } });
    defer stacked.deinit();
    _ = try expectOverlap(&stacked, .faces_intersect, .face);
    // Two solids one inside the other, their bottoms in one plane facing one way
    var nested = try boxes(testing.allocator, &.{ .{ .lo = .{ 0, 0, 0 }, .hi = .{ 4, 4, 4 } }, .{ .lo = .{ 1, 1, 0 }, .hi = .{ 2, 2, 1 } } });
    defer nested.deinit();
    _ = try expectOverlap(&nested, .faces_intersect, .face);
}

test "overlap: features nearer than twice the tolerance that do not meet are warned of; a box has none" {
    // research/consistent-tolerances.md, T3: the minimum feature size a boolean reaching
    // both needs is twice its reach; valid bodies may come nearer, and say so. A flat
    // tetrahedron's opposite edges 1.5e-5 apart, a plate 3e-5 thick
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // Wound outward: the lower edge's faces face down, the upper's up
    var tetra = try primitives.polyhedron(testing.allocator, tol, &.{ .{ -1, 0, 0 }, .{ 1, 0, 0 }, .{ 0, -1, 1.5e-5 }, .{ 0, 1, 1.5e-5 } }, &.{ .{ 0, 1, 2 }, .{ 0, 3, 1 }, .{ 2, 1, 3 }, .{ 0, 2, 3 } }, &diag);
    defer tetra.deinit();
    try overlap.check(testing.allocator, &tetra, .{}, &diag);
    try testing.expectEqual(@as(usize, 1), diag.warnings());
    const w = diag.findings.items[0];
    try testing.expectEqual(diagnostics.Code.features_near, w.code);
    try testing.expectEqual(diagnostics.EntityKind.edge, w.entity.kind);
    try testing.expectApproxEqAbs(@as(f64, 1.5e-5), w.measured, 1e-12);
    diag.clear();
    var plate = try boxes(testing.allocator, &.{.{ .lo = .{ 0, 0, 0 }, .hi = .{ 10, 10, 3e-5 } }});
    defer plate.deinit();
    try overlap.check(testing.allocator, &plate, .{}, &diag);
    try testing.expectEqual(@as(usize, 1), diag.warnings());
    try testing.expectApproxEqAbs(@as(f64, 3e-5), diag.findings.items[0].measured, 1e-12);
    diag.clear();
    var box = try primitives.box(testing.allocator, tol, 1, 2, 3, false, &diag);
    defer box.deinit();
    try overlap.check(testing.allocator, &box, .{}, &diag);
    try testing.expectEqual(@as(usize, 0), diag.findings.items.len);
}

/// Fold `outline` as drawn, its narrow side first or second, turned by `quarter` quarter
/// turns about z and mirrored in x or not (turned round, so it still runs counter-
/// clockwise and the same side comes first).
fn placedOutline(outline: [4]vec.Vec2, narrow_first: bool, quarter: usize, mirrored: bool) [4]vec.Vec2 {
    const drawn: [4]vec.Vec2 = if (narrow_first) .{ outline[1], outline[2], outline[3], outline[0] } else outline;
    const order: [4]usize = if (mirrored) .{ 1, 0, 3, 2 } else .{ 0, 1, 2, 3 };
    var points: [4]vec.Vec2 = undefined;
    for (&points, order) |*p, from| {
        var q: vec.Vec2 = .{ if (mirrored) -drawn[from][0] else drawn[from][0], drawn[from][1] };
        for (0..quarter) |_| {
            const turned: vec.Vec2 = .{ -q[1], q[0] };
            q = turned;
        }
        p.* = q;
    }
    return points;
}

test "overlap: a narrow side face folded within the zone of its neighbour's edge covers no region of it, and the face past the fold touching the neighbour along the fold's far edge is a pinch, whichever face comes first, turned or mirrored" {
    // The nightly's find (2026-11-21, bu): a sheet's corner where a side 2.1e-5 long
    // leaves a long one at 64.7°, its far end 1.9e-5 over the long side's line and 9e-6
    // back along it. Extruded, the narrow side face lies in the long one's plane (both its
    // edges within the tolerance of it) and the long one does not lie in the narrow one's;
    // the overlay of the two was taken in the first face's plane, so with the narrow face
    // first the long face, flattened 64.7° into its plane, covered it (`faces_intersect`),
    // and with the long face first the narrow one was a strip within the zone of their
    // shared edge, no region. The plane that holds both decides (`planar_faces.Holder`).
    // The face after the fold has its edge at the fold's far end 1.9e-5 from the long
    // face's plane, over it, and 2.1e-5 from its boundary, past the intersection
    // tolerance: the solid touches itself along that edge, a pinch (in OCCT's terms a
    // vertex within the tolerance of a face it does not bound). That edge and the long
    // face's at the corner are at one place along the two faces' line at both ends, and
    // the rules asked only the gaps the marks' order across the line left, two diagonals
    // between the edges, each on both boundaries by its middle, so the prism was called
    // sound; every pair of a place asked (`planar_faces.meet`, as the paves ask them since
    // dv; fo), the far edge is asked too. Refused `pinched` in every order, turned and
    // mirrored; covering a region together, the narrow and the long face would be
    // `below_feature_size` (`faces_intersect`, which the rules name before a pinch)
    for (FOLDS) |outline| for ([_]bool{ false, true }) |narrow_first| for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("narrow side first {}, {d} quarter turns, mirrored {}\n", .{ narrow_first, quarter, mirrored });
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const points = placedOutline(outline, narrow_first, quarter, mirrored);
        var sheet = try primitives.polygon(testing.allocator, tol, &points, &diag);
        defer sheet.deinit();
        try testing.expectError(error.Degenerate, sweep.extrude(testing.allocator, &sheet, .{ 0, 0, FOLD_HEIGHT }, .{}, &diag));
        try testing.expectEqual(diagnostics.Code.pinched, diag.first().?.code);
    };
}

test "overlap: a narrow side face folded back over its neighbour past the zone is swept into no solid, refused below the feature size whichever face comes first, turned or mirrored" {
    // The folds the narrow face covers its neighbour in past the zone, in the plane that
    // holds both: features of the sheet nearer than the minimum feature size, a solid's
    // faces lying on each other over a strip wider than the zone. The sweep refuses them
    // as the boolean refuses such a result (`overlap.nearRules`); the nightly's sheet
    // (2026-11-21, bu) had one at its other corner, a side 3.8e-5 long 31.8° off its
    // neighbour, its far end 2e-5 over that neighbour's line
    for (FOLDS_PAST) |fold| for ([_]bool{ false, true }) |narrow_first| for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("{d}° and {e} over, narrow side first {}, {d} quarter turns, mirrored {}\n", .{ fold[0], fold[1], narrow_first, quarter, mirrored });
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const outline = [4]vec.Vec2{ .{ 0, 0 }, .{ 0.5, 0 }, .{ 0.5 - fold[1] / @tan(fold[0] * std.math.pi / 180.0), fold[1] }, .{ 0.15, 0.12 } };
        const points = placedOutline(outline, narrow_first, quarter, mirrored);
        var sheet = try primitives.polygon(testing.allocator, tol, &points, &diag);
        defer sheet.deinit();
        try testing.expectError(error.Degenerate, sweep.extrude(testing.allocator, &sheet, .{ 0, 0, FOLD_HEIGHT }, .{}, &diag));
        try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
    };
}

test "overlap: a vertex its gap covers at its edges' lines to rounding is on its own faces by record, not at the tolerance (find eh)" {
    // Find eh (the locus_solids session on 4e969adf): a union the boolean made, whose
    // vertex lay 2.031e-5 from both edges it ends on its face, at a reach of 2.031e-5:
    // `cover.coverLine` gives a vertex off its edge's line the gap that covers the
    // distance less D27's band. The rules measured the vertex against its own face's
    // boundary and refused it there (`at_tolerance`). A vertex of a face is on it by
    // record (`planar_faces.VertexOf`): sound in place, moved far and mirrored, the corner
    // within the tolerance of its edges or covered past it
    for (CORNER_BOXES) |spec| for (CORNER_OFFSETS) |offset| {
        errdefer std.debug.print("box to {any}, corner off its edges by {e}\n", .{ spec.hi, offset });
        var body = try boxes(testing.allocator, &.{spec});
        defer body.deinit();
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        for (body.vertices.items, 0..) |v, i| {
            const p = body.point(.of(i));
            if (v.tombstone or p[0] != spec.hi[0] or p[1] != spec.hi[1] or p[2] != spec.hi[2]) continue;
            // Along the diagonal, off each edge's line by √(2/3) of the move
            const by = offset * @sqrt(1.5) / @sqrt(3.0);
            body.geometry.points.items[@backingInt(v.point)] = vec.add(spec.hi, .{ by, by, by });
            // Its edges' ranges ending at its projection on their lines, as an edit of an
            // edge's ends sets them (`simplify`'s `rebase`)
            for (body.edges.items) |*e| {
                if (e.flags.tombstone) continue;
                const line = body.geometry.curve(e.curve).line;
                if (e.start == types.VertexIndex.of(i)) e.t0 = line.project(body.point(e.start));
                if (e.end == types.VertexIndex.of(i)) e.t1 = line.project(body.point(e.end));
            }
        }
        try cover.coverBody(&body, .declared, &diag);
        try expectSound(&body);
        const far = mat.Affine.translate(CORNER_FAR).compose(&mat.Affine.rotate(vec.normalized(CORNER_TURN_AXIS).?, CORNER_TURN));
        const moves = [_]mat.Affine{ far, mat.Affine.mirror(vec.X3), mat.Affine.mirror(vec.Y3), mat.Affine.mirror(vec.Z3) };
        for (moves, 0..) |move, k| {
            errdefer std.debug.print("move {d}\n", .{k});
            var moved = try transform.transform(testing.allocator, &body, &move, .{}, &diag);
            defer moved.deinit();
            try expectSound(&moved);
        }
    };
}

/// The sheet in z = 0 with the V notch whose apex is `apex` over the x axis, and the sheet
/// in y = 0 with the notch up from its bottom (`NOTCH_APEX`), each mirrored in x = 0 when
/// `mirrored` and moved by `shift`.
fn notchedSheets(apex: f64, mirrored: bool, shift: Vec3, diag: *Diagnostics) ![2]Body {
    const level = [_]vec.Vec2{ .{ 0, -5 }, .{ 10, -5 }, .{ 10, 5 }, .{ 5.5, 5 }, .{ 5, apex }, .{ 4.5, 5 }, .{ 0, 5 } };
    const upright = [_]vec.Vec2{ .{ -1, -1 }, .{ 4, -1 }, .{ 4, 0.5 }, .{ 6, 0.5 }, .{ 6, -1 }, .{ 11, -1 }, .{ 11, 1 }, .{ -1, 1 } };
    // (x, y, 0) to (x, 0, y), exactly; then the mirror and the move
    const stand: mat.Affine = .{ .linear = .{ 1, 0, 0, 0, 0, 1, 0, 1, 0 } };
    var place = mat.Affine.translate(shift);
    if (mirrored) place = place.compose(&mat.Affine.mirror(vec.X3));
    var sheets: [2]Body = undefined;
    for ([2][]const vec.Vec2{ &level, &upright }, [2]mat.Affine{ place, place.compose(&stand) }, &sheets, 0..) |points, map, *sheet, k| {
        var drawn = try primitives.polygon(testing.allocator, tol, points, diag);
        defer drawn.deinit();
        sheet.* = transform.transform(testing.allocator, &drawn, &map, .{}, diag) catch |err| {
            if (k == 1) sheets[0].deinit();
            return err;
        };
    }
    return sheets;
}

test "overlap: two faces' shared pieces are found alike whichever face comes first, a gap's middle at one's boundary to rounding and outside the other" {
    // The audit of order and frame, 2026-11-27: `planar_faces.meet` judged a gap between
    // two marks on the faces' line by its middle in the first face, then in the second;
    // the middle the tolerance to rounding from the first's boundary (the V's apex) was
    // refused (`at_tolerance`) though it lies clearly outside the second (in its notch),
    // which settles it whatever the first says, and the other way round the pieces were
    // found. Both faces are placed before either decides, as the paves' `placeInBoth`
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const planar_faces = @import("../intersect/planar_faces.zig");
    const Smooth = @import("../topology/smooth.zig").Smooth;
    const f = types.FaceIndex.of(0);
    for (NOTCH_APEX) |apex| for ([_]bool{ false, true }) |mirrored| for (NOTCH_SHIFTS) |shift| {
        errdefer std.debug.print("apex {d} tolerances over the line, mirrored {}, moved {any}\n", .{ apex, mirrored, shift });
        var sheets = try notchedSheets(apex * tol.xsect, mirrored, shift, &diag);
        defer for (&sheets) |*sheet| sheet.deinit();
        var counts: [2]usize = undefined;
        for ([2][2]*const Body{ .{ &sheets[0], &sheets[1] }, .{ &sheets[1], &sheets[0] } }, &counts) |order, *count| {
            var pieces: std.ArrayList(planar_faces.Piece) = .empty;
            defer pieces.deinit(testing.allocator);
            var band: planar_faces.Band = .{};
            var smooth: [2]Smooth = undefined;
            for (&smooth, order) |*s, sheet| s.* = try Smooth.init(testing.allocator, sheet);
            defer for (&smooth) |*s| s.deinit(testing.allocator);
            const relation = try planar_faces.meet(testing.allocator, order[0], &smooth[0], f, order[1], &smooth[1], f, tol, &band, &pieces, &diag);
            try testing.expect(relation == .crossing);
            count.* = pieces.items.len;
        }
        try testing.expectEqual(counts[0], counts[1]);
        try testing.expectEqual(@as(usize, 2), counts[0]);
    };
}

/// The total area of the outer cycles of the overlay of face `f` alone, in its own plane's
/// frame (`planar_faces.addFace`, as `coplanarOverlap` reads a face).
fn overlaidArea(body: *const Body, f: types.FaceIndex, diag: *Diagnostics) !f64 {
    const planar_faces = @import("../intersect/planar_faces.zig");
    const overlay_mod = @import("../sketch/overlay.zig");
    var o = overlay_mod.Overlay.init(testing.allocator, body.tol);
    defer o.deinit();
    _ = try o.addInput();
    try planar_faces.addFace(&o, body, f, planar_faces.frameOf(body, f).?, diag);
    try o.run();
    var area: f64 = 0;
    for (o.cycles.items) |c| if (c.area > 0) {
        area += c.area;
    };
    return area;
}

test "overlap: a planar face with an arc is not overlaid in the plane of a face at an angle to it, where its circle is no circle (find is)" {
    // Find is: a lens's cap read in its flat side's plane (every edge within reach of it),
    // its arc's circle flattened there as it stood, its centre moved onto the side's plane
    // and its radius kept, the ends off it: the two faces read covering a region together
    // in place and differing by their order with the circle's seam inside the lens. A
    // circle the frame's plane is not parallel to is an ellipse there, or a segment square
    // to it, which the overlay does not hold (M5): refused, never made up. The major
    // segment of the H1 test below, extruded: its cap in its chord's side's frame
    const s: f64 = @sqrt(3.0) / 2.0;
    const outline = [_]@import("../sketch/overlay.zig").InputEdge{
        .{ .a = .{ s, 0.5 }, .b = .{ -s, 0.5 } },
        .{ .a = .{ -s, 0.5 }, .b = .{ s, 0.5 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } },
    };
    const planar_faces = @import("../intersect/planar_faces.zig");
    const overlay_mod = @import("../sketch/overlay.zig");
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sheet = try @import("../sketch/boolean.zig").evenOddEdges(testing.allocator, tol, &.{&outline}, &diag);
    defer sheet.deinit();
    var solid = try sweep.extrude(testing.allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer solid.deinit();
    var cap: ?types.FaceIndex = null;
    var side: ?geometry.Frame = null;
    for (solid.faces.items, 0..) |face, i| {
        if (face.flags.tombstone or face.surface.kind != .plane) continue;
        const frame = solid.geometry.planes.items[face.surface.index].frame;
        if (@abs(frame.z[2]) > 0.5) cap = types.FaceIndex.of(i) else side = frame;
    }
    var o = overlay_mod.Overlay.init(testing.allocator, tol);
    defer o.deinit();
    _ = try o.addInput();
    try testing.expectError(error.NotImplemented, planar_faces.addFace(&o, &solid, cap.?, side.?, &diag));
    // In its own plane, an arc as before
    var own = overlay_mod.Overlay.init(testing.allocator, tol);
    defer own.deinit();
    _ = try own.addInput();
    try planar_faces.addFace(&own, &solid, cap.?, planar_faces.frameOf(&solid, cap.?).?, &diag);
}

test "overlap: a planar face with an arc is overlaid as itself mirrored in x, y or z, turned and moved far out" {
    // The audit of 2026-12-06, H1: `planar_faces.addFace` took an arc's sense against its
    // plane's `frame.z`, not against `x × y` (`Frame.turn`), which the overlay's
    // coordinates `(p·x, p·y)` turn about: a mirror leaves the frame left-handed, and the
    // mirrored cap of a major segment of the unit disc (240° of arc over the chord
    // y = 0.5), extruded, was overlaid as the whole disc, its arc run the other way round
    // between its ends. Every planar face, its area as made, whatever the move.
    const s: f64 = @sqrt(3.0) / 2.0;
    const outline = [_]@import("../sketch/overlay.zig").InputEdge{
        .{ .a = .{ s, 0.5 }, .b = .{ -s, 0.5 } },
        .{ .a = .{ -s, 0.5 }, .b = .{ s, 0.5 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } },
    };
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sheet = try @import("../sketch/boolean.zig").evenOddEdges(testing.allocator, tol, &.{&outline}, &diag);
    defer sheet.deinit();
    var solid = try sweep.extrude(testing.allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer solid.deinit();
    // The 240° sector and the triangle to the chord; the chord's side face, √3 by 1
    const segment: f64 = std.math.pi * 2.0 / 3.0 + s * 0.5;
    var made: std.ArrayList(f64) = .empty;
    defer made.deinit(testing.allocator);
    var caps: usize = 0;
    for (solid.faces.items, 0..) |face, i| {
        if (face.flags.tombstone or face.surface.kind != .plane) continue;
        const area = try overlaidArea(&solid, types.FaceIndex.of(i), &diag);
        const cap = @abs(solid.geometry.planes.items[face.surface.index].frame.z[2]) > 0.5;
        try testing.expectApproxEqAbs(if (cap) segment else 2 * s, area, 1e-9);
        if (cap) caps += 1;
        try made.append(testing.allocator, area);
    }
    try testing.expectEqual(@as(usize, 2), caps);
    const far = mat.Affine.translate(.{ 3e5, -2e5, 1e5 });
    const turned = mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.7);
    const moves = [_]mat.Affine{
        mat.Affine.mirror(vec.X3),
        mat.Affine.mirror(vec.Y3),
        mat.Affine.mirror(vec.Z3),
        turned,
        turned.compose(&mat.Affine.mirror(vec.X3)),
        far.compose(&mat.Affine.mirror(vec.Y3)),
    };
    for (moves, 0..) |move, m| {
        var moved = try transform.transform(testing.allocator, &solid, &move, .{}, &diag);
        defer moved.deinit();
        var k: usize = 0;
        for (moved.faces.items, 0..) |face, i| {
            if (face.flags.tombstone or face.surface.kind != .plane) continue;
            const area = try overlaidArea(&moved, types.FaceIndex.of(i), &diag);
            errdefer std.debug.print("move {d}, face {d}: overlaid area {d}, as made {d}\n", .{ m, i, area, made.items[k] });
            // Far out the coordinates' rounding is 3e5 times larger
            try testing.expectApproxEqAbs(made.items[k], area, 1e-6);
            k += 1;
        }
        try testing.expectEqual(made.items.len, k);
    }
}

/// The frames the interior-point tests take their rings in: the world's, a mirrored one
/// (left-handed: `y` reversed) and one turned and far.
fn interiorFrames() [3]geometry.Frame {
    const turned = vec.normalized(.{ 1, 2, 3 }).?;
    return .{
        geometry.Frame.world,
        .{ .origin = vec.ZERO3, .x = vec.X3, .y = vec.neg(vec.Y3), .z = vec.Z3 },
        geometry.Frame.fromAxis(.{ 3e5, -2e5, 1e5 }, turned),
    };
}

/// Whether `p`, in `frame`'s plane, lies strictly inside the square `side` wide whose corner
/// is at `at` in the frame's coordinates, and outside the box `hole` (min, max) when given.
fn insideSquare(frame: geometry.Frame, p: Vec3, at: vec.Vec2, side: f64, hole: ?[2]vec.Vec2) bool {
    const l = frame.toLocal(p);
    const in_square = l[0] > at[0] and l[0] < at[0] + side and l[1] > at[1] and l[1] < at[1] + side;
    const h = hole orelse return in_square;
    const in_hole = l[0] >= h[0][0] and l[0] <= h[1][0] and l[1] >= h[0][1] and l[1] <= h[1][1];
    return in_square and !in_hole;
}

test "overlap: a small square far from its frame's origin has interior points inside it, as near it, either way round, in a mirrored and a far frame" {
    for (interiorFrames(), 0..) |frame, fi| for (INTERIOR_SIDES) |side| for (INTERIOR_FAR) |far| for (INTERIOR_TOWARD) |toward| {
        errdefer std.debug.print("frame {d}: side {d} at {d} along ({d}, {d})\n", .{ fi, side, far, toward[0], toward[1] });
        const at: vec.Vec2 = .{ far * toward[0], far * toward[1] };
        const ccw = [_]vec.Vec2{ at, .{ at[0] + side, at[1] }, .{ at[0] + side, at[1] + side }, .{ at[0], at[1] + side } };
        const starts = [_]u32{ 0, 4 };
        for (0..2) |way| {
            var points = ccw;
            if (way == 1) std.mem.reverse(vec.Vec2, &points);
            const p = (try overlap.interiorPoint(testing.allocator, frame, &points, &starts, &.{})) orelse return error.TestNoInteriorPoint;
            try testing.expect(insideSquare(frame, p, at, side, null));
            // The rings are given back as they came
            for (points, 0..) |q, k| try testing.expectEqual(if (way == 1) ccw[3 - k] else ccw[k], q);
            var all: std.ArrayList(Vec3) = .empty;
            defer all.deinit(testing.allocator);
            try overlap.interiorPoints(testing.allocator, frame, &points, &starts, &.{}, &all);
            try testing.expect(all.items.len > 0);
            for (all.items) |q| try testing.expect(insideSquare(frame, q, at, side, null));
        }
    };
}

test "overlap: a square with a hole far out has its interior points in the region, not the hole, the hole listed first or last" {
    for (interiorFrames(), 0..) |frame, fi| for (INTERIOR_FAR) |far| {
        errdefer std.debug.print("frame {d}: {d} out\n", .{ fi, far });
        const side = 1e-2;
        const at: vec.Vec2 = .{ far, -far };
        const outer = [_]vec.Vec2{ at, .{ at[0] + side, at[1] }, .{ at[0] + side, at[1] + side }, .{ at[0], at[1] + side } };
        // A hole over the middle, clockwise
        const lo: vec.Vec2 = .{ at[0] + 0.2 * side, at[1] + 0.2 * side };
        const hi: vec.Vec2 = .{ at[0] + 0.8 * side, at[1] + 0.8 * side };
        const hole = [_]vec.Vec2{ lo, .{ lo[0], hi[1] }, hi, .{ hi[0], lo[1] } };
        const starts = [_]u32{ 0, 4, 8 };
        for ([_][8]vec.Vec2{ outer ++ hole, hole ++ outer }) |given| {
            var points = given;
            var all: std.ArrayList(Vec3) = .empty;
            defer all.deinit(testing.allocator);
            try overlap.interiorPoints(testing.allocator, frame, &points, &starts, &.{}, &all);
            try testing.expect(all.items.len > 0);
            for (all.items) |q| try testing.expect(insideSquare(frame, q, at, side, .{ lo, hi }));
        }
    };
}

test "overlap: a ring of no area, a slit out and back, has no interior point, near or far" {
    for (INTERIOR_FAR) |far| {
        var points = [_]vec.Vec2{ .{ far, far }, .{ far + 1, far }, .{ far + 2, far }, .{ far + 1, far } };
        const starts = [_]u32{ 0, 4 };
        try testing.expectEqual(@as(?Vec3, null), try overlap.interiorPoint(testing.allocator, geometry.Frame.world, &points, &starts, &.{}));
    }
}

test "overlap: a small box's faces have a point inside each, their planes' origins moved far along them, the box turned, mirrored and far" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var made = try primitives.box(testing.allocator, tol, 1e-3, 2e-3, 1.5e-3, false, &diag);
    defer made.deinit();
    const turn = mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.7);
    const moves = [_]mat.Affine{
        mat.Affine.translate(vec.ZERO3),
        turn,
        mat.Affine.mirror(vec.X3),
        mat.Affine.mirror(vec.Y3),
        mat.Affine.mirror(vec.Z3),
        mat.Affine.translate(.{ 3e5, -3e5, 3e5 }),
        mat.Affine.translate(.{ 3e5, -3e5, 3e5 }).compose(&turn.compose(&mat.Affine.mirror(vec.Y3))),
    };
    for (moves, 0..) |move, m| for (PLANE_ORIGIN_SHIFTS) |shift| {
        errdefer std.debug.print("move {d}, planes' origins moved {d}\n", .{ m, shift });
        var box = try transform.transform(testing.allocator, &made, &move, .{}, &diag);
        defer box.deinit();
        // Each plane's origin moved along the plane, away from its face: the same plane
        for (box.geometry.planes.items) |*plane| {
            const f = plane.frame;
            plane.frame.origin = vec.add(f.origin, vec.add(vec.scale(f.x, shift), vec.scale(f.y, -0.6 * shift)));
        }
        var report = try check.run(testing.allocator, &box, .global);
        defer report.deinit(testing.allocator);
        try testing.expect(report.ok());
        const centre = move.point(.{ 0.5e-3, 1e-3, 0.75e-3 });
        for (box.faces.items, 0..) |face, i| {
            if (face.flags.tombstone) continue;
            const f = types.FaceIndex.of(i);
            for ([_]?Vec3{ try overlap.facePoint(testing.allocator, &box, f, &diag), try overlap.pointInside(testing.allocator, &box, f, &diag) }) |found| {
                const p = found orelse return error.TestNoFacePoint;
                // On the face's plane, within the box's half-diagonal of its centre
                const frame = box.geometry.planes.items[face.surface.index].frame;
                try testing.expect(@abs(vec.dot(vec.sub(p, frame.origin), frame.z)) <= tol.zone);
                try testing.expect(vec.distance(p, centre) < vec.length(.{ 0.5e-3, 1e-3, 0.75e-3 }));
            }
        }
    };
}

/// The box and the tetrahedron of `TIED_EDGE_DROP` as two shells of one body, the apex at
/// `TIED_APEX_OUT` beyond the edge in x (`out`).
fn tiedApexBody(allocator: std.mem.Allocator, out: f64) !Body {
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var b = try primitives.Builder.init(allocator, tol, .solid, &diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const low = 1 - TIED_EDGE_DROP;
    const points = [_]Vec3{
        .{ 0, 0, 0 },                          .{ 1, 0, 0 },   .{ 1, 1, 0 },   .{ 0, 1, 0 },
        .{ 0, 0, 1 },                          .{ 1, 0, low }, .{ 1, 1, low }, .{ 0, 1, 1 },
        .{ 1 + out, 0.5, 1 + TIED_APEX_RISE }, TIED_TETRA[0],  TIED_TETRA[1],  TIED_TETRA[2],
    };
    var v: [points.len]types.VertexIndex = undefined;
    for (points, 0..) |p, i| v[i] = try b.vertex(p);
    // The box's faces counter-clockwise about their outward normals, its top's plane
    // through (0, 0, 1); the tetrahedron's, their normals from their corners
    const cycles = [_][]const u8{
        &.{ 0, 3, 2, 1 }, &.{ 4, 5, 6, 7 }, &.{ 0, 1, 5, 4 }, &.{ 1, 2, 6, 5 }, &.{ 2, 3, 7, 6 }, &.{ 3, 0, 4, 7 },
        &.{ 8, 10, 9 },   &.{ 8, 9, 11 },   &.{ 8, 11, 10 },  &.{ 9, 10, 11 },
    };
    var normals: [cycles.len]Vec3 = undefined;
    normals[0..6].* = .{ vec.neg(vec.Z3), vec.Z3, vec.neg(vec.Y3), vec.X3, vec.Y3, vec.neg(vec.X3) };
    for (cycles[6..], normals[6..]) |c, *n| n.* = vec.normalized(vec.cross(vec.sub(points[c[1]], points[c[0]]), vec.sub(points[c[2]], points[c[0]]))).?;
    var edges: [cycles.len][4]sew.EdgeSpec = undefined;
    var loops: [cycles.len][1]sew.LoopSpec = undefined;
    var faces: [cycles.len]sew.FaceSpec = undefined;
    for (cycles, normals, 0..) |cycle, n, f| {
        for (cycle, 0..) |c, k| edges[f][k] = try b.straight(v[c], v[cycle[(k + 1) % cycle.len]]);
        loops[f] = .{.{ .edges = edges[f][0..cycle.len] }};
        const x = vec.normalized(vec.sub(points[cycle[1]], points[cycle[0]])).?;
        var holds: [4]Vec3 = undefined;
        for (cycle, 0..) |c, k| holds[k] = points[c];
        const facing = try b.facingPlane(geometry.Frame.init(points[cycle[0]], vec.normalized(vec.sub(x, vec.scale(n, vec.dot(x, n)))).?, n), holds[0..cycle.len]);
        const frame = b.body.geometry.planes.items[facing.surface.index].frame;
        var uv = geometry.Box2.empty;
        for (cycle) |c| {
            const l = frame.toLocal(points[c]);
            uv.grow(.{ l[0], l[1] });
        }
        faces[f] = .{ .surface = facing.surface, .same_sense = facing.same_sense, .loops = &loops[f], .uv_box = uv, .off = facing.off };
    }
    return b.finish(&faces, .outer);
}

test "overlap: a vertex within reach of a face's plane, beyond reach of its boundary, its foot on the face's loops to rounding, is read inside and refused below the feature size (find ku)" {
    // Find ku: the loops' parity at a point on their image is a tie a rigid move reads
    // either way, so a vertex of the body there is read inside the face (Leo, 2026-12-19;
    // `planar_faces.inBoth`'s `tiedInside`, as the paves' `clearOnFace`), and its foot,
    // within reach of the face's boundary, refused (`refuseFootAtBoundary`). Here a
    // tetrahedron's apex 1.2e-5 over a box's top's plane, 2.2e-5 straight over the top's
    // right edge lowered 1e-5 under it, its foot 1e-8 outside the top by the loops: read
    // outside, the two solids passed as apart. 1e-6 beyond the edge, clear of the loops
    // past rounding, they pass
    {
        var body = try tiedApexBody(testing.allocator, TIED_APEX_OUT);
        defer body.deinit();
        try expectChecked(&body);
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        try testing.expectError(error.Degenerate, overlap.check(testing.allocator, &body, .{}, &diag));
        try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
    }
    var clear = try tiedApexBody(testing.allocator, 1e-6);
    defer clear.deinit();
    try expectSound(&clear);
}

test "overlap: a vertex near a straight edge's line past its end vertex, and past both the paves' readings of the edge, is no nearest pair through a face's boundary (find kz's review)" {
    // The vertex–edge pair reads a straight edge as the paves do (the segment between its
    // vertices' points or its line between their feet, `incidence.edgeLimits`); the
    // vertex–face pair with the vertex's foot outside the face read the face's boundary by
    // its edges' curves over their ranges, a second reading of the same question: the
    // corner, 3.74e-5 from the edge's curve where its range runs past its vertex, was a pair
    // of the faces the edge bounds, and the body below its minimum feature size, by the
    // reading the vertex–edge pair had dropped. No pair, in place, mirrored and moved far
    var body = try boxes(testing.allocator, &KZ_BOXES);
    defer body.deinit();
    const end: Vec3 = .{ 1, 0, 0 };
    var overrun: usize = 0;
    for (body.edges.items) |*e| {
        if (e.flags.tombstone) continue;
        const a = body.point(e.start);
        const b = body.point(e.end);
        const line = body.geometry.curve(e.curve).line;
        const past = vec.addScaled(end, vec.X3, KZ_OVERRUN);
        if (std.meta.eql(a, vec.ZERO3) and std.meta.eql(b, end)) e.t1 = line.project(past) else if (std.meta.eql(b, vec.ZERO3) and std.meta.eql(a, end)) e.t0 = line.project(past) else continue;
        e.gap = KZ_GAP;
        for ([2]types.VertexIndex{ e.start, e.end }) |v| body.vertex(v).gap = KZ_GAP;
        overrun += 1;
    }
    try testing.expectEqual(1, overrun);
    try expectChecked(&body);
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const far = mat.Affine.translate(CORNER_FAR).compose(&mat.Affine.rotate(vec.normalized(CORNER_TURN_AXIS).?, CORNER_TURN));
    const places = [_]mat.Affine{ mat.Affine.identity, far, mat.Affine.mirror(vec.X3), mat.Affine.mirror(vec.Y3), mat.Affine.mirror(vec.Z3) };
    for (places, 0..) |place, k| {
        errdefer std.debug.print("placement {d}\n", .{k});
        var moved = try transform.transform(testing.allocator, &body, &place, .{}, &diag);
        defer moved.deinit();
        var index = try index_mod.FaceIndex.build(testing.allocator, &moved, &diag);
        defer index.deinit(testing.allocator);
        const decide: incidence.Decider = .{ .tol = moved.tol, .scale = canonical.magnitude(&.{ index.box.min, index.box.max }) };
        if (try overlap.nearest(testing.allocator, &moved, &index, moved.tol, decide.band(), &diag)) |near| {
            std.debug.print("near {e} limit {e}, {any} and {any}\n", .{ near.distance, near.limit, near.a, near.b });
            return error.TestUnexpectedPair;
        }
    }
}

test "overlap: a vertex within a gapped edge's segment limit of an indexed face's boundary is a nearest pair, past the reach and its own gap, read by the edge and by the face alike (find kz's review)" {
    // `boundaryNear` reads a straight edge of a face's boundary by its segment within the
    // reach and both gaps (`incidence.edgeLimits`): the face's trees must reach that far
    // (`FacesAsked`, the largest gap and the face's). The edge is one of `nearest`'s own
    // too, a cap's edge past a half turn no seam (find mz: flagged one, it was left out, and
    // the cap's boundary alone read it); flagged one by hand, as no operation makes it, the
    // cap's boundary is asked alone, and says the same. In place, mirrored and moved far
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var ngon: [KZ_SIDES]vec.Vec2 = undefined;
    for (&ngon, 0..) |*q, k| {
        const t = (@as(f64, @floatFromInt(k)) + 0.5) * 2 * std.math.pi / KZ_SIDES;
        q.* = .{ KZ_CENTRE[0] + @cos(t), KZ_CENTRE[1] + @sin(t) };
    }
    const side = KZ_CENTRE[0] + @cos(std.math.pi / @as(f64, KZ_SIDES));
    const corner = side + KZ_EDGE_APART;
    const triangle = [_]vec.Vec2{ .{ corner, 0 }, .{ corner + 0.5, -0.3 }, .{ corner + 0.5, 0.3 } };
    var flat = try primitives.polygonsEvenOdd(testing.allocator, tol, &.{ &ngon, &triangle }, &diag);
    defer flat.deinit();
    const up = mat.Affine.rotate(vec.X3, std.math.pi / 2.0);
    var profile = try transform.transform(testing.allocator, &flat, &up, .{}, &diag);
    defer profile.deinit();
    var body = try sweep.revolve(testing.allocator, &profile, vec.ZERO3, vec.Z3, KZ_TURN, .{}, &diag);
    defer body.deinit();
    // The edge's two vertices, on the cap y = 0 at x = side, and the corner
    var gapped: usize = 0;
    for (body.vertices.items, 0..) |*v, i| {
        const p = body.point(.of(i));
        if (v.tombstone or @abs(p[1]) > 1e-9) continue;
        const on_side = @abs(p[0] - side) < 1e-9 and @abs(p[2]) < 0.1;
        const at_corner = @abs(p[0] - corner) < 1e-9 and @abs(p[2]) < 1e-9;
        if (!on_side and !at_corner) continue;
        v.gap = KZ_EDGE_GAP;
        gapped += 1;
    }
    try testing.expectEqual(3, gapped);
    try expectChecked(&body);
    const far = mat.Affine.translate(CORNER_FAR).compose(&mat.Affine.rotate(vec.normalized(CORNER_TURN_AXIS).?, CORNER_TURN));
    const places = [_]mat.Affine{ mat.Affine.identity, mat.Affine.mirror(vec.X3), mat.Affine.mirror(vec.Y3), mat.Affine.mirror(vec.Z3), far };
    for (places, 0..) |place, k| {
        errdefer std.debug.print("placement {d}\n", .{k});
        var moved = try transform.transform(testing.allocator, &body, &place, .{}, &diag);
        defer moved.deinit();
        var index = try index_mod.FaceIndex.build(testing.allocator, &moved, &diag);
        defer index.deinit(testing.allocator);
        const decide: incidence.Decider = .{ .tol = moved.tol, .scale = canonical.magnitude(&.{ index.box.min, index.box.max }) };
        var edge: ?types.EdgeIndex = null;
        for ([_]diagnostics.EntityKind{ .edge, .face }) |reader| {
            if (reader == .face) moved.edge(edge.?).flags.seam = true;
            const near = try overlap.nearest(testing.allocator, &moved, &index, moved.tol, decide.band(), &diag) orelse return error.TestNoNearPair;
            try testing.expectEqual(.vertex, near.a.kind);
            try testing.expectEqual(reader, near.b.kind);
            if (reader == .edge) edge = .of(near.b.index);
            try testing.expectApproxEqAbs(KZ_EDGE_APART, near.distance, 1e-9);
            try testing.expectApproxEqAbs(tol.xsect * 2 + 2 * KZ_EDGE_GAP, near.limit, 1e-12);
        }
    }
}

/// A can about the y axis, radius 4 and 4 high, with a cavity in it (`solidWithCavity`).
fn canWithCavity(cavity: []const vec.Vec2, map: *const mat.Affine, diag: *Diagnostics) !Body {
    return solidWithCavity(&.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } }, cavity, map, diag);
}

/// The solid `outer`, an outline whose ends are on the y axis, sweeps about it, with a cavity in
/// it: `cavity`'s outline, its ends on the axis as well, turned about it, then the cavity alone
/// moved by `map`, the records of its faces, edges and vertices with it (none of them `outer`'s).
fn solidWithCavity(outer: []const vec.Vec2, cavity: []const vec.Vec2, map: *const mat.Affine, diag: *Diagnostics) !Body {
    const a = testing.allocator;
    var outline: std.ArrayList(vec.Vec2) = .empty;
    defer outline.deinit(a);
    try outline.appendSlice(a, outer);
    try outline.appendSlice(a, cavity);
    var sheet = try primitives.polygonsEvenOdd(a, fine, &.{outline.items}, diag);
    defer sheet.deinit();
    var solid = try sweep.revolve(a, &sheet, vec.ZERO3, vec.Y3, 2 * std.math.pi, .{}, diag);
    errdefer solid.deinit();
    const cavity_shell = for (solid.shells.items, 0..) |shell, i| {
        if (shell.kind == .void) break i;
    } else return error.TestUnexpectedResult;
    try moveShell(&solid, @fromBackingInt(@intCast(cavity_shell)), map);
    try expectChecked(&solid);
    return solid;
}

/// Shell `shell` of `solid` moved by `map`, the records of its faces, edges and vertices with it
/// (none of them another shell's).
fn moveShell(solid: *Body, shell: types.ShellIndex, map: *const mat.Affine) !void {
    const a = testing.allocator;
    // Each record once, however many share it
    var moved: std.AutoHashMapUnmanaged([2]u32, void) = .empty;
    defer moved.deinit(a);
    const g = &solid.geometry;
    for (solid.faces.items, 0..) |face, i| {
        if (face.shell != shell) continue;
        if (!(try moved.getOrPut(a, .{ 0, @bitCast(face.surface) })).found_existing) {
            const frame = switch (face.surface.kind) {
                .plane => &g.planes.items[face.surface.index].frame,
                .cylinder => &g.cylinders.items[face.surface.index].frame,
                .cone => &g.cones.items[face.surface.index].frame,
                .sphere, .torus, .extrusion, .revolution, .nurbs => return error.TestUnexpectedResult,
            };
            moveFrame(frame, map);
        }
        var loops = traverse.Loops.init(solid, @fromBackingInt(@intCast(i)));
        while (try loops.next()) |l| {
            var it = traverse.Coedges.init(solid, l);
            while (try it.next()) |c| {
                const v = solid.vertex(solid.coedgeStart(c)).point;
                if (!(try moved.getOrPut(a, .{ 1, @backingInt(v) })).found_existing) {
                    g.points.items[@backingInt(v)] = map.point(g.point(v));
                }
                const curve = solid.edge(solid.coedge(c).edge).curve;
                if ((try moved.getOrPut(a, .{ 2, @bitCast(curve) })).found_existing) continue;
                switch (curve.kind) {
                    .line => {
                        const line = &g.lines.items[curve.index];
                        line.o = map.point(line.o);
                        line.d = map.vector(line.d);
                    },
                    .circle => {
                        const circle = &g.circles.items[curve.index];
                        circle.c = map.point(circle.c);
                        circle.x = map.vector(circle.x);
                        circle.y = map.vector(circle.y);
                    },
                    .ellipse, .nurbs => return error.TestUnexpectedResult,
                }
            }
        }
    }
}

fn moveFrame(frame: *geometry.Frame, map: *const mat.Affine) void {
    frame.* = .{ .origin = map.point(frame.origin), .x = map.vector(frame.x), .y = map.vector(frame.y), .z = map.vector(frame.z) };
}

/// What the overlap rules say of `body` at `tol`: null when it passes them, else the code.
fn codeAt(body: *const Body, diag: *Diagnostics) !?diagnostics.Code {
    diag.clear();
    overlap.check(testing.allocator, body, .{ .tolerance = tol }, diag) catch |e| switch (e) {
        error.OutOfMemory => return e,
        else => return diag.first().?.code,
    };
    return null;
}

test "overlap: a cavity's apex within the tolerance of a face of its solid is pinched, over the floor and under the roof alike, and another solid's stays apart (find my)" {
    const a = testing.allocator;
    const w = CORNER_OVER;
    const Case = struct { pinched: bool, contours: []const []const vec.Vec2 };
    // Profiles about the y axis
    const cases = [_]Case{
        .{ .pinched = true, .contours = &.{&.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 3 }, .{ 0, 3 }, .{ 0, 1 }, .{ 1, 1 }, .{ 0, w } }} },
        .{ .pinched = true, .contours = &.{&.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 3 }, .{ 0, 3 }, .{ 0, 3 - w }, .{ 1, 1 }, .{ 0, 1 } }} },
        .{ .pinched = false, .contours = &.{ &.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, -1 }, .{ 0, -1 } }, &.{ .{ 0, w }, .{ 1, 1 }, .{ 0, 1 } } } },
    };
    for (cases, 0..) |case, i| {
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        errdefer std.debug.print("case {d}: {f}\n", .{ i, diag });
        var sheet = try primitives.polygonsEvenOdd(a, fine, case.contours, &diag);
        defer sheet.deinit();
        var solid = try sweep.revolve(a, &sheet, vec.ZERO3, vec.Y3, 2 * std.math.pi, .{}, &diag);
        defer solid.deinit();
        try testing.expectEqual(if (case.pinched) diagnostics.Code.pinched else null, try codeAt(&solid, &diag));
    }
}

test "overlap: a curved face's corner reaches a planar face by its gap as well, as a planar face's does (find my)" {
    const a = testing.allocator;
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    var sheet = try primitives.polygonsEvenOdd(a, fine, &.{&.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 0, tol.xsect + 0.5 * tol.zone } }}, &diag);
    defer sheet.deinit();
    var solid = try sweep.revolve(a, &sheet, vec.ZERO3, vec.Y3, 2 * std.math.pi, .{}, &diag);
    defer solid.deinit();
    try testing.expectEqual(null, try codeAt(&solid, &diag));
    for (0..solid.vertices.items.len) |i| {
        const v = solid.vertex(@fromBackingInt(@intCast(i)));
        const p = solid.point(@fromBackingInt(@intCast(i)));
        if (@abs(p[0]) + @abs(p[2]) < tol.zone and p[1] > tol.zone) v.gap = tol.zone;
    }
    try testing.expectEqual(diagnostics.Code.pinched, try codeAt(&solid, &diag));
}

test "overlap: a curved face's vertex alone in its loop, within the tolerance of a planar face of its solid, is pinched as its corners are (find my)" {
    const a = testing.allocator;
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    // A drilled block, the hole's side close over the bottom, and a vertex put on the side there
    const c: vec.Vec2 = .{ 2, 1 + CORNER_OVER };
    const bore: primitives.OutlineArc = .{ .c = c, .r = 1, .ccw = true };
    const left: vec.Vec2 = .{ c[0] - 1, c[1] };
    const right: vec.Vec2 = .{ c[0] + 1, c[1] };
    var sheet = try primitives.outlines(a, fine, &.{
        &.{ .{ .a = .{ 0, 0 }, .b = .{ 4, 0 } }, .{ .a = .{ 4, 0 }, .b = .{ 4, 4 } }, .{ .a = .{ 4, 4 }, .b = .{ 0, 4 } }, .{ .a = .{ 0, 4 }, .b = .{ 0, 0 } } },
        &.{ .{ .a = right, .b = left, .arc = bore }, .{ .a = left, .b = right, .arc = bore } },
    }, &diag);
    defer sheet.deinit();
    var solid = try sweep.extrude(a, &sheet, .{ 0, 0, 4 }, .{}, &diag);
    defer solid.deinit();
    try testing.expectEqual(null, try codeAt(&solid, &diag));
    const low: Vec3 = .{ 2, CORNER_OVER, 2 };
    const side = for (0..solid.faces.items.len) |i| {
        const f: types.FaceIndex = @fromBackingInt(@intCast(i));
        if (solid.geometry.surface(solid.face(f).surface) != .plane and try in_face.classify(&solid, f, low, in_face.uvOf(&solid, f, low), 0, &diag) == .inside) break f;
    } else return error.TestUnexpectedResult;
    _ = try euler.mvh(&solid, side, try solid.geometry.addPoint(a, low));
    try testing.expectEqual(diagnostics.Code.pinched, try codeAt(&solid, &diag));
}

test "overlap: where a round cavity's seam meets its rim says nothing of a face near by: the rules read a rim the same there as between, and leaning over the face it touches it at its lowest point (finds my and nc)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    // Leaning, its rim's lowest point over the floor, a seam there or a part of a turn on
    const lean = 0.3;
    const down = mat.Affine.rotate(vec.Z3, -lean);
    const over = mat.Affine.translate(.{ 0, @sin(lean) + CORNER_OVER, 0 });
    for ([_]f64{ 0, 0.5, 1, 2 }) |turn| {
        errdefer std.debug.print("the seam turned {d}\n", .{turn});
        const map = over.compose(&down).compose(&mat.Affine.rotate(vec.Y3, turn)).compose(&mat.Affine.translate(.{ 0, -1, 0 }));
        var solid = try canWithCavity(&.{ .{ 0, 2 }, .{ 1, 2 }, .{ 1, 1 }, .{ 0, 1 } }, &map, &diag);
        defer solid.deinit();
        try testing.expectEqual(diagnostics.Code.pinched, try codeAt(&solid, &diag));
    }
}

test "overlap: a cavity's apex within the tolerance of a face is pinched in the face, and beside the face's edge on its boundary, no pinch of the face (find my)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    for ([_]f64{ 1.5, 2.5, 100 }) |aside| {
        errdefer std.debug.print("{d} zones in from the rim\n", .{aside});
        // The apex under the roof, the cavity leaning in from the rim
        const map = mat.Affine.translate(.{ 4 - aside * tol.zone, 4 - CORNER_OVER, 0 }).compose(&mat.Affine.rotate(vec.Z3, -std.math.pi / 4.0)).compose(&mat.Affine.translate(.{ 0, -2, 0 }));
        var solid = try canWithCavity(&.{ .{ 0, 2 }, .{ 0.3, 1 }, .{ 0, 1 } }, &map, &diag);
        defer solid.deinit();
        try testing.expectEqual(if (aside * tol.zone > tol.xsect) diagnostics.Code.pinched else null, try codeAt(&solid, &diag));
    }
}

test "overlap: a curved face's vertex whose foot is the tolerance from a planar face's edge is at the tolerance inside the face, and on its boundary or outside it alike no pinch (finds my, lc and le)" {
    const a = testing.allocator;
    // Under a ledge beside a wall going up: past the ledge's edge the vertex is still in the solid
    const near = tol.zone / 5;
    const Case = struct { in: f64, code: ?diagnostics.Code };
    const cases = [_]Case{
        .{ .in = tol.xsect + near, .code = .pinched }, .{ .in = tol.xsect, .code = .at_tolerance },
        .{ .in = tol.xsect - near, .code = null },     .{ .in = 0, .code = null },
        .{ .in = near - tol.xsect, .code = null },     .{ .in = -tol.xsect, .code = null },
        .{ .in = -tol.xsect - near, .code = null },
    };
    const turned = mat.Affine.translate(.{ 100, -70, 30 }).compose(&mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 1.1));
    for (cases) |case| for ([_]mat.Affine{ mat.Affine.identity, turned }, 0..) |map, frame| {
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        errdefer std.debug.print("{e} in from the edge, frame {d}: {f}\n", .{ case.in, frame, diag });
        const c: vec.Vec2 = .{ 3 + case.in, 2.5 - CORNER_OVER };
        const bore: primitives.OutlineArc = .{ .c = c, .r = 0.5, .ccw = true };
        const left: vec.Vec2 = .{ c[0] - 0.5, c[1] };
        const right: vec.Vec2 = .{ c[0] + 0.5, c[1] };
        const corners = [_]vec.Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 3 }, .{ 3, 3 }, .{ 3, 5 }, .{ 0, 5 } };
        var outer: [corners.len]primitives.OutlineEdge = undefined;
        for (&outer, 0..) |*e, i| e.* = .{ .a = corners[i], .b = corners[(i + 1) % corners.len] };
        var sheet = try primitives.outlines(a, fine, &.{ &outer, &.{ .{ .a = right, .b = left, .arc = bore }, .{ .a = left, .b = right, .arc = bore } } }, &diag);
        defer sheet.deinit();
        var drawn = try sweep.extrude(a, &sheet, .{ 0, 0, 4 }, .{}, &diag);
        defer drawn.deinit();
        var solid = try transform.transform(a, &drawn, &map, .{}, &diag);
        defer solid.deinit();
        // The bore's crown, a vertex alone on one of its two halves
        const side = for (0..solid.faces.items.len) |i| {
            const f: types.FaceIndex = @fromBackingInt(@intCast(i));
            if (solid.geometry.surface(solid.face(f).surface) != .plane) break f;
        } else return error.TestUnexpectedResult;
        _ = try euler.mvh(&solid, side, try solid.geometry.addPoint(a, map.point(.{ c[0], 3 - CORNER_OVER, 2 })));
        try testing.expectEqual(case.code, try codeAt(&solid, &diag));
    };
}

test "overlap: a cavity's sharp ring that passes through the floor cuts it, and is no touch, its two faces curved and every planar pair clear (find nc)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    const lean = 1.2;
    for ([_]f64{ -0.05, CORNER_OVER, 0.05 }) |over| for ([_]f64{ 0, 0.5, std.math.pi / 2.0, 2 }) |turn| {
        errdefer std.debug.print("{e} over, the seam turned {d}\n", .{ over, turn });
        const map = mat.Affine.translate(.{ 0, @sin(lean) + over, 0 }).compose(&mat.Affine.rotate(vec.Z3, -lean)).compose(&mat.Affine.rotate(vec.Y3, turn)).compose(&mat.Affine.translate(.{ 0, -2, 0 }));
        var solid = try canWithCavity(&.{ .{ 0, 3 }, .{ 1, 2 }, .{ 0, 1 } }, &map, &diag);
        defer solid.deinit();
        const code: ?diagnostics.Code = if (over < 0) .faces_intersect else if (over < tol.xsect) .pinched else null;
        try testing.expectEqual(code, try codeAt(&solid, &diag));
    };
}

test "overlap: an arc is as near a face as its turn over it or its crossing of it, whole or between two corners and wherever it is split, its ends' gaps in its reach (find nc)" {
    const a = testing.allocator;
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    const Reading = struct {
        fn of(solid: *const Body, d: *Diagnostics) !?overlap.Near {
            var index = try index_mod.FaceIndex.build(testing.allocator, solid, d);
            defer index.deinit(testing.allocator);
            return overlap.nearest(testing.allocator, solid, &index, tol, 0, d);
        }
    };
    // A can's cavity leaning, its rim's lowest point over the floor or its rim through it
    const lean = 0.3;
    for ([_]f64{ CORNER_OVER, -0.05 }) |over| for ([_]f64{ 0, 0.5, std.math.pi / 2.0, 2, std.math.pi, 4 }) |turn| {
        errdefer std.debug.print("whole, {e} over, the seam turned {d}\n", .{ over, turn });
        const map = mat.Affine.translate(.{ 0, @sin(lean) + over, 0 }).compose(&mat.Affine.rotate(vec.Z3, -lean)).compose(&mat.Affine.rotate(vec.Y3, turn)).compose(&mat.Affine.translate(.{ 0, -1, 0 }));
        var solid = try canWithCavity(&.{ .{ 0, 2 }, .{ 1, 2 }, .{ 1, 1 }, .{ 0, 1 } }, &map, &diag);
        defer solid.deinit();
        const near = try Reading.of(&solid, &diag) orelse return error.TestNoNearPair;
        try testing.expectEqual(.edge, near.a.kind);
        try testing.expectEqual(.face, near.b.kind);
        try testing.expectApproxEqAbs(@max(over, 0), near.distance, 1e-12);
    };
    // Two rings turned one radian, the second stood on its rim over the first's top, `lowest` the
    // angle of its lowest point: through the top on both sides of it or on one, the arc's end
    // before the other
    var sheet = try primitives.polygonsEvenOdd(a, fine, &.{
        &.{ .{ 1, 0 }, .{ 6, 0 }, .{ 6, 1 }, .{ 1, 1 } },
        &.{ .{ 2.9, 10 }, .{ 3, 10 }, .{ 3, 10.1 }, .{ 2.9, 10.1 } },
    }, &diag);
    defer sheet.deinit();
    const Case = struct { over: f64, lowest: f64, gap: f64 = 0, near: ?f64 };
    for ([_]Case{
        .{ .over = CORNER_OVER, .lowest = 0.3, .near = CORNER_OVER },
        .{ .over = CORNER_OVER, .lowest = 0.7, .near = CORNER_OVER },
        .{ .over = -0.05, .lowest = 0.5, .near = 0 },
        .{ .over = -0.05, .lowest = 0.9, .near = 0 },
        .{ .over = -0.05, .lowest = 0.1, .near = 0 },
        .{ .over = 4.5e-5, .lowest = 0.3, .near = null },
        .{ .over = 4.5e-5, .lowest = 0.3, .gap = 1e-5, .near = 4.5e-5 },
    }) |case| {
        errdefer std.debug.print("{e} over at {d}, gap {e}\n", .{ case.over, case.lowest, case.gap });
        var solid = try sweep.revolve(a, &sheet, vec.ZERO3, vec.Y3, 1, .{}, &diag);
        defer solid.deinit();
        const shell = for (solid.faces.items) |face| {
            if (solid.point(solid.coedgeStart(solid.loop(face.first_loop).first))[1] > 5) break face.shell;
        } else return error.TestUnexpectedResult;
        for (solid.vertices.items) |*v| {
            if (solid.geometry.point(v.point)[1] > 5) v.gap = case.gap;
        }
        const stood = mat.Affine.rotate(vec.Z3, -std.math.pi / 2.0).compose(&mat.Affine.translate(.{ 0, -10, 0 })).compose(&mat.Affine.rotate(vec.Y3, -case.lowest));
        const map = mat.Affine.rotate(vec.Y3, 0.5).compose(&mat.Affine.translate(.{ 3.5, 4 + case.over, 0 })).compose(&stood);
        try moveShell(&solid, shell, &map);
        const near = try Reading.of(&solid, &diag) orelse {
            try testing.expectEqual(case.near, null);
            continue;
        };
        try testing.expectEqual(.edge, near.a.kind);
        try testing.expectEqual(.face, near.b.kind);
        try testing.expectApproxEqAbs(case.near orelse return error.TestUnexpectedPair, near.distance, 1e-12);
        try testing.expectApproxEqAbs(2 * tol.xsect + case.gap, near.limit, 1e-15);
    }
}

test "overlap: a cavity's sharp ring level with a floor and within the tolerance of it is pinched wherever a part of it is over the floor, however its seam is turned, and beside the floor or past the tolerance is not (find nc)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    // The bottom steps down past radius 2: the floor over the step is a disc
    const stepped = [_]vec.Vec2{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, -1 }, .{ 4, -1 }, .{ 4, 4 }, .{ 0, 4 } };
    const Case = struct { aside: f64, over: f64, code: ?diagnostics.Code };
    for ([_]Case{
        .{ .aside = 0, .over = CORNER_OVER, .code = .pinched },
        .{ .aside = 1, .over = CORNER_OVER, .code = .pinched },
        .{ .aside = 1.8, .over = CORNER_OVER, .code = .pinched },
        // Over the floor by 4e-5 at most, at one place
        .{ .aside = 2.5 - 4e-5, .over = CORNER_OVER, .code = .pinched },
        .{ .aside = 2.51, .over = CORNER_OVER, .code = null },
        .{ .aside = 3, .over = CORNER_OVER, .code = null },
        .{ .aside = 0, .over = 2.5e-5, .code = null },
        .{ .aside = 1.8, .over = 2.5e-5, .code = null },
        .{ .aside = 0, .over = tol.xsect, .code = .at_tolerance },
    }) |case| for ([_]f64{ 0, 0.5, 1, 2, 3 }) |turn| for ([_]f64{ 0, 0.8 }) |about| {
        errdefer std.debug.print("{d} aside, {e} over, the seam turned {d}, set {d} about the axis\n", .{ case.aside, case.over, turn, about });
        // The cavity's ring, of radius 0.5, at the height of its outline's second corner, 1
        const map = mat.Affine.rotate(vec.Y3, about).compose(&mat.Affine.translate(.{ case.aside, case.over - 1, 0 })).compose(&mat.Affine.rotate(vec.Y3, turn));
        var solid = try solidWithCavity(&stepped, &.{ .{ 0, 2 }, .{ 0.5, 1 }, .{ 0, 1.5 } }, &map, &diag);
        defer solid.deinit();
        try testing.expectEqual(case.code, try codeAt(&solid, &diag));
    };
}

test "overlap: an arc lying along a face is cut where it crosses the face's boundary, straight or round, a middle in each piece, and a whole circle nowhere else (find nc)" {
    const a = testing.allocator;
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    // A square with a round hole, its front face the caps'
    const hole: primitives.OutlineArc = .{ .c = .{ 2, 2 }, .r = 1, .ccw = true };
    var sheet = try primitives.outlines(a, tol, &.{
        &.{ .{ .a = .{ 0, 0 }, .b = .{ 4, 0 } }, .{ .a = .{ 4, 0 }, .b = .{ 4, 4 } }, .{ .a = .{ 4, 4 }, .b = .{ 0, 4 } }, .{ .a = .{ 0, 4 }, .b = .{ 0, 0 } } },
        &.{ .{ .a = .{ 3, 2 }, .b = .{ 1, 2 }, .arc = hole }, .{ .a = .{ 1, 2 }, .b = .{ 3, 2 }, .arc = hole } },
    }, &diag);
    defer sheet.deinit();
    var solid = try sweep.extrude(a, &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer solid.deinit();
    const f = for (0..solid.faces.items.len) |i| {
        const f: types.FaceIndex = @fromBackingInt(@intCast(i));
        const frame = @import("../intersect/planar_faces.zig").frameOf(&solid, f) orelse continue;
        if (@abs(frame.z[2]) > 0.5 and @abs(frame.origin[2]) < 0.5) break f;
    } else return error.TestUnexpectedResult;
    const plane = @import("../intersect/planar_faces.zig").planeOf(@import("../intersect/planar_faces.zig").frameOf(&solid, f).?);
    const Case = struct { c: vec.Vec2, r: f64, cuts: usize };
    for ([_]Case{
        .{ .c = .{ 0.5, 0.5 }, .r = 0.2, .cuts = 0 },
        .{ .c = .{ 2, 2 }, .r = 0.5, .cuts = 0 },
        .{ .c = .{ 2, 2 }, .r = 1.5, .cuts = 0 },
        .{ .c = .{ 0, 2 }, .r = 0.5, .cuts = 2 },
        .{ .c = .{ 0, 0 }, .r = 0.5, .cuts = 2 },
        .{ .c = .{ 3, 2 }, .r = 0.5, .cuts = 2 },
        .{ .c = .{ 3.4, 2 }, .r = 0.7, .cuts = 4 },
        .{ .c = .{ 2, 2 }, .r = 2.2, .cuts = 8 },
        .{ .c = .{ 9, 2 }, .r = 1, .cuts = 0 },
    }) |case| for ([_]f64{ 0, 0.4, 1.9, 4 }) |seam| {
        errdefer std.debug.print("a circle of {d} about {any}, split at {d}\n", .{ case.r, case.c, seam });
        const circle: @import("../geometry/curves.zig").Circle = .{ .c = .{ case.c[0], case.c[1], 1e-5 }, .x = .{ @cos(seam), @sin(seam), 0 }, .y = .{ -@sin(seam), @cos(seam), 0 }, .r = case.r };
        var middles: std.ArrayList(Vec3) = .empty;
        defer middles.deinit(a);
        try overlap.pieceMiddles(a, &solid, f, plane, .{ .circle = circle, .from = 0, .to = 2 * std.math.pi }, true, tol.xsect, &middles, &diag);
        try testing.expectEqual(@max(case.cuts, 1), middles.items.len);
        // The pieces inside and outside take turns
        var inside: usize = 0;
        for (middles.items) |p| {
            if (try in_face.classify(&solid, f, p, in_face.uvOf(&solid, f, p), 0, &diag) == .inside) inside += 1;
        }
        if (case.cuts > 0) try testing.expectEqual(case.cuts / 2, inside);
        // An arc of it, from the split a turn less a bit: a piece more, but where a cut is in the bit
        middles.clearRetainingCapacity();
        try overlap.pieceMiddles(a, &solid, f, plane, .{ .circle = circle, .from = 0, .to = 2 * std.math.pi - 1e-3 }, false, tol.xsect, &middles, &diag);
        try testing.expect(middles.items.len <= case.cuts + 1 and middles.items.len >= @max(case.cuts, 1));
    };
}

test "overlap: a curved face's arc reaches a planar face of its solid by its vertices' gaps as well, a whole circle's and one's between two corners (find nc's review)" {
    const a = testing.allocator;
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    // Past the tolerance over the floor, and within it and the gap
    const over = tol.xsect + 0.5 * tol.zone;
    for ([_]f64{ 0, 0.4 }) |lean| for ([_]f64{ 0, tol.zone }) |gap| {
        errdefer std.debug.print("whole, leaning {d}, gap {e}\n", .{ lean, gap });
        const map = mat.Affine.translate(.{ 0, 0.5 * @sin(lean) + over, 0 }).compose(&mat.Affine.rotate(vec.Z3, -lean)).compose(&mat.Affine.translate(.{ 0, -1, 0 }));
        var solid = try canWithCavity(&.{ .{ 0, 2 }, .{ 0.5, 1 }, .{ 0, 1.5 } }, &map, &diag);
        defer solid.deinit();
        // The ring's vertices alone, the cavity's lowest
        for (solid.vertices.items) |*v| {
            const p = solid.geometry.point(v.point);
            if (std.math.hypot(p[0], p[2]) < 0.6 and p[1] < 0.6 and p[1] > tol.zone) v.gap = gap;
        }
        try testing.expectEqual(if (gap > 0) diagnostics.Code.pinched else null, try codeAt(&solid, &diag));
    };
    // Turned one radian, a fang over a ledge: the ends of its ring are over the ledge's edge,
    // no corner inside it, and the ring between them is over the ledge
    var sheet = try primitives.polygonsEvenOdd(a, fine, &.{&.{ .{ 1, 0 }, .{ 4, 0 }, .{ 4, 1 }, .{ 2, 1 }, .{ 2, 3 }, .{ 3, 1 + over }, .{ 4, 3 }, .{ 4, 4 }, .{ 1, 4 } }}, &diag);
    defer sheet.deinit();
    var solid = try sweep.revolve(a, &sheet, vec.ZERO3, vec.Y3, 1, .{}, &diag);
    defer solid.deinit();
    for ([_]f64{ 0, tol.zone }) |gap| {
        errdefer std.debug.print("between two corners, gap {e}\n", .{gap});
        for (solid.vertices.items) |*v| {
            const p = solid.geometry.point(v.point);
            if (@abs(p[1] - 1 - over) < 0.1 * tol.zone) v.gap = gap;
        }
        try testing.expectEqual(if (gap > 0) diagnostics.Code.pinched else null, try codeAt(&solid, &diag));
    }
}

test "overlap: an arc all but level with a face, its highest point at the tolerance over it and its lowest within, is pinched wherever it is split (find nc's review)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    // The ring, of radius 0.5, rises half the tolerance across
    const rise = 0.5 * tol.xsect;
    for ([_]f64{ 0, 0.5, std.math.pi / 2.0, 2, std.math.pi, 4 }) |turn| {
        errdefer std.debug.print("the seam turned {d}\n", .{turn});
        const map = mat.Affine.translate(.{ 0, tol.xsect - rise / 2, 0 }).compose(&mat.Affine.rotate(vec.Z3, rise)).compose(&mat.Affine.rotate(vec.Y3, turn)).compose(&mat.Affine.translate(.{ 0, -1, 0 }));
        var solid = try canWithCavity(&.{ .{ 0, 2 }, .{ 0.5, 1 }, .{ 0, 1.5 } }, &map, &diag);
        defer solid.deinit();
        try testing.expectEqual(diagnostics.Code.pinched, try codeAt(&solid, &diag));
    }
}

test "overlap: an arc a rounding past the reach over a face is a nearest pair for a caller that asks a band past it, and none without (find nc's review)" {
    const a = testing.allocator;
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    const past = 1e-13;
    const map = mat.Affine.translate(.{ 0, 2 * tol.xsect + past - 1, 0 });
    var solid = try canWithCavity(&.{ .{ 0, 2 }, .{ 0.5, 1 }, .{ 0, 1.5 } }, &map, &diag);
    defer solid.deinit();
    var index = try index_mod.FaceIndex.build(a, &solid, &diag);
    defer index.deinit(a);
    try testing.expectEqual(null, try overlap.nearest(a, &solid, &index, tol, 0, &diag));
    const near = try overlap.nearest(a, &solid, &index, tol, 10 * past, &diag) orelse return error.TestNoNearPair;
    try testing.expectEqual(.edge, near.a.kind);
    try testing.expectEqual(.face, near.b.kind);
    try testing.expectApproxEqAbs(2 * tol.xsect + past, near.distance, 0.1 * past);
}

/// A wedge `WEDGE_LENGTH` by 1, its top strips on z = 0 between the corners of its hinge
/// with the bottom, which falls from there at `slope`: the ends on y = 0, and one at each of
/// `at` of the length, `offs` intersection tolerances past that line. Sound for any offs:
/// each strip shares one edge with the bottom. The caller frees it.
pub fn stripWedge(allocator: std.mem.Allocator, t: Tolerance, at: []const f64, offs: []const f64, slope: f64, diag: *Diagnostics) !Body {
    var points: std.ArrayList(Vec3) = .empty;
    defer points.deinit(allocator);
    var triangles: std.ArrayList([3]u32) = .empty;
    defer triangles.deinit(allocator);
    try addStripWedge(allocator, t, at, offs, slope, 0, &points, &triangles);
    return primitives.polyhedron(allocator, t, points.items, triangles.items, diag);
}

/// `stripWedge`'s corners, moved by `along` in x, and its triangles, added to a polyhedron's.
fn addStripWedge(allocator: std.mem.Allocator, t: Tolerance, at: []const f64, offs: []const f64, slope: f64, along: f64, points: *std.ArrayList(Vec3), triangles: *std.ArrayList([3]u32)) !void {
    const n: u32 = @intCast(at.len + 2);
    const corners = points.items.len;
    const sides = triangles.items.len;
    for ([2]f64{ 0, 1 }) |y| for (0..n) |i| {
        const end = i == 0 or i == n - 1;
        const x = if (i == 0) 0 else if (i == n - 1) WEDGE_LENGTH else WEDGE_LENGTH * at[i - 1];
        try points.append(allocator, .{ x, if (y == 1) 1 else if (end) 0 else -offs[i - 1] * t.xsect, 0 });
    };
    const low = 2 * n;
    for ([2]f64{ 0, WEDGE_LENGTH }) |x| try points.append(allocator, .{ x, 1, -slope });
    try triangles.appendSlice(allocator, &.{ .{ 0, low, low + 1 }, .{ 0, n, low }, .{ n - 1, low + 1, 2 * n - 1 }, .{ n, n + 1, low }, .{ n + 1, low + 1, low } });
    for (0..n - 1) |k| {
        const i: u32 = @intCast(k);
        try triangles.appendSlice(allocator, &.{ .{ i, i + 1, n + i + 1 }, .{ i, n + i + 1, n + i }, .{ i, low + 1, i + 1 } });
        if (i > 0) try triangles.append(allocator, .{ n + i, n + i + 1, low + 1 });
    }
    for (points.items[corners..]) |*p| p[0] += along;
    for (triangles.items[sides..]) |*triangle| for (triangle) |*corner| {
        corner.* += @intCast(corners);
    };
}

/// Whether `body` has a face folded back over another (`overlap.foldsBack`), the one pair of it.
fn foldsBack(body: *const Body, diag: *Diagnostics) !bool {
    var index = try index_mod.FaceIndex.build(testing.allocator, body, diag);
    defer index.deinit(testing.allocator);
    var folds: std.ArrayList(overlap.Fold) = .empty;
    defer folds.deinit(testing.allocator);
    try overlap.foldsBack(testing.allocator, body, &index, .{ .tol = body.tol, .scale = check.extentOf(body) }, &folds, diag);
    try testing.expect(folds.items.len <= 1);
    return folds.items.len == 1;
}

/// The finding `overlap.refuseMade` refuses `body` with, null when it does not.
fn refusalOf(body: *const Body) !?diagnostics.Finding {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    _ = overlap.refuseMade(testing.allocator, body, "the features of the solid", .{}, &diag) catch |err| {
        try testing.expectEqual(error.Degenerate, err);
        return diag.first().?;
    };
    return null;
}

test "overlap: a wedge's one top and one bottom sharing corners off one line, at most the angular tolerance apart, are folded back for the rules to read, in every frame and numbering, and what they find lying on each other among them (finds nt and nx)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (WEDGE_CASES) |case| {
        errdefer std.debug.print("{any}\n", .{case});
        var wedge = try stripWedge(testing.allocator, tol, &WEDGE_AT, &case.offs, case.slope, &diag);
        defer wedge.deinit();
        try testing.expect(!try foldsBack(&wedge, &diag));
        // The strips one face, as a boolean's simplification makes them
        var log: simplify.Log = .{};
        defer log.deinit(testing.allocator);
        try simplify.run(&wedge, &diag, &log);
        for (test_moves.MOVES) |move| {
            errdefer std.debug.print("{s}\n", .{move.name});
            var moved = try transform.transform(testing.allocator, &wedge, &move.affine, .{}, &diag);
            defer moved.deinit();
            try testing.expectEqual(case.folds, try foldsBack(&moved, &diag));
            for (WEDGE_SEEDS) |seed| {
                var renumbered = try test_renumber.renumbered(testing.allocator, &moved, seed);
                defer renumbered.deinit();
                try testing.expectEqual(case.folds, try foldsBack(&renumbered, &diag));
            }
            // No rule finds a fault the sign does not show
            var scratch = Diagnostics.init(testing.allocator);
            defer scratch.deinit();
            overlap.check(testing.allocator, &moved, .{}, &scratch) catch try testing.expect(case.folds);
        }
    }
}

test "overlap: a top and the face going on from it, falling 0.0085 rad from a chain of corners off one line, are not folded back: they face one way (find nt's control)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const off = 3 * tol.xsect;
    var solid = try hull.hull(testing.allocator, tol, &.{ .{ 0, 0, 0 }, .{ 1, -off, 0 }, .{ 2, 0, 0 }, .{ 0, 1, 0 }, .{ 2, 1, 0 }, .{ 0, -1, -WEDGE_SLOPE }, .{ 2, -1, -WEDGE_SLOPE }, .{ 0, -1, -1 }, .{ 2, -1, -1 }, .{ 0, 1, -1 }, .{ 2, 1, -1 } }, &diag);
    defer solid.deinit();
    // The top and the face beside it each with the three corners, or the case says nothing
    try testing.expectEqual(7, solid.counts().faces);
    try testing.expectEqual(11, solid.counts().vertices);
    try testing.expect(!try foldsBack(&solid, &diag));
}

test "overlap: faces folded back over each other are refused by how far off one line their corners lie, against half the tolerance (the review of finds nt and nx)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for ([_][2]f64{ .{ 3, 3 }, .{ 0, 7 } }) |offs| {
        errdefer std.debug.print("{any}\n", .{offs});
        var wedge = try stripWedge(testing.allocator, tol, &WEDGE_AT, &offs, WEDGE_SLOPE, &diag);
        defer wedge.deinit();
        var log: simplify.Log = .{};
        defer log.deinit(testing.allocator);
        try simplify.run(&wedge, &diag, &log);
        const refused = try refusalOf(&wedge) orelse return error.TestNotRefused;
        try testing.expectEqual(.below_feature_size, refused.code);
        try testing.expectApproxEqRel(offs[1] * tol.xsect, refused.measured, 1e-6);
        try testing.expectApproxEqRel(0.5 * tol.xsect, refused.threshold, 1e-12);
    }
}

test "overlap: two faces whose angle and a chord of whose shared corners are both at their limits are refused, each question read both ways with the other either way (the review of finds nt and nx)" {
    // Read both one way, then both the other, the two agreed: parallel, every chord asked, that
    // one on the boundary; not parallel, the chord never asked. Parallel with the chord inside
    // by the loops, the faces lie on each other
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (CHORD_CASES) |case| {
        errdefer std.debug.print("{any}\n", .{case});
        const off = CHORD_OFF * case.chord;
        var wedge = try stripWedge(testing.allocator, tol, &WEDGE_AT, &.{ off, -off }, case.slope, &diag);
        defer wedge.deinit();
        var log: simplify.Log = .{};
        defer log.deinit(testing.allocator);
        try simplify.run(&wedge, &diag, &log);
        for (test_moves.MOVES) |move| {
            errdefer std.debug.print("{s}\n", .{move.name});
            var moved = try transform.transform(testing.allocator, &wedge, &move.affine, .{}, &diag);
            defer moved.deinit();
            for (WEDGE_SEEDS) |seed| {
                var renumbered = try test_renumber.renumbered(testing.allocator, &moved, seed);
                defer renumbered.deinit();
                const refused = try refusalOf(&renumbered);
                try testing.expectEqual(case.refused, if (refused) |f| f.code else null);
            }
        }
    }
}

test "overlap: two faces at the angular tolerance that one reading takes for apart and the other refuses are refused at the angle (the review of finds nt and nx)" {
    // As parallel, every chord of the three corners is on both boundaries: nothing. As not, two
    // of the corners are at one place along the faces' line or at two by rounding (`steep`),
    // which hangs the pieces on it: no finding to agree with the first's
    for (STEEP_CASES) |case| {
        errdefer std.debug.print("{any}\n", .{case});
        const y = -STEEP_STEP * tol.xsect;
        const z = -case.slope * y;
        const x = tol.angleSine() * case.turn * @sqrt(y * y + z * z);
        const last = y - STEEP_STEP * tol.xsect * @sin(STEEP_DOWN);
        const points = [_]Vec3{ vec.ZERO3, .{ x, y, z }, .{ x + STEEP_STEP * tol.xsect * @cos(STEEP_DOWN), last, -case.slope * last }, .{ 1, 0.3, 0 }, .{ 1, 1, 0 }, .{ 0.6, 1, 0 }, .{ 1, 0.3, -0.3 * case.slope }, .{ 1, 1, -case.slope }, .{ 0.6, 1, -case.slope } };
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var body = hull.hull(testing.allocator, tol, &points, &diag) catch |err| {
            try testing.expectEqual(error.Degenerate, err);
            const refused = diag.first().?;
            try testing.expectEqual(case.refused, refused.code);
            // The angle as compared, not the places' refusal
            try testing.expectApproxEqAbs(tol.angle, refused.threshold, 1e-15);
            try testing.expect(std.mem.startsWith(u8, refused.label, "two faces parallel"));
            continue;
        };
        defer body.deinit();
        try testing.expectEqual(case.refused, null);
        try testing.expect(try foldsBack(&body, &diag));
    }
}

test "overlap: a pair's four readings decide it only where all agree, any one that differs or is refused refusing it, and one that meets what the first did not has it read too" {
    const planar_faces = @import("../intersect/planar_faces.zig");
    // Each reading by its worlds, the points' second ahead of the angle's, and in which of
    // them the point and the angle are met
    const Table = struct {
        findings: [4]?overlap.Finding,
        point_met: [4]bool = @splat(true),
        angle_met: [4]bool = @splat(true),

        pub fn read(self: *const @This(), band: *planar_faces.Band, diag: *Diagnostics) diagnostics.Error!overlap.Finding {
            const k = 2 * @as(usize, @backingInt(band.angle)) + @backingInt(band.points);
            const comparison = canonical.Comparison.distance(1, 1, 1);
            if (self.point_met[k]) band.met_point = .{ .face = .of(1), .comparison = comparison };
            if (self.angle_met[k]) band.met_angle = .{ .face = .of(2), .label = "the angle", .comparison = comparison };
            return self.findings[k] orelse diag.fail(error.Degenerate, .{ .code = .sliver_face });
        }
    };
    for ([_]overlap.Finding{ .none, .intersect }) |finding| for (0..4) |k| for ([_]?overlap.Finding{ .pinched, null }) |other| {
        errdefer std.debug.print("{t}, reading {d} {?t}\n", .{ finding, k, other });
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var table: Table = .{ .findings = @splat(finding) };
        try testing.expectEqual(finding, try overlap.agreed(&table, &diag));
        table.findings[k] = other;
        try testing.expectError(error.Degenerate, overlap.agreed(&table, &diag));
        // The first reading's own refusal stands; any other's is the limit's
        const refused: diagnostics.Code = if (k == 0 and other == null) .sliver_face else .at_tolerance;
        try testing.expectEqual(1, diag.findings.items.len);
        try testing.expectEqual(refused, diag.first().?.code);
    };
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // Not met, not read: neither, and the point met with the faces apart alone
    var table: Table = .{ .findings = .{ .none, .intersect, .intersect, .intersect }, .point_met = @splat(false), .angle_met = @splat(false) };
    try testing.expectEqual(.none, try overlap.agreed(&table, &diag));
    table = .{ .findings = .{ .none, .none, .none, .intersect }, .point_met = .{ false, false, true, true } };
    try testing.expectError(error.Degenerate, overlap.agreed(&table, &diag));
}

test "overlap: of several pairs of faces folded back, one on each other and one at the tolerance, the refusal is the first by its code whatever the faces' numbers (the review of finds nt and nx)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var points: std.ArrayList(Vec3) = .empty;
    defer points.deinit(testing.allocator);
    var triangles: std.ArrayList([3]u32) = .empty;
    defer triangles.deinit(testing.allocator);
    // Three wedges in a row: at the tolerance, on each other, and sound
    try addStripWedge(testing.allocator, tol, &WEDGE_AT, &.{ CHORD_OFF, -CHORD_OFF }, 0.999 * WEDGE_SLOPE_AT, 0, &points, &triangles);
    try addStripWedge(testing.allocator, tol, &WEDGE_AT, &.{ 3, 3 }, WEDGE_SLOPE, 2 * WEDGE_LENGTH, &points, &triangles);
    try addStripWedge(testing.allocator, tol, &WEDGE_AT, &.{ 0.8, -0.8 }, WEDGE_SLOPE, 4 * WEDGE_LENGTH, &points, &triangles);
    var solids = try primitives.polyhedron(testing.allocator, tol, points.items, triangles.items, &diag);
    defer solids.deinit();
    var log: simplify.Log = .{};
    defer log.deinit(testing.allocator);
    try simplify.run(&solids, &diag, &log);
    for (0..8) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var renumbered = try test_renumber.renumbered(testing.allocator, &solids, seed);
        defer renumbered.deinit();
        const refused = try refusalOf(&renumbered) orelse return error.TestNotRefused;
        try testing.expectEqual(.below_feature_size, refused.code);
    }
}

test "overlap: a face passing through two folded back soundly, away from any near feature, is no more the made solid's to find than through two that are not folded (architecture.md §7.1's limit)" {
    // Whoever gives the crossing triangles, no maker looks for it, and the rules on the body
    // find it. With every rule run on the sign, the fold beside it had it refused, and the same
    // wedge a third of a tolerance straighter had it made: a refusal by coincidence
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (THROUGH_CASES) |case| {
        errdefer std.debug.print("{any}\n", .{case});
        var points: std.ArrayList(Vec3) = .empty;
        defer points.deinit(testing.allocator);
        var triangles: std.ArrayList([3]u32) = .empty;
        defer triangles.deinit(testing.allocator);
        try addStripWedge(testing.allocator, tol, &WEDGE_AT, &case.offs, WEDGE_SLOPE, 0, &points, &triangles);
        for (0..2) |k| {
            const through = k == 1;
            if (through) {
                const first: u32 = @intCast(points.items.len);
                try points.appendSlice(testing.allocator, &THROUGH_CORNERS);
                for (THROUGH_TRIANGLES) |t| try triangles.append(testing.allocator, .{ first + t[0], first + t[1], first + t[2] });
            }
            var body = try primitives.polyhedron(testing.allocator, tol, points.items, triangles.items, &diag);
            defer body.deinit();
            var log: simplify.Log = .{};
            defer log.deinit(testing.allocator);
            try simplify.run(&body, &diag, &log);
            try testing.expectEqual(case.folds, try foldsBack(&body, &diag));
            try testing.expectEqual(null, try refusalOf(&body));
            var of_body = Diagnostics.init(testing.allocator);
            defer of_body.deinit();
            const found = overlap.check(testing.allocator, &body, .{}, &of_body);
            if (through) try testing.expectError(error.NotValid, found) else try found;
        }
    }
}

test "overlap: a circle nearly a round face's own is cut where the two cross, a middle inside the face and one outside, on any radius" {
    // Two crossings taken too far along both ways alike leave the middles between them where they
    // are, so this holds the middles, not the crossings (`meeting_test`)
    const a = testing.allocator;
    for ([_]f64{ 1, 1e4, 1e5 }) |r| for ([_]f64{ 5, 60, 1000 }) |zones| for ([_]f64{ 0, 0.5, -0.8 }) |share| for ([_]f64{ 0.3, 2, 4.4 }) |turn| {
        errdefer std.debug.print("radius {e}, {d} zones apart, the radii {d} of it, turned {d}\n", .{ r, zones, share, turn });
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        const rim: primitives.OutlineArc = .{ .c = .{ 0, 0 }, .r = r, .ccw = true };
        var disc = try primitives.outlines(a, tol, &.{&.{ .{ .a = .{ r, 0 }, .b = .{ -r, 0 }, .arc = rim }, .{ .a = .{ -r, 0 }, .b = .{ r, 0 }, .arc = rim } }}, &diag);
        defer disc.deinit();
        const f: types.FaceIndex = @fromBackingInt(0);
        const plane = @import("../intersect/planar_faces.zig").planeOf(@import("../intersect/planar_faces.zig").frameOf(&disc, f).?);
        const apart = zones * tol.zone;
        const other = r + share * apart;
        const circle: @import("../geometry/curves.zig").Circle = .{ .c = .{ apart * @cos(turn), apart * @sin(turn), 0 }, .x = vec.X3, .y = vec.Y3, .r = other };
        var middles: std.ArrayList(Vec3) = .empty;
        defer middles.deinit(a);
        try overlap.pieceMiddles(a, &disc, f, plane, .{ .circle = circle, .from = 0, .to = 2 * std.math.pi }, true, tol.zone / 1000, &middles, &diag);
        try testing.expectEqual(2, middles.items.len);
        // The outer middle on the side the circle's centre lies to, its inner across from it
        var out: usize = 0;
        for (middles.items) |p| {
            const off = std.math.hypot(p[0], p[1]) - r;
            const way = std.math.sign(p[0] * @cos(turn) + p[1] * @sin(turn));
            try testing.expectApproxEqAbs(way * apart + share * apart, off, 1e-3 * apart);
            if (off > 0) out += 1;
        }
        try testing.expectEqual(1, out);
    };
}
