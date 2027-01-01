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
const mass = @import("../measure/mass.zig");
const overlap = @import("overlap.zig");
const cover = @import("../topology/cover.zig");
const transform = @import("../construct/transform.zig");
const mat = @import("../math/mat.zig");
const index_mod = @import("index.zig");
const incidence = @import("../geometry/incidence.zig");
const canonical = @import("../geometry/canonical.zig");
const in_face = @import("in_face.zig");
const euler = @import("../topology/euler.zig");
const pipeline = @import("../boolean/pipeline.zig");
const simplify = @import("../boolean/simplify.zig");
const hull = @import("../construct/hull.zig");
const test_moves = @import("../test_moves.zig");
const talloc = @import("../test_alloc.zig");
const test_renumber = @import("../test_renumber.zig");
const test_bodies = @import("../construct/test_bodies.zig");
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;

const tol = Tolerance.fromZone(1e-5);
/// What the solids of the curved corners' tests are made at, features within `tol` of each
/// other among them: finer than the tolerance they are asked at.
const fine = Tolerance.fromZone(1e-7);
/// How far a curved face's corner is held from a planar face of its solid: between the zone
/// and the intersection tolerance.
const CORNER_OVER: f64 = 1.5e-5;
/// Far out for a sheet drawn at `fine`, whose zone allows no more.
const OUT: Vec3 = .{ 3e4, -3e4, 3e4 };
/// How far apart two features of a solid are, in zones, and whether that is too near: under the
/// intersection tolerance, at it to rounding, or past it.
const APART = [_]struct { zones: f64, code: enum { refused, at_tolerance, made } }{
    .{ .zones = 0.5, .code = .refused },    .{ .zones = 1.5, .code = .refused }, .{ .zones = 1.99, .code = .refused },
    .{ .zones = 2, .code = .at_tolerance }, .{ .zones = 2.01, .code = .made },   .{ .zones = 3, .code = .made },
};
/// How many ways round an arc two solids' walls are swept from is turned.
const WALL_TURNS = 5;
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
    // Off the angular tolerance, corners this far off the hinge show it all the same (find ol)
    .{ .offs = .{ 3, 0 }, .slope = 0.0142, .folds = true },
};
const WEDGE_SEEDS = [_]u64{ 1, 2, 3 };
/// Slopes past the angular tolerance, a little and far, and for a hinge whose one corner lies `off`
/// tolerances off the line of its ends, on the bottom's plane by the tolerance at each, what the
/// rules make of the wedge's one top over its bottom: the hinge is within the tolerance of the
/// line, or at it to rounding in the bottom's plane (null), or the top lies on the bottom between it and the line.
const STEEP_SLOPES = [_]f64{ 0.0143, 0.02, 0.1 };
const STEEP_HINGES = [_]struct { off: ?f64, code: ?diagnostics.Code }{
    .{ .off = -8, .code = null },
    .{ .off = 0.9, .code = null },
    .{ .off = 0.99, .code = null },
    .{ .off = null, .code = .at_tolerance },
    .{ .off = 1.01, .code = .below_feature_size },
    .{ .off = 1.5, .code = .below_feature_size },
    .{ .off = 8, .code = .below_feature_size },
};
/// The hinge's middle, and corners along it more places apart than two.
const STEEP_AT = [_]f64{0.5};
const STEEP_CHAIN = [_]f64{ 0.2, 0.4, 0.6, 0.8 };
const STEEP_CHAINS = [_]struct { offs: [4]f64, code: ?diagnostics.Code }{
    // Bent out all along; out at one corner; in all along, where no line between two corners is
    // in the faces; and in at two with one on the line between them, out from the line they make
    .{ .offs = .{ 6, 9, 9, 6 }, .code = .below_feature_size },
    .{ .offs = .{ 6, 0, 0, 0 }, .code = .below_feature_size },
    .{ .offs = .{ -6, -9, -9, -6 }, .code = null },
    .{ .offs = .{ -6, 0, -6, 0 }, .code = .below_feature_size },
};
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
/// what the wedge is refused as when it is: the chord decides alone, whatever the angle (find vc;
/// past the angular tolerance it was never asked, and the last two were taken for sound).
const CHORD_CASES = [_]struct { chord: f64 = 1, slope: f64 = WEDGE_SLOPE_AT, refused: ?diagnostics.Code }{
    .{ .refused = .at_tolerance },
    .{ .slope = 0.999 * WEDGE_SLOPE_AT, .refused = .at_tolerance },
    .{ .chord = 1.01, .refused = .below_feature_size },
    // The chord on the edges, and past them
    .{ .chord = 0.99, .refused = null },
    .{ .chord = 0.99, .slope = 0.999 * WEDGE_SLOPE_AT, .refused = null },
    .{ .chord = 1.01, .slope = 0.999 * WEDGE_SLOPE_AT, .refused = .below_feature_size },
    .{ .slope = 1.001 * WEDGE_SLOPE_AT, .refused = .at_tolerance },
    .{ .chord = 1.01, .slope = 1.001 * WEDGE_SLOPE_AT, .refused = .below_feature_size },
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
        if (try integrals.shellSense(&b.body, s, .{}, &diag) == .inward) b.body.shell(s).kind = .void;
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

test "overlap: features nearer than twice the tolerance that do not meet are warned of, nearer than the tolerance refused; a box has none" {
    // research/consistent-tolerances.md, T3: the minimum feature size a boolean reaching
    // both needs is twice its reach; valid bodies may come nearer, and say so. A flat
    // tetrahedron's opposite edges 3e-5 apart, a plate 3e-5 thick
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // Wound outward: the lower edge's faces face down, the upper's up
    const Tetra = struct {
        fn of(at: Tolerance, height: f64, d: *Diagnostics) !Body {
            return primitives.polyhedron(testing.allocator, at, &.{ .{ -1, 0, 0 }, .{ 1, 0, 0 }, .{ 0, -1, height }, .{ 0, 1, height } }, &.{ .{ 0, 1, 2 }, .{ 0, 3, 1 }, .{ 2, 1, 3 }, .{ 0, 2, 3 } }, d);
        }
    };
    // The two edges 1.5e-5 apart, all four of its edges joining them: that thin in its middle
    try testing.expectError(error.Degenerate, Tetra.of(tol, 1.5e-5, &diag));
    try testing.expectEqual(diagnostics.Code.pinched, diag.first().?.code);
    var flat = try Tetra.of(fine, 1.5e-5, &diag);
    defer flat.deinit();
    try testing.expectEqual(diagnostics.Code.pinched, try codeAt(&flat, &diag));
    diag.clear();
    var tetra = try Tetra.of(tol, 3e-5, &diag);
    defer tetra.deinit();
    try overlap.check(testing.allocator, &tetra, .{}, &diag);
    try testing.expectEqual(@as(usize, 1), diag.warnings());
    const w = diag.findings.items[0];
    try testing.expectEqual(diagnostics.Code.features_near, w.code);
    try testing.expectEqual(diagnostics.EntityKind.edge, w.entity.kind);
    try testing.expectApproxEqAbs(@as(f64, 3e-5), w.measured, 1e-12);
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

test "overlap: a narrow side face folded within the zone of its neighbour's edge covers no region of it, and is with it a corner that opens, made whichever face comes first, turned or mirrored (bu, ue)" {
    // The nightly's find (2026-11-21, bu): a sheet's corner where a side 2.1e-5 long
    // leaves a long one at 64.7°, its far end 1.9e-5 over the long side's line and 9e-6
    // back along it. Extruded, the narrow side face lies in the long one's plane (both its
    // edges within the tolerance of it) and the long one does not lie in the narrow one's;
    // the overlay of the two was taken in the first face's plane, so with the narrow face
    // first the long face, flattened 64.7° into its plane, covered it (`faces_intersect`),
    // and with the long face first the narrow one was a strip within the zone of their
    // shared edge, no region. The plane that holds both decides (`planar_faces.Holder`).
    // The face after the fold has its edge at the fold's far end 1.9e-5 from the long face's plane,
    // and turns away there: the corner is open past it, and is made (find ue; it was refused
    // `pinched` here, and made turned leaning about an axis). The first outline, the nightly's, is at
    // the limit elsewhere: the long side passes the edge at the fold's far end exactly two zones off,
    // square to the face past the fold (ti)
    for (FOLDS, [_]?diagnostics.Code{ .at_tolerance, null }) |outline, code| for ([_]bool{ false, true }) |narrow_first| for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("narrow side first {}, {d} quarter turns, mirrored {}\n", .{ narrow_first, quarter, mirrored });
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const points = placedOutline(outline, narrow_first, quarter, mirrored);
        var sheet = try primitives.polygon(testing.allocator, tol, &points, &diag);
        defer sheet.deinit();
        const swept = sweep.extrude(testing.allocator, &sheet, .{ 0, 0, FOLD_HEIGHT }, .{}, &diag);
        if (code) |refused| {
            try testing.expectError(error.Degenerate, swept);
            try testing.expectEqual(refused, diag.first().?.code);
            continue;
        }
        var solid = try swept;
        defer solid.deinit();
        try overlap.check(testing.allocator, &solid, .{}, &diag);
    };
}

test "overlap: a narrow side face folded back over its neighbour past the zone is the side of a corner that opens, made whichever face comes first, turned or mirrored (bu, ue)" {
    // The folds the narrow face covers its neighbour in past the zone, in the plane that holds both.
    // Refused `below_feature_size` as faces lying on each other, while the same sheet turned leaning
    // about an axis was made: the face past the fold turns away, so the corner is nowhere thinner
    // than the plain one of its angle (find ue)
    for (FOLDS_PAST) |fold| for ([_]bool{ false, true }) |narrow_first| for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("{d}° and {e} over, narrow side first {}, {d} quarter turns, mirrored {}\n", .{ fold[0], fold[1], narrow_first, quarter, mirrored });
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const outline = [4]vec.Vec2{ .{ 0, 0 }, .{ 0.5, 0 }, .{ 0.5 - fold[1] / @tan(fold[0] * std.math.pi / 180.0), fold[1] }, .{ 0.15, 0.12 } };
        const points = placedOutline(outline, narrow_first, quarter, mirrored);
        var sheet = try primitives.polygon(testing.allocator, tol, &points, &diag);
        defer sheet.deinit();
        var solid = try sweep.extrude(testing.allocator, &sheet, .{ 0, 0, FOLD_HEIGHT }, .{}, &diag);
        defer solid.deinit();
        try overlap.check(testing.allocator, &solid, .{}, &diag);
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
            const relation = try planar_faces.meet(testing.allocator, order[0], &smooth[0], f, order[1], &smooth[1], f, .{ null, null }, tol, &band, &pieces, &diag);
            try testing.expect(relation == .crossing);
            count.* = pieces.items.len;
        }
        try testing.expectEqual(counts[0], counts[1]);
        try testing.expectEqual(@as(usize, 2), counts[0]);
    };
}

/// The total area of the outer cycles of the overlay of face `f` alone in `frame`'s plane
/// (`planar_faces.addFace`, as `coplanarOverlap` reads a face).
fn overlaidArea(body: *const Body, f: types.FaceIndex, frame: geometry.Frame, diag: *Diagnostics) !f64 {
    const planar_faces = @import("../intersect/planar_faces.zig");
    const overlay_mod = @import("../sketch/overlay.zig");
    var o = overlay_mod.Overlay.init(testing.allocator, body.tol);
    defer o.deinit();
    _ = try o.addInput();
    try planar_faces.addFace(&o, body, f, frame, diag);
    try o.run();
    var area: f64 = 0;
    for (o.cycles.items) |c| if (c.area > 0) {
        area += c.area;
    };
    return area;
}

