//! The tessellation of a box, a slab with a hole, a cylinder, a sphere, a cone, a torus,
//! a sketch with a hole, a mirrored body, and twice over: every mesh welded (each edge of
//! a closed body once each way, `CHECK_EDGE_PAIRS`), its triangles turned outward
//! (positive signed volume), its area and volume the exact ones for flat faces and
//! within the chords' share of them for curved ones; the edges' polylines.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const tolerance = @import("../tolerance.zig");
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const Body = @import("../topology/body.zig").Body;
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const transform = @import("../construct/transform.zig");
const test_bodies = @import("../construct/test_bodies.zig");
const edges = @import("edges.zig");
const tessellate = @import("tessellate.zig");
const validate = @import("validate.zig");
const boolean = @import("../sketch/boolean.zig");
const mass = @import("../measure/mass.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Mesh = tessellate.Mesh;

const tol = tolerance.Tolerance.fromZone(1e-5);
const PI = std.math.pi;
/// How close a mesh measure is to the exact one, relative.
const CLOSE = 1e-12;
/// Find oc's plate: holes along a side, a unit apart, and their sides.
const HOLES_SIDE = 16;
const HOLE_SIDES = 12;
const HOLE_RADIUS: f64 = 0.3;
/// The 2D chain fuzzer's sheet of 2026-11-21 (bw): three rings of grid points, each point
/// with the bulge and sense of the arc it leaves by (none for a line), as the fuzzer drew
/// them. The third ring's two arcs leave (2, 0) 7.1° apart, curving the same way, and the
/// even-odd sheet keeps the region about the narrow wedge between them.
const WEDGE_RINGS = [_][]const WedgePoint{
    &.{ .{ .p = .{ 6, 0 } }, .{ .p = .{ 4, 3 } }, .{ .p = .{ 1, 5 }, .bulge = -0.5, .ccw = true } },
    &.{ .{ .p = .{ 5, 4 } }, .{ .p = .{ 2, 2 } }, .{ .p = .{ 5, 6 } }, .{ .p = .{ 1, 0 } }, .{ .p = .{ 1, 2 } }, .{ .p = .{ 1, 5 } } },
    &.{ .{ .p = .{ 4, 1 } }, .{ .p = .{ 4, 4 }, .bulge = -0.5, .ccw = true }, .{ .p = .{ 2, 0 }, .bulge = 0.5, .ccw = false }, .{ .p = .{ 4, 3 } } },
};
const WedgePoint = struct { p: Vec2, bulge: ?f64 = null, ccw: bool = false };
/// The lunes of two circles through one vertex, their tangents there the angle apart (in
/// degrees: past the angular tolerance, 0.8°, where the cusp matcher stops) and both
/// centres on one side: radii, and the lune drawn as a sheet or as a hole in a square.
const LUNE_ANGLES = [_]f64{ 1.5, 3, 7.1, 15 };
const LUNE_RADII = [_]f64{ 2.5, 2 };
const LUNE_SQUARE = [2]Vec2{ .{ -6, -6 }, .{ 6, 6 } };
/// The 2D chain fuzzer's sheet of 2026-11-22 (cf), its log's `c` a clockwise arc. Two
/// arcs leave (0, 1), curving the same way, each to a point of the first ring's line from
/// (0, 1) to (3, 3) where another edge crosses it; the even-odd sheet keeps the region
/// between the two arcs and that line, and each arc is one chord, along the line.
const FOLD_RINGS = [_][]const WedgePoint{
    &.{ .{ .p = .{ 0, 1 } }, .{ .p = .{ 2, 5 }, .bulge = -1 }, .{ .p = .{ 0, 1 } }, .{ .p = .{ 3, 3 } }, .{ .p = .{ 4, 3 } }, .{ .p = .{ 3, 5 } }, .{ .p = .{ 5, 2 } }, .{ .p = .{ 2, 0 } } },
    &.{ .{ .p = .{ 2, 6 } }, .{ .p = .{ 1, 5 }, .bulge = -1, .ccw = true }, .{ .p = .{ 4, 6 }, .bulge = 1 }, .{ .p = .{ 1, 5 } }, .{ .p = .{ 4, 4 }, .bulge = -0.5 }, .{ .p = .{ 6, 0 } }, .{ .p = .{ 4, 5 } }, .{ .p = .{ 0, 4 } } },
    &.{ .{ .p = .{ 0, 5 }, .bulge = -0.5 }, .{ .p = .{ 1, 4 } }, .{ .p = .{ 3, 0 } }, .{ .p = .{ 0, 1 }, .bulge = 0.5, .ccw = true } },
};
/// The face of the 2D chain fuzzer's find cw (2026-11-22), as the chain made it: a
/// crescent between an outer arc about (1.75, 2.5) and an inner one about (2, 4), closed
/// by a line and a short arc about (-1, 5), 0.05 thick at x = 2. At the default resolution
/// the outer arc's chord from its start to its top passes through the inner arc's top to
/// 2.5e-17. The vertices round the ring from the line's start, and the circles of the
/// three arcs after it with their senses.
const CRESCENT_VERTICES = [_]Vec2{ .{ 3.78885438199983, 5.341640786499876 }, .{ 3.447213595499958, 5.894427190999916 }, .{ 0.8892216841632099, 6.196177841329426 }, .{ 1, 6 } };
const CRESCENT_ARCS = [_]struct { c: Vec2, r: f64, ccw: bool }{
    .{ .c = .{ 1.75, 2.5 }, .r = 3.7950849718747373, .ccw = true },
    .{ .c = .{ -1, 5 }, .r = 2.23606797749979, .ccw = false },
    .{ .c = .{ 2, 4 }, .r = 2.23606797749979, .ccw = false },
};
/// The 2D chain fuzzer's sheet of 2026-12-03 (gw): one ring along y = 2 through (2, 2) and
/// (5, 2) twice. The even-odd sheet is two regions touching at (5, 2): one under the arc
/// about (4, 1) and over the arc about (3.5, 1.25) and the lens below (5, 2)–(6, 2), its
/// two arcs tangent at (2, 2) (a cusp); the other under the arc about (4, 1.5), which is
/// tangent at (5, 2) to the arc about (3.5, 1.25), a cusp of the two regions. The arc
/// about (3.5, 1.25) is the flatter at one cusp and the tighter at the other.
const CHAIN_RINGS = [_][]const WedgePoint{
    &.{ .{ .p = .{ 2, 2 } }, .{ .p = .{ 3, 2 }, .bulge = -0.5 }, .{ .p = .{ 5, 2 }, .bulge = 1, .ccw = true }, .{ .p = .{ 6, 2 }, .bulge = 0.5, .ccw = true }, .{ .p = .{ 2, 2 } }, .{ .p = .{ 5, 2 }, .bulge = 0.5, .ccw = true } },
};
/// The find's ring along the x axis (`chainRing`): the places of its points `q`, `a`,
/// `p` and `e` (the find's 2, 3, 5 and 6 less 2, then each repeated point moved), and the
/// bulge the three tangent arcs share (arcs of one bulge on chords along one line from one
/// point are tangent there): from 152° arcs to 53° ones, under a quarter turn.
const CHAIN_PLACES = [_][4]f64{ .{ 0, 1, 3, 4 }, .{ 0, 2, 3, 4 }, .{ 0, 1, 2, 4 }, .{ 0, 1, 3, 5 } };
const CHAIN_BULGES = [_]f64{ 0.25, 0.5, 1, 2 };
/// The chain ring's points `q`, `a`, `p` and `e` in other orders along the line, where an
/// arc is read as the tighter at one cusp before its other cusp, where it is the flatter,
/// adds points to it (`CHAIN_PLACES` reach only the other order: the sheet numbers the
/// vertex where the regions touch first); every bulge leaves two regions or more.
const CHAIN_ORDERS = [_][4]f64{ .{ 4, 5, 0, 1 }, .{ 4, 5, 2, 3 }, .{ 3, 5, 1, 2 }, .{ 3, 4, 0, 2 } };
/// The most rings, and points a ring, of the sheets drawn from `WedgePoint`s.
const MAX_WEDGE_RINGS = 3;
const MAX_WEDGE_POINTS = 8;
/// The region between two arcs leaving one vertex, curving the same way, each to a point
/// of one line through it, and that line (the configuration of find cf): the line's
/// directions from the vertex at the origin, the centres' height over the line, and the
/// two arcs' half-chords along it, the outer's first. Flat enough that an arc is one
/// chord at some resolution, and then the two chords and the line are one line.
const FOLD_DIRECTIONS = [_]Vec2{ .{ 3, 2 }, .{ 1, 0 }, .{ 5, 1 } };
const FOLD_HEIGHTS = [_]f64{ 5, 10, 20 };
const FOLD_REACHES = [_][2]f64{ .{ 1, 0.5 }, .{ 1.5, 0.25 } };
/// The resolutions the sheets of these tests are meshed at: the default, and grids of 4,
/// 8 and 64 segments a circle (the coarse ones leave a flat arc one chord).
const MESH_RESOLUTIONS = [_]tolerance.Resolution{ .{}, .{ .segments = 4 }, .{ .segments = 8 }, .{ .segments = 64 } };
/// A sliver between a flatter arc and a tighter one tangent to it at the origin, both
/// curving up from the x axis, closed by a line between their far ends (the audit's
/// configuration of 2026-11-22: a short tighter arc whose far vertex the cusp matcher left
/// out). The flatter circle's radius, the tighter's as shares of it, and the tighter arc's
/// far end's tangent coordinates (each past the intersection tolerance above the flatter
/// arc there, each within a quarter turn).
const CUSP_FLAT_R: f64 = 1000;
const CUSP_FLAT_REACH: f64 = 100;
const CUSP_TIGHT_SHARES = [_]f64{ 0.5, 0.1, 0.01 };
const CUSP_TIGHT_REACHES = [_]f64{ 0.3, 1, 3 };
/// The audit's own tighter arc: radius 100, its far end at tangent coordinate 0.07.
const CUSP_FIND_SHARE: f64 = 0.1;
const CUSP_FIND_REACH: f64 = 0.07;
/// The square the sliver is a hole in.
const CUSP_SQUARE = [2]Vec2{ .{ -150, -150 }, .{ 150, 150 } };
/// A half ellipse's plate with a square hole near its rim (`test_bodies.ellipseSheetWithHole`):
/// the hole's right side this far inside the rim's widest point (the ellipse's chords at
/// the default resolution bow about 0.006 there), and the hole's side.
const ELLIPSE_INSETS = [_]f64{ 0.001, 0.003, 0.005, 0.01 };
const ELLIPSE_HOLE_SIDES = [_]f64{ 0.05, 0.1 };

/// The crescents of the test of a revolved cusp: between an arc of radius 1 about the axis
/// and one of `CRESCENT_R` tangent to it inside at the angle `CRESCENT_CUSPS` (or its
/// negative, the cusp at the arcs' other end), both cut off `CRESCENT_SPAN` on by a line
/// between them, drawn turned by each of `CRESCENT_TURNS` equal steps of a turn: where the
/// arcs' circles have their seams.
const CRESCENT_R: f64 = 0.6;
const CRESCENT_CUSPS = [_]f64{ -0.8, 0.1 };
const CRESCENT_SPAN: f64 = 1.1;
const CRESCENT_TURNS = 24;

/// The crescents of the test of a cusp on the axis: between an arc of radius `POLE_R`
/// centred by the axis and a tighter one of `POLE_TIGHT_R` inside it, tangent to it on the
/// axis, each spanning `POLE_SPANS`; the centres `POLE_OFFS` zones off the axis, so a half
/// turn's copy is taken for the profile's own circle and its end lies as much as the zone
/// off its vertex; drawn turned so that a grid point of the tighter arc lies `POLE_BESIDE`
/// zones from the cusp.
const POLE_R: f64 = 1000;
const POLE_TIGHT_R: f64 = 300;
const POLE_SPANS = [_]f64{ 0.4, 2.5 };
const POLE_OFFS = [_][2]f64{ .{ -0.49, 0.49 }, .{ 0.49, -0.49 }, .{ -0.3, 0.3 }, .{ 0, 0 } };
const POLE_BESIDE = [_]f64{ -1.8, -1.4, -1.2, -1.02, 1.02, 1.2, 1.4, 1.8 };
const POLE_ANGLES = [_]f64{ PI, 3.3 };
const POLE_SEGMENTS = 8;
/// The crescent of the test of a cusp beside a seam and another record of its arcs' circles,
/// in zones but for `PAST_R` and `PAST_SPAN`: as above, of radii `PAST_R` and `PAST_TIGHT_R` and
/// `PAST_SPAN` wide, both its centres `PAST_CENTRES` off the axis. The cusp is drawn
/// `PAST_BESIDE` from the world's axis, so the flatter arc's end is nearly
/// the zone from its circle's seam. A sliver beside the profile has an arc whose circle the
/// half turn's copy of the tighter arc's is within the zone of, its centre `PAST_TWIN` off the
/// axis; its points are `PAST_STEP` apart. Each arc ends within `PAST_MOST` of its vertex.
const PAST_R: f64 = 0.03;
const PAST_TIGHT_R: f64 = 360;
const PAST_CENTRES: f64 = -0.49;
const PAST_BESIDE: f64 = 1.48;
const PAST_TWIN: f64 = 1.45;
const PAST_STEP: f64 = 0.1;
const PAST_SPAN: f64 = 0.25;
const PAST_MOST: f64 = 1e-6;

/// The crescents of the test of a point beside a cusp (find nn): between arcs of radius `NEAR_R`
/// and a share `NEAR_SHARES` of it, tangent inside, each `NEAR_SPAN` long, with the seams of
/// their circles or a point of their grids `NEAR_PAST` zones past the cusp; the mesh's segments,
/// how many steps of the grid the point is from the seam, and the triangles the same crescent
/// has at the most for those of one with neither there.
const NEAR_R = [_]f64{ 1, 100, 1e5 };
const NEAR_SHARES = [_]f64{ 0.6, 0.95, 0.999, 0.9999 };
const NEAR_PAST = [_]f64{ 1.5, 3, 10, 90, 900 };
const NEAR_SPAN: f64 = 1.1;
const NEAR_SEGMENTS: f64 = 48;
const NEAR_STEPS = [_]f64{ 0, 6 };
const NEAR_MOST = 2;
/// How far past its vertex, in zones, an arc's range starts in the test of one, and how far on
/// the tighter arc's vertex is; the gaps of the edge and the vertex that allow it.
const LATE_START: f64 = 1.7;
const LATE_POINT: f64 = 1.4;
/// The same past what the gaps allow for: no point of the edge at all.
const LOST_START: f64 = 7.5;
const LOST_POINT: f64 = 5;
/// The crescent and the wedge of the tests of two tighter arcs at one cusp: the flatter arc's
/// radius, the tighter ones' shares of it, how far on the crescent's inner seam or grid point
/// is, and how far past the flatter arc's place for it the wedge's arc ends, in zones.
const Wedged = struct { r: f64, share: f64, wedge: f64, past: f64, off: f64 };
/// Its places within the zone of each other, in either order; and the wedge's end welded to the
/// crescent's arcs, most of the zone off both.
const WEDGE_BESIDE = [_]Wedged{ .{ .r = 1, .share = 0.9995, .wedge = 0.3, .past = 800, .off = -0.6 }, .{ .r = 1, .share = 0.9995, .wedge = 0.3, .past = 800, .off = 0.7 }, .{ .r = 2, .share = 0.999, .wedge = 0.6, .past = 900, .off = 0.95 } };
const WEDGE_WELDED = [_]Wedged{.{ .r = 10, .share = 0.9999, .wedge = 0.3, .past = 900, .off = 0 }};
const WEDGE_MOST: usize = 60;
/// A flatter arc split `SPLIT_AT` past its cusp and on to `SPLIT_END`, its tighter one
/// `SPLIT_SHARE` of it; how far off its circle the split's vertex is, and how far along from it
/// the tighter arc's place, along the tangent, in zones; and nearer than what the two are one.
const SPLIT_AT: f64 = 0.5;
const SPLIT_END: f64 = 0.8;
const SPLIT_SHARE: f64 = 0.6;
const SPLIT_OFF = [_]f64{ -0.8, 0, 0.8 };
const SPLIT_ALONG = [_]f64{ -0.8, -0.4, -1e-5, 1e-7, 1e-3, 0.4, 0.8 };
const SPLIT_ONE: f64 = 1e-4;
/// A lens on one chord with no point of its arc's grid but one `FLAT_PAST` zones past its corner,
/// however often the circle's grid is doubled by its own steps: `FLAT_FAR` out that is on the chord
/// to rounding.
const FLAT_R: f64 = 3000;
const FLAT_LONG: f64 = 1;
const FLAT_PAST: f64 = 3;
const FLAT_FAR: f64 = 1e6;
/// The solid of the test of a face's grid: where a circle's segments go from 28 to 32 at the
/// default resolution, how near its features are, its long arc's radius, and the angle on it of
/// the hole's corner; and the most triangles a face of it has. A mesh has up to two a point and
/// the grid may come to the limit's 2^18 points: this is what the points inside the face's ring
/// give, a quarter of the million it had.
const GRID_JUMP: f64 = 3.18076;
const GRID_NEAR: f64 = 3e-5;
const GRID_ARC_R: f64 = 30;
const GRID_AT: f64 = -PI / 4.0 + 0.03;
const GRID_MOST_TRIANGLES: usize = 1 << 18;

fn meshOf(body: *const Body, resolution: tolerance.Resolution) !Mesh {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return tessellate.tessellate(talloc.allocator(), body, resolution, .{}, &diag);
}

fn area(mesh: Mesh) f64 {
    var total: f64 = 0;
    for (mesh.triangles) |t| {
        const a = mesh.positions[t[0]];
        const b = mesh.positions[t[1]];
        const c = mesh.positions[t[2]];
        total += vec.length(vec.cross(vec.sub(b, a), vec.sub(c, a))) / 2;
    }
    return total;
}

/// The volume by the divergence theorem over the triangles: positive when they face out.
fn signedVolume(mesh: Mesh) f64 {
    var total: f64 = 0;
    for (mesh.triangles) |t| total += vec.dot(mesh.positions[t[0]], vec.cross(mesh.positions[t[1]], mesh.positions[t[2]])) / 6;
    return total;
}

/// `CHECK_EDGE_PAIRS`: every directed edge of the triangles appears once, and its reverse
/// once: the mesh is closed and consistently wound, with no vertex duplicated.
fn expectEdgePairs(mesh: Mesh) !void {
    // `CHECK_EDGE_PAIRS` in the checker's words: closed, no singular vertex, nothing
    // degenerate (mesh/validate.zig)
    const verdict = try validate.grade(talloc.allocator(), mesh.triangles, mesh.positions.len);
    errdefer std.debug.print("mesh: {s}, {d} singular vertices, {d} degenerate triangles\n", .{ verdict.grade.condition.word(), verdict.grade.singular_vertices, verdict.degenerate_triangles });
    try testing.expect(verdict.isManifoldClosed());
}

fn expectNoDegenerate(mesh: Mesh) !void {
    for (mesh.triangles) |t| {
        try testing.expect(t[0] != t[1] and t[1] != t[2] and t[0] != t[2]);
        const a = mesh.positions[t[0]];
        const b = mesh.positions[t[1]];
        const c = mesh.positions[t[2]];
        try testing.expect(vec.lengthSq(vec.cross(vec.sub(b, a), vec.sub(c, a))) > 0);
    }
}

fn expectPointsInOrder(body: *const Body, points: edges.EdgePoints) !void {
    for (body.edges.items, 0..) |e, i| {
        if (e.flags.tombstone or e.flags.degenerate) continue;
        const params = points.paramsOf(.of(i));
        try testing.expectEqual(e.t0, params[0]);
        try testing.expectEqual(e.t1, params[params.len - 1]);
        for (params[0 .. params.len - 1], params[1..]) |s, t| try testing.expect(s < t);
    }
}

fn countStatus(mesh: Mesh, status: tessellate.Status) usize {
    var n: usize = 0;
    for (mesh.faces) |f| n += @intFromBool(f.status == status);
    return n;
}

test "tessellate: a box is eight vertices and twelve triangles, two per face, closed and outward" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box = try primitives.box(talloc.allocator(), tol, 2, 3, 4, false, &diag);
    defer box.deinit();
    var mesh = try meshOf(&box, .{});
    defer mesh.deinit(talloc.allocator());
    try testing.expectEqual(@as(usize, 8), mesh.positions.len);
    try testing.expectEqual(@as(usize, 12), mesh.triangles.len);
    try testing.expectEqual(@as(usize, 6), mesh.faces.len);
    for (mesh.faces) |f| {
        try testing.expectEqual(tessellate.Status.ok, f.status);
        try testing.expectEqual(@as(u32, 2), f.count);
    }
    try expectEdgePairs(mesh);
    try expectNoDegenerate(mesh);
    try testing.expectApproxEqRel(@as(f64, 2 * (6 + 12 + 8)), area(mesh), CLOSE);
    try testing.expectApproxEqRel(@as(f64, 24), signedVolume(mesh), CLOSE);
}

