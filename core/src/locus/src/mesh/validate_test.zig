//! The mesh validator's verdicts, in the checker's words: a tetrahedron closed, one
//! triangle short oriented, a triangle turned over regular, three triangles on one edge
//! irregular, two tetrahedra at one vertex closed and singular, a repeated corner
//! degenerate; every tessellated primitive closed with no singular vertex.

const std = @import("std");
const testing = std.testing;
const tolerance = @import("../tolerance.zig");
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const primitives = @import("../construct/primitives.zig");
const tessellate = @import("tessellate.zig");
const validate = @import("validate.zig");
const condition = @import("../topology/condition.zig");
const Body = @import("../topology/body.zig").Body;

const tol = tolerance.Tolerance.fromZone(1e-5);
const TETRA = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 0, 3, 2 }, .{ 1, 2, 3 } };

fn verdictOf(triangles: []const [3]u32, n: usize) !validate.Verdict {
    return validate.grade(testing.allocator, triangles, n);
}

test "validate: a tetrahedron closed; short a triangle oriented; one turned over regular; a fin irregular" {
    const whole = try verdictOf(&TETRA, 4);
    try testing.expect(whole.isManifoldClosed());

    const open = try verdictOf(TETRA[0..3], 4);
    try testing.expectEqual(condition.Condition.oriented, open.grade.condition);
    try testing.expectEqual(@as(u32, 0), open.grade.singular_vertices);

    var flipped = TETRA;
    flipped[3] = .{ 1, 3, 2 };
    const turned = try verdictOf(&flipped, 4);
    try testing.expectEqual(condition.Condition.regular, turned.grade.condition);

    // A fin: a third triangle on the edge 0–1
    const fin = TETRA ++ [_][3]u32{.{ 0, 1, 4 }};
    const finned = try verdictOf(&fin, 5);
    try testing.expectEqual(condition.Condition.irregular, finned.grade.condition);
    try testing.expectEqual(@as(?u32, 0), finned.grade.first_short);
}

test "validate: two tetrahedra at one vertex are closed and singular; a repeated corner is degenerate" {
    const pair = TETRA ++ [_][3]u32{ .{ 0, 4, 5 }, .{ 0, 6, 4 }, .{ 0, 5, 6 }, .{ 4, 6, 5 } };
    const v = try verdictOf(&pair, 7);
    try testing.expectEqual(condition.Condition.closed, v.grade.condition);
    try testing.expectEqual(@as(u32, 1), v.grade.singular_vertices);
    try testing.expectEqual(@as(?u32, 0), v.grade.first_singular);
    try testing.expect(!v.isManifoldClosed());

    const bad = TETRA ++ [_][3]u32{.{ 1, 1, 2 }};
    const d = try verdictOf(&bad, 4);
    try testing.expectEqual(@as(u32, 1), d.degenerate_triangles);
    try testing.expectEqual(condition.Condition.closed, d.grade.condition);
    try testing.expect(!d.isManifoldClosed());
}

test "validate: every tessellated primitive is closed with no singular vertex, poles and apexes included" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var bodies = [_]@import("../topology/body.zig").Body{
        try primitives.box(testing.allocator, tol, 2, 3, 4, false, &diag),
        try primitives.cylinder(testing.allocator, tol, 2, 3, false, &diag),
        try primitives.cone(testing.allocator, tol, 2, 0, 3, false, &diag),
        try primitives.sphere(testing.allocator, tol, 2, &diag),
        try primitives.torus(testing.allocator, tol, 3, 1, &diag),
    };
    defer for (&bodies) |*b| b.deinit();
    for (&bodies) |*body| {
        var mesh = try tessellate.tessellate(testing.allocator, body, .{ .segments = 16 }, .{}, &diag);
        defer mesh.deinit(testing.allocator);
        const v = try validate.grade(testing.allocator, mesh.triangles, mesh.positions.len);
        try testing.expect(v.isManifoldClosed());
    }
}