test "overlap: a planar face with an arc is overlaid in the plane of a face at an angle to it as it is seen there, its area by the angle's cosine, none where it stands square to it (finds is, ps)" {
    // Find is: a lens's cap read in its flat side's plane (every edge within reach of it),
    // its arc's circle flattened there as it stood, its centre moved onto the side's plane
    // and its radius kept, the ends off it: the two faces read covering a region together
    // in place and differing by their order with the circle's seam inside the lens. Refused
    // since as not held, which refused a short rod turned near a half turn, its two caps
    // each within reach of the other's plane (find ps); an ellipse there, drawn as arcs. The
    // major segment of the H1 test below, extruded: its cap
    const s: f64 = @sqrt(3.0) / 2.0;
    const outline = [_]@import("../sketch/overlay.zig").InputEdge{
        .{ .a = .{ s, 0.5 }, .b = .{ -s, 0.5 } },
        .{ .a = .{ -s, 0.5 }, .b = .{ s, 0.5 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } },
    };
    const area = 2.0 * std.math.pi / 3.0 + s / 2;
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sheet = try @import("../sketch/boolean.zig").evenOddEdges(testing.allocator, tol, &.{&outline}, &diag);
    defer sheet.deinit();
    var solid = try sweep.extrude(testing.allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer solid.deinit();
    const planar_faces = @import("../intersect/planar_faces.zig");
    for (solid.faces.items, 0..) |face, i| {
        if (face.flags.tombstone or face.surface.kind != .plane) continue;
        const f = types.FaceIndex.of(i);
        const own = planar_faces.frameOf(&solid, f).?;
        if (@abs(own.z[2]) < 0.5) continue;
        for ([_]f64{ 0, 0.02, 0.1, 0.3, std.math.pi / 2.0 }) |lean| for (0..7) |k| {
            errdefer std.debug.print("face {d}, leaning {d} about {d} sevenths\n", .{ i, lean, k });
            const way = std.math.pi * @as(f64, @floatFromInt(k)) / 7;
            const turn = @import("../math/mat.zig").Affine.rotate(.{ @cos(way), @sin(way), 0 }, lean);
            const frame = geometry.Frame.init(.{ 3, -2, 1 }, turn.vector(own.x), turn.vector(own.z));
            const seen = try overlaidArea(&solid, f, frame, &diag);
            try testing.expectApproxEqAbs(area * @cos(lean), seen, 0.1 * tol.zone);
        };
    }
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
        const area = try overlaidArea(&solid, types.FaceIndex.of(i), @import("../intersect/planar_faces.zig").frameOf(&solid, types.FaceIndex.of(i)).?, &diag);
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
            const area = try overlaidArea(&moved, types.FaceIndex.of(i), @import("../intersect/planar_faces.zig").frameOf(&moved, types.FaceIndex.of(i)).?, &diag);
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

test "overlap: a region's interior points are its mirror image's mirrored, in their order, the first as far from its edges and from what cuts it as any centroid after it" {
    const ell = [_]vec.Vec2{ .{ 0, 0 }, .{ 5, 0 }, .{ 5, 1 }, .{ 2, 1.5 }, .{ 1, 4 }, .{ 0, 3 }, .{ 1, 1 }, .{ 1, 2 }, .{ 1.5, 1 } };
    const starts = [_]u32{ 0, 6, 9 };
    const slit = [_]vec.Vec2{ .{ 2, 0 }, .{ 2.5, 1 } };
    var told: [2]std.ArrayList(Vec3) = .{ .empty, .empty };
    defer for (&told) |*each| each.deinit(testing.allocator);
    var mirrored: [2][2]vec.Vec2 = undefined;
    for (&told, &mirrored, 0..) |*out, *cut, way| {
        const sign: f64 = if (way == 0) 1 else -1;
        var points = ell;
        for (&points) |*p| p[1] *= sign;
        for (cut, slit) |*q, p| q.* = .{ p[0], sign * p[1] };
        try overlap.interiorPoints(testing.allocator, geometry.Frame.world, &points, &starts, &.{cut.*}, out);
    }
    try testing.expect(told[0].items.len > 0 and told[0].items.len == told[1].items.len);
    for (told[0].items, told[1].items) |p, q| {
        try testing.expectApproxEqAbs(p[0], q[0], 1e-12);
        try testing.expectApproxEqAbs(p[1], -q[1], 1e-12);
    }
    // Each triangle gives its centroid, its incenter and six points more
    var least: f64 = std.math.inf(f64);
    for (told[1].items[0 .. told[1].items.len / 8]) |p| {
        var clear = incidence.segmentDistance2(mirrored[1][0], mirrored[1][1], .{ p[0], p[1] });
        for (0..starts.len - 1) |r| {
            const ring = ell[starts[r]..starts[r + 1]];
            for (ring, 0..) |a, i| {
                const b = ring[(i + 1) % ring.len];
                clear = @min(clear, incidence.segmentDistance2(.{ a[0], -a[1] }, .{ b[0], -b[1] }, .{ p[0], p[1] }));
            }
        }
        try testing.expect(clear <= least + 1e-12);
        least = clear;
    }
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

/// What the faces' rules say of `body`, asked before the distance of its features: null where they
/// find nothing and `codeAt` is null or that distance's alone.
fn ruleAt(body: *const Body, diag: *Diagnostics) !?diagnostics.Code {
    const code = try codeAt(body, diag) orelse return null;
    return if (std.mem.eql(u8, diag.first().?.label, overlap.PARTED_LABEL)) null else code;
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
    // A round block with a ring for a cavity, its side close over the bottom, and a vertex put on
    // the side there. No edge of the ring is near the bottom (a bore's rims are at both its ends,
    // features of their own); its side is refused by its distance there, whatever the rules say
    // (te), and they are asked first
    const c: vec.Vec2 = .{ 2, 1 + CORNER_OVER };
    const bore: primitives.OutlineArc = .{ .c = c, .r = 1, .ccw = true };
    const left: vec.Vec2 = .{ c[0] - 1, c[1] };
    const right: vec.Vec2 = .{ c[0] + 1, c[1] };
    var sheet = try primitives.outlines(a, fine, &.{
        &.{ .{ .a = .{ 0, 0 }, .b = .{ 4, 0 } }, .{ .a = .{ 4, 0 }, .b = .{ 4, 4 } }, .{ .a = .{ 4, 4 }, .b = .{ 0, 4 } }, .{ .a = .{ 0, 4 }, .b = .{ 0, 0 } } },
        &.{ .{ .a = right, .b = left, .arc = bore }, .{ .a = left, .b = right, .arc = bore } },
    }, &diag);
    defer sheet.deinit();
    var solid = try sweep.revolve(a, &sheet, vec.ZERO3, vec.Y3, 2 * std.math.pi, .{}, &diag);
    defer solid.deinit();
    try testing.expectEqual(null, try ruleAt(&solid, &diag));
    const low: Vec3 = .{ 0, CORNER_OVER, 2 };
    const side = for (0..solid.faces.items.len) |i| {
        const f: types.FaceIndex = @fromBackingInt(@intCast(i));
        if (solid.geometry.surface(solid.face(f).surface) != .plane and try in_face.classify(&solid, f, low, in_face.uvOf(&solid, f, low), 0, &diag) == .inside) break f;
    } else return error.TestUnexpectedResult;
    _ = try euler.mvh(&solid, side, try solid.geometry.addPoint(a, low));
    try testing.expectEqual(diagnostics.Code.pinched, try ruleAt(&solid, &diag));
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
        try testing.expectEqual(if (aside * tol.zone > tol.xsect) diagnostics.Code.pinched else null, try ruleAt(&solid, &diag));
        // Two features of one solid too near each other all the same, as a flat-sided cavity's tip is
        try testing.expectEqual(.pinched, try codeAt(&solid, &diag));
    }
}

test "overlap: a curved face's vertex whose foot is the tolerance from a planar face's edge is at the tolerance inside the face, and on its boundary or outside it alike no pinch by the rules (finds my, lc and le)" {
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
        // Turned, a ring for a cavity: no edge of it is near the ledge
        var drawn = try sweep.revolve(a, &sheet, vec.ZERO3, vec.Y3, 2 * std.math.pi, .{}, &diag);
        defer drawn.deinit();
        var solid = try transform.transform(a, &drawn, &map, .{}, &diag);
        defer solid.deinit();
        // The ring's crown, a vertex alone on one of its faces
        const crown = map.point(.{ 0, 3 - CORNER_OVER, c[0] });
        const side = for (0..solid.faces.items.len) |i| {
            const f: types.FaceIndex = @fromBackingInt(@intCast(i));
            if (solid.geometry.surface(solid.face(f).surface) != .plane and try in_face.classify(&solid, f, crown, in_face.uvOf(&solid, f, crown), 0, &diag) == .inside) break f;
        } else return error.TestUnexpectedResult;
        _ = try euler.mvh(&solid, side, try solid.geometry.addPoint(a, crown));
        try testing.expectEqual(case.code, try ruleAt(&solid, &diag));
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

/// The faces of `body` on one plane record, none with a hole, joined across their edges as they
/// stand, and the edges that leaves then simplified: what `simplify` makes of triangles but where
/// the one face would lie on another, which it asks first (find vc2) and the rules here are asked of.
fn joinWhole(body: *Body, diag: *Diagnostics) !void {
    for (0..body.edges.items.len) |i| {
        const e = body.edges.items[i];
        if (e.flags.tombstone) continue;
        const dying = body.loop(body.coedge(e.coedge).loop).face;
        const kept = body.loop(body.coedge(body.coedge(e.coedge).partner).loop).face;
        if (dying == kept or !body.face(dying).surface.eql(body.face(kept).surface) or body.face(dying).same_sense != body.face(kept).same_sense) continue;
        body.face(kept).uv_box = body.face(kept).uv_box.merge(body.face(dying).uv_box);
        try euler.kef(body, e.coedge);
    }
    var log: simplify.Log = .{};
    defer log.deinit(testing.allocator);
    try simplify.run(body, diag, &log);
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

/// Whether `body` has two faces that share corners off one line (`overlap.foldsBack`), the one pair of it.
fn foldsBack(body: *const Body, diag: *Diagnostics) !bool {
    var index = try index_mod.FaceIndex.build(testing.allocator, body, diag);
    defer index.deinit(testing.allocator);
    var folds: std.ArrayList(overlap.Fold) = .empty;
    defer folds.deinit(testing.allocator);
    try overlap.foldsBack(testing.allocator, body, index.faces, null, .{ .tol = body.tol, .scale = check.extentOf(body) }, &folds, diag);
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

test "overlap: a wedge's one top and one bottom sharing corners off one line, whatever the angle between them, are folded back for the rules to read, in every frame and numbering, and what they find lying on each other among them (finds nt and nx)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (WEDGE_CASES) |case| {
        errdefer std.debug.print("{any}\n", .{case});
        var wedge = try stripWedge(testing.allocator, tol, &WEDGE_AT, &case.offs, case.slope, &diag);
        defer wedge.deinit();
        try testing.expect(!try foldsBack(&wedge, &diag));
        // The strips one face, as a boolean's simplification makes them
        try joinWhole(&wedge, &diag);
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

/// The corners of a box with its top at 0 and of a prism whose ridge lies `d` over it, from
/// `from` to `to`, its sides `rise` up and `out` across, the second leaning over the first where
/// that is negative; and the two solids' triangles, one polyhedron.
fn ridgeOverBox(d: f64, from: vec.Vec2, to: vec.Vec2, rise: [2]f64, out: [2]f64) [14]Vec3 {
    const s = 0.75;
    const way = vec.normalized(Vec3{ to[0] - from[0], to[1] - from[1], 0 }).?;
    const across: Vec3 = .{ -way[1], way[0], 0 };
    const p: Vec3 = .{ from[0], from[1], d };
    const q: Vec3 = .{ to[0], to[1], d };
    return .{
        .{ -s, -s, -1 },                                               .{ s, -s, -1 },                                                .{ s, s, -1 },                                                  .{ -s, s, -1 },
        .{ -s, -s, 0 },                                                .{ s, -s, 0 },                                                 .{ s, s, 0 },                                                   .{ -s, s, 0 },
        p,                                                             q,                                                             vec.add(p, vec.addScaled(.{ 0, 0, rise[0] }, across, -out[0])), vec.add(q, vec.addScaled(.{ 0, 0, rise[0] }, across, -out[0])),
        vec.add(q, vec.addScaled(.{ 0, 0, rise[1] }, across, out[1])), vec.add(p, vec.addScaled(.{ 0, 0, rise[1] }, across, out[1])),
    };
}
const RIDGE_BOX = [_][3]u32{
    .{ 0, 2, 1 },  .{ 0, 3, 2 },   .{ 4, 5, 6 },  .{ 4, 6, 7 },   .{ 0, 1, 5 },    .{ 0, 5, 4 },    .{ 1, 2, 6 },   .{ 1, 6, 5 },   .{ 2, 3, 7 }, .{ 2, 7, 6 }, .{ 3, 0, 4 }, .{ 3, 4, 7 },
    .{ 8, 9, 11 }, .{ 8, 11, 10 }, .{ 8, 12, 9 }, .{ 8, 13, 12 }, .{ 10, 12, 13 }, .{ 10, 11, 12 }, .{ 8, 10, 13 }, .{ 9, 12, 11 },
};

test "overlap: one solid's ridge over another's flat is refused under two zones wherever it passes from one of the flat's triangles to the next or over its edge, and made past them (audit F's row 22; ti)" {
    talloc.begin();
    defer talloc.end();
    const Place = struct { from: vec.Vec2, to: vec.Vec2, rise: [2]f64 = .{ 0.6, 0.6 }, out: [2]f64 = .{ 0.5, 0.5 } };
    const places = [_]Place{
        // Over the flat's diagonal, beside it, and out over the flat's edge
        .{ .from = .{ -0.4, 0 }, .to = .{ 0.35, 0 } },
        .{ .from = .{ -0.4, 0.4 }, .to = .{ 0.2, 0.4 } },
        .{ .from = .{ -0.2, 0.1 }, .to = .{ 1.3, -0.2 } },
        // Sides so level that each lies in the flat's plane for some way
        .{ .from = .{ -0.4, 0 }, .to = .{ 0.35, 0 }, .rise = .{ 0.04, 0.04 } },
        // The second side leaning over the first: its plane meets the flat's beside the ridge
        .{ .from = .{ 0.3, -0.2 }, .to = .{ 1.1, 0.3 }, .rise = .{ 0.1, 0.3 }, .out = .{ 0.3, -0.1 } },
        .{ .from = .{ 0.7263, -0.0229 }, .to = .{ 0.8314, -0.2148 }, .rise = .{ 0.0863, 0.4085 }, .out = .{ 0.3, -0.09 } },
        .{ .from = .{ 0.0055, 0.8434 }, .to = .{ 0.1114, 0.3397 }, .rise = .{ 0.0813, 0.2332 }, .out = .{ 0.3, -0.09 } },
        .{ .from = .{ 0.4635, -0.8591 }, .to = .{ 0.3312, -0.7285 }, .rise = .{ 0.0342, 0.2241 }, .out = .{ 0.3, -0.09 } },
    };
    for (places, 0..) |place, i| for ([_]f64{ 0.5, 1.2, 1.5, 1.99, 2, 2.01, 3 }) |zones| for ([_]bool{ false, true }) |ridge_first| for (test_moves.MOVES) |move| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("place {d}, {d} zones, the ridge's faces first {}, {s}: {f}\n", .{ i, zones, ridge_first, move.name, diag });
        var points = ridgeOverBox(zones * tol.zone, place.from, place.to, place.rise, place.out);
        for (&points) |*p| p.* = move.affine.point(p.*);
        var triangles = RIDGE_BOX;
        if (ridge_first) std.mem.reverse([3]u32, &triangles);
        if (move.affine.determinant() < 0) for (&triangles) |*t| std.mem.swap(u32, &t[1], &t[2]);
        if (primitives.polyhedron(talloc.allocator(), tol, &points, &triangles, &diag)) |made| {
            var solid = made;
            defer solid.deinit();
            try testing.expect(zones > 2);
        } else |_| {
            try testing.expect(zones <= 2);
            try testing.expectEqual(if (zones == 2) check.Rule.at_tolerance else .below_feature_size, diag.first().?.code);
        }
    };
}

/// Hinges a few zones wide whose faces open out within the angular tolerance and past it: how far
/// apart the hinge's corners lie in zones, and the slope in units of that tolerance.
const HINGES = [_]struct { zones: f64, slope: f64 }{
    .{ .zones = 5, .slope = 0.5 },
    .{ .zones = 5, .slope = 1.1 },
    .{ .zones = 5, .slope = 2 },
    .{ .zones = 5, .slope = 8 },
    .{ .zones = 5, .slope = 20 },
    .{ .zones = 10, .slope = 2 },
    .{ .zones = 10, .slope = 5 },
};

test "overlap: a hinge a few zones wide opening out within the angular tolerance and past it is made by the hull with no face lying through another at the corners they share (finds ol and oa)" {
    // Three corners of the top and the bottom within the zone of both planes, off one line: one
    // face each, the two were through each other, first made so and then refused. The hull keeps
    // the facets at the hinge apart
    for (HINGES) |case| for (test_moves.MOVES) |move| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("{any}, {s}: {f}\n", .{ case, move.name, diag });
        const h = case.zones * tol.zone;
        const k = WEDGE_SLOPE_AT * case.slope;
        const p: vec.Vec2 = .{ tol.angleSine() * h * 0.5, -h };
        const q: vec.Vec2 = .{ p[0] + h * @cos(std.math.pi / 6.0), p[1] - h * @sin(std.math.pi / 6.0) };
        var points = [_]Vec3{ .{ 0, 0, 0 }, .{ p[0], p[1], -k * p[1] }, .{ q[0], q[1], -k * q[1] }, .{ 1, 0.3, 0 }, .{ 1, 1, 0 }, .{ 0.6, 1, 0 }, .{ 1, 0.3, -0.3 * k }, .{ 1, 1, -k }, .{ 0.6, 1, -k } };
        for (&points) |*x| x.* = move.affine.point(x.*);
        var solid = try hull.hull(testing.allocator, tol, &points, &diag);
        defer solid.deinit();
        try overlap.check(testing.allocator, &solid, .{}, &diag);
        // `k·y` high over the quadrilateral the hinge is a corner of, two triangles from it: a
        // third of the heights at each one's corners times its area
        const volume = k * (0.35 * (0.3 + 1) / 3.0 + 0.2 * (1.0 + 1) / 3.0);
        try testing.expectApproxEqAbs(volume, (try mass.mass(&solid, .{}, &diag)).volume, 2 * tol.zone);
    };
}

test "overlap: a top and the face going on from it, falling 0.0085 rad from a chain of corners off one line, are read by the rules, which find nothing: they lie beside each other (find nt's control)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const off = 3 * tol.xsect;
    var solid = try hull.hull(testing.allocator, tol, &.{ .{ 0, 0, 0 }, .{ 1, -off, 0 }, .{ 2, 0, 0 }, .{ 0, 1, 0 }, .{ 2, 1, 0 }, .{ 0, -1, -WEDGE_SLOPE }, .{ 2, -1, -WEDGE_SLOPE }, .{ 0, -1, -1 }, .{ 2, -1, -1 }, .{ 0, 1, -1 }, .{ 2, 1, -1 } }, &diag);
    defer solid.deinit();
    // The top and the face beside it each with the three corners, or the case says nothing
    try testing.expectEqual(7, solid.counts().faces);
    try testing.expectEqual(11, solid.counts().vertices);
    // A pair of the sign's since faces that face one way are (find 8 of the conditions' audit)
    try testing.expect(try foldsBack(&solid, &diag));
    try testing.expectEqual(null, try refusalOf(&solid));
}

/// `overlap.check`'s refusal of the wedge's one top over its bottom, in every frame and numbering,
/// where `code` is one, and `refuseMade`'s alike; sound where it is null.
fn expectSteepWedge(at: []const f64, offs: []const f64, slope: f64, code: ?diagnostics.Code) !void {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var wedge = try stripWedge(testing.allocator, tol, at, offs, slope, &diag);
    defer wedge.deinit();
    try joinWhole(&wedge, &diag);
    try testing.expectEqual(5, wedge.counts().faces);
    for (test_moves.MOVES) |move| {
        errdefer std.debug.print("{any} off by {any}, slope {d}, {s}\n", .{ at, offs, slope, move.name });
        var moved = try transform.transform(testing.allocator, &wedge, &move.affine, .{}, &diag);
        defer moved.deinit();
        for (WEDGE_SEEDS) |seed| {
            var renumbered = try test_renumber.renumbered(testing.allocator, &moved, seed);
            defer renumbered.deinit();
            const made = try refusalOf(&renumbered);
            try testing.expectEqual(code, if (made) |f| f.code else null);
            var scratch = Diagnostics.init(testing.allocator);
            defer scratch.deinit();
            if (overlap.check(testing.allocator, &renumbered, .{}, &scratch)) |_| try testing.expectEqual(null, code) else |_| try testing.expect(code != null);
        }
    }
}

test "overlap: a wedge's top on its bottom between corners of their hinge two places apart and more is refused past the angular tolerance as within it, one corner or several, and sound where the hinge bends in (find vc)" {
    for (STEEP_SLOPES) |slope| for (STEEP_HINGES) |case| {
        // Off the bottom's plane by more than the zone the bottom is no one face
        const off = case.off orelse @sqrt(1 + slope * slope);
        if (@abs(off) * slope > 0.45) continue;
        try expectSteepWedge(&STEEP_AT, &.{off}, slope, case.code);
    };
    for (STEEP_SLOPES[0..2]) |slope| for (STEEP_CHAINS) |case| try expectSteepWedge(&STEEP_CHAIN, &case.offs, slope, case.code);
}

test "overlap: faces folded back over each other are refused by how far off one line their corners lie, against half the tolerance (the review of finds nt and nx)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for ([_][2]f64{ .{ 3, 3 }, .{ 0, 7 } }) |offs| {
        errdefer std.debug.print("{any}\n", .{offs});
        var wedge = try stripWedge(testing.allocator, tol, &WEDGE_AT, &offs, WEDGE_SLOPE, &diag);
        defer wedge.deinit();
        try joinWhole(&wedge, &diag);
        const refused = try refusalOf(&wedge) orelse return error.TestNotRefused;
        try testing.expectEqual(.below_feature_size, refused.code);
        try testing.expectApproxEqRel(offs[1] * tol.xsect, refused.measured, 1e-6);
        try testing.expectApproxEqRel(0.5 * tol.xsect, refused.threshold, 1e-12);
    }
}