test "tessellate: a slab with a hole, every face planar with a hole or a notch, closed and exact" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const outer = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    const inner = [_]Vec2{ .{ 2, 2 }, .{ 2, 4 }, .{ 4, 4 }, .{ 4, 2 } };
    var sheet = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &outer, &inner }, &diag);
    defer sheet.deinit();
    var slab = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 3 }, .{}, &diag);
    defer slab.deinit();
    var mesh = try meshOf(&slab, .{});
    defer mesh.deinit(talloc.allocator());
    try testing.expectEqual(@as(usize, 16), mesh.positions.len);
    try testing.expectEqual(@as(usize, 10), mesh.faces.len);
    try testing.expectEqual(@as(usize, 10), countStatus(mesh, .ok));
    // Two caps of 8 points and a hole (8 triangles each), eight walls of 2
    try testing.expectEqual(@as(usize, 2 * 8 + 8 * 2), mesh.triangles.len);
    try expectEdgePairs(mesh);
    try expectNoDegenerate(mesh);
    try testing.expectApproxEqRel(@as(f64, 2 * 96 + 40 * 3 + 8 * 3), area(mesh), CLOSE);
    try testing.expectApproxEqRel(@as(f64, 96 * 3), signedVolume(mesh), CLOSE);
}

test "tessellate: a sketch with a hole is a sheet of n + 2h − 2 triangles facing up" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const outer = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    const inner = [_]Vec2{ .{ 2, 2 }, .{ 2, 4 }, .{ 4, 4 }, .{ 4, 2 } };
    var sheet = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &outer, &inner }, &diag);
    defer sheet.deinit();
    var mesh = try meshOf(&sheet, .{});
    defer mesh.deinit(talloc.allocator());
    try testing.expectEqual(@as(usize, 8), mesh.triangles.len);
    try testing.expectApproxEqRel(@as(f64, 96), area(mesh), CLOSE);
    for (mesh.triangles) |t| {
        const n = vec.cross(vec.sub(mesh.positions[t[1]], mesh.positions[t[0]]), vec.sub(mesh.positions[t[2]], mesh.positions[t[0]]));
        try testing.expect(n[2] > 0);
    }
}

test "tessellate: a cylinder's caps are polygons on the circle's grid and its sides the quads between, closed, the mesh engine's vertices" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cyl = try primitives.cylinder(talloc.allocator(), tol, 2, 5, false, &diag);
    defer cyl.deinit();
    const n: u32 = 16;
    var mesh = try meshOf(&cyl, .{ .segments = n });
    defer mesh.deinit(talloc.allocator());
    try testing.expectEqual(mesh.faces.len, countStatus(mesh, .ok));
    // The grid's 16 points on each circle and no other: what Manifold's cylinder has
    try testing.expectEqual(@as(usize, 2 * n), mesh.positions.len);
    // Each cap 14 triangles, each half side 16 (the quads between the grids split)
    try testing.expectEqual(@as(usize, 2 * (n - 2) + 2 * n), mesh.triangles.len);
    try expectEdgePairs(mesh);
    try expectNoDegenerate(mesh);
    const polygon_area = 0.5 * @as(f64, n) * 4 * @sin(2 * PI / @as(f64, n));
    try testing.expectApproxEqRel(polygon_area * 5, signedVolume(mesh), 1e-9);
    // Every point is on its circle: the grid points are evaluated on the curve
    for (mesh.positions) |p| try testing.expectApproxEqAbs(@as(f64, 2), @sqrt(p[0] * p[0] + p[1] * p[1]), 1e-12);
    // The edges' polylines: the circles' halves run through the grid, the seams are
    // two vertices and smooth (g1), so a viewer draws no seam
    var seams: usize = 0;
    for (mesh.edges) |e| {
        const ids = mesh.verticesOf(e);
        if (e.regularity == .g1) {
            seams += 1;
            try testing.expectEqual(@as(usize, 2), ids.len);
        } else {
            try testing.expectEqual(@as(usize, n / 2 + 1), ids.len);
        }
    }
    try testing.expectEqual(@as(usize, 2), seams);
}

test "tessellate: an odd segment count gives the circle's grid plus the half-circles' meeting point" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var disc = try primitives.circle(talloc.allocator(), tol, 2, &diag);
    defer disc.deinit();
    var points = try edges.discretize(talloc.allocator(), &disc, .{ .segments = 7 }, &diag);
    defer points.deinit(talloc.allocator());
    // Two half-circle edges: angle 0 and π are the vertices; grid angles 1..3 and 4..6
    // of 2π/7 lie strictly inside them
    var total: usize = 0;
    for (0..disc.edges.items.len) |i| total += points.of(.of(i)).len;
    try testing.expectEqual(@as(usize, 2 * (2 + 3)), total);
}

