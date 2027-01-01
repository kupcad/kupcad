//! Bodies with free-form geometry for tests (a sketch has only lines and arcs, so these
//! are built by hand): a sheet with a B-spline side, one with an elliptic side, a quarter
//! disc whose arc is a rational B-spline, a box whose top is a bilinear patch, flat or a
//! saddle. Shared by the STEP writer's and the tessellator's tests. The sheets of the
//! fuzzer's rings (`ringSheet`), for its finds replayed as tests. And a block under a lying
//! cylinder with holes and steps in it (`roofBlock`), which no boolean makes yet.

const std = @import("std");
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const nurbs = @import("../geometry/nurbs.zig");
const tolerance = @import("../tolerance.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const primitives = @import("primitives.zig");
const sew = @import("sew.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Body = body_mod.Body;
const Tolerance = tolerance.Tolerance;
const Diagnostics = diagnostics.Diagnostics;

/// A sheet on z = 0 over the square [0, 2] × [0, 3] whose right side is a free-form
/// curve (a straight line as a degree-one B-spline): what a sketch with a spline edge is.
pub fn splineSheet(allocator: std.mem.Allocator, tol: Tolerance, diag: *Diagnostics) !Body {
    var b = try primitives.Builder.init(allocator, tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const corners = [4]Vec3{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 2, 3, 0 }, .{ 0, 3, 0 } };
    var v: [4]types.VertexIndex = undefined;
    for (corners, 0..) |p, i| v[i] = try b.vertex(p);
    var spline = try nurbs.lineSegment(allocator, corners[1], corners[2], 0, 1);
    defer spline.deinit(allocator);
    const right = try b.body.geometry.addNurbsCurve(allocator, .{ .degree = spline.degree, .knots = spline.knots, .points = spline.points });
    const edges = [4]sew.EdgeSpec{
        try b.straight(v[0], v[1]),
        .{ .start = v[1], .end = v[2], .curve = right, .t0 = 0, .t1 = 1 },
        try b.straight(v[2], v[3]),
        try b.straight(v[3], v[0]),
    };
    const plane = try b.plane(geometry.Frame.world, &.{});
    return b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ 0, 0 }, .max = .{ 2, 3 } } }}, .sheet);
}

/// A sheet on z = 0 between the parabola y = (x − `apart`)², a quadratic spline over the half
/// width `half` either side of its lowest point, and the level line between its ends.
pub fn parabolaSheet(allocator: std.mem.Allocator, tol: Tolerance, half: f64, apart: f64, diag: *Diagnostics) !Body {
    var b = try primitives.Builder.init(allocator, tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const top = half * half;
    const left = try b.vertex(.{ apart - half, top, 0 });
    const right = try b.vertex(.{ apart + half, top, 0 });
    const points = [3]vec.Vec4{ .{ apart - half, top, 0, 1 }, .{ apart, -top, 0, 1 }, .{ apart + half, top, 0, 1 } };
    const curve = try b.body.geometry.addNurbsCurve(allocator, .{ .degree = 2, .knots = &.{ 0, 0, 0, 1, 1, 1 }, .points = &points });
    const edges = [2]sew.EdgeSpec{ .{ .start = left, .end = right, .curve = curve, .t0 = 0, .t1 = 1 }, try b.straight(right, left) };
    const plane = try b.plane(geometry.Frame.world, &.{});
    return b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ apart - half, 0 }, .max = .{ apart + half, top } } }}, .sheet);
}