test "overlap: two faces whose angle and a chord of whose shared corners are both at their limits are refused, each question read both ways with the other either way (the review of finds nt and nx)" {
    // The chord inside by the loops, the faces lie on each other, parallel or not
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (CHORD_CASES) |case| {
        errdefer std.debug.print("{any}\n", .{case});
        const off = CHORD_OFF * case.chord;
        var wedge = try stripWedge(testing.allocator, tol, &WEDGE_AT, &.{ off, -off }, case.slope, &diag);
        defer wedge.deinit();
        try joinWhole(&wedge, &diag);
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
    try joinWhole(&solids, &diag);
    for (0..8) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var renumbered = try test_renumber.renumbered(testing.allocator, &solids, seed);
        defer renumbered.deinit();
        const refused = try refusalOf(&renumbered) orelse return error.TestNotRefused;
        try testing.expectEqual(.below_feature_size, refused.code);
    }
}

test "overlap: a polyhedron's triangles passing through others away from any near feature are refused by it, the faces they pass through folded back soundly or not (tc)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (THROUGH_CASES) |case| {
        errdefer std.debug.print("{any}\n", .{case});
        var points: std.ArrayList(Vec3) = .empty;
        defer points.deinit(testing.allocator);
        var triangles: std.ArrayList([3]u32) = .empty;
        defer triangles.deinit(testing.allocator);
        try addStripWedge(testing.allocator, tol, &WEDGE_AT, &case.offs, WEDGE_SLOPE, 0, &points, &triangles);
        var body = try primitives.polyhedron(testing.allocator, tol, points.items, triangles.items, &diag);
        defer body.deinit();
        try joinWhole(&body, &diag);
        try testing.expectEqual(case.folds, try foldsBack(&body, &diag));
        try testing.expectEqual(null, try refusalOf(&body));
        const first: u32 = @intCast(points.items.len);
        try points.appendSlice(testing.allocator, &THROUGH_CORNERS);
        for (THROUGH_TRIANGLES) |t| try triangles.append(testing.allocator, .{ first + t[0], first + t[1], first + t[2] });
        try testing.expectError(error.NotValid, primitives.polyhedron(testing.allocator, tol, points.items, triangles.items, &diag));
        try testing.expectEqual(diagnostics.Code.faces_intersect, diag.first().?.code);
        diag.clear();
    }
}

/// The round solids and holes of the test below, `w` across at their narrowest.
const Round = enum {
    sphere,
    tube,
    ring_hole,
    hole,
    split_hole,
    turned_hole,
    lens,
    cones,

    fn make(self: Round, w: f64, diag: *Diagnostics) !Body {
        const allocator = talloc.allocator();
        const square = [_]vec.Vec2{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 } };
        var plate: [4]primitives.OutlineEdge = undefined;
        for (&plate, 0..) |*e, i| e.* = .{ .a = square[i], .b = square[(i + 1) % 4] };
        const r = w / 2;
        switch (self) {
            .sphere => return primitives.sphere(allocator, tol, r, diag),
            .tube => return primitives.torus(allocator, tol, 5, r, diag),
            .ring_hole => return primitives.torus(allocator, tol, 5, 5 - r, diag),
            .hole, .split_hole => {
                const turn: f64 = if (self == .split_hole) 0.7 else 0;
                const a: vec.Vec2 = .{ 0.2 + r * @cos(turn), r * @sin(turn) };
                const b: vec.Vec2 = .{ 0.2 - r * @cos(turn), -r * @sin(turn) };
                const arc: primitives.OutlineArc = .{ .c = .{ 0.2, 0 }, .r = r, .ccw = true };
                const round = [_]primitives.OutlineEdge{ .{ .a = a, .b = b, .arc = arc }, .{ .a = b, .b = a, .arc = arc } };
                var sheet = try primitives.outlines(allocator, tol, &.{ &plate, &round }, diag);
                defer sheet.deinit();
                return sweep.extrude(allocator, &sheet, .{ 0, 0, 1 }, .{}, diag);
            },
            // Made at a finer tolerance, under which the profile stays off the axis, and may itself be half
            // as wide as what it is turned to: an arc from the axis to the axis, and two cones base to base
            .turned_hole, .lens, .cones => {
                const c: vec.Vec2 = .{ 1 + r, 0 };
                const arc: primitives.OutlineArc = .{ .c = c, .r = 1, .ccw = true };
                const bow = (0.01 + r * r) / (2 * r);
                const profile: []const primitives.OutlineEdge = switch (self) {
                    .lens => &.{ .{ .a = .{ 0, -0.1 }, .b = .{ 0, 0.1 }, .arc = .{ .c = .{ r - bow, 0 }, .r = bow, .ccw = true } }, .{ .a = .{ 0, 0.1 }, .b = .{ 0, -0.1 } } },
                    .cones => &.{ .{ .a = .{ 0, 0 }, .b = .{ 1, r } }, .{ .a = .{ 1, r }, .b = .{ 0, w } }, .{ .a = .{ 0, w }, .b = .{ 0, 0 } } },
                    else => &.{ .{ .a = .{ 2 + r, 0 }, .b = .{ r, 0 }, .arc = arc }, .{ .a = .{ r, 0 }, .b = .{ 2 + r, 0 }, .arc = arc } },
                };
                var sheet = try primitives.outlines(allocator, fine, &.{profile}, diag);
                defer sheet.deinit();
                var body = try sweep.revolve(allocator, &sheet, vec.ZERO3, vec.Y3, 2 * std.math.pi, .{}, diag);
                errdefer body.deinit();
                body.tol = tol;
                _ = try overlap.refuseMade(allocator, &body, "the ring", .{}, diag);
                return body;
            },
        }
    }
};

test "overlap: a round solid and a round hole are kept the tolerance across by their diameter, a ring by its tube's and its hole's, a lens by its middle, two cones by their tips, wherever their circles are split (finds oy, td)" {
    talloc.begin();
    defer talloc.end();
    for (std.enums.values(Round)) |round| for ([_]f64{ 1.5, 1.9, 1.99, 2, 2.01, 3 }) |zones| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{t}, {d} zones: {f}\n", .{ round, zones, diag });
        if (round.make(zones * tol.zone, &diag)) |made| {
            var solid = made;
            defer solid.deinit();
            try testing.expect(zones > 2);
            diag.clear();
            // Warned of as near while within twice the limit
            try overlap.check(talloc.allocator(), &solid, .{}, &diag);
            try testing.expectEqual(1, diag.warnings());
            const near = diag.findings.items[0];
            try testing.expectEqual(diagnostics.Code.features_near, near.code);
            try testing.expectApproxEqAbs(zones * tol.zone, near.measured, 1e-12);
        } else |_| {
            try testing.expect(zones <= 2);
            try testing.expectEqual(if (zones == 2) diagnostics.Code.at_tolerance else .pinched, diag.first().?.code);
        }
    };
}

test "overlap: a disc that touches the axis at a point, turned in part, is as thick as it is across, its generator come round to the place it starts at" {
    talloc.begin();
    defer talloc.end();
    for ([_]f64{ 1, 3, 4, 6 }) |turn| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("turned {d}: {f}\n", .{ turn, diag });
        const arc: primitives.OutlineArc = .{ .c = .{ 1, 0 }, .r = 1, .ccw = true };
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&.{ .{ .a = .{ 0, 0 }, .b = .{ 2, 0 }, .arc = arc }, .{ .a = .{ 2, 0 }, .b = .{ 0, 0 }, .arc = arc } }}, &diag);
        defer sheet.deinit();
        var body = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, turn, .{}, &diag);
        defer body.deinit();
        try overlap.check(talloc.allocator(), &body, .{}, &diag);
        try testing.expectEqual(0, diag.warnings());
    }
}

test "overlap: a solid whose tips on its axis are past the tolerance from each other and from its flanks is sound however near, turned whole and past the half, in every frame" {
    // The stretch of the axis between two tips is a side of theirs alone: not of a tip and itself, nor of a
    // generator's end off the axis
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    const room = lines(8, .{ .{ 0, -3 }, .{ 1 + 2 * z, -3 }, .{ 1 + 2 * z, 5 }, .{ 0, 5 }, .{ 0, 2.5 * z }, .{ 2 * z, 4 }, .{ 2 * z, -2 }, .{ 0, 0 } });
    const disc = lines(4, .{ .{ 0, 0 }, .{ 0.15, -3.1 * z }, .{ 0.15, 3.4 }, .{ 0, 4.7 * z } });
    // A cone's tip under a shallow cap's, its rim a few zones from the axis
    var cap = lines(3, .{ .{ 0, 0 }, .{ 2.4196 * z, 2.3129 * z }, .{ 0, 4.6258 * z } });
    const Case = struct { profile: []const primitives.OutlineEdge, at: Tolerance, turn: f64 };
    cap[1].arc = circleThrough(cap[1].a, cap[1].b, 3.33724 * z);
    for ([_]Case{
        .{ .profile = &room, .at = tol, .turn = 2 * std.math.pi },
        .{ .profile = &disc, .at = tol, .turn = 4.5 },
        .{ .profile = &cap, .at = fine, .turn = 2 * std.math.pi },
    }, 0..) |case, k| for (test_moves.movesAt(OUT), 0..) |placed, m| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("profile {d}, move {d}: {f}\n", .{ k, m, diag });
        var sheet = try primitives.outlines(talloc.allocator(), case.at, &.{case.profile}, &diag);
        defer sheet.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, case.turn, .{}, &diag);
        defer solid.deinit();
        var moved = try transform.transform(talloc.allocator(), &solid, &placed.affine, .{}, &diag);
        defer moved.deinit();
        try overlap.check(talloc.allocator(), &moved, .{ .tolerance = tol }, &diag);
    };
}