test "tessellate: a sphere is a closed latitude-longitude mesh facing out, its poles fans, within the chords of the exact ball" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var ball = try primitives.sphere(talloc.allocator(), tol, 3, &diag);
    defer ball.deinit();
    for ([_]tolerance.Resolution{ .{ .segments = 8 }, .{}, .{ .segments = 64 } }) |resolution| {
        var mesh = try meshOf(&ball, resolution);
        defer mesh.deinit(talloc.allocator());
        try testing.expectEqual(mesh.faces.len, countStatus(mesh, .ok));
        try testing.expectEqual(@as(usize, 0), diag.warnings());
        try expectEdgePairs(mesh);
        try expectNoDegenerate(mesh);
        // Every vertex on the sphere; every triangle facing out from the centre
        for (mesh.positions) |p| try testing.expectApproxEqAbs(@as(f64, 3), vec.length(p), 1e-12);
        for (mesh.triangles) |t| {
            const a = mesh.positions[t[0]];
            const nrm = vec.cross(vec.sub(mesh.positions[t[1]], a), vec.sub(mesh.positions[t[2]], a));
            try testing.expect(vec.dot(nrm, a) > 0);
        }
        // The inscribed mesh's volume and area are under the ball's, within the chords'
        // share: a few percent at 8 segments, under a per mille at 64
        const n: f64 = @floatFromInt(resolution.segmentsFor(3));
        const share = 1 - @cos(PI / n) * @cos(PI / n);
        const volume = signedVolume(mesh);
        const exact_volume = 4.0 / 3.0 * PI * 27;
        try testing.expect(volume < exact_volume and volume > exact_volume * (1 - 3 * share));
        const total = area(mesh);
        try testing.expect(total < 4 * PI * 9 and total > 4 * PI * 9 * (1 - 3 * share));
    }
    // At 16 a turn: two poles and 7 parallels of 16, the latitude-longitude grid
    var grid = try meshOf(&ball, .{ .segments = 16 });
    defer grid.deinit(talloc.allocator());
    try testing.expectEqual(@as(usize, 2 + 7 * 16), grid.positions.len);
    try testing.expectEqual(@as(usize, 2 * 16 + 6 * 16 * 2), grid.triangles.len);
}

test "tessellate: a cone's side fans to its apex, a frustum's joins two grids, closed and facing out" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cone = try primitives.cone(talloc.allocator(), tol, 3, 0, 4, false, &diag);
    defer cone.deinit();
    var mesh = try meshOf(&cone, .{ .segments = 12 });
    defer mesh.deinit(talloc.allocator());
    try testing.expectEqual(mesh.faces.len, countStatus(mesh, .ok));
    try expectEdgePairs(mesh);
    try expectNoDegenerate(mesh);
    // The base's 12 grid points and the apex
    try testing.expectEqual(@as(usize, 13), mesh.positions.len);
    const base_area = 0.5 * 12 * 9 * @sin(2 * PI / 12.0);
    try testing.expectApproxEqRel(base_area * 4 / 3, signedVolume(mesh), 1e-9);
    // A frustum of radii 3 and 1: the two circles have grids of their own (3 by angle,
    // 1 by length at the default resolution), joined across the side
    var frustum = try primitives.cone(talloc.allocator(), tol, 3, 1, 4, false, &diag);
    defer frustum.deinit();
    var side = try meshOf(&frustum, .{});
    defer side.deinit(talloc.allocator());
    try testing.expectEqual(side.faces.len, countStatus(side, .ok));
    try expectEdgePairs(side);
    try expectNoDegenerate(side);
    const exact = PI * 4.0 / 3.0 * (9 + 3 + 1);
    const volume = signedVolume(side);
    try testing.expect(volume < exact and volume > 0.9 * exact);
}

test "tessellate: a torus is a closed grid of its ring and tube circles, facing out, within the chords of the exact one" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var ring = try primitives.torus(talloc.allocator(), tol, 5, 1, &diag);
    defer ring.deinit();
    var mesh = try meshOf(&ring, .{ .segments = 16 });
    defer mesh.deinit(talloc.allocator());
    try testing.expectEqual(mesh.faces.len, countStatus(mesh, .ok));
    try testing.expectEqual(@as(usize, 0), diag.warnings());
    try expectEdgePairs(mesh);
    try expectNoDegenerate(mesh);
    try testing.expectEqual(@as(usize, 16 * 16), mesh.positions.len);
    try testing.expectEqual(@as(usize, 2 * 16 * 16), mesh.triangles.len);
    // Every vertex on the torus: its distance from the ring's circle is the minor radius
    for (mesh.positions) |p| {
        const rho = @sqrt(p[0] * p[0] + p[1] * p[1]);
        try testing.expectApproxEqAbs(@as(f64, 1), @sqrt((rho - 5) * (rho - 5) + p[2] * p[2]), 1e-12);
    }
    const exact = 2 * PI * PI * 5;
    const share = 1 - @cos(PI / 16.0) * @cos(PI / 16.0);
    const volume = signedVolume(mesh);
    try testing.expect(volume < exact and volume > exact * (1 - 3 * share));
}

test "tessellate: the edges' polylines of a box are its twelve edges, two vertices each, creases" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box = try primitives.box(talloc.allocator(), tol, 2, 3, 4, false, &diag);
    defer box.deinit();
    var mesh = try meshOf(&box, .{});
    defer mesh.deinit(talloc.allocator());
    try testing.expectEqual(@as(usize, 12), mesh.edges.len);
    try testing.expectEqual(@as(usize, 24), mesh.edge_vertices.len);
    for (mesh.edges, 0..) |e, i| {
        try testing.expectEqual(@as(usize, i), @backingInt(e.edge));
        try testing.expectEqual(@as(u32, 2), e.count);
        try testing.expectEqual(@import("../topology/types.zig").Regularity.c0, e.regularity);
        const ids = mesh.verticesOf(e);
        try testing.expectEqual(@as(u32, @intCast(@backingInt(box.edge(e.edge).start))), ids[0]);
        try testing.expectEqual(@as(u32, @intCast(@backingInt(box.edge(e.edge).end))), ids[1]);
    }
}

test "tessellate: a mirrored box keeps its triangles facing out" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box = try primitives.box(talloc.allocator(), tol, 2, 3, 4, false, &diag);
    defer box.deinit();
    const affine = mat.Affine.mirror(vec.X3);
    var mirrored = try transform.transform(talloc.allocator(), &box, &affine, .{}, &diag);
    defer mirrored.deinit();
    var mesh = try meshOf(&mirrored, .{});
    defer mesh.deinit(talloc.allocator());
    try expectEdgePairs(mesh);
    try testing.expectApproxEqRel(@as(f64, 24), signedVolume(mesh), CLOSE);
}

test "tessellate: a union whose boundary passes a vertex twice, once along a straight run, keeps the vertex on both passages" {
    // Two sheets of crossing rings (the fuzzer's): their union's boundary runs along the
    // line y = 0.8x through (3, 2.4), a vertex its other passage turns at; the straight
    // run's pieces were once merged into one edge through that vertex, which no
    // triangulation could take. All faces are triangulated and cover the exact area.
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const a0 = [_]Vec2{ .{ 6, 4 }, .{ 2, 0 }, .{ 6, 5 } };
    const a1 = [_]Vec2{ .{ 3, 1 }, .{ 3, 6 }, .{ 6, 2 }, .{ 1, 2 }, .{ 6, 3 }, .{ 3, 5 }, .{ 0, 2 } };
    var first = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &a0, &a1 }, &diag);
    defer first.deinit();
    const b0 = [_]Vec2{ .{ 2, 6 }, .{ 5, 4 }, .{ 1, 0 }, .{ 4, 0 }, .{ 0, 6 }, .{ 1, 4 }, .{ 0, 4 } };
    const b1 = [_]Vec2{ .{ 2, 5 }, .{ 0, 1 }, .{ 5, 4 }, .{ 0, 0 }, .{ 3, 2 }, .{ 5, 6 }, .{ 5, 2 }, .{ 0, 1 } };
    var second = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &b0, &b1 }, &diag);
    defer second.deinit();
    var joined = try boolean.boolean(talloc.allocator(), &.{ &first, &second }, .@"union", .{}, &diag);
    defer joined.deinit();
    var mesh = try meshOf(&joined, .{});
    defer mesh.deinit(talloc.allocator());
    try testing.expectEqual(mesh.faces.len, countStatus(mesh, .ok));
    try testing.expectApproxEqRel((try mass.mass(&joined, .{}, &diag)).area, area(mesh), 1e-9);
    try testing.expectEqual(@as(usize, 0), diag.warnings());
}

test "tessellate: the same body twice gives the same mesh" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const outer = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    const inner = [_]Vec2{ .{ 2, 2 }, .{ 2, 4 }, .{ 4, 4 }, .{ 4, 2 } };
    var sheet = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &outer, &inner }, &diag);
    defer sheet.deinit();
    var slab = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 3 }, .{}, &diag);
    defer slab.deinit();
    var first = try meshOf(&slab, .{});
    defer first.deinit(talloc.allocator());
    var second = try meshOf(&slab, .{});
    defer second.deinit(talloc.allocator());
    try testing.expectEqualSlices([3]u32, first.triangles, second.triangles);
    try testing.expectEqualSlices(Vec3, first.positions, second.positions);
}

test "tessellate: a cancel flag set before the call is error.Canceled" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box = try primitives.box(talloc.allocator(), tol, 2, 3, 4, false, &diag);
    defer box.deinit();
    var flag = std.atomic.Value(bool).init(true);
    try testing.expectError(error.Canceled, tessellate.tessellate(talloc.allocator(), &box, .{}, .{ .cancel = &flag }, &diag));
}

test "tessellate: a crescent of two circles tangent at a point is simple at every resolution (a cusp)" {
    // The outer disc of radius 2.5 about (0, −1.5) less the inner disc of radius 2 about
    // (0, −1), tangent at (0, 1): a crescent whose two arcs meet at the cusp. Their
    // chords crossed near it however fine the grids; the flatter arc now takes points
    // at the tighter arc's tangent coordinates (edges.matchCusps). Area 2.25π
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const Arc = primitives.OutlineArc;
    const outer = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, 1 }, .b = .{ 0, -4 }, .arc = Arc{ .c = .{ 0, -1.5 }, .r = 2.5, .ccw = true } },
        .{ .a = .{ 0, -4 }, .b = .{ 0, 1 }, .arc = Arc{ .c = .{ 0, -1.5 }, .r = 2.5, .ccw = true } },
    };
    const inner = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, 1 }, .b = .{ 0, -3 }, .arc = Arc{ .c = .{ 0, -1 }, .r = 2, .ccw = true } },
        .{ .a = .{ 0, -3 }, .b = .{ 0, 1 }, .arc = Arc{ .c = .{ 0, -1 }, .r = 2, .ccw = true } },
    };
    var crescent = try primitives.outlines(talloc.allocator(), tol, &.{ &outer, &inner }, &diag);
    defer crescent.deinit();
    for ([_]tolerance.Resolution{ .{}, .{ .segments = 8 }, .{ .segments = 64 } }) |resolution| {
        var mesh = try meshOf(&crescent, resolution);
        defer mesh.deinit(talloc.allocator());
        for (mesh.faces) |range| try testing.expectEqual(tessellate.Status.ok, range.status);
        try testing.expect(mesh.triangles.len > 0);
        // Within the chords' share of the area: a few percent at the coarsest
        try testing.expectApproxEqRel(2.25 * PI, area(mesh), 0.05);
    }
}

test "tessellate: a sheet with an elliptic side extruded is closed, its side the ellipse's certified chords, within the chords of the exact volume" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try test_bodies.ellipseSheet(talloc.allocator(), tol, &diag);
    defer sheet.deinit();
    var block = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 4 }, .{}, &diag);
    defer block.deinit();
    for ([_]tolerance.Resolution{ .{}, .{ .segments = 64 } }) |resolution| {
        var mesh = try meshOf(&block, resolution);
        defer mesh.deinit(talloc.allocator());
        try testing.expectEqual(mesh.faces.len, countStatus(mesh, .ok));
        try testing.expectEqual(@as(usize, 0), diag.warnings());
        try expectEdgePairs(mesh);
        try expectNoDegenerate(mesh);
        // The half ellipse's edge is cut, and its side face (an extrusion surface) runs
        // between the two copies' chords: every vertex on the ellipse or a corner
        var on_ellipse: usize = 0;
        for (mesh.positions) |p| {
            const dy = (p[1] - 1.5) / 1.5;
            const dx = (p[0] - 2) / 0.8;
            if (p[0] > 2 + 1e-9) {
                try testing.expectApproxEqAbs(@as(f64, 1), dx * dx + dy * dy, 1e-9);
                on_ellipse += 1;
            }
        }
        try testing.expect(on_ellipse >= 2 * 3);
        const exact = (6 + 0.6 * PI) * 4;
        const volume = signedVolume(mesh);
        try testing.expect(volume < exact + 1e-9 and volume > exact * 0.97);
        if (resolution.segments == 64) try testing.expect(volume > exact * 0.999);
    }
}

