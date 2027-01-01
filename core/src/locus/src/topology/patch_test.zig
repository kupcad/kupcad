//! Faces on a cylinder whose loops a test draws in UV, corner by corner, and the checker's rules
//! of a curved face's loops asked of them: which way a loop runs, which hole lies in which loop,
//! and what is said where a coedge has no pcurve.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const primitives = @import("../construct/primitives.zig");
const sew = @import("../construct/sew.zig");
const types = @import("types.zig");
const Body = @import("body.zig").Body;
const check = @import("check.zig");
const Vec2 = vec.Vec2;

const tol = Tolerance.fromZone(1e-5);
const TURN = 2 * std.math.pi;
const RADIUS: f64 = 1.5;
/// The most corners a loop here has.
const MAX_CORNERS = 8;
/// The most loops a face here has.
const MAX_LOOPS = 3;

/// A rectangle's corners in UV from `lo` to `hi`, counter-clockwise, or clockwise as a hole's.
fn rectangle(lo: Vec2, hi: Vec2, hole: bool) [4]Vec2 {
    return if (hole) .{ lo, .{ lo[0], hi[1] }, hi, .{ hi[0], lo[1] } } else .{ lo, .{ hi[0], lo[1] }, hi, .{ lo[0], hi[1] } };
}

/// A sheet of one face on the cylinder about z, its loops the polygons `loops` of corners in UV, the
/// outer one first, each side along `u` or along `v`. A side along `v` at a whole turn is the one
/// at 0, a seam. The caller frees it.
pub fn patch(loops: []const []const Vec2, box: geometry.Box2) !Body {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.Builder.init(testing.allocator, tol, .sheet, &diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const a = testing.allocator;
    const g = &b.body.geometry;
    const side = try g.addCylinder(a, .{ .frame = .world, .r = RADIUS });
    var corners: std.ArrayList(struct { uv: Vec2, vertex: types.VertexIndex }) = .empty;
    defer corners.deinit(a);
    var uprights: std.ArrayList(struct { u: f64, curve: geometry.CurveRef }) = .empty;
    defer uprights.deinit(a);
    var edges: [MAX_LOOPS][MAX_CORNERS]sew.EdgeSpec = undefined;
    var specs: [MAX_LOOPS]sew.LoopSpec = undefined;
    for (loops, 0..) |loop, l| {
        for (loop, 0..) |from, i| {
            const to = loop[(i + 1) % loop.len];
            var ends: [2]types.VertexIndex = undefined;
            for (&ends, [2]Vec2{ from, to }) |*end, uv| {
                const at: Vec2 = .{ if (uv[0] == TURN) 0 else uv[0], uv[1] };
                end.* = for (corners.items) |c| {
                    if (std.meta.eql(c.uv, at)) break c.vertex;
                } else made: {
                    const v = try b.vertex(.{ RADIUS * @cos(at[0]), RADIUS * @sin(at[0]), at[1] });
                    try corners.append(a, .{ .uv = at, .vertex = v });
                    break :made v;
                };
            }
            const along: usize = if (from[1] == to[1]) 0 else 1;
            std.debug.assert(from[1 - along] == to[1 - along]);
            const curve = if (along == 0)
                try g.addCircle(a, .{ .c = .{ 0, 0, from[1] }, .x = vec.X3, .y = vec.Y3, .r = RADIUS })
            else upright: {
                const u = if (from[0] == TURN) 0 else from[0];
                for (uprights.items) |up| if (up.u == u) break :upright up.curve;
                const line = try g.addLine(a, .{ .o = .{ RADIUS * @cos(u), RADIUS * @sin(u), 0 }, .d = vec.Z3 });
                try uprights.append(a, .{ .u = u, .curve = line });
                break :upright line;
            };
            edges[l][i] = .{
                .start = ends[0],
                .end = ends[1],
                .curve = curve,
                .t0 = @min(from[along], to[along]),
                .t1 = @max(from[along], to[along]),
                .forward = to[along] > from[along],
                .pcurve = try g.addLine2(a, if (along == 0) .{ .o = .{ 0, from[1] }, .d = .{ 1, 0 } } else .{ .o = .{ from[0], 0 }, .d = .{ 0, 1 } }),
            };
        }
        specs[l] = .{ .edges = edges[l][0..loop.len] };
    }
    _ = try sew.sew(&b.body, &.{.{ .surface = side, .loops = specs[0..loops.len], .uv_box = box }}, .sheet);
    return b.body;
}

/// The failures the checker finds in `body` at level 2, all by `rule`; any other is an error.
fn named(body: *const Body, rule: check.Rule) !usize {
    var report = try check.run(testing.allocator, body, .global);
    defer report.deinit(testing.allocator);
    var n: usize = 0;
    for (report.findings.items) |f| if (f.severity == .failure) {
        try testing.expectEqual(rule, f.code);
        n += 1;
    };
    return n;
}

test "check: a hole of a curved face outside its outer loop, or in another hole, is named, and one inside is not, wherever on the turn" {
    // The box holds them all: an invalid face by no other rule
    const box: geometry.Box2 = .{ .min = .{ 0, 0 }, .max = .{ TURN, 4 } };
    const outer = rectangle(.{ 0.5, 0.5 }, .{ 5.5, 2 }, false);
    const first = rectangle(.{ 1, 0.75 }, .{ 3, 1.75 }, true);
    const Case = struct { lo: Vec2, hi: Vec2, sound: bool };
    for ([_]Case{
        .{ .lo = .{ 4, 1 }, .hi = .{ 5, 1.5 }, .sound = true },
        .{ .lo = .{ 5.25, 1 }, .hi = .{ 5.4, 1.5 }, .sound = true },
        .{ .lo = .{ 1.5, 1 }, .hi = .{ 2, 1.5 }, .sound = false },
        .{ .lo = .{ 4, 2.5 }, .hi = .{ 5, 3 }, .sound = false },
        .{ .lo = .{ 5.6, 1 }, .hi = .{ 6, 1.5 }, .sound = false },
        .{ .lo = .{ 0.1, 1 }, .hi = .{ 0.4, 1.5 }, .sound = false },
    }) |case| {
        errdefer std.debug.print("a hole from {any} to {any}\n", .{ case.lo, case.hi });
        const hole = rectangle(case.lo, case.hi, true);
        for ([_]bool{ false, true }) |swapped| {
            var body = try patch(if (swapped) &.{ &outer, &hole, &first } else &.{ &outer, &first, &hole }, box);
            defer body.deinit();
            try testing.expectEqual(@intFromBool(!case.sound), try named(&body, .hole_outside_outer));
        }
    }
}

test "check: a loop with no pcurve on a turning surface is not read where its points might lie a turn along: no hole of it is outside, and it runs neither way" {
    // A whole turn with a window: its seam, projected, is at 0 on both sides, and the window in
    // nothing. A face in the shape of a U: what is left of its loop without the pcurves round
    // its outside runs the other way
    const whole = [_]Vec2{ .{ 0, 0 }, .{ 3.5, 0 }, .{ TURN, 0 }, .{ TURN, 2 }, .{ 3.5, 2 }, .{ 0, 2 } };
    const window = rectangle(.{ 1, 0.5 }, .{ 3, 1.5 }, true);
    const u = [_]Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 3 }, .{ 3, 3 }, .{ 3, 0.5 }, .{ 1, 0.5 }, .{ 1, 3 }, .{ 0, 3 } };
    for ([_]usize{ 0, 1, 2, 3, 4 }) |left_out| {
        errdefer std.debug.print("{d} sides without a pcurve\n", .{left_out});
        var body = try patch(&.{ &whole, &window }, .{ .min = .{ 0, 0 }, .max = .{ TURN, 2 } });
        defer body.deinit();
        var c = body.loop(body.faces.items[0].first_loop).first;
        for (0..left_out) |_| {
            body.coedge(c).pcurve = .none;
            c = body.coedge(c).next;
        }
        try testing.expectEqual(0, try named(&body, .hole_outside_outer));
        var bent = try patch(&.{&u}, .{ .min = .{ 0, 0 }, .max = .{ 4, 3 } });
        defer bent.deinit();
        c = bent.loop(bent.faces.items[0].first_loop).first;
        for (0..left_out) |_| {
            bent.coedge(c).pcurve = .none;
            c = bent.coedge(c).next;
        }
        try testing.expectEqual(0, try named(&bent, .loop_winding));
    }
}