/// The arc of radius `r` from `a` to `b` to the right of the way between, run clockwise.
fn circleThrough(a: vec.Vec2, b: vec.Vec2, r: f64) primitives.OutlineArc {
    const d = vec.sub2(b, a);
    const l = vec.length2(d);
    const back = @sqrt(r * r - l * l / 4) / l;
    return .{ .c = .{ (a[0] + b[0]) / 2 + d[1] * back, (a[1] + b[1]) / 2 - d[0] * back }, .r = r, .ccw = false };
}

/// A box 2 by 2 by 1 whose top is a fan about its last point.
const FAN_TRIANGLES = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 5 }, .{ 0, 5, 4 }, .{ 1, 2, 6 }, .{ 1, 6, 5 }, .{ 2, 3, 7 }, .{ 2, 7, 6 }, .{ 3, 0, 4 }, .{ 3, 4, 7 }, .{ 4, 5, 8 }, .{ 5, 6, 8 }, .{ 6, 7, 8 }, .{ 7, 4, 8 } };
const FAN_POINTS = [_]Vec3{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 2, 2, 0 }, .{ 0, 2, 0 }, .{ 0, 0, 1 }, .{ 2, 0, 1 }, .{ 2, 2, 1 }, .{ 0, 2, 1 } };
/// A wedge's thin edge under a unit box's bottom edge, its top passing under that edge within the
/// intersection tolerance: how far in and under it lies, in zones, and its rises.
const TIP_IN = [_]f64{ 2.2, 3, 4.01, 5 };
const TIP_UNDER = [_]f64{ 2.01, 2.5, 3 };
const TIP_RISES = [_]f64{ 0.21615726115501857, 0.5662757579786402 };

/// A sector turned by a hair about its straight side, its caps two planes that angle apart: its
/// radius, its height, half the angle its top bows through and its turns.
const HAIR_R: f64 = 271.8517447753693;
const HAIR_HEIGHT: f64 = 81.55552343261661;
const HAIR_BOW: f64 = 0.25;
const HAIR_TURNS = [_]f64{ 2.293207355068582e-7, 2.48169562431551e-7, 4e-7 };

/// Where that point is put, and whether the mesh is made or what it is refused as: over the
/// bottom, just over it and past two zones off, through it, through a side (whose fan shares
/// corners with it), out over the top's edge leaning past a side and clear of it.
const FAN_MIDDLES = [_]struct { at: Vec3, code: ?diagnostics.Code }{
    .{ .at = .{ 1, 1.1, 0.5 }, .code = null },
    .{ .at = .{ 1, 1.1, 2.1e-5 }, .code = null },
    .{ .at = .{ 1, 1.1, 1.9e-5 }, .code = .pinched },
    .{ .at = .{ 1, 1.1, -0.5 }, .code = .faces_intersect },
    .{ .at = .{ 1, 1.1, -1e-3 }, .code = .faces_intersect },
    .{ .at = .{ 2.7, 0.9, 0.4 }, .code = .faces_intersect },
    .{ .at = .{ 2.7, 0.9, 1.4 }, .code = null },
};

test "overlap: a box whose top's middle is pulled about is made while its fan stays clear of the other faces and refused where it passes through one, in every move and listing (tc)" {
    talloc.begin();
    defer talloc.end();
    for (FAN_MIDDLES) |case| for (test_moves.MOVES) |move| for ([_]bool{ false, true }) |backwards| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{any}, {s}, listed backwards {}: {f}\n", .{ case, move.name, backwards, diag });
        var points = FAN_POINTS ++ [_]Vec3{case.at};
        for (&points) |*p| p.* = move.affine.point(p.*);
        var triangles = FAN_TRIANGLES;
        if (backwards) std.mem.reverse([3]u32, &triangles);
        if (move.affine.determinant() < 0) for (&triangles) |*t| std.mem.swap(u32, &t[1], &t[2]);
        try expectPolyhedron(&points, &triangles, case.code, &diag);
    };
    // A tetrahedron with one face a fan pulled through another, which every triangle of the fan
    // shares a corner with
    for ([_]f64{ 0.3, -0.3 }) |height| for (test_moves.MOVES) |move| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("the fan's middle at {d}, {s}: {f}\n", .{ height, move.name, diag });
        var points = [_]Vec3{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 0, 2, 0 }, .{ 0, 0, 2 }, .{ 0.4, 0.4, height } };
        for (&points) |*p| p.* = move.affine.point(p.*);
        var triangles = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 0, 3, 2 }, .{ 4, 1, 2 }, .{ 4, 2, 3 }, .{ 4, 3, 1 } };
        if (move.affine.determinant() < 0) for (&triangles) |*t| std.mem.swap(u32, &t[1], &t[2]);
        try expectPolyhedron(&points, &triangles, if (height > 0) null else .faces_intersect, &diag);
    };
}

/// The polyhedron made, or refused as `code`, not valid where its faces pass through each other.
fn expectPolyhedron(points: []const Vec3, triangles: []const [3]u32, code: ?diagnostics.Code, diag: *Diagnostics) !void {
    if (primitives.polyhedron(talloc.allocator(), tol, points, triangles, diag)) |made| {
        var solid = made;
        defer solid.deinit();
        try testing.expectEqual(null, code);
    } else |err| {
        try testing.expectEqual(code, diag.first().?.code);
        if (code.? == .faces_intersect) try testing.expectEqual(error.NotValid, err);
    }
}

/// Whether a solid whose features are as near as `apart` says was made or refused as it is to be.
fn expectApart(apart: @TypeOf(APART[0]), made: diagnostics.Error!Body, diag: *const Diagnostics) !void {
    if (made) |solid| {
        var body = solid;
        defer body.deinit();
        try testing.expectEqual(.made, apart.code);
    } else |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        const code = diag.first().?.code;
        try testing.expect(if (apart.code == .at_tolerance) code == .at_tolerance else apart.code == .refused and code != .at_tolerance);
    }
}

fn arcOf(c: vec.Vec2, r: f64, from: f64, to: f64) primitives.OutlineEdge {
    return .{ .a = .{ c[0] + r * @cos(from), c[1] + r * @sin(from) }, .b = .{ c[0] + r * @cos(to), c[1] + r * @sin(to) }, .arc = .{ .c = c, .r = r, .ccw = true } };
}

fn lines(comptime n: usize, corners: [n]vec.Vec2) [n]primitives.OutlineEdge {
    var out: [n]primitives.OutlineEdge = undefined;
    for (&out, 0..) |*e, i| e.* = .{ .a = corners[i], .b = corners[(i + 1) % n] };
    return out;
}

test "overlap: two features of one solid that do not meet are kept the tolerance apart by their distance, whatever they are: corners, ends and round sides, extruded and turned (find nu, ta)" {
    talloc.begin();
    defer talloc.end();
    const a = talloc.allocator();
    const pi = std.math.pi;
    // Turned whole, no cap has the pair as edges: the generators do (te)
    const disc: vec.Vec2 = .{ 3, 2 };
    const plate = lines(4, .{ .{ 1, 0 }, .{ 5, 0 }, .{ 5, 4 }, .{ 1, 4 } });
    for (APART) |apart| {
        const w = apart.zones * tol.zone;
        const tip = lines(4, .{ .{ 3, 2 }, .{ 2.5, 2.5 }, .{ 2, 2 }, .{ 2.5, 1.5 } });
        // The other's tip beside it, the end of its flat, and round holes by the plate's side and
        // by each other: every pair on the boundaries of both its faces
        const facing = lines(4, .{ .{ 3 + w, 2 }, .{ 3.5, 1.5 }, .{ 4, 2 }, .{ 3.5, 2.5 } });
        const end = lines(4, .{ .{ 3 + w, 2 }, .{ 4, 2 }, .{ 4, 2.5 }, .{ 3 + w, 2.5 } });
        const low = [2]primitives.OutlineEdge{ arcOf(.{ 3, 0.5 + w }, 0.5, 0, pi), arcOf(.{ 3, 0.5 + w }, 0.5, pi, 2 * pi) };
        const beside = [2]primitives.OutlineEdge{ arcOf(.{ 4 + w, 2 }, 0.5, 0, pi), arcOf(.{ 4 + w, 2 }, 0.5, pi, 2 * pi) };
        const middle = [2]primitives.OutlineEdge{ arcOf(disc, 0.5, 0, pi), arcOf(disc, 0.5, pi, 2 * pi) };
        // A disc slit from its rim to `w` short of the other side: one edge joins the slit's end to
        // the rim, whose far side it all but reaches
        const last = arcOf(disc, 1, 0, 2 * pi - 0.2);
        const slit = [3]primitives.OutlineEdge{ last, .{ .a = last.b, .b = .{ 2 + w, 2 } }, .{ .a = .{ 2 + w, 2 }, .b = last.a } };
        // Walls upright and slanting, a hole's lowest place where its circle is not split, and a hole
        // over a flat end no wider than it
        const thin = lines(4, .{ .{ 3, 0 }, .{ 3 + w, 0 }, .{ 3 + w, 3 }, .{ 3, 3 } });
        const slope = w / 0.6;
        const slanting = lines(4, .{ .{ 3, 0 }, .{ 3 + slope, 0 }, .{ 7 + slope, 3 }, .{ 7, 3 } });
        const over = [2]primitives.OutlineEdge{ arcOf(.{ 3, 0.5 + w }, 0.5, pi / 2.0, 1.5 * pi), arcOf(.{ 3, 0.5 + w }, 0.5, 1.5 * pi, 2.5 * pi) };
        const cases = [_][]const []const primitives.OutlineEdge{ &.{ &plate, &tip, &facing }, &.{ &plate, &tip, &end }, &.{ &plate, &low }, &.{ &plate, &middle, &beside }, &.{&slit}, &.{&slanting}, &.{ &plate, &over }, &.{&thin} };
        for (cases, 0..) |contours, k| for (test_moves.movesAt(OUT), 0..) |placed, m| for ([_]?f64{ null, 1.1, 2 * pi }) |turned| {
            const move = placed.affine;
            var diag = Diagnostics.init(a);
            defer diag.deinit();
            errdefer std.debug.print("{d} zones, case {d}, move {d}, turned {?d}: {f}\n", .{ apart.zones, k, m, turned, diag });
            var drawn = try primitives.outlines(a, fine, contours, &diag);
            defer drawn.deinit();
            var sheet = try transform.transform(a, &drawn, &move, .{}, &diag);
            defer sheet.deinit();
            const at: diagnostics.Options = .{ .tolerance = tol };
            const made = if (turned) |angle| sweep.revolve(a, &sheet, move.point(vec.ZERO3), move.vector(if (placed.mirrored) vec.neg(vec.Y3) else vec.Y3), angle, at, &diag) else sweep.extrude(a, &sheet, move.vector(.{ 0, 0, 1 }), at, &diag);
            try expectApart(apart, made, &diag);
        };
    }
}

test "overlap: two edges of one polyhedron crossing over each other are kept the tolerance apart, joined by its every other edge or by none (ta)" {
    talloc.begin();
    defer talloc.end();
    const a = talloc.allocator();
    for (APART) |apart| for (test_moves.MOVES, 0..) |move, m| for ([_]bool{ false, true }) |turned| {
        const w = apart.zones * tol.zone;
        // A flat tetrahedron's two long edges, its lower one listed first or last
        var points = [4]Vec3{ .{ -1, 0, 0 }, .{ 1, 0.1, 0 }, .{ 0, -1, w }, .{ 0.2, 1, w } };
        for (&points) |*p| p.* = move.affine.point(p.*);
        var triangles = [4][3]u32{ .{ 0, 1, 2 }, .{ 0, 3, 1 }, .{ 2, 1, 3 }, .{ 0, 2, 3 } };
        if (turned) std.mem.reverse([3]u32, &triangles);
        if (move.mirrored) for (&triangles) |*t| std.mem.swap(u32, &t[0], &t[1]);
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        errdefer std.debug.print("{d} zones, move {d}: {f}\n", .{ apart.zones, m, diag });
        try expectApart(apart, primitives.polyhedron(a, tol, &points, &triangles, &diag), &diag);
    };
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

test "overlap: a wall between two whole turned faces is kept the tolerance thick by its maker and by the check, by its generators wherever they are split (te)" {
    talloc.begin();
    defer talloc.end();
    const a = talloc.allocator();
    const pi = std.math.pi;
    // A ring's rind, and a ring hole by a tube's wall: no rim of one is near the other
    for (APART) |apart| for (0..2) |k| for (test_moves.movesAt(OUT)) |placed| {
        const w = apart.zones * tol.zone;
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        errdefer std.debug.print("{d} zones, case {d}: {f}\n", .{ apart.zones, k, diag });
        const outer: [2]primitives.OutlineEdge = .{ arcOf(.{ 5, 2 }, 1, 0.3, 0.3 + pi), arcOf(.{ 5, 2 }, 1, 0.3 + pi, 0.3 + 2 * pi) };
        const off = 0.1 - w;
        const inner: [2]primitives.OutlineEdge = .{ arcOf(.{ 5 + off, 2 }, 0.9, 0.3, 0.3 + pi), arcOf(.{ 5 + off, 2 }, 0.9, 0.3 + pi, 0.3 + 2 * pi) };
        const bulge = lines(4, .{ .{ 6.5, 0 }, .{ 8, 0 }, .{ 8, 4 }, .{ 6.5, 4 } });
        const beside: [2]primitives.OutlineEdge = .{ arcOf(.{ 7, 2 }, 0.5 - w, 0.3, 0.3 + pi), arcOf(.{ 7, 2 }, 0.5 - w, 0.3 + pi, 0.3 + 2 * pi) };
        const contours: []const []const primitives.OutlineEdge = switch (k) {
            0 => &.{ &outer, &inner },
            else => &.{ &bulge, &beside },
        };
        // Made at a tolerance it is far from, then moved and checked at the one it is near; and at that one
        var drawn = try primitives.outlines(a, fine, contours, &diag);
        defer drawn.deinit();
        try expectApart(apart, sweep.revolve(a, &drawn, vec.ZERO3, vec.Y3, 2 * pi, .{ .tolerance = tol }, &diag), &diag);
        diag.clear();
        var ring = try sweep.revolve(a, &drawn, vec.ZERO3, vec.Y3, 2 * pi, .{ .tolerance = fine }, &diag);
        defer ring.deinit();
        var moved = try transform.transform(a, &ring, &placed.affine, .{ .tolerance = fine }, &diag);
        defer moved.deinit();
        if (overlap.check(a, &moved, .{ .tolerance = tol }, &diag)) try testing.expect(apart.code != .refused) else |err| {
            try testing.expectEqual(error.Degenerate, err);
            try testing.expectEqual(.refused, apart.code);
        }
    };
}

test "overlap: round sides swept leaning are kept the tolerance apart as seen along the sweep: a bar, a hole, and two sides bulging toward each other or one within the other (te)" {
    talloc.begin();
    defer talloc.end();
    const a = talloc.allocator();
    const pi = std.math.pi;
    for (APART) |apart| for ([_]f64{ 0.2, 0.5, 0.9 }) |rise| for (0..4) |k| for (test_moves.movesAt(OUT), 0..) |placed, m| {
        const w = apart.zones * tol.zone;
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        errdefer std.debug.print("{d} zones, rise {d}, case {d}, move {d}: {f}\n", .{ apart.zones, rise, k, m, diag });
        // The lean is along y, so what is `w` thick there is `w / rise` in the drawing
        const d = w / rise;
        const c: vec.Vec2 = .{ 2, 2 };
        const bar = [2]primitives.OutlineEdge{ arcOf(c, d / 2, 0.4, 0.4 + pi), arcOf(c, d / 2, 0.4 + pi, 0.4 + 2 * pi) };
        const plate = lines(4, .{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } });
        const below = [2]primitives.OutlineEdge{ arcOf(.{ 2, 1.5 - d / 2 }, 0.5, 0.4, 0.4 + pi), arcOf(.{ 2, 1.5 - d / 2 }, 0.5, 0.4 + pi, 0.4 + 2 * pi) };
        const above = [2]primitives.OutlineEdge{ arcOf(.{ 2, 2.5 + d / 2 }, 0.5, 0.4, 0.4 + pi), arcOf(.{ 2, 2.5 + d / 2 }, 0.5, 0.4 + pi, 0.4 + 2 * pi) };
        const outer = [2]primitives.OutlineEdge{ arcOf(c, 1, 0.4, 0.4 + pi), arcOf(c, 1, 0.4 + pi, 0.4 + 2 * pi) };
        const inner = [2]primitives.OutlineEdge{ arcOf(.{ 2, 2.5 - d }, 0.5, 0.4, 0.4 + pi), arcOf(.{ 2, 2.5 - d }, 0.5, 0.4 + pi, 0.4 + 2 * pi) };
        const contours: []const []const primitives.OutlineEdge = switch (k) {
            0 => &.{&bar},
            1 => &.{ &plate, &bar },
            2 => &.{ &plate, &below, &above },
            else => &.{ &outer, &inner },
        };
        var drawn = try primitives.outlines(a, fine, contours, &diag);
        defer drawn.deinit();
        var sheet = try transform.transform(a, &drawn, &placed.affine, .{}, &diag);
        defer sheet.deinit();
        try expectApart(apart, sweep.extrude(a, &sheet, placed.affine.vector(.{ 0, @sqrt(1 - rise * rise) / rise, 1 }), .{ .tolerance = tol }, &diag), &diag);
    };
}