test "tessellate: a quarter disc with a rational arc extruded, and a spline profile revolved, mesh closed within the chords of the exact volume" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var disc = try test_bodies.quarterDisc(talloc.allocator(), tol, &diag);
    defer disc.deinit();
    var wedge = try sweep.extrude(talloc.allocator(), &disc, .{ 0, 0, 3 }, .{}, &diag);
    defer wedge.deinit();
    var mesh = try meshOf(&wedge, .{ .segments = 32 });
    defer mesh.deinit(talloc.allocator());
    try testing.expectEqual(mesh.faces.len, countStatus(mesh, .ok));
    try expectEdgePairs(mesh);
    try expectNoDegenerate(mesh);
    for (mesh.positions) |p| {
        const rho = @sqrt(p[0] * p[0] + p[1] * p[1]);
        try testing.expect(rho <= 2 + 1e-9);
    }
    const exact = PI * 3;
    const volume = signedVolume(mesh);
    try testing.expect(volume < exact and volume > exact * 0.99);

    // The spline sheet shifted to x in [1, 3] and stood up, turned about z: a ring whose
    // outer and inner walls are surfaces of revolution (the spline is straight, so the
    // exact volume is the rectangle's 6 swept at its centroid's radius 2)
    var sheet = try test_bodies.splineSheet(talloc.allocator(), tol, &diag);
    defer sheet.deinit();
    var shifted = try transform.transform(talloc.allocator(), &sheet, &mat.Affine.translate(.{ 1, 0, 0 }), .{}, &diag);
    defer shifted.deinit();
    var profile = try transform.transform(talloc.allocator(), &shifted, &mat.Affine.rotate(vec.X3, PI / 2.0), .{}, &diag);
    defer profile.deinit();
    var ring = try sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Z3, 2 * PI, .{}, &diag);
    defer ring.deinit();
    var ring_mesh = try meshOf(&ring, .{ .segments = 24 });
    defer ring_mesh.deinit(talloc.allocator());
    try testing.expectEqual(ring_mesh.faces.len, countStatus(ring_mesh, .ok));
    try expectEdgePairs(ring_mesh);
    try expectNoDegenerate(ring_mesh);
    const ring_exact = 2 * PI * 2 * 6;
    const ring_volume = signedVolume(ring_mesh);
    // The inscribed polygon's share: cos²(π/24) of the area of each disc
    try testing.expect(ring_volume < ring_exact and ring_volume > ring_exact * 0.98);
}

test "tessellate: a box with a bilinear top is two triangles when flat and a refined saddle when not, closed, the exact volume within the chords" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var flat = try test_bodies.patchTopBox(talloc.allocator(), tol, 0, &diag);
    defer flat.deinit();
    var mesh = try meshOf(&flat, .{});
    defer mesh.deinit(talloc.allocator());
    try testing.expectEqual(mesh.faces.len, countStatus(mesh, .ok));
    try testing.expectEqual(@as(usize, 8), mesh.positions.len);
    try testing.expectEqual(@as(usize, 12), mesh.triangles.len);
    try expectEdgePairs(mesh);
    try testing.expectApproxEqRel(@as(f64, 24), signedVolume(mesh), CLOSE);

    var saddle = try test_bodies.patchTopBox(talloc.allocator(), tol, 2, &diag);
    defer saddle.deinit();
    var refined = try meshOf(&saddle, .{});
    defer refined.deinit(talloc.allocator());
    try testing.expectEqual(refined.faces.len, countStatus(refined, .ok));
    try expectEdgePairs(refined);
    try expectNoDegenerate(refined);
    // Refined: points inside the top beyond its four corners, every one on the patch
    try testing.expect(refined.positions.len > 8);
    for (refined.positions) |p| {
        if (p[2] <= 4 + 1e-12 and (p[0] == 0 or p[0] == 2 or p[1] == 0 or p[1] == 3)) continue;
        const u = p[0] / 2;
        const v = p[1] / 3;
        try testing.expectApproxEqAbs(4 + 2 * u * v, p[2], 1e-9);
    }
    const exact = 6.0 * (16 + 2) / 4.0;
    try testing.expectApproxEqRel(exact, signedVolume(refined), 0.01);
}

test "tessellate: a budget bounds a provisional mesh by edge, face and body, closed still; a body within it gets its full mesh unmarked" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var ball = try primitives.sphere(talloc.allocator(), tol, 3, &diag);
    defer ball.deinit();
    const fine: tolerance.Resolution = .{ .segments = 256 };
    var full = try tessellate.tessellate(talloc.allocator(), &ball, fine, .{}, &diag);
    defer full.deinit(talloc.allocator());
    try testing.expect(!full.provisional);
    try testing.expectEqual(@as(usize, 2 + 127 * 256), full.positions.len);
    const budget: tessellate.Budget = .{ .points_per_edge = 16, .points_per_face = 1000, .points_per_body = 4000 };
    var bounded = try tessellate.tessellateWithin(talloc.allocator(), &ball, fine, budget, .{}, &diag);
    defer bounded.deinit(talloc.allocator());
    try testing.expect(bounded.provisional);
    try testing.expect(bounded.positions.len <= 4000 + 2 + 4 * 16);
    try testing.expect(bounded.positions.len > 100);
    try testing.expectEqual(bounded.faces.len, countStatus(bounded, .ok));
    try expectEdgePairs(bounded);
    try expectNoDegenerate(bounded);
    for (bounded.positions) |p| try testing.expectApproxEqAbs(@as(f64, 3), vec.length(p), 1e-12);
    const exact = 4.0 / 3.0 * PI * 27;
    try testing.expect(signedVolume(bounded) < exact and signedVolume(bounded) > 0.8 * exact);
    // Each meridian half has its 16 interior points at most
    for (bounded.edges) |e| try testing.expect(e.count <= 16 + 2);
    // The same mesh with an unbounded budget, and a box, which no cap touches
    var free = try tessellate.tessellateWithin(talloc.allocator(), &ball, fine, tessellate.Budget.unbounded, .{}, &diag);
    defer free.deinit(talloc.allocator());
    try testing.expect(!free.provisional);
    try testing.expectEqualSlices([3]u32, full.triangles, free.triangles);
    var box = try primitives.box(talloc.allocator(), tol, 2, 3, 4, false, &diag);
    defer box.deinit();
    var small = try tessellate.tessellateWithin(talloc.allocator(), &box, .{}, .{ .points_per_edge = 1, .points_per_face = 1, .points_per_body = 1 }, .{}, &diag);
    defer small.deinit(talloc.allocator());
    try testing.expect(!small.provisional);
    try testing.expectEqual(@as(usize, 12), small.triangles.len);
    // A cylinder's circles resampled to 8 points per half: still closed, on the circle
    var cyl = try primitives.cylinder(talloc.allocator(), tol, 2, 5, false, &diag);
    defer cyl.deinit();
    var coarse = try tessellate.tessellateWithin(talloc.allocator(), &cyl, .{ .segments = 64 }, .{ .points_per_edge = 8, .points_per_face = 1 << 20, .points_per_body = 1 << 20 }, .{}, &diag);
    defer coarse.deinit(talloc.allocator());
    try testing.expect(coarse.provisional);
    try testing.expectEqual(@as(usize, 4 + 4 * 8), coarse.positions.len);
    try expectEdgePairs(coarse);
    try expectNoDegenerate(coarse);
    for (coarse.positions) |p| try testing.expectApproxEqAbs(@as(f64, 2), @sqrt(p[0] * p[0] + p[1] * p[1]), 1e-12);
}

test "tessellate: two long arcs tangent at a cusp, each sweeping past a quarter turn, are matched there (fuzz find)" {
    // A fuzz sheet of 2026-11-11 (found unread then, by the exit code): arcs about (2, 2),
    // radius √5, and about (2.25, 2.5), radius √5·1.25, both ending at (1, 0) where the
    // circles are internally tangent, each sweeping some 243°. The cusp matcher measured
    // the flatter arc's reach by its far end's place along the tangent, behind the
    // tangent for an arc past a quarter turn, and matched nothing; the face's chords
    // crossed at every doubling
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const Arc = primitives.OutlineArc;
    // Built as the fuzzer built it: the ring with its two coincident arcs, which cancel
    const P = struct { p: Vec2, bulge: ?f64, ccw: bool };
    const points = [_]P{
        .{ .p = .{ 4, 1 }, .bulge = -1, .ccw = false },
        .{ .p = .{ 3, 1 }, .bulge = 1, .ccw = true },
        .{ .p = .{ 4, 1 }, .bulge = -1, .ccw = true },
        .{ .p = .{ 1, 0 }, .bulge = 0.5, .ccw = false },
        .{ .p = .{ 5, 3 }, .bulge = null, .ccw = false },
    };
    var outline: [points.len]primitives.OutlineEdge = undefined;
    for (points, 0..) |r, k| {
        const a = r.p;
        const b = points[(k + 1) % points.len].p;
        outline[k] = .{ .a = a, .b = b };
        if (r.bulge) |bulge| {
            const half = vec.scale2(vec.sub2(b, a), 0.5);
            const c = vec.add2(vec.add2(a, half), vec.scale2(vec.perp2(half), bulge));
            outline[k].arc = Arc{ .c = c, .r = vec.distance2(a, c), .ccw = r.ccw };
        }
    }
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
    defer sheet.deinit();
    const exact = (try mass.mass(&sheet, .{}, &diag)).area;
    for ([_]tolerance.Resolution{ .{}, .{ .segments = 8 }, .{ .segments = 64 } }) |resolution| {
        var mesh = try meshOf(&sheet, resolution);
        defer mesh.deinit(talloc.allocator());
        for (mesh.faces) |range| try testing.expectEqual(tessellate.Status.ok, range.status);
        try testing.expectApproxEqRel(exact, area(mesh), 0.05);
    }
}

test "tessellate: an arc's grid point within the zone of its end is the end's: no chord along the tangent line beside it (fuzz find)" {
    // The locus fuzzer's find (the 10K session on f8c19412, 2026-11-16), a face of a chain
    // moved whole, as it came: a sliver between the line x = 100000 and an arc of radius
    // 3.54 tangent to it at the circle's grid angle π, the arc ending 1.2e-8 rad before
    // it. The grid point at π was the arc's own, 4.2e-8 from its end and on the line, and
    // the ring ran back along the line from it (not simple: the face failed)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const Arc = primitives.OutlineArc;
    const a: Vec2 = .{ 100000, -199995.9593898218 };
    const b: Vec2 = .{ 100000.00573026108, -199995.95857121306 };
    const c: Vec2 = .{ 100000, -199995.75735927073 };
    const outline = [_]primitives.OutlineEdge{
        .{ .a = a, .b = b },
        .{ .a = b, .b = c, .arc = Arc{ .c = .{ 100003.53553390593, -199995.75735931288 }, .r = 3.5355339059327378, .ccw = false } },
        .{ .a = c, .b = a },
    };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
    defer sheet.deinit();
    const exact = (try mass.mass(&sheet, .{}, &diag)).area;
    // The sliver is a few chords' segments wide: the mesh within the arc's whole segment,
    // ½ r² (θ − sin θ), the most its chords can cut off
    const r = 3.5355339059327378;
    const span = 2 * std.math.asin(vec.distance2(b, c) / (2 * r));
    const segment = r * r * (span - @sin(span)) / 2;
    for ([_]tolerance.Resolution{ .{}, .{ .segments = 8 }, .{ .segments = 64 } }) |resolution| {
        var mesh = try meshOf(&sheet, resolution);
        defer mesh.deinit(talloc.allocator());
        for (mesh.faces) |range| try testing.expectEqual(tessellate.Status.ok, range.status);
        try testing.expectApproxEqAbs(exact, area(mesh), segment * (1 + 1e-6));
    }
}

test "tessellate: solids touching at a corner, along an edge or apex to apex are each closed by the mesh's indices" {
    // research/manifold-parity.md: two cubes sharing an edge exported a 3MF object with an
    // edge on four triangles (3MF judges by indices; lib3mf's IsManifoldAndOriented said
    // no); a vertex where solids touch is now a mesh vertex for each, at one place
    const pipeline = @import("../boolean/pipeline.zig");
    const helpers = @import("../boolean/pipeline_test.zig");
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var a = try helpers.box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer a.deinit();
    var corner = try helpers.box(.{ 1, 1, 1 }, .{ 2, 2, 2 });
    defer corner.deinit();
    var edge = try helpers.box(.{ 1, 1, 0 }, .{ 2, 2, 1 });
    defer edge.deinit();
    const hull = @import("../construct/hull.zig");
    var down = try hull.hull(talloc.allocator(), tol, &.{ .{ 0, 0, 0 }, .{ 1, -1, -2 }, .{ -1, -1, -2 }, .{ 0, 1.5, -2 } }, &diag);
    defer down.deinit();
    var up = try hull.hull(talloc.allocator(), tol, &.{ .{ 0, 0, 0 }, .{ 1, -1, 2 }, .{ -1, -1, 2 }, .{ 0, 1.5, 2 } }, &diag);
    defer up.deinit();
    const pairs = [_][2]*const Body{ .{ &a, &corner }, .{ &a, &edge }, .{ &down, &up } };
    for (pairs, [_]usize{ 16, 16, 8 }) |pair, vertices| {
        var u = try pipeline.boolean(talloc.allocator(), pair[0], pair[1], .@"union", .{}, &diag, null);
        defer u.deinit();
        try testing.expectEqual(@as(usize, 2), u.counts().shells);
        var mesh = try meshOf(&u, .{});
        defer mesh.deinit(talloc.allocator());
        const verdict = try validate.grade(talloc.allocator(), mesh.triangles, mesh.positions.len);
        try testing.expect(verdict.isManifoldClosed());
        // Each solid its own vertices where they touch
        try testing.expectEqual(vertices, mesh.positions.len);
        const want = (try mass.mass(pair[0], .{}, &diag)).volume + (try mass.mass(pair[1], .{}, &diag)).volume;
        try testing.expectApproxEqAbs(want, signedVolume(mesh), 1e-12);
    }
}