/// A sheet on z = 0: the square [0, 2] × [0, 3] whose right side bulges out as half an
/// ellipse about (2, 1.5), 1.5 along y and 0.8 along x (area 6 + 0.6π).
pub fn ellipseSheet(allocator: std.mem.Allocator, tol: Tolerance, diag: *Diagnostics) !Body {
    var b = try primitives.Builder.init(allocator, tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const corners = [4]Vec3{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 2, 3, 0 }, .{ 0, 3, 0 } };
    var v: [4]types.VertexIndex = undefined;
    for (corners, 0..) |p, i| v[i] = try b.vertex(p);
    // At angle 0 the top corner (2, 3), at π the bottom one (2, 0); the loop runs the
    // edge from the bottom, so backwards along the parameter
    const right = try b.body.geometry.addEllipse(allocator, .{ .c = .{ 2, 1.5, 0 }, .x = vec.Y3, .y = vec.X3, .a = 1.5, .b = 0.8 });
    const edges = [4]sew.EdgeSpec{
        try b.straight(v[0], v[1]),
        .{ .start = v[1], .end = v[2], .curve = right, .t0 = 0, .t1 = std.math.pi, .forward = false },
        try b.straight(v[2], v[3]),
        try b.straight(v[3], v[0]),
    };
    const plane = try b.plane(geometry.Frame.world, &.{});
    return b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ 0, 0 }, .max = .{ 2.8, 3 } } }}, .sheet);
}

/// A sheet on z = 0: the ellipse about the origin with semi-axes `a` along `x` and `b`
/// along `y` (unit, perpendicular, in z = 0), its boundary two edges of the one ellipse,
/// cut at the parameters `t0` and `t0 + span`.
pub fn ellipseDisc(allocator: std.mem.Allocator, tol: Tolerance, x: Vec3, y: Vec3, a: f64, b_axis: f64, t0: f64, span: f64, diag: *Diagnostics) !Body {
    var b = try primitives.Builder.init(allocator, tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const e: @import("../geometry/curves.zig").Ellipse = .{ .c = .{ 0, 0, 0 }, .x = x, .y = y, .a = a, .b = b_axis };
    const ref = try b.body.geometry.addEllipse(allocator, e);
    const v0 = try b.vertex(e.eval(t0));
    const v1 = try b.vertex(e.eval(t0 + span));
    // Counter-clockwise about +z: along the parameter when the ellipse turns that way
    const forward = vec.cross(x, y)[2] > 0;
    const edges = if (forward) [2]sew.EdgeSpec{
        .{ .start = v0, .end = v1, .curve = ref, .t0 = t0, .t1 = t0 + span, .forward = true },
        .{ .start = v1, .end = v0, .curve = ref, .t0 = t0 + span, .t1 = t0 + 2 * std.math.pi, .forward = true },
    } else [2]sew.EdgeSpec{
        .{ .start = v0, .end = v1, .curve = ref, .t0 = t0 + span, .t1 = t0 + 2 * std.math.pi, .forward = false },
        .{ .start = v1, .end = v0, .curve = ref, .t0 = t0, .t1 = t0 + span, .forward = false },
    };
    const plane = try b.plane(geometry.Frame.world, &.{});
    return b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ -a, -a }, .max = .{ a, a } } }}, .sheet);
}

/// `ellipseSheet` with a square hole of side `side` whose right side lies `inset` inside
/// the half ellipse's rim at its widest point (2.8, 1.5): a chord of the ellipse, which
/// may bow up to `Resolution.chordBow` off it, can pass through the hole.
pub fn ellipseSheetWithHole(allocator: std.mem.Allocator, tol: Tolerance, inset: f64, side: f64, diag: *Diagnostics) !Body {
    var b = try primitives.Builder.init(allocator, tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const corners = [4]Vec3{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 2, 3, 0 }, .{ 0, 3, 0 } };
    var v: [4]types.VertexIndex = undefined;
    for (corners, 0..) |p, i| v[i] = try b.vertex(p);
    const right = try b.body.geometry.addEllipse(allocator, .{ .c = .{ 2, 1.5, 0 }, .x = vec.Y3, .y = vec.X3, .a = 1.5, .b = 0.8 });
    const edges = [4]sew.EdgeSpec{
        try b.straight(v[0], v[1]),
        .{ .start = v[1], .end = v[2], .curve = right, .t0 = 0, .t1 = std.math.pi, .forward = false },
        try b.straight(v[2], v[3]),
        try b.straight(v[3], v[0]),
    };
    // The hole clockwise, its right side at x = 2.8 − inset
    const x1 = 2.8 - inset;
    const x0 = x1 - side;
    const hole_corners = [4]Vec3{ .{ x0, 1.5 - side / 2, 0 }, .{ x0, 1.5 + side / 2, 0 }, .{ x1, 1.5 + side / 2, 0 }, .{ x1, 1.5 - side / 2, 0 } };
    var h: [4]types.VertexIndex = undefined;
    for (hole_corners, 0..) |p, i| h[i] = try b.vertex(p);
    const hole = [4]sew.EdgeSpec{ try b.straight(h[0], h[1]), try b.straight(h[1], h[2]), try b.straight(h[2], h[3]), try b.straight(h[3], h[0]) };
    const plane = try b.plane(geometry.Frame.world, &.{});
    return b.finish(&.{.{ .surface = plane, .loops = &.{ .{ .edges = &edges }, .{ .edges = &hole } }, .uv_box = .{ .min = .{ 0, 0 }, .max = .{ 2.8, 3 } } }}, .sheet);
}