/// One of the two sides of the test below facing each other, from (-1, -1) to (1, -1), its place
/// nearest the other at the origin: a flat, a tip, a flat's end, or a bulge.
const Facing = enum {
    line,
    corner,
    end,
    arc,

    /// The pairs of them, each once.
    const PAIRS = [_][2]Facing{ .{ .line, .line }, .{ .line, .corner }, .{ .line, .arc }, .{ .corner, .corner }, .{ .corner, .arc }, .{ .end, .line }, .{ .end, .corner }, .{ .end, .arc }, .{ .arc, .arc } };

    fn points(self: Facing) []const vec.Vec2 {
        const s = @sqrt(0.5);
        return switch (self) {
            .line => &.{ .{ -1, -1 }, .{ -0.5, 0 }, .{ 0.4, 0 }, .{ 1, -1 } },
            .corner => &.{ .{ -1, -1 }, .{ 0, 0 }, .{ 1, -1 } },
            .end => &.{ .{ -1, -1 }, .{ -0.5, 0 }, .{ 0, 0 }, .{ 1, -1 } },
            .arc => &.{ .{ -1, -1 }, .{ -s, s - 1 }, .{ s, s - 1 }, .{ 1, -1 } },
        };
    }

    /// The outline of a block whose two facing sides, `lower` and `upper`, are `apart`, the
    /// material between them or, with `gap`, round them, turned by `turn` and put at (4, 0.25).
    fn outline(lower: Facing, upper: Facing, gap: bool, apart: f64, turn: f64, out: *[16]primitives.OutlineEdge) []const primitives.OutlineEdge {
        var at: [16]vec.Vec2 = undefined;
        var n: usize = 0;
        for (lower.points()) |p| {
            at[n] = p;
            n += 1;
        }
        if (gap) for ([_]vec.Vec2{ .{ 1, -2 }, .{ -2, -2 }, .{ -2, 2 }, .{ 1, 2 } }) |p| {
            at[n] = p;
            n += 1;
        };
        const above = n;
        const up = upper.points();
        for (0..up.len) |i| {
            const p = up[up.len - 1 - i];
            at[n] = .{ p[0], apart - p[1] };
            n += 1;
        }
        const c = @cos(turn);
        const s = @sin(turn);
        const place = struct {
            fn of(p: vec.Vec2, cos: f64, sin: f64) vec.Vec2 {
                return .{ 4 + cos * p[0] - sin * p[1], 0.25 + sin * p[0] + cos * p[1] };
            }
        }.of;
        for (0..n) |i| out[i] = .{ .a = place(at[i], c, s), .b = place(at[(i + 1) % n], c, s) };
        // The bulges' middle pieces, circles of radius 1 whose tops are the places nearest
        if (lower == .arc) out[1].arc = .{ .c = place(.{ 0, -1 }, c, s), .r = 1, .ccw = false };
        if (upper == .arc) out[above + 1].arc = .{ .c = place(.{ 0, apart + 1 }, c, s), .r = 1, .ccw = false };
        return out[0..n];
    }
};

test "overlap: two sides facing each other, whatever they are, across a wall or a gap, are refused under two zones and made past them however they are swept, in every frame (audit F's table; th)" {
    talloc.begin();
    defer talloc.end();
    // The distance is the outline's own, drawn, so that no measure of the kernel's is asked. The
    // sheet is made at a tolerance under which none of it is small
    const drawn = Tolerance.fromZone(1e-8);
    const spot = mat.Affine.translate(.{ -11.7, 5.9, 3.1 }).compose(&mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 2.1));
    const places = [_]struct { turn: f64, move: mat.Affine }{ .{ .turn = 0, .move = .identity }, .{ .turn = std.math.pi / 6.0, .move = .identity }, .{ .turn = 3.5, .move = spot } };
    for (Facing.PAIRS) |pair| for ([_]bool{ false, true }) |gap| for ([_]enum { square, leaning, whole, part }{ .square, .leaning, .whole, .part }) |way| {
        for ([_]f64{ 1.01, 1.99, 2, 2.01 }) |zones| for (places, 0..) |place, k| {
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            errdefer std.debug.print("{t} and {t}, gap {}, {t}, {d} zones, place {d}: {f}\n", .{ pair[0], pair[1], gap, way, zones, k, diag });
            var edges: [16]primitives.OutlineEdge = undefined;
            // Leaning 60 degrees across the sides brings them to half their distance
            const apart = zones * tol.zone * @as(f64, if (way == .leaning) 2 else 1);
            var flat = try primitives.outlines(talloc.allocator(), drawn, &.{Facing.outline(pair[0], pair[1], gap, apart, place.turn, &edges)}, &diag);
            defer flat.deinit();
            var sheet = try transform.transform(talloc.allocator(), &flat, &place.move, .{}, &diag);
            defer sheet.deinit();
            const across = 2 * @sqrt(0.75);
            const result = switch (way) {
                .square => sweep.extrude(talloc.allocator(), &sheet, place.move.vector(vec.Z3), .{ .tolerance = tol }, &diag),
                .leaning => sweep.extrude(talloc.allocator(), &sheet, place.move.vector(.{ -@sin(place.turn) * across, @cos(place.turn) * across, 1 }), .{ .tolerance = tol }, &diag),
                .whole, .part => sweep.revolve(talloc.allocator(), &sheet, place.move.point(vec.ZERO3), place.move.vector(vec.Y3), if (way == .whole) 2 * std.math.pi else 3.1, .{ .tolerance = tol }, &diag),
            };
            if (result) |made| {
                var solid = made;
                defer solid.deinit();
                try testing.expect(zones > 2);
            } else |_| {
                try testing.expect(zones <= 2);
                if (zones == 2) try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
            }
        };
    };
}

/// A strip whose sides share its corners at (-0.5, 0) and (0.5, 0), of the test below: a triangle, a
/// lens of a line and an arc, or a crescent, `apart` high over the lower side; the solid or a hole.
const Strip = enum {
    needle,
    slit,
    lens,
    lens_hole,
    crescent,
    crescent_hole,

    /// How far the crescents' inner arcs bow.
    const BOW = 0.1;

    /// The arc over (-0.5, 0) to (0.5, 0) that rises by `rise`, run toward -x.
    fn arc(rise: f64) primitives.OutlineEdge {
        const r = (0.25 + rise * rise) / (2 * rise);
        return .{ .a = .{ 0.5, 0 }, .b = .{ -0.5, 0 }, .arc = .{ .c = .{ 0, rise - r }, .r = r, .ccw = true } };
    }

    fn back(e: primitives.OutlineEdge) primitives.OutlineEdge {
        var out = e;
        std.mem.swap(vec.Vec2, &out.a, &out.b);
        if (out.arc) |*a| a.ccw = !a.ccw;
        return out;
    }

    fn ring(points: []const vec.Vec2, out: *[8]primitives.OutlineEdge) []primitives.OutlineEdge {
        for (points, out[0..points.len], 0..) |p, *e, i| e.* = .{ .a = p, .b = points[(i + 1) % points.len] };
        return out[0..points.len];
    }

    fn place(p: vec.Vec2, turn: f64) vec.Vec2 {
        return .{ 4 + @cos(turn) * p[0] - @sin(turn) * p[1], 0.25 + @sin(turn) * p[0] + @cos(turn) * p[1] };
    }

    /// The outlines, turned by `turn` and put at (4, 0.25).
    fn outlines(self: Strip, apart: f64, turn: f64, edges: *[2][8]primitives.OutlineEdge) [2][]const primitives.OutlineEdge {
        const base: primitives.OutlineEdge = .{ .a = .{ -0.5, 0 }, .b = .{ 0.5, 0 } };
        const outer = ring(&.{ .{ -2, -2 }, .{ 2, -2 }, .{ 2, 2 }, .{ -2, 2 } }, &edges[0]);
        const out: [2][]primitives.OutlineEdge = switch (self) {
            .slit => .{ outer, ring(&.{ .{ -0.5, 0 }, .{ 0.1, apart }, .{ 0.5, 0 } }, &edges[1]) },
            .needle => .{ ring(&.{ .{ -0.5, 0 }, .{ 0.5, 0 }, .{ 0.1, apart } }, &edges[0]), edges[1][0..0] },
            .lens, .lens_hole, .crescent, .crescent_hole => bowed: {
                const round = self == .crescent or self == .crescent_hole;
                edges[1][0..2].* = .{ if (round) back(arc(BOW)) else base, arc(apart + if (round) @as(f64, BOW) else 0) };
                break :bowed if (self == .lens_hole or self == .crescent_hole) .{ outer, edges[1][0..2] } else .{ edges[1][0..2], edges[0][0..0] };
            },
        };
        for (out) |loop| for (loop) |*e| {
            e.a = place(e.a, turn);
            e.b = place(e.b, turn);
            if (e.arc) |*round| round.c = place(round.c, turn);
        };
        return .{ out[0], out[1] };
    }
};

test "overlap: a strip whose sides share its corners is refused under two zones and made past them however it is swept, a needle or a slit of three corners, a lens or a crescent, in every frame (tf, pz)" {
    // A corner near an edge that a side joins it to was let off as a sharp corner's though the other
    // side joins it to the edge's far end, and two edges with the same two ends were no pair: made
    // turned at any width, and lenses extruded too
    talloc.begin();
    defer talloc.end();
    // Under which none of it is small, and a lens's arc, 24000 in radius, not too large
    const drawn = Tolerance.fromZone(1e-7);
    const far = mat.Affine.translate(.{ 3e3, -2e3, 1e3 }).compose(&mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 2.1));
    const places = [_]struct { turn: f64, move: mat.Affine }{ .{ .turn = 0, .move = .identity }, .{ .turn = std.math.pi / 6.0, .move = mat.Affine.scaleBy(.{ -1, 1, 1 }) }, .{ .turn = 2, .move = far } };
    for (std.enums.values(Strip)) |strip| for ([_]enum { square, leaning, whole, part }{ .square, .leaning, .whole, .part }) |way| {
        for ([_]f64{ 1.05, 1.95, 2.05 }) |zones| for (places, 0..) |place, k| {
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            errdefer std.debug.print("{t}, {t}, {d} zones, place {d}: {f}\n", .{ strip, way, zones, k, diag });
            var edges: [2][8]primitives.OutlineEdge = undefined;
            // Leaning 60 degrees across the sides brings them to half their distance
            const loops = strip.outlines(zones * tol.zone * @as(f64, if (way == .leaning) 2 else 1), place.turn, &edges);
            var flat = try primitives.outlines(talloc.allocator(), drawn, loops[0..if (loops[1].len > 0) 2 else 1], &diag);
            defer flat.deinit();
            var sheet = try transform.transform(talloc.allocator(), &flat, &place.move, .{}, &diag);
            defer sheet.deinit();
            const across = 2 * @sqrt(0.75);
            const result = switch (way) {
                .square => sweep.extrude(talloc.allocator(), &sheet, place.move.vector(vec.Z3), .{ .tolerance = tol }, &diag),
                .leaning => sweep.extrude(talloc.allocator(), &sheet, place.move.vector(.{ -@sin(place.turn) * across, @cos(place.turn) * across, 1 }), .{ .tolerance = tol }, &diag),
                .whole, .part => sweep.revolve(talloc.allocator(), &sheet, place.move.point(vec.ZERO3), if (place.move.determinant() < 0) vec.neg(vec.Y3) else place.move.vector(vec.Y3), if (way == .whole) 2 * std.math.pi else 3.1, .{ .tolerance = tol }, &diag),
            };
            if (result) |made| {
                var solid = made;
                defer solid.deinit();
                try testing.expect(zones > 2);
            } else |_| {
                try testing.expect(zones < 2);
            }
        };
    };
}