/// Gives every solid of `body` the first one's edge where theirs is the same circle between the same
/// vertices, as a boolean of solids touching along one leaves it; how many edges were given up.
fn shareCircles(body: *Body) usize {
    var given_up: usize = 0;
    for (body.edges.items, 0..) |*e, i| {
        if (e.flags.tombstone or e.curve.kind != .circle) continue;
        const first = for (body.edges.items[0..i], 0..) |f, k| {
            if (f.flags.tombstone or f.curve.kind != .circle or f.start != e.start or f.end != e.end) continue;
            const middle = body.geometry.curve(e.curve).eval((e.t0 + e.t1) / 2);
            if (vec.distance(middle, body.geometry.curve(f.curve).eval((f.t0 + f.t1) / 2)) <= tol.zone) break k;
        } else continue;
        for (body.coedges.items) |*c| {
            if (@backingInt(c.edge) == i) c.edge = .of(first);
        }
        e.flags.tombstone = true;
        given_up += 1;
    }
    return given_up;
}

test "tessellate: solids touching along a circle, each with an edge of its own there or all with one, are each closed by the mesh's indices (find qr)" {
    talloc.begin();
    defer talloc.end();
    // An edge's inner points were one mesh vertex for all the solids that hold it, its vertices
    // one for each: every chord but the first and the last was of four triangles, or of six
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const left = [_]Vec2{ .{ 10, 0 }, .{ 14, 0 }, .{ 12, 3 } };
    const right = [_]Vec2{ .{ 12, 3 }, .{ 14, 6 }, .{ 10, 6 } };
    const third = [_]Vec2{ .{ 12, 3 }, .{ 16, 2 }, .{ 16, 4 } };
    const regions = [_][]const Vec2{ &left, &right, &third };
    for ([_]usize{ 2, 3 }) |count| for ([_]f64{ 2 * std.math.pi, 2 }) |angle| {
        var sheet = try boolean.evenOdd(talloc.allocator(), tol, regions[0..count], &diag);
        defer sheet.deinit();
        var body = try sweep.revolve(talloc.allocator(), &sheet, .{ 0, 0, 0 }, .{ 0, 1, 0 }, angle, .{}, &diag);
        defer body.deinit();
        try testing.expectEqual(count, body.counts().shells);
        for ([_]bool{ false, true }) |together| {
            if (together) try testing.expect(shareCircles(&body) >= count - 1);
            for (MESH_RESOLUTIONS) |resolution| {
                errdefer std.debug.print("{d} regions turned {d}, one edge {}, {any}\n", .{ count, angle, together, resolution });
                var mesh = try meshOf(&body, resolution);
                defer mesh.deinit(talloc.allocator());
                const verdict = try validate.grade(talloc.allocator(), mesh.triangles, mesh.positions.len);
                try testing.expect(verdict.isManifoldClosed());
            }
        }
    };
}

/// Point `p` turned `quarter` quarter turns about the origin, then mirrored in the y axis
/// when `mirrored`: exact for grid points.
fn wedgeMove(p: Vec2, quarter: usize, mirrored: bool) Vec2 {
    var q = p;
    for (0..quarter) |_| {
        const turned: Vec2 = .{ -q[1], q[0] };
        q = turned;
    }
    return if (mirrored) .{ -q[0], q[1] } else q;
}

/// The sheet of `rings`, each point leaving by the arc of its bulge and sense or by a line,
/// turned `quarter` quarter turns and mirrored when `mirrored` (`wedgeMove`).
fn wedgeSheet(rings: []const []const WedgePoint, quarter: usize, mirrored: bool, diag: *Diagnostics) !Body {
    var storage: [MAX_WEDGE_RINGS][MAX_WEDGE_POINTS]primitives.OutlineEdge = undefined;
    var outlines: [MAX_WEDGE_RINGS][]const primitives.OutlineEdge = undefined;
    for (rings, 0..) |ring, r| {
        for (ring, 0..) |point, k| {
            const a = point.p;
            const b = ring[(k + 1) % ring.len].p;
            storage[r][k] = .{ .a = wedgeMove(a, quarter, mirrored), .b = wedgeMove(b, quarter, mirrored) };
            if (point.bulge) |bulge| {
                const half = vec.scale2(vec.sub2(b, a), 0.5);
                const c = vec.add2(vec.add2(a, half), vec.scale2(vec.perp2(half), bulge));
                storage[r][k].arc = .{ .c = wedgeMove(c, quarter, mirrored), .r = vec.distance2(a, c), .ccw = point.ccw != mirrored };
            }
        }
        outlines[r] = storage[r][0..ring.len];
    }
    return primitives.outlines(talloc.allocator(), tol, outlines[0..rings.len], diag);
}

/// The sheet and its extrusion by 1 each meshed with every face triangulated at
/// `MESH_RESOLUTIONS`, every triangle of some area, the extrusion's mesh closed with no
/// singular vertex (each solid of regions touching at a corner its own vertices there).
fn expectSheetAndSolidMeshed(sheet: *const Body) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (MESH_RESOLUTIONS) |resolution| {
        errdefer std.debug.print("resolution {any}\n", .{resolution});
        var flat = try meshOf(sheet, resolution);
        defer flat.deinit(talloc.allocator());
        for (flat.faces) |range| try testing.expectEqual(tessellate.Status.ok, range.status);
        try expectNoDegenerate(flat);
        var solid = try sweep.extrude(talloc.allocator(), sheet, .{ 0, 0, 1 }, .{}, &diag);
        defer solid.deinit();
        var mesh = try meshOf(&solid, resolution);
        defer mesh.deinit(talloc.allocator());
        for (mesh.faces) |range| try testing.expectEqual(tessellate.Status.ok, range.status);
        try expectNoDegenerate(mesh);
        const verdict = try validate.grade(talloc.allocator(), mesh.triangles, mesh.positions.len);
        errdefer std.debug.print("mesh {s}, {d} singular\n", .{ verdict.grade.condition.word(), verdict.grade.singular_vertices });
        try testing.expect(verdict.isManifoldClosed());
    }
}

test "tessellate: two arcs leaving a vertex 7° apart, curving the same way, are chorded so that their polylines do not cross, the extrusion's mesh closed, in every quarter turn, mirrored or not (fuzz find bw)" {
    talloc.begin();
    defer talloc.end();
    // The 2D chain fuzzer's find (2026-11-21, bw): the flatter arc's one chord from (2, 0)
    // passed over the other arc's grid point 0.2 from the vertex, 1.5e-3 above it, and the
    // face's chorded outline crossed itself there; the triangulator took it, the region
    // between the chords wound twice and covered twice, and the extrusion's top cap was
    // left a side used once, its triangles overlapping
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("quarter turns {d}, mirrored {}\n", .{ quarter, mirrored });
        var sheet = try wedgeSheet(&WEDGE_RINGS, quarter, mirrored, &diag);
        defer sheet.deinit();
        try expectSheetAndSolidMeshed(&sheet);
    };
}

test "tessellate: the lune of two circles through a vertex, their tangents there past the angular tolerance apart, as a sheet or a hole, is meshed and its extrusion closed in every quarter turn, mirrored or not" {
    talloc.begin();
    defer talloc.end();
    // The configuration of the find above: two arcs leaving one vertex into a narrow wedge,
    // both curving to one side, where a chord of the flatter can pass over the other's
    // polyline; within the angular tolerance the two are a cusp, matched (`edges.zig`)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (LUNE_ANGLES) |degrees| for ([_]bool{ false, true }) |as_hole| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("{d}°, as a hole {}, quarter turns {d}, mirrored {}\n", .{ degrees, as_hole, quarter, mirrored });
        const angle = degrees * PI / 180;
        const a_centre: Vec2 = .{ 0, LUNE_RADII[0] };
        const b_centre = vec.scale2(.{ -@sin(angle), @cos(angle) }, LUNE_RADII[1]);
        // The circles' second meeting: the vertex reflected in the line of the centres
        const along = vec.sub2(b_centre, a_centre);
        const t = -vec.dot2(a_centre, along) / vec.dot2(along, along);
        const far = vec.scale2(vec.add2(a_centre, vec.scale2(along, t)), 2);
        const v = wedgeMove(.{ 0, 0 }, quarter, mirrored);
        const p = wedgeMove(far, quarter, mirrored);
        // The lune inside the first circle, outside the second: up the first from the
        // vertex counter-clockwise, back down the second clockwise
        var lune = [_]primitives.OutlineEdge{
            .{ .a = v, .b = p, .arc = .{ .c = wedgeMove(a_centre, quarter, mirrored), .r = LUNE_RADII[0], .ccw = !mirrored } },
            .{ .a = p, .b = v, .arc = .{ .c = wedgeMove(b_centre, quarter, mirrored), .r = LUNE_RADII[1], .ccw = mirrored } },
        };
        const lo = LUNE_SQUARE[0];
        const hi = LUNE_SQUARE[1];
        const square = [_]primitives.OutlineEdge{
            .{ .a = lo, .b = .{ hi[0], lo[1] } },
            .{ .a = .{ hi[0], lo[1] }, .b = hi },
            .{ .a = hi, .b = .{ lo[0], hi[1] } },
            .{ .a = .{ lo[0], hi[1] }, .b = lo },
        };
        const with_square = [_][]const primitives.OutlineEdge{ &square, &lune };
        const alone = [_][]const primitives.OutlineEdge{&lune};
        var sheet = try primitives.outlines(talloc.allocator(), tol, if (as_hole) &with_square else &alone, &diag);
        defer sheet.deinit();
        try expectSheetAndSolidMeshed(&sheet);
    };
}

test "tessellate: two arcs from one vertex to points of one line, their chords fallen onto it, are refined until the region between them has area, its extrusion closed, in every quarter turn, mirrored or not (fuzz find cf)" {
    talloc.begin();
    defer talloc.end();
    // The 2D chain fuzzer's find (2026-11-22, cf): each arc one chord along the line, the
    // region's polygon three points of one line, its one triangle of no area; neither
    // neighbour of the fold one mesh vertex, so the spike went unpruned and its arcs
    // unrefined
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("quarter turns {d}, mirrored {}\n", .{ quarter, mirrored });
        var sheet = try wedgeSheet(&FOLD_RINGS, quarter, mirrored, &diag);
        defer sheet.deinit();
        try expectSheetAndSolidMeshed(&sheet);
    };
}

test "tessellate: the region between two arcs leaving one vertex to points of one line, and the line, as a sheet or a hole, is meshed with area and its extrusion closed in every quarter turn, mirrored or not" {
    talloc.begin();
    defer talloc.end();
    // The configuration of the find above: both centres over the line, the outer arc to the
    // farther point; where each arc is one chord, the region's chords are the line's
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (FOLD_DIRECTIONS) |direction| for (FOLD_HEIGHTS) |height| for (FOLD_REACHES) |reach| for ([_]bool{ false, true }) |as_hole| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("direction {any}, height {d}, reach {any}, as a hole {}, quarter turns {d}, mirrored {}\n", .{ direction, height, reach, as_hole, quarter, mirrored });
        const d = vec.normalized2(direction).?;
        const n = vec.perp2(d);
        const v = wedgeMove(.{ 0, 0 }, quarter, mirrored);
        const outer_end = wedgeMove(vec.scale2(d, 2 * reach[0]), quarter, mirrored);
        const inner_end = wedgeMove(vec.scale2(d, 2 * reach[1]), quarter, mirrored);
        const outer_centre = vec.add2(vec.scale2(d, reach[0]), vec.scale2(n, height));
        const inner_centre = vec.add2(vec.scale2(d, reach[1]), vec.scale2(n, height));
        // Out along the outer arc, back along the line to the inner arc's end, home along
        // the inner arc: the region on the left, below the line
        var region = [_]primitives.OutlineEdge{
            .{ .a = v, .b = outer_end, .arc = .{ .c = wedgeMove(outer_centre, quarter, mirrored), .r = vec.length2(outer_centre), .ccw = !mirrored } },
            .{ .a = outer_end, .b = inner_end },
            .{ .a = inner_end, .b = v, .arc = .{ .c = wedgeMove(inner_centre, quarter, mirrored), .r = vec.length2(inner_centre), .ccw = mirrored } },
        };
        const lo = LUNE_SQUARE[0];
        const hi = LUNE_SQUARE[1];
        const square = [_]primitives.OutlineEdge{
            .{ .a = lo, .b = .{ hi[0], lo[1] } },
            .{ .a = .{ hi[0], lo[1] }, .b = hi },
            .{ .a = hi, .b = .{ lo[0], hi[1] } },
            .{ .a = .{ lo[0], hi[1] }, .b = lo },
        };
        const with_square = [_][]const primitives.OutlineEdge{ &square, &region };
        const alone = [_][]const primitives.OutlineEdge{&region};
        var sheet = try primitives.outlines(talloc.allocator(), tol, if (as_hole) &with_square else &alone, &diag);
        defer sheet.deinit();
        try expectSheetAndSolidMeshed(&sheet);
    };
}