/// A quarter disc of radius 2 on z = 0 whose arc is a rational B-spline.
pub fn quarterDisc(allocator: std.mem.Allocator, tol: Tolerance, diag: *Diagnostics) !Body {
    var arc = try nurbs.circleArc(allocator, vec.ZERO3, vec.X3, vec.Y3, 2, 0, std.math.pi / 2.0);
    defer arc.deinit(allocator);
    var b = try primitives.Builder.init(allocator, tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const ends = [3]Vec3{ .{ 2, 0, 0 }, .{ 0, 2, 0 }, .{ 0, 0, 0 } };
    var v: [3]types.VertexIndex = undefined;
    for (ends, 0..) |p, i| v[i] = try b.vertex(p);
    const curve = try b.body.geometry.addNurbsCurve(allocator, .{ .degree = arc.degree, .knots = arc.knots, .points = arc.points });
    const sector = [3]sew.EdgeSpec{
        .{ .start = v[0], .end = v[1], .curve = curve, .t0 = arc.knots[0], .t1 = arc.knots[arc.knots.len - 1] },
        try b.straight(v[1], v[2]),
        try b.straight(v[2], v[0]),
    };
    return b.finish(&.{.{ .surface = try b.plane(geometry.Frame.world, &.{}), .loops = &.{.{ .edges = &sector }}, .uv_box = .{ .min = .{ 0, 0 }, .max = .{ 2, 2 } } }}, .sheet);
}

/// A box of 2 × 3 × 4 whose top is the bilinear patch over its four top corners, the
/// corner above (2, 3) raised by `lift`: flat at 0, a saddle otherwise (volume
/// `6 · (16 + lift) / 4`, the patch's height averaging its corners').
pub fn patchTopBox(allocator: std.mem.Allocator, tol: Tolerance, lift: f64, diag: *Diagnostics) !Body {
    return patchBox(allocator, tol, 4, 0, lift, diag);
}

/// A plate of 2 × 3, `thick` upright, twisted: its corner above (2, 3) raised by `lift`, its top and
/// its bottom one bilinear patch `thick` apart (volume `6 · thick`).
pub fn saddlePlate(allocator: std.mem.Allocator, tol: Tolerance, thick: f64, lift: f64, diag: *Diagnostics) !Body {
    return patchBox(allocator, tol, thick, lift, lift, diag);
}

/// A box of 2 × 3 × `high`, the corners at (2, 3) raised, the lower by `low` and the upper by `lift`:
/// a face with a raised corner is a bilinear patch.
pub fn patchBox(allocator: std.mem.Allocator, tol: Tolerance, high: f64, low: f64, lift: f64, diag: *Diagnostics) !Body {
    var b = try primitives.Builder.init(allocator, tol, .solid, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const c = [8]Vec3{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 2, 3, low }, .{ 0, 3, 0 }, .{ 0, 0, high }, .{ 2, 0, high }, .{ 2, 3, high + lift }, .{ 0, 3, high } };
    var v: [8]types.VertexIndex = undefined;
    for (c, 0..) |p, i| v[i] = try b.vertex(p);
    // Each patch's normal is up, or down: its corners taken the other way about
    const top = try addBilinear(&b.body, allocator, c[4], c[5], c[7], c[6]);
    const bottom = if (low == 0) null else try addBilinear(&b.body, allocator, c[0], c[3], c[1], c[2]);
    // Each face's corners counter-clockwise seen from outside
    const quads = [6][4]usize{ .{ 0, 3, 2, 1 }, .{ 0, 1, 5, 4 }, .{ 1, 2, 6, 5 }, .{ 2, 3, 7, 6 }, .{ 3, 0, 4, 7 }, .{ 4, 5, 6, 7 } };
    const normals = [5]Vec3{ vec.neg(vec.Z3), vec.neg(vec.Y3), vec.X3, vec.Y3, vec.neg(vec.X3) };
    var edges: [6][4]sew.EdgeSpec = undefined;
    var loops: [6][1]sew.LoopSpec = undefined;
    var specs: [6]sew.FaceSpec = undefined;
    for (quads, 0..) |q, f| {
        for (0..4) |k| edges[f][k] = try b.straight(v[q[k]], v[q[(k + 1) % 4]]);
        loops[f] = .{.{ .edges = &edges[f] }};
        if (f == 0 and bottom != null) {
            specs[f] = .{ .surface = bottom.?, .loops = &loops[f], .uv_box = .{ .min = .{ 0, 0 }, .max = .{ 1, 1 } } };
        } else if (f < 5) {
            const frame = geometry.Frame.init(c[q[0]], vec.normalized(vec.sub(c[q[1]], c[q[0]])).?, normals[f]);
            specs[f] = .{ .surface = try b.plane(frame, &.{ c[q[0]], c[q[1]], c[q[2]], c[q[3]] }), .loops = &loops[f], .uv_box = .{ .min = .{ 0, 0 }, .max = .{ @max(3, high) + 1 + @abs(lift), @max(3, high) + 1 + @abs(lift) } } };
        } else {
            specs[f] = .{ .surface = top, .loops = &loops[f], .uv_box = .{ .min = .{ 0, 0 }, .max = .{ 1, 1 } } };
        }
    }
    return b.finish(&specs, .outer);
}

fn addBilinear(body: *Body, allocator: std.mem.Allocator, a: Vec3, b: Vec3, c: Vec3, d: Vec3) !geometry.SurfaceRef {
    var patch = try nurbs.bilinear(allocator, a, b, c, d, .{ 0, 1 }, .{ 0, 1 });
    defer patch.deinit(allocator);
    return body.geometry.addNurbsSurface(allocator, .{ .degree_u = patch.degree_u, .degree_v = patch.degree_v, .knots_u = patch.knots_u, .knots_v = patch.knots_v, .count_u = patch.count_u, .count_v = patch.count_v, .points = patch.points });
}

/// A ring's point as the fuzzer writes it (fuzz_test.zig's `sheet`, `~bulge` after the
/// point, `c` for clockwise): the edge to the next point is an arc when `bulge` is set, its
/// centre off the chord's middle by `bulge` half-chords to the left, run counter-clockwise
/// unless `ccw` is false.
pub const RingPoint = struct { p: Vec2, bulge: ?f64 = null, ccw: bool = true };

/// The sheet `rings` fill by the even-odd rule, built as the fuzzer builds its sheets.
pub fn ringSheet(allocator: std.mem.Allocator, tol: Tolerance, rings: []const []const RingPoint, diag: *Diagnostics) !Body {
    var total: usize = 0;
    for (rings) |ring| total += ring.len;
    const edges = try allocator.alloc(primitives.OutlineEdge, total);
    defer allocator.free(edges);
    const outlines = try allocator.alloc([]const primitives.OutlineEdge, rings.len);
    defer allocator.free(outlines);
    var at: usize = 0;
    for (rings, outlines) |ring, *outline| {
        outline.* = ringEdges(ring, edges[at..][0..ring.len]);
        at += ring.len;
    }
    return primitives.outlines(allocator, tol, outlines, diag);
}

/// The edges of one ring, into `out` (as long as the ring): a line, or an arc where the
/// point has a bulge.
fn ringEdges(ring: []const RingPoint, out: []primitives.OutlineEdge) []primitives.OutlineEdge {
    for (ring, 0..) |pt, k| {
        const a = pt.p;
        const b = ring[(k + 1) % ring.len].p;
        out[k] = .{ .a = a, .b = b };
        if (pt.bulge) |bulge| {
            const half = vec.scale2(vec.sub2(b, a), 0.5);
            const c = vec.add2(vec.add2(a, half), vec.scale2(vec.perp2(half), bulge));
            out[k].arc = .{ .c = c, .r = vec.distance2(a, c), .ccw = pt.ccw };
        }
    }
    return out[0..ring.len];
}

/// A block under a cylinder lying along z, its crown at the origin and of radius `r`: `loops`
/// its plan, points (x, z) of sides along x and z in turn, each counter-clockwise about y but
/// for the holes, upright from y = `low`. No boolean cuts a round face yet: sewn by hand.
pub fn roofBlock(allocator: std.mem.Allocator, tol: Tolerance, r: f64, low: f64, loops: []const []const Vec2, diag: *Diagnostics) !Body {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const mem = arena.allocator();
    var b = try primitives.Builder.init(allocator, tol, .solid, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const g = &b.body.geometry;
    const side = try b.interner.cylinder(allocator, g, .{ .frame = geometry.Frame.init(.{ 0, -r, 0 }, vec.X3, vec.Z3), .r = r });
    var specs: std.ArrayList(sew.FaceSpec) = .empty;
    const tops = try mem.alloc(sew.LoopSpec, loops.len);
    const bottoms = try mem.alloc(sew.LoopSpec, loops.len);
    var uv = geometry.Box2.empty;
    for (loops, tops, bottoms) |loop, *top_loop, *bottom_loop| {
        const n = loop.len;
        const up = try mem.alloc(types.VertexIndex, n);
        const down = try mem.alloc(types.VertexIndex, n);
        for (loop, up, down) |p, *u, *d| {
            u.* = try b.vertex(.{ p[0], -p[0] * p[0] / (r + @sqrt((r - p[0]) * (r + p[0]))), p[1] });
            d.* = try b.vertex(.{ p[0], low, p[1] });
        }
        const top = try mem.alloc(sew.EdgeSpec, n);
        const bottom = try mem.alloc(sew.EdgeSpec, n);
        for (loop, 0..) |p, i| {
            const j = (i + 1) % n;
            const q = loop[j];
            const ua = std.math.acos(p[0] / r);
            const ub = std.math.acos(q[0] / r);
            uv.grow(.{ ua, p[1] });
            if (p[1] == q[1]) {
                const circle = try b.interner.circle(allocator, g, .{ .c = .{ 0, -r, p[1] }, .x = vec.X3, .y = vec.Y3, .r = r });
                top[i] = .{ .start = up[i], .end = up[j], .curve = circle, .t0 = @min(ua, ub), .t1 = @max(ua, ub), .forward = ub > ua, .pcurve = try b.pcurveLine(.{ 0, p[1] }, .{ 1, 0 }) };
            } else {
                top[i] = try b.straight(up[i], up[j]);
                const l = g.curve(top[i].curve).line;
                top[i].pcurve = try b.pcurveLine(.{ ua, l.o[2] }, .{ 0, l.d[2] });
            }
            var under = try b.straight(down[i], down[j]);
            const rise = try b.straight(down[j], up[j]);
            var fall = try b.straight(down[i], up[i]);
            fall.forward = !fall.forward;
            std.mem.swap(types.VertexIndex, &fall.start, &fall.end);
            var back = top[i];
            back.forward = !back.forward;
            std.mem.swap(types.VertexIndex, &back.start, &back.end);
            back.pcurve = geometry.PCurveRef.none;
            const d = vec.normalized(Vec3{ q[0] - p[0], 0, q[1] - p[1] }).?;
            const facing = try b.facingPlane(geometry.Frame.init(.{ p[0], low, p[1] }, d, vec.cross(d, vec.Y3)), &.{ b.body.point(up[i]), b.body.point(up[j]), b.body.point(down[i]), b.body.point(down[j]) });
            const wall = try mem.alloc(sew.EdgeSpec, 4);
            wall[0..4].* = .{ under, rise, back, fall };
            const loop_of = try mem.alloc(sew.LoopSpec, 1);
            loop_of[0] = .{ .edges = wall };
            const plane = g.surface(facing.surface).plane;
            var box = geometry.Box2.empty;
            for ([_]Vec3{ b.body.point(up[i]), b.body.point(up[j]), b.body.point(down[i]), b.body.point(down[j]), .{ p[0], 0, p[1] } }) |c| box.grow(plane.project(c));
            try specs.append(mem, .{ .surface = facing.surface, .same_sense = facing.same_sense, .loops = loop_of, .uv_box = box });
            under.forward = !under.forward;
            std.mem.swap(types.VertexIndex, &under.start, &under.end);
            bottom[n - 1 - i] = under;
        }
        top_loop.* = .{ .edges = top };
        bottom_loop.* = .{ .edges = bottom };
    }
    try specs.append(mem, .{ .surface = side, .loops = tops, .uv_box = uv });
    const floor = try b.facingPlane(geometry.Frame.init(.{ 0, low, 0 }, vec.X3, vec.neg(vec.Y3)), &.{});
    var box = geometry.Box2.empty;
    for (loops[0]) |p| box.grow(g.surface(floor.surface).plane.project(.{ p[0], low, p[1] }));
    try specs.append(mem, .{ .surface = floor.surface, .same_sense = floor.same_sense, .loops = bottoms, .uv_box = box });
    return b.finish(specs.items, .outer);
}

/// A sheet on z = 0 between a line on the x axis from 10 to 30 and one uniform cubic spline of
/// `spans` spans over it, which swings between heights 5 and 5.2 at every other control point.
pub fn longSplineSheet(allocator: std.mem.Allocator, tol: Tolerance, spans: usize, diag: *Diagnostics) !Body {
    var b = try primitives.Builder.init(allocator, tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const points = try allocator.alloc(vec.Vec4, spans + 3);
    defer allocator.free(points);
    const knots = try allocator.alloc(f64, spans + 7);
    defer allocator.free(knots);
    const last = points.len - 1;
    for (points, 0..) |*q, i| {
        const along = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(last));
        const height: f64 = if (i == 0 or i == last) 0 else if (i % 2 == 1) 5.2 else 5;
        q.* = .{ 30 - 20 * along, height, 0, 1 };
    }
    for (knots, 0..) |*t, i| t.* = @floatFromInt(@min(@max(i, 3), spans + 3) - 3);
    const right = try b.vertex(.{ 30, 0, 0 });
    const left = try b.vertex(.{ 10, 0, 0 });
    const spline = try b.body.geometry.addNurbsCurve(allocator, .{ .degree = 3, .knots = knots, .points = points });
    const edges = [2]sew.EdgeSpec{
        .{ .start = right, .end = left, .curve = spline, .t0 = 0, .t1 = @floatFromInt(spans) },
        try b.straight(left, right),
    };
    const plane = try b.plane(geometry.Frame.world, &.{});
    return b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ 10, 0 }, .max = .{ 30, 6 } } }}, .sheet);
}