/// A corner of the test below: a long side along y = 0 from the tip at the origin, and a short one
/// `length` zones long that ends `off` from it; `Beyond` is what follows there.
const Beyond = enum {
    /// It turns away: the corner is open.
    away,
    /// It turns away in a hole: a slot's sharp end.
    hole,
    /// It runs on beside the long side, a zone and more farther along, then turns away: a corner
    /// none of whose sides ends there lies beside the long side.
    along,

    fn outlines(self: Beyond, length: f64, off: f64, turn: f64, edges: *[2][8]primitives.OutlineEdge) [2][]const primitives.OutlineEdge {
        const z = tol.zone;
        const end: vec.Vec2 = .{ @sqrt(length * length - off * off) * z, off * z };
        const on: vec.Vec2 = .{ end[0] + 40 * z, 1.97 * z };
        const cut = if (self == .along) Strip.ring(&.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ on[0], 1 }, on, end }, &edges[0]) else Strip.ring(&.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ end[0], 1 }, end }, &edges[0]);
        const about = Strip.ring(&.{ .{ -1, -1 }, .{ 2, -1 }, .{ 2, 2 }, .{ -1, 2 } }, &edges[1]);
        for ([_][]primitives.OutlineEdge{ cut, about }) |loop| for (loop) |*e| {
            e.a = Strip.place(e.a, turn);
            e.b = Strip.place(e.b, turn);
        };
        return if (self == .hole) .{ about, cut } else .{ cut, about[0..0] };
    }
};

test "overlap: a corner whose short side ends beside the long one and turns away is made whichever way it is swept, its long side flat or round, and one that runs on beside it is refused (ue)" {
    // Flat, by an extrusion or a turn with the long side square to the axis, the short side's face lay
    // on the long one's and the next one touched it: refused, and made turned any other way
    talloc.begin();
    defer talloc.end();
    const drawn = Tolerance.fromZone(1e-8);
    const far = mat.Affine.translate(.{ 3e3, -2e3, 1e3 }).compose(&mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 2.1));
    const moves = [_]mat.Affine{ .identity, .scaleBy(.{ -1, 1, 1 }), far };
    for (std.enums.values(Beyond)) |beyond| for ([_]enum { square, leaning, whole, part }{ .square, .leaning, .whole, .part }) |way| for ([_]f64{ 0, 0.4 }) |turn| {
        for ([_]f64{ 1.05, 1.95, 2.05 }) |off| for ([_]f64{ 3, 12, 1000 }) |length| for (moves, 0..) |move, k| {
            // Past reach where it ends, the corner is open whatever follows
            if (beyond == .along and off > 2) continue;
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            errdefer std.debug.print("{t}, {t}, turned {d}, {d} zones long, {d} off, move {d}: {f}\n", .{ beyond, way, turn, length, off, k, diag });
            var edges: [2][8]primitives.OutlineEdge = undefined;
            const loops = beyond.outlines(length, off, turn, &edges);
            var flat = try primitives.outlines(talloc.allocator(), drawn, loops[0..if (loops[1].len > 0) 2 else 1], &diag);
            defer flat.deinit();
            var sheet = try transform.transform(talloc.allocator(), &flat, &move, .{}, &diag);
            defer sheet.deinit();
            const result = switch (way) {
                .square => sweep.extrude(talloc.allocator(), &sheet, move.vector(vec.Z3), .{ .tolerance = tol }, &diag),
                .leaning => sweep.extrude(talloc.allocator(), &sheet, move.vector(.{ 0.3, 0.2, 1 }), .{ .tolerance = tol }, &diag),
                .whole, .part => sweep.revolve(talloc.allocator(), &sheet, move.point(vec.ZERO3), if (move.determinant() < 0) vec.neg(vec.Y3) else move.vector(vec.Y3), if (way == .whole) 2 * std.math.pi else 0.8, .{ .tolerance = tol }, &diag),
            };
            if (beyond == .along) {
                try testing.expectError(error.Degenerate, result);
                continue;
            }
            var solid = try result;
            defer solid.deinit();
            try overlap.check(talloc.allocator(), &solid, .{}, &diag);
        };
    };
}

test "overlap: a slit whose round side rises past the tolerance and comes back within it before its flat side ends is a neck, refused in every frame, and one that never rises past it is a corner that opens" {
    // The side between the two was read at its middle alone: under the limit there and over it at the
    // crest, a neck straight up was let off as a corner's, and refused where the caps lay aslant
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    // Where the arc ends, which the flat side goes on past: the crest over it is half of that, the sag
    // and `END * END / 16 / sag` high, and at the least sag past the arc's end, on no part of it
    const END = 1.9;
    for ([_]struct { sag: f64, neck: bool }{ .{ .sag = 1.03, .neck = true }, .{ .sag = 0.9, .neck = true }, .{ .sag = 0.5, .neck = false }, .{ .sag = 0.1, .neck = false } }) |case| for ([_]f64{ 40, 1000 }) |length| for (test_moves.movesAt(OUT), 0..) |placed, m| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{any}, {d} zones long, move {d}: {f}\n", .{ case, length, m, diag });
        const to: vec.Vec2 = .{ 1 + length * z, END * z };
        var ring = lines(7, .{ .{ 0, -1 }, .{ 2, -1 }, .{ 2, 0 }, .{ 1, 0 }, to, .{ to[0], 2 }, .{ 0, 2 } });
        const chord = vec.sub2(to, ring[3].a);
        const l = vec.length2(chord);
        const r = (l * l / 4 + case.sag * z * case.sag * z) / (2 * case.sag * z);
        const back = (r - case.sag * z) / l;
        ring[3].arc = .{ .c = .{ 1 + chord[0] / 2 + chord[1] * back, chord[1] / 2 - chord[0] * back }, .r = r, .ccw = false };
        var flat = try primitives.outlines(talloc.allocator(), fine, &.{&ring}, &diag);
        defer flat.deinit();
        var sheet = try transform.transform(talloc.allocator(), &flat, &placed.affine, .{}, &diag);
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, placed.affine.vector(vec.Z3), .{}, &diag);
        defer solid.deinit();
        const found = overlap.check(talloc.allocator(), &solid, .{ .tolerance = tol }, &diag);
        if (!case.neck) try found else {
            try testing.expectError(error.Degenerate, found);
            try testing.expectEqual(diagnostics.Code.pinched, diag.first().?.code);
        }
    };
}

/// A profile in zones, each corner with how far the side that leaves it bows to its left, and
/// whether it is made: its sides near each other open from a corner, or a wall or a room between two of
/// them is thin where no corner opens or all the way round.
const Opening = struct {
    about: []const u8,
    sides: []const Side,
    made: bool,

    const Side = struct { x: f64, y: f64, bow: f64 = 0 };

    /// Its outline from corner `first` on, in `out`.
    fn outline(self: Opening, first: usize, out: *[8]primitives.OutlineEdge) []primitives.OutlineEdge {
        const n = self.sides.len;
        for (out[0..n], 0..) |*e, k| {
            const from = self.sides[(first + k) % n];
            const to = self.sides[(first + k + 1) % n];
            e.* = .{ .a = .{ from.x * tol.zone, from.y * tol.zone }, .b = .{ to.x * tol.zone, to.y * tol.zone } };
            if (from.bow == 0) continue;
            const chord = vec.sub2(e.b, e.a);
            const l = vec.length2(chord);
            const sag = @abs(from.bow) * tol.zone;
            const r = (l * l / 4 + sag * sag) / (2 * sag);
            // The centre is on the other side of the chord
            const back = (r - sag) / l * -std.math.sign(from.bow);
            e.arc = .{ .c = .{ (e.a[0] + e.b[0]) / 2 - chord[1] * back, (e.a[1] + e.b[1]) / 2 + chord[0] * back }, .r = r, .ccw = from.bow < 0 };
        }
        return out[0..n];
    }
};

const FAR_UP = 2e5;
const OPENINGS = [_]Opening{
    // A corner nearer a flat side than the zone, where the side it ends turns away: made turned with its
    // long side round, refused upright and with it flat
    .{ .about = "a sharp corner whose short side ends half a zone over the long one", .made = true, .sides = &.{ .{ .x = 1e4, .y = 0 }, .{ .x = 9e4, .y = 0 }, .{ .x = 7e4, .y = 0.5 }, .{ .x = 7e4, .y = FAR_UP }, .{ .x = 1e4, .y = FAR_UP } } },
    .{ .about = "and a twentieth", .made = true, .sides = &.{ .{ .x = 1e4, .y = 0 }, .{ .x = 9e4, .y = 0 }, .{ .x = 7e4, .y = 0.05 }, .{ .x = 7e4, .y = FAR_UP }, .{ .x = 1e4, .y = FAR_UP } } },
    // One of two sides in one plane that is the side of a corner says it
    .{ .about = "a sliver whose long side leans out of its base's reach in two steps", .made = true, .sides = &.{ .{ .x = 33543, .y = 0 }, .{ .x = 47859, .y = 0 }, .{ .x = 34568, .y = 1.366 }, .{ .x = 33543, .y = 2.742 } } },
    .{ .about = "and the second step an arc", .made = true, .sides = &.{ .{ .x = 55047, .y = 0 }, .{ .x = 141619, .y = 0 }, .{ .x = 55151, .y = 1.926, .bow = -4.77 }, .{ .x = 55047, .y = 3.086 } } },
    .{ .about = "a fin from a block's side, its end cut off past the tolerance", .made = true, .sides = &.{ .{ .x = 17963, .y = 0 }, .{ .x = 18118, .y = 0 }, .{ .x = 18118, .y = -1e5 }, .{ .x = 118273, .y = -1e5 }, .{ .x = 118273, .y = 1e5 }, .{ .x = 18273, .y = 1e5 }, .{ .x = 18273, .y = 1.906 } } },
    // An arc over a flat side joined by the next side of the profile
    .{ .about = "a sliver whose next side is an arc that leaves", .made = true, .sides = &.{ .{ .x = 14733, .y = 0 }, .{ .x = 17483, .y = 0 }, .{ .x = 17149, .y = 0.448, .bow = 0.3 }, .{ .x = 14733, .y = 2.12 } } },
    .{ .about = "and one whose first side is flat to a few hundredths of a zone", .made = true, .sides = &.{ .{ .x = 23426, .y = 0 }, .{ .x = 69047, .y = 0 }, .{ .x = 114668, .y = 0.056, .bow = 0.32 }, .{ .x = 23426, .y = 2.494 } } },
    .{ .about = "a slit whose round roof never rises past the tolerance", .made = true, .sides = &.{ .{ .x = 1000, .y = -FAR_UP }, .{ .x = 94159, .y = -FAR_UP }, .{ .x = 94159, .y = 0 }, .{ .x = 6908, .y = 0, .bow = 1.22 }, .{ .x = 70007, .y = 0.688 }, .{ .x = 70007, .y = FAR_UP }, .{ .x = 1000, .y = FAR_UP } } },
    // A room between two sides near each other at both its ends, a corner at either
    .{ .about = "a round room closed by a blunt end at either side, one of them askew", .made = true, .sides = &.{ .{ .x = 30306, .y = 0 }, .{ .x = 38954, .y = 0 }, .{ .x = 39046, .y = 1.274, .bow = -1.216 }, .{ .x = 30546, .y = 1.331 } } },
    // A neck: a side that leaves the other and comes back before its end, or bends nearer it before it leaves
    .{ .about = "a slit whose round roof rises past the tolerance and comes back over the floor's end", .made = false, .sides = &.{ .{ .x = 1000, .y = -FAR_UP }, .{ .x = 12920, .y = -FAR_UP }, .{ .x = 12920, .y = 0 }, .{ .x = 12372, .y = 0, .bow = 1.31 }, .{ .x = 12960, .y = 1.416 }, .{ .x = 12960, .y = FAR_UP }, .{ .x = 1000, .y = FAR_UP } } },
    .{ .about = "a sliver whose next side is an arc that bends nearer first", .made = false, .sides = &.{ .{ .x = 14733, .y = 0 }, .{ .x = 17483, .y = 0 }, .{ .x = 17149, .y = 0.448, .bow = 0.79 }, .{ .x = 14733, .y = 2.12 } } },
    // Thin all the way round: a flat side of a whole turn is asked of a round one, and of another flat one
    .{ .about = "a needle of four corners under the tolerance, flat below", .made = false, .sides = &.{ .{ .x = 66404, .y = 0 }, .{ .x = 66807, .y = 0 }, .{ .x = 69375, .y = 0.294 }, .{ .x = 66667, .y = 1.983 } } },
    .{ .about = "and flat above and below", .made = false, .sides = &.{ .{ .x = 6221, .y = 0 }, .{ .x = 6937, .y = 0 }, .{ .x = 6963, .y = 0.621 }, .{ .x = 6935, .y = 0.621 } } },
};

test "overlap: a corner opens, a neck is refused and a needle is, whichever way the profile is swept, in every frame and drawn from whichever corner" {
    talloc.begin();
    defer talloc.end();
    const drawn = Tolerance.fromZone(1e-7);
    for (OPENINGS) |case| for (0..case.sides.len) |first| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var edges: [8]primitives.OutlineEdge = undefined;
        var flat = try primitives.outlines(talloc.allocator(), drawn, &.{case.outline(first, &edges)}, &diag);
        defer flat.deinit();
        for ([_]enum { straight, whole, part }{ .straight, .whole, .part }) |way| {
            errdefer std.debug.print("{s}, from corner {d}, {t}: {f}\n", .{ case.about, first, way, diag });
            var swept = switch (way) {
                .straight => try sweep.extrude(talloc.allocator(), &flat, vec.Z3, .{}, &diag),
                .whole, .part => try sweep.revolve(talloc.allocator(), &flat, vec.ZERO3, vec.Y3, if (way == .whole) 2 * std.math.pi else 2, .{}, &diag),
            };
            defer swept.deinit();
            for (test_moves.movesAt(OUT)) |placed| {
                errdefer std.debug.print("{s}\n", .{placed.name});
                var solid = try transform.transform(talloc.allocator(), &swept, &placed.affine, .{}, &diag);
                defer solid.deinit();
                const found = overlap.check(talloc.allocator(), &solid, .{ .tolerance = tol }, &diag);
                if (case.made) try found else try testing.expectError(error.Degenerate, found);
                diag.clear();
            }
        }
    };
}