/// The cusp sliver (`CUSP_*`): the tighter circle of radius `share · CUSP_FLAT_R`, its arc
/// from the origin to tangent coordinate `reach`, turned and mirrored (`wedgeMove`), alone
/// or as a hole in `CUSP_SQUARE`.
fn cuspSheet(share: f64, reach: f64, quarter: usize, mirrored: bool, as_hole: bool, diag: *Diagnostics) !Body {
    const flat_r = CUSP_FLAT_R;
    const tight_r = share * CUSP_FLAT_R;
    const v = wedgeMove(.{ 0, 0 }, quarter, mirrored);
    const tight_far = wedgeMove(.{ reach, tight_r - @sqrt(tight_r * tight_r - reach * reach) }, quarter, mirrored);
    const flat_far = wedgeMove(.{ CUSP_FLAT_REACH, flat_r - @sqrt(flat_r * flat_r - CUSP_FLAT_REACH * CUSP_FLAT_REACH) }, quarter, mirrored);
    // Along the flatter arc counter-clockwise, back along the line, down the tighter arc
    const sliver = [_]primitives.OutlineEdge{
        .{ .a = v, .b = flat_far, .arc = .{ .c = wedgeMove(.{ 0, flat_r }, quarter, mirrored), .r = flat_r, .ccw = !mirrored } },
        .{ .a = flat_far, .b = tight_far },
        .{ .a = tight_far, .b = v, .arc = .{ .c = wedgeMove(.{ 0, tight_r }, quarter, mirrored), .r = tight_r, .ccw = mirrored } },
    };
    const lo = CUSP_SQUARE[0];
    const hi = CUSP_SQUARE[1];
    const square = [_]primitives.OutlineEdge{
        .{ .a = lo, .b = .{ hi[0], lo[1] } },
        .{ .a = .{ hi[0], lo[1] }, .b = hi },
        .{ .a = hi, .b = .{ lo[0], hi[1] } },
        .{ .a = .{ lo[0], hi[1] }, .b = lo },
    };
    const with_square = [_][]const primitives.OutlineEdge{ &square, &sliver };
    const alone = [_][]const primitives.OutlineEdge{&sliver};
    return primitives.outlines(talloc.allocator(), tol, if (as_hole) &with_square else &alone, diag);
}

test "tessellate: a short tighter arc tangent to a long flatter one at a cusp has its far vertex matched too, the sliver meshed and its extrusion closed in every quarter turn, mirrored or not, as a sheet or a hole" {
    talloc.begin();
    defer talloc.end();
    // The mesher audit (2026-11-22, finding 3): a tighter arc of radius 100 sweeping 7e-4
    // rad, its far vertex 2.2e-5 above a flatter arc of radius 1000 tangent to it at the
    // origin. The cusp matcher gave the flatter arc the tighter one's interior points'
    // tangent coordinates and had none to give: the flatter arc's first chord left the
    // vertex steeper than the tighter arc's only chord, the outline inverted, and no
    // doubling brought it under (the face failed at the default resolution and at 8
    // segments a circle)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]bool{ false, true }) |as_hole| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("as a hole {}, quarter turns {d}, mirrored {}\n", .{ as_hole, quarter, mirrored });
        var sheet = try cuspSheet(CUSP_FIND_SHARE, CUSP_FIND_REACH, quarter, mirrored, as_hole, &diag);
        defer sheet.deinit();
        try expectSheetAndSolidMeshed(&sheet);
    };
}

test "tessellate: tighter arcs of a half, a tenth and a hundredth of a flatter one's radius, tangent to it at a cusp and ending at three tangent coordinates, are meshed and their extrusions closed in every quarter turn, mirrored or not" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (CUSP_TIGHT_SHARES) |share| for (CUSP_TIGHT_REACHES) |reach| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("radius share {d}, reach {d}, quarter turns {d}, mirrored {}\n", .{ share, reach, quarter, mirrored });
        var sheet = try cuspSheet(share, reach, quarter, mirrored, false, &diag);
        defer sheet.deinit();
        try expectSheetAndSolidMeshed(&sheet);
    };
}

/// The affine of `quarter` quarter turns about z, then a mirror in the y axis when
/// `mirrored`, with exact entries.
fn quarterAffine(quarter: usize, mirrored: bool) mat.Affine {
    const cs = [4][2]f64{ .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 } };
    const c = cs[quarter][0];
    const s = cs[quarter][1];
    const m: f64 = if (mirrored) -1 else 1;
    return mat.Affine.fromRows(.{ m * c, -m * s, 0, 0, s, c, 0, 0, 0, 0, 1, 0 });
}

test "tessellate: a half ellipse's plate with a square hole near its rim, its chords across the hole, has the ellipse refined until the face meshes, its extrusion closed, in every quarter turn, mirrored or not" {
    talloc.begin();
    defer talloc.end();
    // The mesher audit (2026-11-22, finding 4): an ellipse's certified chord bows up to
    // `Resolution.chordBow` off it and passed through a hole 0.005 inside the rim; the
    // tessellator refined only circles, so a face whose curved edges are free-form failed
    // at once (fan-filled), at the default resolution
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (ELLIPSE_INSETS) |inset| for (ELLIPSE_HOLE_SIDES) |side| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("inset {d}, side {d}, quarter turns {d}, mirrored {}\n", .{ inset, side, quarter, mirrored });
        var drawn = try test_bodies.ellipseSheetWithHole(talloc.allocator(), tol, inset, side, &diag);
        defer drawn.deinit();
        const affine = quarterAffine(quarter, mirrored);
        var sheet = try transform.transform(talloc.allocator(), &drawn, &affine, .{}, &diag);
        defer sheet.deinit();
        try expectSheetAndSolidMeshed(&sheet);
    };
}

test "tessellate: a crescent whose outer arc's chord passes through the inner arc's top is refined, its sheet and extrusion meshed with every triangle of some area, in every quarter turn, mirrored or not (fuzz find cw)" {
    // The 2D chain fuzzer's find (2026-11-22, cw): an offset sheet less another, extruded;
    // the cap's chorded outline touched itself at the inner arc's top, 2.5e-17 to the
    // region's side of the outer arc's chord, and the triangulator, simple to the exact
    // turns, made a triangle across the touch of no area in 3D. A touch within rounding
    // is refused as not simple (`triangulate.expectNoCrossing`), and the arcs refined
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("quarter turns {d}, mirrored {}\n", .{ quarter, mirrored });
        var ring: [CRESCENT_VERTICES.len]primitives.OutlineEdge = undefined;
        for (CRESCENT_VERTICES, 0..) |a, k| {
            const b = CRESCENT_VERTICES[(k + 1) % CRESCENT_VERTICES.len];
            ring[k] = .{ .a = wedgeMove(a, quarter, mirrored), .b = wedgeMove(b, quarter, mirrored) };
            if (k > 0) {
                const arc = CRESCENT_ARCS[k - 1];
                ring[k].arc = .{ .c = wedgeMove(arc.c, quarter, mirrored), .r = arc.r, .ccw = arc.ccw != mirrored };
            }
        }
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&ring}, &diag);
        defer sheet.deinit();
        try expectSheetAndSolidMeshed(&sheet);
    };
}

/// The ring of the find gw along the x axis at `places` (`q`, `a`, `p`, `e`) with the
/// tangent arcs' bulge `bulge` (`CHAIN_PLACES`), into `out`, run backwards when `reversed`
/// (each arc then leaves the point it arrived at, its bulge and sense turned over).
fn chainRing(places: [4]f64, bulge: f64, reversed: bool, out: *[6]WedgePoint) []const WedgePoint {
    const q: Vec2 = .{ places[0], 0 };
    const a: Vec2 = .{ places[1], 0 };
    const p: Vec2 = .{ places[2], 0 };
    const e: Vec2 = .{ places[3], 0 };
    const ring = [6]WedgePoint{
        .{ .p = q },
        .{ .p = a, .bulge = -bulge },
        .{ .p = p, .bulge = 1, .ccw = true },
        .{ .p = e, .bulge = bulge, .ccw = true },
        .{ .p = q },
        .{ .p = p, .bulge = bulge, .ccw = true },
    };
    if (!reversed) {
        out.* = ring;
        return out;
    }
    for (0..6) |k| {
        // Point k of the reversed ring is point 5 − k, leaving by the arc that arrived at it
        const arrived = ring[(6 + 5 - k - 1) % 6];
        out[k] = .{ .p = ring[5 - k].p, .bulge = if (arrived.bulge) |b| -b else null, .ccw = !arrived.ccw };
    }
    return out;
}

test "tessellate: an arc the flatter at one cusp and the tighter at its other end is matched at both, the extrusion's mesh closed, in every quarter turn, mirrored or not (fuzz find gw)" {
    talloc.begin();
    defer talloc.end();
    // The 2D chain fuzzer's find (2026-12-03, gw), extruded 5: the arc about (3.5, 1.25)
    // took the tighter arc's points at (5, 2), appended after its own, and at (2, 2) the
    // cusp matcher read them from there as its first, found them going the wrong way and
    // matched nothing. Both circles there get one grid and (2, 2) lies at one angle on
    // each, so their first chords lay on one line at every doubling: a spike pruned from
    // the caps (the limit warned) and their sides left open
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("quarter turns {d}, mirrored {}\n", .{ quarter, mirrored });
        var sheet = try wedgeSheet(&CHAIN_RINGS, quarter, mirrored, &diag);
        defer sheet.deinit();
        try expectSheetAndSolidMeshed(&sheet);
    };
}

test "tessellate: three arcs of one bulge on chords along one line, tangent in a chain at two cusps, in either ring order, are meshed and their extrusions closed in every quarter turn, mirrored or not" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (CHAIN_PLACES) |places| for (CHAIN_BULGES) |bulge| for ([_]bool{ false, true }) |reversed| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("places {any}, bulge {d}, reversed {}, quarter turns {d}, mirrored {}\n", .{ places, bulge, reversed, quarter, mirrored });
        var storage: [6]WedgePoint = undefined;
        const ring = chainRing(places, bulge, reversed, &storage);
        var sheet = try wedgeSheet(&.{ring}, quarter, mirrored, &diag);
        defer sheet.deinit();
        try testing.expectEqual(@as(usize, 2), sheet.counts().faces);
        try expectSheetAndSolidMeshed(&sheet);
    };
}

test "tessellate: three tangent arcs on chords along one line, their points in other orders, an arc read as the tighter at one cusp before its other cusp adds points to it, are meshed and their extrusions closed in every quarter turn, mirrored or not" {
    talloc.begin();
    defer talloc.end();
    // The other order of find gw's: the cusp matcher reads a tighter arc in parameter order
    // whichever cusp comes first, the points it takes as the flatter at its other end in
    // its list already or not
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (CHAIN_ORDERS) |places| for (CHAIN_BULGES) |bulge| for ([_]bool{ false, true }) |reversed| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("places {any}, bulge {d}, reversed {}, quarter turns {d}, mirrored {}\n", .{ places, bulge, reversed, quarter, mirrored });
        var storage: [6]WedgePoint = undefined;
        const ring = chainRing(places, bulge, reversed, &storage);
        var sheet = try wedgeSheet(&.{ring}, quarter, mirrored, &diag);
        defer sheet.deinit();
        try testing.expect(sheet.counts().faces >= 2);
        try expectSheetAndSolidMeshed(&sheet);
    };
}

/// The moment about the y axis, `∮ x²/2 dy`, of the arc of radius `r` about `c` from angle
/// `from` to `to`.
fn arcMoment(c: Vec2, r: f64, from: f64, to: f64) f64 {
    const sines = @sin(to) - @sin(from);
    const cos2 = (to - from) / 2 + (@sin(2 * to) - @sin(2 * from)) / 4;
    const cos3 = sines - (std.math.pow(f64, @sin(to), 3) - std.math.pow(f64, @sin(from), 3)) / 3;
    return r / 2 * (c[0] * c[0] * sines + 2 * c[0] * r * cos2 + r * r * cos3);
}

test "tessellate: a crescent about an axis, its outer arc centred on it, is revolved and meshed closed, every edge's points in order inside its range, wherever its arcs' seams are (the review of find nd: a range starting before 0, a cusp's point a turn past it, refined without end)" {
    // The outer arc's copy at half a turn lies on the profile's own circle the other way
    // round, over a range that may start before the circle's seam. The points it takes from
    // the inner arc at their cusp are at its circle's angles in [0, 2π), and were not taken
    // back into the range: sorted past its end, the polyline ran back over itself
    talloc.begin();
    defer talloc.end();
    var before_seam: usize = 0;
    for (CRESCENT_CUSPS) |cusp| for ([_]bool{ false, true }) |low| for (0..CRESCENT_TURNS) |turn| for ([_]f64{ 2 * PI, -PI }) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("cusp {d}, low {}, turn {d}, angle {d}: {f}\n", .{ cusp, low, turn, angle, diag });
        const from = if (low) -cusp else cusp;
        const to = if (low) from - CRESCENT_SPAN else from + CRESCENT_SPAN;
        const c: Vec2 = .{ (1 - CRESCENT_R) * @cos(from), (1 - CRESCENT_R) * @sin(from) };
        const psi = 2 * PI * @as(f64, @floatFromInt(turn)) / CRESCENT_TURNS;
        const at = struct {
            fn at(centre: Vec2, r: f64, t: f64, turned: f64) Vec2 {
                const p: Vec2 = .{ centre[0] + r * @cos(t), centre[1] + r * @sin(t) };
                return .{ @cos(turned) * p[0] - @sin(turned) * p[1], @sin(turned) * p[0] + @cos(turned) * p[1] };
            }
        }.at;
        const tip = at(.{ 0, 0 }, 1, from, psi);
        const a = at(.{ 0, 0 }, 1, to, psi);
        const b = at(c, CRESCENT_R, to, psi);
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&.{
            .{ .a = tip, .b = a, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = !low } },
            .{ .a = a, .b = b },
            .{ .a = b, .b = tip, .arc = .{ .c = at(c, 0, 0, psi), .r = CRESCENT_R, .ccw = low } },
        }}, &diag);
        defer sheet.deinit();
        var profile = try transform.transform(talloc.allocator(), &sheet, &mat.Affine.rotate(vec.Z3, -psi), .{}, &diag);
        defer profile.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer solid.deinit();
        for (solid.edges.items) |e| before_seam += @intFromBool(!e.flags.tombstone and e.curve.kind == .circle and e.t0 < -0.1);
        const resolution: tolerance.Resolution = .{ .segments = 48 };
        var points = try edges.discretize(talloc.allocator(), &solid, resolution, &diag);
        defer points.deinit(talloc.allocator());
        try expectPointsInOrder(&solid, points);
        // Pappus: the crescent's moment about the axis, its line's between the two arcs'
        const p = at(.{ 0, 0 }, 1, to, 0);
        const q = at(c, CRESCENT_R, to, 0);
        const line = (q[1] - p[1]) * (p[0] * p[0] + p[0] * q[0] + q[0] * q[0]) / 6;
        const want = @abs(angle * (arcMoment(.{ 0, 0 }, 1, from, to) + line + arcMoment(c, CRESCENT_R, to, from)));
        try testing.expectApproxEqRel(want, (try mass.mass(&solid, .{}, &diag)).volume, 1e-6);
        var mesh = try tessellate.tessellate(talloc.allocator(), &solid, resolution, .{}, &diag);
        defer mesh.deinit(talloc.allocator());
        try testing.expectEqual(@as(usize, 0), countStatus(mesh, .failed));
        try expectEdgePairs(mesh);
        try testing.expectApproxEqRel(want, signedVolume(mesh), 0.03);
    };
    // The family has the ranges it is about
    try testing.expect(before_seam > 0);
}