/// A sheet on z = 0 between one free-form curve and the straight line back from its end to its
/// start, which lies on its left.
pub fn curveSheet(allocator: std.mem.Allocator, tol: Tolerance, curve: nurbs.Curve, diag: *Diagnostics) !Body {
    var b = try primitives.Builder.init(allocator, tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const range = curve.domain();
    const start = try b.vertex(curve.eval(range.t0));
    const end = try b.vertex(curve.eval(range.t1));
    const ref = try b.body.geometry.addNurbsCurve(allocator, curve);
    const edges = [2]sew.EdgeSpec{ .{ .start = start, .end = end, .curve = ref, .t0 = range.t0, .t1 = range.t1 }, try b.straight(end, start) };
    const plane = try b.plane(geometry.Frame.world, &.{});
    const box = curve.bounds(range.t0, range.t1);
    return b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = box.min[0..2].*, .max = box.max[0..2].* } }}, .sheet);
}

/// A sheet on z = 0 of the shape of a C, between radii of about 1 and 2 and open to the right:
/// its whole outline but the opening's lower side is one spline, most of its parameter spent on
/// the inner side, which it runs along clockwise.
pub fn cSheet(allocator: std.mem.Allocator, tol: Tolerance, diag: *Diagnostics) !Body {
    const inner = 40;
    const outer = 8;
    const degree = 3;
    const spans = inner + outer - degree;
    const gap = 0.2;
    const sweep = 2 * std.math.pi - 2 * gap;
    var b = try primitives.Builder.init(allocator, tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    var points: [inner + outer]vec.Vec4 = undefined;
    for (&points, 0..) |*q, i| {
        const r: f64 = if (i < inner) 1 else 2;
        const along = if (i < inner) 1 - @as(f64, @floatFromInt(i)) / (inner - 1) else @as(f64, @floatFromInt(i - inner)) / (outer - 1);
        q.* = .{ r * @cos(gap + sweep * along), r * @sin(gap + sweep * along), 0, 1 };
    }
    var knots: [points.len + degree + 1]f64 = undefined;
    for (&knots, 0..) |*t, i| t.* = @floatFromInt(@min(@max(i, degree), points.len) - degree);
    const from = try b.vertex(vec.project4(points[0]));
    const to = try b.vertex(vec.project4(points[points.len - 1]));
    const spline = try b.body.geometry.addNurbsCurve(allocator, .{ .degree = degree, .knots = &knots, .points = &points });
    const edges = [2]sew.EdgeSpec{
        .{ .start = from, .end = to, .curve = spline, .t0 = 0, .t1 = spans },
        try b.straight(to, from),
    };
    const plane = try b.plane(geometry.Frame.world, &.{});
    return b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ -2, -2 }, .max = .{ 2, 2 } } }}, .sheet);
}