/// Profiles with something thin at the axis, or a side that goes on past the one near it, and the ways of
/// sweeping them that make a body: whole a tip's room is as wide as it is round, in part its caps are near
/// each other, and a turn of a half lays them in one plane. Each row's verdict hangs on a condition of
/// `Parted` or of the joints at a seam or a vertex that no row above asks.
const Swept = struct {
    about: []const u8,
    made: []const Way,
    sides: []const Opening.Side,

    const Way = enum {
        whole,
        half,
        part,
        most,
        straight,

        fn angle(self: Way) ?f64 {
            return switch (self) {
                .whole => 2 * std.math.pi,
                .half => std.math.pi,
                .part => 2,
                .most => 4.5,
                .straight => null,
            };
        }
    };
};

const SWEPT = [_]Swept{
    .{ .about = "two tips at the axis in a room between them", .made = &.{}, .sides = &.{ .{ .x = 0, .y = -100119.159223 }, .{ .x = 101882.603497, .y = -100119.159223 }, .{ .x = 101882.603497, .y = 100004.779056 }, .{ .x = 0, .y = 100004.779056 }, .{ .x = 0, .y = 1.99 }, .{ .x = 1882.603497, .y = 4.779056 }, .{ .x = 1882.603497, .y = -119.159223 }, .{ .x = 0, .y = 0 } } },
    .{ .about = "a lens of two arcs a zone and a half thick at the axis", .made = &.{ .half, .part }, .sides = &.{ .{ .x = 0, .y = 0, .bow = -10.799261 }, .{ .x = 101.129813, .y = 0.75, .bow = -9.134395 }, .{ .x = 0, .y = 1.5 } } },
    .{ .about = "two tips in a room thinner than the tolerance", .made = &.{}, .sides = &.{ .{ .x = 0, .y = -100001.5 }, .{ .x = 100000.349181, .y = -100001.5 }, .{ .x = 100000.349181, .y = 100543.027993 }, .{ .x = 0, .y = 100543.027993 }, .{ .x = 0, .y = 0.99 }, .{ .x = 0.349181, .y = 543.027993 }, .{ .x = 0.349181, .y = -1.5 }, .{ .x = 0, .y = 0 } } },
    .{ .about = "a room a tolerance wide at the axis, a tip below and one far above", .made = &.{.whole}, .sides = &.{ .{ .x = 0, .y = -100000 }, .{ .x = 100001.804251, .y = -100000 }, .{ .x = 100001.804251, .y = 100047.393233 }, .{ .x = 0, .y = 100047.393233 }, .{ .x = 0, .y = 46.383233 }, .{ .x = 1.804251, .y = 47.393233 }, .{ .x = 1.804251, .y = 0 }, .{ .x = 0, .y = 0 } } },
    .{ .about = "a lens under the tolerance, one of its sides most of a circle", .made = &.{ .half, .part }, .sides = &.{ .{ .x = 0, .y = 0, .bow = -0.035221 }, .{ .x = 4.113788, .y = 1.001945, .bow = -1.122758 }, .{ .x = 0, .y = 1.683545 } } },
    .{ .about = "a tip and an arc under the tolerance wide, far apart at the axis", .made = &.{.whole}, .sides = &.{ .{ .x = 0, .y = 0 }, .{ .x = 1.981877, .y = 4.422967, .bow = 0.247548 }, .{ .x = 0, .y = 11.677755 } } },
    .{ .about = "a disc dimpled to a zone at the axis", .made = &.{.part}, .sides = &.{ .{ .x = 0, .y = 0 }, .{ .x = 182762.296238, .y = -34113.771153 }, .{ .x = 182762.296238, .y = 296.571081 }, .{ .x = 0, .y = 1 } } },
    .{ .about = "two arcs to a tip under the tolerance wide, twice it apart at the axis", .made = &.{.whole}, .sides = &.{ .{ .x = 0, .y = 0, .bow = 0.008887 }, .{ .x = 1.694734, .y = 2, .bow = -0.138846 }, .{ .x = 0, .y = 4 } } },
    .{ .about = "a room half a zone wide at the axis", .made = &.{}, .sides = &.{ .{ .x = 0, .y = -102692.133716 }, .{ .x = 100000.5, .y = -102692.133716 }, .{ .x = 100000.5, .y = 102646.11227 }, .{ .x = 0, .y = 102646.11227 }, .{ .x = 0, .y = 3.791864 }, .{ .x = 0.5, .y = 2646.11227 }, .{ .x = 0.5, .y = -2692.133716 }, .{ .x = 0, .y = 0 } } },
    .{ .about = "a slit whose floor goes on past its round roof", .made = &.{ .whole, .half, .part, .most, .straight }, .sides = &.{ .{ .x = 205965.813298, .y = -101635.052997 }, .{ .x = 308046.141632, .y = -101635.052997 }, .{ .x = 308046.141632, .y = 0 }, .{ .x = 305965.813298, .y = 0, .bow = 0.882783 }, .{ .x = 307600.866295, .y = 1.292081 }, .{ .x = 307600.866295, .y = 202080.328335 }, .{ .x = 205965.813298, .y = 202080.328335 } } },
    .{ .about = "and one of no corner, its end nine tenths of a zone high", .made = &.{}, .sides = &.{ .{ .x = 2957.226518, .y = -103232.908259 }, .{ .x = 107153.532822, .y = -103232.908259 }, .{ .x = 107153.532822, .y = 0 }, .{ .x = 102957.226518, .y = 0 }, .{ .x = 102957.226518, .y = 0.890785, .bow = 3.756859 }, .{ .x = 106190.134777, .y = 1.807755 }, .{ .x = 106190.134777, .y = 204196.306304 }, .{ .x = 2957.226518, .y = 204196.306304 } } },
    .{ .about = "a wedge whose flat side goes on past its round one", .made = &.{ .whole, .half, .part, .most, .straight }, .sides = &.{ .{ .x = 22423.657611, .y = 0 }, .{ .x = 24229.829455, .y = 0 }, .{ .x = 24217.545858, .y = 1.020277, .bow = -2.145288 } } },
    .{ .about = "a sliver whose round side starts under the tolerance and leaves", .made = &.{ .whole, .half, .part, .most, .straight }, .sides = &.{ .{ .x = 3299.152469, .y = 0 }, .{ .x = 11127.568227, .y = 0 }, .{ .x = 6585.842893, .y = 0.840821, .bow = -642.26986 }, .{ .x = 3299.152469, .y = 3.553764 } } },
    .{ .about = "and one whose round side starts so and goes up steeply, short", .made = &.{}, .sides = &.{ .{ .x = 219131.310483, .y = 0 }, .{ .x = 219485.021341, .y = 0 }, .{ .x = 219186.307255, .y = 1.29333, .bow = 3.133113 }, .{ .x = 219131.310483, .y = 6 } } },
    .{ .about = "a slit's neck where its round roof dips past its end", .made = &.{}, .sides = &.{ .{ .x = 117072.584441, .y = -100021.289466 }, .{ .x = 217207.122907, .y = -100021.289466 }, .{ .x = 217207.122907, .y = 0 }, .{ .x = 217072.584441, .y = 0 }, .{ .x = 217072.584441, .y = 2.01, .bow = -1.2 }, .{ .x = 217093.873907, .y = 1.064646 }, .{ .x = 217093.873907, .y = 200134.538466 }, .{ .x = 117072.584441, .y = 200134.538466 } } },
};

test "overlap: a tip, a lens or a room thin at the axis, and a side that goes on past the one near it, are made or refused by how far they turn, in every frame and mirrored" {
    talloc.begin();
    defer talloc.end();
    const drawn = Tolerance.fromZone(1e-7);
    for (SWEPT) |case| for ([_]bool{ false, true }) |flipped| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        // Mirrored along the axis and run the other way, a side still bows to the same hand
        var sides: [8]Opening.Side = undefined;
        const n = case.sides.len;
        for (sides[0..n], 0..) |*s, k| {
            const corner = case.sides[n - 1 - k];
            s.* = if (flipped) .{ .x = corner.x, .y = -corner.y, .bow = case.sides[(2 * n - 2 - k) % n].bow } else case.sides[k];
        }
        var edges: [8]primitives.OutlineEdge = undefined;
        const profile = Opening{ .about = case.about, .sides = sides[0..n], .made = undefined };
        var flat = try primitives.outlines(talloc.allocator(), drawn, &.{profile.outline(0, &edges)}, &diag);
        defer flat.deinit();
        for (std.enums.values(Swept.Way)) |way| {
            errdefer std.debug.print("{s}, {t}, flipped {}: {f}\n", .{ case.about, way, flipped, diag });
            var swept = if (way.angle()) |angle| try sweep.revolve(talloc.allocator(), &flat, vec.ZERO3, vec.Y3, angle, .{}, &diag) else try sweep.extrude(talloc.allocator(), &flat, vec.Z3, .{}, &diag);
            defer swept.deinit();
            const made = std.mem.findScalar(Swept.Way, case.made, way) != null;
            for (test_moves.movesAt(OUT)) |placed| {
                errdefer std.debug.print("{s}\n", .{placed.name});
                var solid = try transform.transform(talloc.allocator(), &swept, &placed.affine, .{}, &diag);
                defer solid.deinit();
                const found = overlap.check(talloc.allocator(), &solid, .{ .tolerance = tol }, &diag);
                if (made) try found else if (found) |_| return error.Made else |_| try testing.expect(diag.first() != null);
                diag.clear();
            }
        }
    };
}

test "overlap: a corner whose next side is an arc that bends back to the long side is refused however it is swept, and made where the arc leaves" {
    // The straight short side was let off as a corner's, and the arc after it as joined to the long side
    // there: a wall 0.35 zones thick farther on was made. Zones: where the short side ends, and the arc
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    const drawn = Tolerance.fromZone(1e-8);
    const Case = struct { from: vec.Vec2, to: vec.Vec2, sag: f64, made: bool };
    for ([_]Case{
        .{ .from = .{ 169, 1.9 }, .to = .{ 191, 2.2 }, .sag = 1.7, .made = false },
        .{ .from = .{ 3.2, 1.1 }, .to = .{ 117, 3 }, .sag = 0.8, .made = false },
        .{ .from = .{ 40, 1.6 }, .to = .{ 3000, 3 }, .sag = 1.2, .made = false },
        .{ .from = .{ 40, 1.6 }, .to = .{ 3000, 8 }, .sag = 0.4, .made = true },
        .{ .from = .{ 3.2, 1.1 }, .to = .{ 117, 3 }, .sag = -0.8, .made = true },
    }) |case| for ([_]enum { square, leaning, part, turned }{ .square, .leaning, .part, .turned }) |way| for ([_]bool{ false, true }) |mirrored| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{any}, {t}, mirrored {}: {f}\n", .{ case, way, mirrored, diag });
        const turn: f64 = if (way == .turned) 0.4 else 0;
        var edges: [8]primitives.OutlineEdge = undefined;
        const ring = Strip.ring(&.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ case.to[0] * z, 1 }, .{ case.to[0] * z, case.to[1] * z }, .{ case.from[0] * z, case.from[1] * z } }, &edges);
        // The arc runs back from `to`, `sag` under its chord
        const along = vec.scale2(vec.sub2(case.to, case.from), z);
        const l = vec.length2(along);
        const sag = @abs(case.sag) * z;
        const r = (l * l / 4 + sag * sag) / (2 * sag);
        const side = (r - sag) / l * std.math.sign(case.sag);
        ring[4].arc = .{ .c = .{ (case.from[0] + case.to[0]) / 2 * z - along[1] * side, (case.from[1] + case.to[1]) / 2 * z + along[0] * side }, .r = r, .ccw = case.sag < 0 };
        for (ring) |*e| {
            e.a = Strip.place(e.a, turn);
            e.b = Strip.place(e.b, turn);
            if (e.arc) |*a| a.c = Strip.place(a.c, turn);
        }
        var flat = try primitives.outlines(talloc.allocator(), drawn, &.{ring}, &diag);
        defer flat.deinit();
        const move: mat.Affine = if (mirrored) .scaleBy(.{ 1, -1, 1 }) else .identity;
        var sheet = try transform.transform(talloc.allocator(), &flat, &move, .{}, &diag);
        defer sheet.deinit();
        const swept = switch (way) {
            .square => sweep.extrude(talloc.allocator(), &sheet, vec.Z3, .{ .tolerance = tol }, &diag),
            .leaning => sweep.extrude(talloc.allocator(), &sheet, .{ 0.3, 0.2, 1 }, .{ .tolerance = tol }, &diag),
            .part, .turned => sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, 0.8, .{ .tolerance = tol }, &diag),
        };
        if (!case.made) {
            try testing.expectError(error.Degenerate, swept);
            try testing.expectEqual(diagnostics.Code.pinched, diag.first().?.code);
            continue;
        }
        var solid = try swept;
        defer solid.deinit();
        try overlap.check(talloc.allocator(), &solid, .{}, &diag);
    };
}

test "overlap: a lens between two solids that touch it at its ends is refused under two zones however it is swept, turned whole as in part, and made past them (uj)" {
    // An arc that dips under a flat side drawn across it: even-odd leaves a solid, the lens and a
    // solid, joined at the lens's corners. The seams of all three, arcs of one circle turned whole,
    // were read as one arc from the first solid's rim to the last's, and the lens's flat never asked
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    const far = mat.Affine.translate(.{ 3e3, -2e3, 1e3 }).compose(&mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 2.1));
    const moves = [_]mat.Affine{ .identity, .scaleBy(.{ -1, 1, 1 }), far };
    for ([_]f64{ 0.3, 1.5, 2.5 }) |under| for ([_]f64{ 3e3, 3e4 }) |zones| for ([_]f64{ 0, 0.4 }) |turn| for ([_]enum { square, part, whole }{ .square, .part, .whole }) |way| for (moves, 0..) |move, k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} zones under, {d} long, turned {d}, {t}, move {d}: {f}\n", .{ under, zones, turn, way, k, diag });
        const l = zones * z;
        const top = 30 * z;
        const sag = top + under * z;
        const r = (l * l / 4 + sag * sag) / (2 * sag);
        var edges: [8]primitives.OutlineEdge = undefined;
        const ring = Strip.ring(&.{ .{ 0, top }, .{ l, top }, .{ l, 1 }, .{ 1, 1 }, .{ 1, 0 }, .{ 0, 0 } }, &edges);
        ring[0].arc = .{ .c = .{ l / 2, top + r - sag }, .r = r, .ccw = true };
        for (ring) |*e| {
            e.a = Strip.place(e.a, turn);
            e.b = Strip.place(e.b, turn);
            if (e.arc) |*a| a.c = Strip.place(a.c, turn);
        }
        var flat = try primitives.outlines(talloc.allocator(), Tolerance.fromZone(1e-8), &.{ring}, &diag);
        defer flat.deinit();
        var sheet = try transform.transform(talloc.allocator(), &flat, &move, .{}, &diag);
        defer sheet.deinit();
        const swept = switch (way) {
            .square => sweep.extrude(talloc.allocator(), &sheet, move.vector(vec.Z3), .{ .tolerance = tol }, &diag),
            .part, .whole => sweep.revolve(talloc.allocator(), &sheet, move.point(vec.ZERO3), if (move.determinant() < 0) vec.neg(vec.Y3) else move.vector(vec.Y3), if (way == .whole) 2 * std.math.pi else 0.8, .{ .tolerance = tol }, &diag),
        };
        if (under < 2) {
            try testing.expectError(error.Degenerate, swept);
            continue;
        }
        var solid = try swept;
        defer solid.deinit();
        try testing.expectEqual(3, solid.counts().shells);
        try overlap.check(talloc.allocator(), &solid, .{}, &diag);
    };
}