test "tessellate: a crescent whose cusp is on the axis is meshed, no point of an edge outside its range or out of order (the second review of find nd: a point a hundredth of the zone from the cusp was before its arc's start, lifted a whole turn on, and the mesh refused)" {
    // The flatter arc is sampled from the vertex on, and its own end lies as much as the zone
    // before or past the vertex: the points between are the vertex's, none of the edge's
    talloc.begin();
    defer talloc.end();
    const turned = struct {
        fn turned(p: Vec2, t: f64) Vec2 {
            return .{ @cos(t) * p[0] - @sin(t) * p[1], @sin(t) * p[0] + @cos(t) * p[1] };
        }
    }.turned;
    var made: usize = 0;
    for (POLE_SPANS) |span| for ([_]f64{ 1, -1 }) |low| for (POLE_OFFS) |offs| for (POLE_BESIDE) |beside| for (POLE_ANGLES) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("span {d}, low {d}, centres off {any}, beside {d}, angle {d}: {f}\n", .{ span, low, offs, beside, angle, diag });
        const cusp = low * PI / 2.0;
        const end = cusp - low * span;
        const psi = beside * tol.zone / POLE_TIGHT_R - cusp;
        const c: Vec2 = .{ offs[0] * tol.zone, 0 };
        const d: Vec2 = .{ offs[1] * tol.zone, low * (POLE_R - POLE_TIGHT_R) };
        const tip = turned(.{ 0, low * POLE_R }, psi);
        const a = turned(.{ c[0] + POLE_R * @cos(end), c[1] + POLE_R * @sin(end) }, psi);
        const b = turned(.{ d[0] + POLE_TIGHT_R * @cos(end), d[1] + POLE_TIGHT_R * @sin(end) }, psi);
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&.{
            .{ .a = tip, .b = a, .arc = .{ .c = turned(c, psi), .r = POLE_R, .ccw = low < 0 } },
            .{ .a = a, .b = b },
            .{ .a = b, .b = tip, .arc = .{ .c = turned(d, psi), .r = POLE_TIGHT_R, .ccw = low > 0 } },
        }}, &diag);
        defer sheet.deinit();
        var profile = try transform.transform(talloc.allocator(), &sheet, &mat.Affine.rotate(vec.Z3, -psi), .{}, &diag);
        defer profile.deinit();
        // A half turn whose split of the sphere comes within the shortest edge of the cusp is
        // refused still (finds mg, ni: a seam decides there)
        var solid = sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, angle, .{}, &diag) catch |e| {
            if (diag.first()) |first| if (first.code == .edge_too_short) continue;
            return e;
        };
        defer solid.deinit();
        made += 1;
        const resolution: tolerance.Resolution = .{ .segments = POLE_SEGMENTS };
        var points = try edges.discretize(talloc.allocator(), &solid, resolution, &diag);
        defer points.deinit(talloc.allocator());
        try expectPointsInOrder(&solid, points);
        // The whole mesh for a few, the rest are the polylines' to say
        if (angle != PI or offs[0] != POLE_OFFS[0][0] or @abs(beside) != 1.2) continue;
        var mesh = try tessellate.tessellate(talloc.allocator(), &solid, resolution, .{}, &diag);
        defer mesh.deinit(talloc.allocator());
        try testing.expectEqual(@as(usize, 0), countStatus(mesh, .failed));
    };
    // All of the turns past a half are made
    try testing.expect(made > POLE_SPANS.len * 2 * POLE_OFFS.len * POLE_BESIDE.len);
}

test "tessellate: a crescent whose arcs end at a cusp near a seam, another circle within the zone of a copy's, ends each at the cusp's vertex and is meshed in order" {
    // The flatter arc's end lay past the cusp by the zone twice: cut to its circle's seam
    // (find sa), and on another record of its circle, the copies looked up among each other's
    // (find og). A point the tighter arc had between them was the vertex's; taken as the
    // edge's, it was a whole turn on, and the mesh was refused. Every arc ends at its vertices
    talloc.begin();
    defer talloc.end();
    const Edge = primitives.OutlineEdge;
    const z = tol.zone;
    const rho = PAST_TIGHT_R * z;
    const psi = PAST_BESIDE * z / PAST_R - PI / 2.0;
    const at = struct {
        fn at(c: Vec2, r: f64, t: f64, turn: f64) Vec2 {
            const p: Vec2 = .{ c[0] + r * @cos(t), c[1] + r * @sin(t) };
            return .{ @cos(turn) * p[0] - @sin(turn) * p[1], @sin(turn) * p[0] + @cos(turn) * p[1] };
        }
    }.at;
    const flat: Vec2 = .{ PAST_CENTRES * z, 0 };
    const tight: Vec2 = .{ PAST_CENTRES * z, PAST_R - rho };
    const twin: Vec2 = .{ PAST_TWIN * z, PAST_R - rho };
    const end = PI / 2.0 - PAST_SPAN;
    const tip = at(.{ 0, PAST_R }, 0, 0, psi);
    const a = at(flat, PAST_R, end, psi);
    const b = at(tight, rho, end, psi);
    const c = at(twin, rho, -PAST_SPAN, psi);
    const d = at(twin, rho, 0, psi);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{
        &[_]Edge{ .{ .a = c, .b = d, .arc = .{ .c = at(twin, 0, 0, psi), .r = rho, .ccw = true } }, .{ .a = d, .b = c } },
        &[_]Edge{
            .{ .a = tip, .b = a, .arc = .{ .c = at(flat, 0, 0, psi), .r = PAST_R, .ccw = false } },
            .{ .a = a, .b = b },
            .{ .a = b, .b = tip, .arc = .{ .c = at(tight, 0, 0, psi), .r = rho, .ccw = true } },
        },
    }, &diag);
    defer sheet.deinit();
    var profile = try transform.transform(talloc.allocator(), &sheet, &mat.Affine.rotate(vec.Z3, -psi), .{}, &diag);
    defer profile.deinit();
    var solid = try sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, PI, .{}, &diag);
    defer solid.deinit();
    // How far past its vertex an arc's end lies, and short of it, in zones
    var past: f64 = 0;
    var short: f64 = 0;
    for (solid.edges.items) |e| {
        if (e.flags.tombstone or e.flags.degenerate or e.curve.kind != .circle) continue;
        const circle = solid.geometry.curve(e.curve).circle;
        for ([_]f64{ e.t0, e.t1 }, [_]@TypeOf(e.start){ e.start, e.end }, [_]f64{ 1, -1 }) |t, v, way| {
            const into = way * vec.dot(vec.sub(circle.eval(t), solid.point(v)), vec.normalized(circle.sample(t).d1).?) / z;
            past = @max(past, into);
            short = @max(short, -into);
        }
    }
    try testing.expect(past < PAST_MOST and short < PAST_MOST);
    const resolution: tolerance.Resolution = .{ .segments = @intFromFloat(2 * PI * PAST_TIGHT_R / PAST_STEP) };
    var points = try edges.discretize(talloc.allocator(), &solid, resolution, &diag);
    defer points.deinit(talloc.allocator());
    try expectPointsInOrder(&solid, points);
}

test "tessellate: a square with hundreds of holes, twelve-sided or round, is meshed at the first try on its edges' own points, with no warning (find oc)" {
    // Refused as not simple by the rounding of its triangles' areas summed, the twelve-sided
    // holes' face was failed, and a plate of it could not be exported; the round holes' was
    // refined for nothing, each circle's points doubled and doubled again
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const edges_of = try allocator.alloc([HOLE_SIDES]primitives.OutlineEdge, HOLES_SIDE * HOLES_SIDE);
    defer allocator.free(edges_of);
    const outlines = try allocator.alloc([]const primitives.OutlineEdge, HOLES_SIDE * HOLES_SIDE + 1);
    defer allocator.free(outlines);
    const w: f64 = HOLES_SIDE;
    const corners = [_]Vec2{ .{ -1, -1 }, .{ w, -1 }, .{ w, w }, .{ -1, w } };
    var square: [corners.len]primitives.OutlineEdge = undefined;
    for (&square, corners, 0..) |*e, p, k| e.* = .{ .a = p, .b = corners[(k + 1) % corners.len] };
    outlines[0] = &square;
    for ([_]bool{ false, true }) |round| {
        errdefer std.debug.print("round {}\n", .{round});
        // A round hole is two half circles, cut into as many chords as the other has sides
        const pieces: usize = if (round) 2 else HOLE_SIDES;
        for (edges_of, 0..) |*ring, h| {
            const c: Vec2 = .{ @floatFromInt(h / HOLES_SIDE), @floatFromInt(h % HOLES_SIDE) };
            var points: [HOLE_SIDES]Vec2 = undefined;
            for (points[0..pieces], 0..) |*p, k| {
                const t = 2 * PI * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(pieces));
                p.* = .{ c[0] + HOLE_RADIUS * @cos(t), c[1] + HOLE_RADIUS * @sin(t) };
            }
            for (ring[0..pieces], 0..) |*e, k| e.* = .{ .a = points[k], .b = points[(k + 1) % pieces], .arc = if (round) .{ .c = c, .r = HOLE_RADIUS, .ccw = true } else null };
            outlines[h + 1] = ring[0..pieces];
        }
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        var sheet = try primitives.outlines(allocator, tol, outlines, &diag);
        defer sheet.deinit();
        var mesh = try tessellate.tessellate(allocator, &sheet, .{ .segments = HOLE_SIDES }, .{}, &diag);
        defer mesh.deinit(allocator);
        errdefer std.debug.print("{f}\n", .{&diag});
        try testing.expectEqual(0, diag.warnings());
        try testing.expectEqual(0, countStatus(mesh, .failed));
        // n + 2h − 2 for its points as the edges are cut, none doubled
        const holes = HOLES_SIDE * HOLES_SIDE;
        try testing.expectEqual(corners.len + HOLE_SIDES * holes + 2 * holes - 2, mesh.triangles.len);
    }
}

/// A crescent of `NEAR_R` and the like, its cusp at the angle `cusp` of both circles.
fn nearCusp(r: f64, share: f64, cusp: f64, diag: *Diagnostics) !Body {
    const tight = r * share;
    const at = struct {
        fn at(c: Vec2, radius: f64, t: f64) Vec2 {
            return .{ c[0] + radius * @cos(t), c[1] + radius * @sin(t) };
        }
    }.at;
    // Clear of the axis it is turned about
    const o: Vec2 = .{ 3 * r, 0 };
    const c = at(o, r - tight, cusp);
    const tip = at(o, r, cusp);
    const a = at(o, r, cusp + NEAR_SPAN);
    const b = at(c, tight, cusp + NEAR_SPAN);
    return primitives.outlines(talloc.allocator(), tol, &.{&.{
        .{ .a = tip, .b = a, .arc = .{ .c = o, .r = r, .ccw = true } },
        .{ .a = a, .b = b },
        .{ .a = b, .b = tip, .arc = .{ .c = c, .r = tight, .ccw = false } },
    }}, diag);
}