test "validate: a lens thinner than its chords, extruded, is refined into a closed mesh, not two quads on one another" {
    // The fuzzer's find of 2026-11-12: two arcs of radius 10 between (0, 0) and (1, 0),
    // each under the 12° a grid step spans, chord onto the same two vertices; the cap's
    // ring was pruned as a spike and the two sides collapsed onto one quad, whose
    // diagonal four triangles used. A pruned spike now refines the face's arcs
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const sweep = @import("../construct/sweep.zig");
    const mass = @import("../measure/mass.zig");
    const r: f64 = 10;
    const d = @sqrt(r * r - 0.25);
    const Arc = primitives.OutlineArc;
    const lens = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, 0 }, .b = .{ 1, 0 }, .arc = Arc{ .c = .{ 0.5, d }, .r = r, .ccw = true } },
        .{ .a = .{ 1, 0 }, .b = .{ 0, 0 }, .arc = Arc{ .c = .{ 0.5, -d }, .r = r, .ccw = true } },
    };
    var sheet = try primitives.outlines(testing.allocator, tol, &.{&lens}, &diag);
    defer sheet.deinit();
    var slab = try sweep.extrude(testing.allocator, &sheet, .{ 0, 0, 2 }, .{}, &diag);
    defer slab.deinit();
    var mesh = try tessellate.tessellate(testing.allocator, &slab, .{}, .{}, &diag);
    defer mesh.deinit(testing.allocator);
    for (mesh.faces) |range| try testing.expect(!range.spikes_pruned);
    const v = try validate.grade(testing.allocator, mesh.triangles, mesh.positions.len);
    try testing.expect(v.isManifoldClosed());
    // Its volume: the lens (two circular segments) times the height, the chords' share off
    var volume: f64 = 0;
    for (mesh.triangles) |t| {
        const vec = @import("../math/vec.zig");
        volume += vec.dot(mesh.positions[t[0]], vec.cross(mesh.positions[t[1]], mesh.positions[t[2]])) / 6;
    }
    const exact = (try mass.mass(&slab, .{}, &diag)).volume;
    try testing.expect(volume > 0.5 * exact and volume <= exact * (1 + 1e-12));
}

/// Two arcs of radius `r` between two points 1 apart, bowing to either side, turned so that each
/// arc's middle lies halfway between two points of the finest grid of its whole circle (the 12° step
/// doubled `edges.MAX_DOUBLINGS` times).
fn slightLens(r: f64, diag: *Diagnostics) !Body {
    const vec = @import("../math/vec.zig");
    const d = @sqrt(r * r - 0.25);
    const turn = std.math.pi / @as(f64, @floatFromInt(@as(u32, 30) << @import("edges.zig").MAX_DOUBLINGS));
    const Turned = struct {
        fn at(p: vec.Vec2, angle: f64) vec.Vec2 {
            return .{ p[0] * @cos(angle) - p[1] * @sin(angle), p[0] * @sin(angle) + p[1] * @cos(angle) };
        }
    };
    const a = Turned.at(.{ -0.5, 0 }, turn);
    const b = Turned.at(.{ 0.5, 0 }, turn);
    const lens = [_]primitives.OutlineEdge{
        .{ .a = a, .b = b, .arc = .{ .c = Turned.at(.{ 0, d }, turn), .r = r, .ccw = true } },
        .{ .a = b, .b = a, .arc = .{ .c = Turned.at(.{ 0, -d }, turn), .r = r, .ccw = true } },
    };
    return primitives.outlines(testing.allocator, tol, &.{&lens}, diag);
}

test "validate: a lens whose arcs bow within the zone is left out of the mesh with a warning naming its face" {
    // The mesher audit (2026-11-22, finding 8): a lens still thinner than its chords past
    // the last doubling is pruned (its two sides one quad in the mesh), and nothing said
    // so. Arcs of radius 13000 bow 0.96 of the zone each, the lens twice that thick: their
    // circles' grids are doubled alone (`edges.segmentsOf`), and none cuts them
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sheet = try slightLens(13000, &diag);
    defer sheet.deinit();
    var meshed = Diagnostics.init(testing.allocator);
    defer meshed.deinit();
    var mesh = try tessellate.tessellate(testing.allocator, &sheet, .{}, .{}, &meshed);
    defer mesh.deinit(testing.allocator);
    try testing.expect(mesh.faces[0].spikes_pruned);
    try testing.expectEqual(@as(usize, 1), meshed.warnings());
    const warning = meshed.findings.items[0];
    try testing.expectEqual(@import("../diagnostics.zig").Code.limit_exceeded, warning.code);
    try testing.expectEqual(@backingInt(mesh.faces[0].face), warning.entity.index);
}

test "validate: a lens whose arcs sweep less than their circle's finest grid step, but bow more than the zone, is meshed" {
    // Radius 10000: each arc sweeps 1e-4 rad and bows 1.25 zones. No grid of the whole circle
    // cut it, and the mesh had no triangle until the first refinement of an arc shorter than a
    // segment cut the arc itself (find qj, 2026-12-30)
    const vec = @import("../math/vec.zig");
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sheet = try slightLens(10000, &diag);
    defer sheet.deinit();
    var mesh = try tessellate.tessellate(testing.allocator, &sheet, .{}, .{}, &diag);
    defer mesh.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), diag.findings.items.len);
    try testing.expect(!mesh.faces[0].spikes_pruned);
    var area: f64 = 0;
    for (mesh.triangles) |t| {
        const cross = vec.cross(vec.sub(mesh.positions[t[1]], mesh.positions[t[0]]), vec.sub(mesh.positions[t[2]], mesh.positions[t[0]]));
        try testing.expect(cross[2] > 0);
        area += cross[2] / 2;
    }
    // Two circle segments, 2/3 of the chord times the bow each: 1/60000; the chords take a few percent
    try testing.expectApproxEqRel(1.0 / 60000.0, area, 0.08);
}