test "overlap: a profile touching itself at a corner is refused as pinched by every turn, past the half as under it, and its body counted sound till then (qd)" {
    // A square with a hole from its corner. Past a half turn the corner's arc is split, and its three
    // vertices on two fans each made the Euler count odd: named broken, not pinched
    talloc.begin();
    defer talloc.end();
    const square = lines(4, .{ .{ 2, 0 }, .{ 4, 0 }, .{ 4, 2 }, .{ 2, 2 } });
    const hole = lines(3, .{ .{ 2, 0 }, .{ 3.5, 1 }, .{ 3, 1.5 } });
    for ([_]f64{ 0.8, 3.1, 3.2, 4.7, 6.2, 2 * std.math.pi }) |angle| for ([_]f64{ 1, -1 }) |way| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("turned {d}, {d}: {f}\n", .{ angle, way, diag });
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ &square, &hole }, &diag);
        defer sheet.deinit();
        try testing.expectError(error.Degenerate, sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, angle * way, .{ .tolerance = tol }, &diag));
        try testing.expectEqual(diagnostics.Code.pinched, diag.first().?.code);
    };
}

test "overlap: a spike whose round flank meets the axis along it, or by less than the zone, is made in every frame, turned whole and in part, from either side; a ring as near the axis is not (the review of m5-thin, D1)" {
    // The flank is a torus whose circle's nearest place is the axis itself, no hole: its
    // end is on the axis, where the turn puts it from within the zone of it
    talloc.begin();
    defer talloc.end();
    for ([_]f64{ 0.3, 1, 50 }) |r| for ([_]f64{ 0, 0.2, 0.6, 0.9 }) |zones| for ([_]f64{ 1, -1 }) |up| for ([_]f64{ 1.1, 4.4, 2 * std.math.pi }) |angle| for (test_moves.MOVES) |move| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("radius {d}, {d} zones off, up {d}, turned {d}, {s}: {f}\n", .{ r, zones, up, angle, move.name, diag });
        const x = zones * tol.zone;
        const tip: vec.Vec2 = .{ x, up };
        const rim: vec.Vec2 = .{ r + x, up * (1 - r) };
        const foot: vec.Vec2 = .{ r + x, -up * r };
        const base: vec.Vec2 = .{ x, -up * r };
        const flank: primitives.OutlineEdge = .{ .a = tip, .b = rim, .arc = .{ .c = .{ r + x, up }, .r = r, .ccw = up > 0 } };
        var flat = try primitives.outlines(talloc.allocator(), tol, &.{&.{ flank, .{ .a = rim, .b = foot }, .{ .a = foot, .b = base }, .{ .a = base, .b = tip } }}, &diag);
        defer flat.deinit();
        var sheet = try transform.transform(talloc.allocator(), &flat, &move.affine, .{}, &diag);
        defer sheet.deinit();
        // The sheet's side of the axis is the one it turns from: mirrored, the other
        const axis = vec.scale(move.affine.vector(vec.Y3), if (move.affine.determinant() < 0) -1 else 1);
        var solid = try sweep.revolve(talloc.allocator(), &sheet, move.affine.point(vec.ZERO3), axis, angle, .{}, &diag);
        defer solid.deinit();
        try overlap.check(talloc.allocator(), &solid, .{}, &diag);
    };
    // No end on the axis: a hole, whose width is asked however near it is
    for ([_]f64{ 0.2, 0.6, 0.9 }) |zones| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("a ring's hole {d} zones across: {f}\n", .{ 2 * zones, diag });
        if (primitives.torus(talloc.allocator(), tol, 1 + zones * tol.zone, 1, &diag)) |made| {
            var ring = made;
            ring.deinit();
            return error.TestExpectedError;
        } else |_| {}
        try testing.expectEqual(diagnostics.Code.pinched, diag.first().?.code);
    }
}

test "overlap: a box is made whatever thin triangles its flat top is cut in, a cut's two corners under a zone from another cut, in every frame (the review of m5-thin, D2)" {
    talloc.begin();
    defer talloc.end();
    const sides = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 5 }, .{ 0, 5, 4 }, .{ 1, 2, 6 }, .{ 1, 6, 5 }, .{ 2, 3, 7 }, .{ 2, 7, 6 }, .{ 3, 0, 4 }, .{ 3, 4, 7 }, .{ 4, 6, 7 }, .{ 4, 5, 8 }, .{ 8, 5, 9 }, .{ 9, 5, 6 } };
    // The thin quadrilateral 4, 8, 9, 6 beside the top's diagonal, cut either way
    const cuts = [_][2][3]u32{ .{ .{ 4, 8, 6 }, .{ 8, 9, 6 } }, .{ .{ 4, 8, 9 }, .{ 4, 9, 6 } } };
    for ([_]f64{ 0.3, 0.7 }) |zones| for ([_][2]f64{ .{ 0.1, 0.5 }, .{ 0.4, 0.6 }, .{ 0.3, 0.9 }, .{ 0.3, 0.301 } }) |along| for (cuts) |cut| for (test_moves.MOVES) |move| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("{d} zones, {any}, {any}, {s}: {f}\n", .{ zones, along, cut, move.name, diag });
        const off = zones * tol.zone / @sqrt(2.0);
        var points = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 0.6 }, .{ 1, 0, 0.6 }, .{ 1, 1, 0.6 }, .{ 0, 1, 0.6 }, .{ along[0] + off, along[0] - off, 0.6 }, .{ along[1] + off, along[1] - off, 0.6 } };
        for (&points) |*p| p.* = move.affine.point(p.*);
        var triangles = sides ++ cut;
        if (move.affine.determinant() < 0) for (&triangles) |*t| std.mem.swap(u32, &t[1], &t[2]);
        try expectPolyhedron(&points, &triangles, null, &diag);
    };
}

test "overlap: a sharp corner of a profile whose one side ends nearer the other than two zones, a few zones long or many, and turns away there, is made turned whole as turned in part, whichever way it points (the review of m5-thin, D3)" {
    // The short side joins the two near features: a turned face's generator on a whole turn, or
    // the line square to the axis between two whole circles, which has no seam
    talloc.begin();
    defer talloc.end();
    const drawn = Tolerance.fromZone(1e-8);
    // Longer ones as well, whose ends are 1.5 zones off the other side
    for ([_][2]f64{ .{ 2.2, 0.3 }, .{ 2.2, 0.5 }, .{ 3.5, 0.3 }, .{ 3.5, 0.5 }, .{ 17, 0.088 }, .{ 1000, 0.0015 } }) |side| for ([_]f64{ 1, -1 }) |up| for (0..12) |k| for ([_]f64{ 1.1, 2 * std.math.pi }) |angle| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("{d} zones, {d} rad, up {d}, {d} twelfths round, turned {d}: {f}\n", .{ side[0], side[1], up, k, angle, diag });
        const zones, const tip = side;
        const short = zones * tol.zone;
        const end: vec.Vec2 = .{ short * @cos(tip), short * @sin(tip) };
        const corners = [_]vec.Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ end[0], 1 }, end };
        // The short side square to the axis in some of them, along it in others
        const round = @as(f64, @floatFromInt(k)) * std.math.pi / 6.0 - up * tip;
        var at: [corners.len]vec.Vec2 = undefined;
        for (corners, 0..) |q, i| at[if (up > 0) i else corners.len - 1 - i] = .{ 5 + q[0] * @cos(round) - up * q[1] * @sin(round), q[0] * @sin(round) + up * q[1] * @cos(round) };
        var edges: [corners.len]primitives.OutlineEdge = undefined;
        for (&edges, 0..) |*e, i| e.* = .{ .a = at[i], .b = at[(i + 1) % at.len] };
        var sheet = try primitives.outlines(talloc.allocator(), drawn, &.{&edges}, &diag);
        defer sheet.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, angle, .{ .tolerance = tol }, &diag);
        defer solid.deinit();
    };
}

test "overlap: a wedge under a box's edge, its top split there by the edge kept off it, is refused or sound alike in every frame" {
    // Where the wedge's bottom's edge passes straight over the split its foot is on the loops of the
    // top's piece by construction, and past the reach of the edge itself, which lies the other side
    // of the top's plane (D28). Read by the loops' parity the bottom met the top at two points in
    // place, nowhere mirrored and along the whole split far out: a union made here and called
    // `faces_intersect` there (find qm)
    var refused: usize = 0;
    for (TIP_RISES) |rise| for (TIP_IN) |in| for (TIP_UNDER) |under| {
        var first: ?bool = null;
        for (test_moves.MOVES) |move| {
            errdefer std.debug.print("rise {d}, {d} zones in, {d} under, {s}\n", .{ rise, in, under, move.name });
            var diag = Diagnostics.init(testing.allocator);
            defer diag.deinit();
            var drawn = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
            defer drawn.deinit();
            var tip = try hull.hull(testing.allocator, tol, &.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 }, .{ 1, 0, rise }, .{ 1, 1, rise } }, &diag);
            defer tip.deinit();
            var box = try transform.transform(testing.allocator, &drawn, &move.affine, .{}, &diag);
            defer box.deinit();
            var wedge = try transform.transform(testing.allocator, &tip, &move.affine.compose(&mat.Affine.translate(.{ 1 - in * tol.zone, 0, -under * tol.zone })), .{}, &diag);
            defer wedge.deinit();
            const made = if (pipeline.boolean(testing.allocator, &box, &wedge, .@"union", .{}, &diag, null)) |both| made: {
                var joined = both;
                defer joined.deinit();
                try overlap.check(testing.allocator, &joined, .{}, &diag);
                // Sound here, sound wherever it is moved to
                for (test_moves.AFFINES) |affine| {
                    var there = try transform.transform(testing.allocator, &joined, &affine, .{}, &diag);
                    defer there.deinit();
                    try overlap.check(testing.allocator, &there, .{}, &diag);
                }
                break :made true;
            } else |err| refusal: {
                try testing.expectEqual(error.Degenerate, err);
                break :refusal false;
            };
            if (!made) refused += 1;
            try testing.expectEqual(first orelse made, made);
            first = made;
        }
    };
    try testing.expect(refused > 0);
}

test "overlap: a sector turned a hair about its straight side is sound in every frame, its two caps meeting along that side alone" {
    // The caps' arcs leave the shared side's corners on the other's plane at 2e-7 rad: far out the
    // rounding put the corner's crossing 5e-5 along the arc, a second place both caps held, and they
    // met beside the side (`faces_intersect`; find qc)
    for (HAIR_TURNS) |turn| for (test_moves.MOVES) |move| {
        errdefer std.debug.print("turned {d}, {s}\n", .{ turn, move.name });
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const r = HAIR_R / 2 / @sin(HAIR_BOW);
        const pi = std.math.pi;
        const bow = arcOf(.{ HAIR_R / 2, HAIR_HEIGHT - r * @cos(HAIR_BOW) }, r, pi / 2.0 - HAIR_BOW, pi / 2.0 + HAIR_BOW);
        const outline = [_]primitives.OutlineEdge{ .{ .a = .{ 0, 0 }, .b = .{ HAIR_R, 0 } }, .{ .a = .{ HAIR_R, 0 }, .b = .{ HAIR_R, HAIR_HEIGHT } }, bow, .{ .a = .{ 0, HAIR_HEIGHT }, .b = .{ 0, 0 } } };
        var drawn = try primitives.outlines(testing.allocator, tol, &.{&outline}, &diag);
        defer drawn.deinit();
        var sheet = try transform.transform(testing.allocator, &drawn, &move.affine, .{}, &diag);
        defer sheet.deinit();
        var sector = try sweep.revolve(testing.allocator, &sheet, move.affine.point(vec.ZERO3), move.affine.vector(if (move.mirrored) vec.neg(vec.Y3) else vec.Y3), turn, .{}, &diag);
        defer sector.deinit();
        errdefer std.debug.print("{f}\n", .{diag});
        try overlap.check(testing.allocator, &sector, .{}, &diag);
    };
}

test "overlap rules: two solids, or one, whose round walls lie on each other fail them, swept from either side of one arc, and end to end along it they pass" {
    const inner = [2]f64{ 0.3, 1.1 };
    for (0..WALL_TURNS) |k| for ([_]f64{ 1.1, 0.5, 0.3, 0.1 }) |from| for ([_]bool{ false, true }) |turned| {
        const by = std.math.tau * @as(f64, @floatFromInt(k)) / WALL_TURNS;
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("turned {d} of {d}, the outer from {d}, revolved {}: {f}\n", .{ k, WALL_TURNS, from, turned, &diag });
        var sheet = try test_bodies.eitherSide(testing.allocator, tol, .{ 9, 0 }, 2, .{ by + inner[0], by + inner[1] }, .{ by + from, by + 2 }, &diag);
        defer sheet.deinit();
        const swept = if (turned) sweep.revolve(testing.allocator, &sheet, vec.ZERO3, vec.Y3, 1.3, .{}, &diag) else sweep.extrude(testing.allocator, &sheet, .{ 0, 0, 3 }, .{}, &diag);
        var solid = swept catch |e| {
            // The sweep asks the same rules of walls so near each other
            try testing.expect(from != inner[1]);
            try testing.expectEqual(error.Degenerate, e);
            continue;
        };
        defer solid.deinit();
        if (from == inner[1]) {
            try overlap.check(testing.allocator, &solid, .{}, &diag);
            continue;
        }
        try testing.expectError(error.NotValid, overlap.check(testing.allocator, &solid, .{}, &diag));
        try testing.expectEqual(.faces_intersect, diag.first().?.code);
    };
}