test "tessellate: two arcs tangent at a cusp with their circles' seams or their grids' points a few zones past it are meshed closed at the resolution asked for, not refined to the last (find nn)" {
    // The two circles are one picture at two sizes about the cusp, so points at one angle lie
    // on one line through it: the first chords were one line at every doubling, a fold taken
    // for a lens a finer mesh would open. 17,222 triangles for 84, minutes for some revolved,
    // and the caps open at the tip all the same
    talloc.begin();
    defer talloc.end();
    const resolution: tolerance.Resolution = .{ .segments = @intFromFloat(NEAR_SEGMENTS) };
    for (NEAR_R) |r| for (NEAR_SHARES) |share| for ([_]bool{ false, true }) |turned| {
        var away: usize = 0;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        for (0..1 + NEAR_STEPS.len * NEAR_PAST.len) |k| {
            const step = NEAR_STEPS[(k -| 1) / NEAR_PAST.len] * 2 * PI / NEAR_SEGMENTS;
            const past = if (k == 0) 0 else NEAR_PAST[(k - 1) % NEAR_PAST.len];
            errdefer std.debug.print("radius {d}, share {d}, turned {}, {d} zones past {d}: {f}\n", .{ r, share, turned, past, step, diag });
            // The first is away from both: half a step from the grid, far from the seam
            var sheet = try nearCusp(r, share, if (k == 0) 6.5 * 2 * PI / NEAR_SEGMENTS else step - past * tol.zone / r, &diag);
            defer sheet.deinit();
            var solid = if (turned) try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, 2, .{}, &diag) else try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, r / 10 }, .{}, &diag);
            defer solid.deinit();
            var mesh = try tessellate.tessellate(talloc.allocator(), &solid, resolution, .{}, &diag);
            defer mesh.deinit(talloc.allocator());
            try testing.expectEqual(0, countStatus(mesh, .failed));
            for (mesh.faces) |range| try testing.expect(!range.spikes_pruned);
            try expectEdgePairs(mesh);
            if (k == 0) away = mesh.triangles.len;
            try testing.expect(mesh.triangles.len <= NEAR_MOST * away);
        }
    };
}

fn onCircle(c: Vec2, r: f64, t: f64) Vec2 {
    return .{ c[0] + r * @cos(t), c[1] + r * @sin(t) };
}

/// Two arcs' crescent, and a wedge under a third tighter still, all tangent at one tip; the
/// wedge drawn first or last, so that the flatter arc is matched to either first.
fn wedged(w: Wedged, step: f64, first: bool, diag: *Diagnostics) !Body {
    const on = w.past * tol.zone / w.r;
    const cusp = step - on;
    const o: Vec2 = .{ 3 * w.r, 0 };
    const r1 = w.r * w.share;
    const r2 = w.r * w.wedge;
    const c1 = onCircle(o, w.r - r1, cusp);
    const c2 = onCircle(o, w.r - r2, cusp);
    const tip = onCircle(o, w.r, cusp);
    const a = onCircle(o, w.r, cusp + NEAR_SPAN);
    const b = onCircle(c1, r1, cusp + NEAR_SPAN);
    const end = onCircle(c2, r2, cusp + std.math.asin((r1 * @sin(on) + w.off * tol.zone) / r2));
    const low = onCircle(o, 0.7 * w.r, cusp + 0.3 * on);
    const crescent = [_]primitives.OutlineEdge{ .{ .a = tip, .b = a, .arc = .{ .c = o, .r = w.r, .ccw = true } }, .{ .a = a, .b = b }, .{ .a = b, .b = tip, .arc = .{ .c = c1, .r = r1, .ccw = false } } };
    const wedge = [_]primitives.OutlineEdge{ .{ .a = tip, .b = end, .arc = .{ .c = c2, .r = r2, .ccw = true } }, .{ .a = end, .b = low }, .{ .a = low, .b = tip } };
    return primitives.outlines(talloc.allocator(), tol, if (first) &.{ &wedge, &crescent } else &.{ &crescent, &wedge }, diag);
}

test "tessellate: a flatter arc takes the places of two tighter ones at its cusp, within the zone of each other or measured from a vertex off its circle" {
    // The second place was left out for the first, and one measured from the vertex was as far
    // off the arc: chords crossed at every doubling, thousands of triangles for some thirty
    talloc.begin();
    defer talloc.end();
    for (WEDGE_BESIDE ++ WEDGE_WELDED) |w| for (NEAR_STEPS) |step| for ([_]bool{ false, true }) |first| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{any}, step {d}, the wedge first {}: {f}\n", .{ w, step, first, diag });
        var sheet = try wedged(w, step * 2 * PI / NEAR_SEGMENTS, first, &diag);
        defer sheet.deinit();
        var mesh = try tessellate.tessellate(talloc.allocator(), &sheet, .{ .segments = @intFromFloat(NEAR_SEGMENTS) }, .{}, &diag);
        defer mesh.deinit(talloc.allocator());
        try testing.expectEqual(0, countStatus(mesh, .failed));
        try testing.expectEqual(0, diag.warnings());
        try testing.expect(mesh.triangles.len <= WEDGE_MOST);
    };
}

test "tessellate: a vertex off its circle stands for a cusp's place beside it, and one on it for its own place alone" {
    // A line leaves the vertex back along the flatter arc: the place kept beside it, the arc's
    // last chord ran from there out to the vertex across that line
    talloc.begin();
    defer talloc.end();
    var one: ?usize = null;
    for (SPLIT_OFF) |off| for (SPLIT_ALONG) |along| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} zones off, {d} along: {f}\n", .{ off, along, diag });
        const cusp: f64 = 0.31;
        const o: Vec2 = .{ 3, 0 };
        const c = onCircle(o, 1 - SPLIT_SHARE, cusp);
        const tip = onCircle(o, 1, cusp);
        const a = onCircle(o, 1, cusp + SPLIT_AT);
        const end = onCircle(o, 1, cusp + SPLIT_END);
        const b = onCircle(c, SPLIT_SHARE, cusp + std.math.asin((@sin(SPLIT_AT) + along * tol.zone) / SPLIT_SHARE));
        const back = onCircle(o, 0.985, cusp + 0.3);
        const low = onCircle(o, 0.8, cusp + 0.7);
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{
            &.{ .{ .a = tip, .b = a, .arc = .{ .c = o, .r = 1, .ccw = true } }, .{ .a = a, .b = back }, .{ .a = back, .b = b }, .{ .a = b, .b = tip, .arc = .{ .c = c, .r = SPLIT_SHARE, .ccw = false } } },
            &.{ .{ .a = a, .b = end, .arc = .{ .c = o, .r = 1, .ccw = true } }, .{ .a = end, .b = low }, .{ .a = low, .b = a } },
        }, &diag);
        defer sheet.deinit();
        // The split's vertex put off its circle, as a weld leaves one
        const to = onCircle(o, 1 + off * tol.zone, cusp + SPLIT_AT);
        var moved: usize = 0;
        for (sheet.geometry.points.items) |*p| {
            if (vec.distance2(.{ p[0], p[1] }, a) > CLOSE) continue;
            p.* = .{ to[0], to[1], 0 };
            moved += 1;
        }
        try testing.expectEqual(1, moved);
        var mesh = try tessellate.tessellate(talloc.allocator(), &sheet, .{ .segments = @intFromFloat(NEAR_SEGMENTS) }, .{}, &diag);
        defer mesh.deinit(talloc.allocator());
        try testing.expectEqual(0, countStatus(mesh, .failed));
        try testing.expectEqual(0, diag.warnings());
        // One point more only where the vertex is on its circle and the place is another
        const apart = off == 0 and @abs(along) > SPLIT_ONE;
        const want = mesh.triangles.len - @intFromBool(apart);
        if (one == null) one = want;
        try testing.expectEqual(one.?, want);
    };
}

/// The sheet of `nearCusp` with the seams `point` zones past its cusp, its flatter arc's range
/// started `start` zones past it, within the gaps of the edge and its vertex or not.
fn lateCusp(point: f64, start: f64, diag: *Diagnostics) !Body {
    const r: f64 = 1;
    const share: f64 = 0.6;
    var sheet = try nearCusp(r, share, -point * tol.zone / (r * share), diag);
    errdefer sheet.deinit();
    var moved: usize = 0;
    for (sheet.edges.items) |*e| {
        if (e.curve.kind != .circle or sheet.geometry.curve(e.curve).circle.r != r) continue;
        // Only the piece that leaves the cusp, the one with a seam next to it
        if ((e.t1 - e.t0) * r > 10 * tol.zone) continue;
        moved += 1;
        e.t0 += start * tol.zone / r;
        e.gap = tol.zone;
        sheet.vertices.items[@backingInt(e.start)].gap = tol.zone;
    }
    try testing.expectEqual(1, moved);
    return sheet;
}

test "edges: a cusp's point between an arc's vertex and where its range starts, both gaps past it, is the vertex's" {
    // A point of the tighter arc there is no point of the flatter one's range: a turn on it was
    // past its end, and the mesh was refused
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try lateCusp(LATE_POINT, LATE_START, &diag);
    defer sheet.deinit();
    var points = try edges.discretize(talloc.allocator(), &sheet, .{ .segments = @intFromFloat(NEAR_SEGMENTS) }, &diag);
    defer points.deinit(talloc.allocator());
    try expectPointsInOrder(&sheet, points);
}

test "tessellate: a mesh refused for a point outside its edge's range says so, and names the edge" {
    // The finding was the attempt's alone: the caller had the error and no word of what
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try lateCusp(LOST_POINT, LOST_START, &diag);
    defer sheet.deinit();
    try testing.expectError(error.NotValid, tessellate.tessellate(talloc.allocator(), &sheet, .{ .segments = @intFromFloat(NEAR_SEGMENTS) }, .{}, &diag));
    const finding = diag.first() orelse return error.TestUnexpectedResult;
    try testing.expectEqual(.limit_exceeded, finding.code);
    try testing.expect(sheet.edges.items[finding.entity.index].curve.kind == .circle);
}

test "tessellate: a face that is one fold at every doubling of its circle's grid is cut by its own arc's, and holds its triangles" {
    // Its ring of three points folded away, the face's range was empty and the triangle no
    // face's: which face it is of was read from memory never written. The lens bows four zones,
    // and eight doublings of a grid longer than it left it that flat triangle: an arc's first
    // refinement cuts the arc since (`edges.segmentsOf`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const from = 6 * 2 * PI / NEAR_SEGMENTS - FLAT_PAST * tol.zone / FLAT_R;
    const c: Vec2 = .{ FLAT_FAR - FLAT_R, 0 };
    const a: Vec2 = .{ c[0] + FLAT_R * @cos(from), c[1] + FLAT_R * @sin(from) };
    const b: Vec2 = .{ c[0] + FLAT_R * @cos(from + FLAT_LONG / FLAT_R), c[1] + FLAT_R * @sin(from + FLAT_LONG / FLAT_R) };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&.{
        .{ .a = a, .b = b, .arc = .{ .c = c, .r = FLAT_R, .ccw = true } },
        .{ .a = b, .b = a },
    }}, &diag);
    defer sheet.deinit();
    var mesh = try tessellate.tessellate(talloc.allocator(), &sheet, .{ .segments = @intFromFloat(NEAR_SEGMENTS) }, .{}, &diag);
    defer mesh.deinit(talloc.allocator());
    try testing.expect(mesh.triangles.len > 1);
    try testing.expect(!mesh.faces[0].spikes_pruned);
    try testing.expectEqual(1, mesh.faces.len);
    try testing.expectEqual(mesh.triangles.len, mesh.of(mesh.faces[0]).len);
}

test "edge matrix, tessellate: a curved face whose edges are refined both ways for their neighbours takes fewer of their lines for its grid, and is closed" {
    // A step of a few zones whose two circles have counts of segments apart, and a hole's corner
    // as near the profile's long arc: the round face between has both its latitude and its
    // generator refined some 2^7 times. A million triangles, and as much as 2^16 times the grid
    if (!@import("test_paths").edge_matrix_full) return error.SkipZigTest;
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const x0 = GRID_JUMP - GRID_NEAR / 2;
    const x1 = GRID_JUMP + GRID_NEAR / 2;
    const resolution: tolerance.Resolution = .{};
    try testing.expect(resolution.segmentsFor(x0) != resolution.segmentsFor(x1));
    const near: Vec2 = .{ x1 + (GRID_ARC_R - GRID_NEAR) * @cos(GRID_AT), GRID_ARC_R + (GRID_ARC_R - GRID_NEAR) * @sin(GRID_AT) };
    const far = [_]Vec2{ .{ near[0] - 2, near[1] + 1 }, .{ near[0] - 1, near[1] + 2 } };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{
        &.{
            .{ .a = .{ x0, 0 }, .b = .{ x1, 0 } },
            .{ .a = .{ x1, 0 }, .b = .{ x1 + GRID_ARC_R, GRID_ARC_R }, .arc = .{ .c = .{ x1, GRID_ARC_R }, .r = GRID_ARC_R, .ccw = true } },
            .{ .a = .{ x1 + GRID_ARC_R, GRID_ARC_R }, .b = .{ x0, GRID_ARC_R } },
            .{ .a = .{ x0, GRID_ARC_R }, .b = .{ x0, 0 } },
        },
        &.{ .{ .a = near, .b = far[0] }, .{ .a = far[0], .b = far[1] }, .{ .a = far[1], .b = near } },
    }, &diag);
    defer sheet.deinit();
    var solid = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, 6, .{}, &diag);
    defer solid.deinit();
    var mesh = try meshOf(&solid, resolution);
    defer mesh.deinit(talloc.allocator());
    try testing.expectEqual(0, countStatus(mesh, .failed));
    for (mesh.faces) |range| try testing.expect(range.count <= GRID_MOST_TRIANGLES);
    try expectEdgePairs(mesh);
}