test "check: a degenerate edge is a point all along it: a cylinder with no ends, its rims whole circles flagged degenerate, is no sound solid" {
    var body = try patch(&.{&.{ .{ 0, 0 }, .{ TURN, 0 }, .{ TURN, 2 }, .{ 0, 2 } }}, .{ .min = .{ 0, 0 }, .max = .{ TURN, 2 } });
    defer body.deinit();
    body.kind = .solid;
    body.shells.items[0].kind = .outer;
    var rims: usize = 0;
    for (body.edges.items) |*e| {
        if (e.curve.kind != .circle) continue;
        try testing.expectEqual(e.start, e.end);
        e.flags.degenerate = true;
        rims += 1;
    }
    try testing.expectEqual(2, rims);
    try testing.expectEqual(2, try named(&body, .degenerate_edge_not_point));
}

test "check: a hole in another hole of a face on a swept spline is named with no pcurve drawn, and one beside it is none" {
    // The cylinder's side over two radians, as a rational arc's, which has no period: a side with
    // no pcurve is where its curve is projected
    const points = [_]vec.Vec4{ .{ RADIUS, 0, 0, 1 }, .{ RADIUS * @cos(1.0), RADIUS * @sin(1.0), 0, @cos(1.0) }, .{ RADIUS * @cos(2.0), RADIUS * @sin(2.0), 0, 1 } };
    const outer = rectangle(.{ 0.1, 0.5 }, .{ 1.9, 3.5 }, false);
    const first = rectangle(.{ 0.3, 1 }, .{ 0.9, 3 }, true);
    for ([_]bool{ false, true }) |within| for ([_]bool{ false, true }) |swapped| {
        errdefer std.debug.print("within {any}, swapped {any}\n", .{ within, swapped });
        const second = if (within) rectangle(.{ 0.5, 1.5 }, .{ 0.7, 2.5 }, true) else rectangle(.{ 1.1, 1.5 }, .{ 1.7, 2.5 }, true);
        var body = try patch(if (swapped) &.{ &outer, &second, &first } else &.{ &outer, &first, &second }, .{ .min = .{ 0, 0 }, .max = .{ 1, 4 } });
        defer body.deinit();
        const g = &body.geometry;
        const arc = try g.addNurbsCurve(testing.allocator, .{ .degree = 2, .knots = &.{ 0, 0, 0, 1, 1, 1 }, .points = &points });
        body.faces.items[0].surface = try g.addExtrusion(testing.allocator, arc, vec.Z3);
        for (body.coedges.items) |*c| c.pcurve = .none;
        try testing.expectEqual(@intFromBool(within), try named(&body, .hole_outside_outer));
    };
}