/// A sheet of two faces either side of the circle of radius `r` about `c`: the piece of the disc its
/// chord cuts off over the angles `inner`, and a piece of the ring round it, to twice the radius,
/// over `outer`, each counter-clockwise from its first. Where the two share angles nothing lies
/// between them, and no edge of either says so. The outer starting at an end of the inner, they
/// share that vertex.
pub fn eitherSide(allocator: std.mem.Allocator, tol: Tolerance, c: Vec2, r: f64, inner: [2]f64, outer: [2]f64, diag: *Diagnostics) diagnostics.Error!Body {
    var b = try primitives.Builder.init(allocator, tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const circle = b.interner.circle(allocator, &b.body.geometry, .{ .c = .{ c[0], c[1], 0 }, .x = vec.X3, .y = vec.Y3, .r = r }) catch |e| return b.fail(e);
    const plane = try b.plane(geometry.Frame.world, &.{});
    const on = struct {
        fn on(from: Vec2, radius: f64, angle: f64) vec.Vec3 {
            return .{ from[0] + radius * @cos(angle), from[1] + radius * @sin(angle), 0 };
        }
    }.on;
    const in_from = try b.vertex(on(c, r, inner[0]));
    const in_to = try b.vertex(on(c, r, inner[1]));
    const out_from = if (outer[0] == inner[1]) in_to else if (outer[0] == inner[0]) in_from else try b.vertex(on(c, r, outer[0]));
    const out_to = try b.vertex(on(c, r, outer[1]));
    const far_from = try b.vertex(on(c, 2 * r, outer[0]));
    const far_to = try b.vertex(on(c, 2 * r, outer[1]));
    const segment = [_]sew.EdgeSpec{ .{ .start = in_from, .end = in_to, .curve = circle, .t0 = inner[0], .t1 = inner[1] }, try b.straight(in_to, in_from) };
    const ring = [_]sew.EdgeSpec{ .{ .start = out_to, .end = out_from, .curve = circle, .t0 = outer[0], .t1 = outer[1], .forward = false }, try b.straight(out_from, far_from), try b.straight(far_from, far_to), try b.straight(far_to, out_to) };
    const box: geometry.Box2 = .{ .min = .{ c[0] - 2 * r, c[1] - 2 * r }, .max = .{ c[0] + 2 * r, c[1] + 2 * r } };
    return b.finish(&.{ .{ .surface = plane, .loops = &.{.{ .edges = &segment }}, .uv_box = box }, .{ .surface = plane, .loops = &.{.{ .edges = &ring }}, .uv_box = box } }, .sheet);
}
