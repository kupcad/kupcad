//! Every producer's output passes the checker at its highest level (MILESTONES, checks for
//! closing M4; research/brepkit-booleans.md, idea 7): each public function that hands out
//! a body (the list source_test.zig's "Producers" test holds closed, `EXERCISED`) run on a
//! small case under the test moves, in place, turned, mirrored and far out, its bodies
//! graded by `check.run` at `.global`. The source test shows each reaches its closing
//! steps; this shows the bodies they let through are sound.

const std = @import("std");
const testing = std.testing;
const talloc = @import("test_alloc.zig");
const vec = @import("math/vec.zig");
const mat = @import("math/mat.zig");
const Tolerance = @import("tolerance.zig").Tolerance;
const diagnostics = @import("diagnostics.zig");
const body_mod = @import("topology/body.zig");
const check = @import("topology/check.zig");
const primitives = @import("construct/primitives.zig");
const hull = @import("construct/hull.zig");
const sweep = @import("construct/sweep.zig");
const transform = @import("construct/transform.zig");
const decompose = @import("construct/decompose.zig");
const pipeline = @import("boolean/pipeline.zig");
const trim = @import("boolean/trim.zig");
const section = @import("boolean/section.zig");
const sketch_boolean = @import("sketch/boolean.zig");
const sketch_hull = @import("sketch/hull.zig");
const offset = @import("sketch/offset.zig");
const overlay = @import("sketch/overlay.zig");
const body_json = @import("io/body_json.zig");
const test_moves = @import("test_moves.zig");
const beside = @import("topology/beside.zig");
const Body = body_mod.Body;
const Vec3 = vec.Vec3;
const Vec2 = vec.Vec2;
const Affine = mat.Affine;
const Diagnostics = diagnostics.Diagnostics;

const tol = Tolerance.fromZone(1e-5);

/// The producers the tests here run, as source_test.zig's `PRODUCERS` names them: the
/// source test fails on a producer missing here. The builders' `finish` and
/// `finishWithVoids` run under every builder (`box`, the revolved ring with a void), and
/// the overlay's sheet `build` under every sketch operation.
pub const EXERCISED = [_][]const u8{
    "construct/primitives.zig:finish",          "construct/primitives.zig:finishWithVoids",
    "construct/primitives.zig:box",             "construct/primitives.zig:cylinder",
    "construct/primitives.zig:sphere",          "construct/primitives.zig:cone",
    "construct/primitives.zig:torus",           "construct/primitives.zig:polygon",
    "construct/primitives.zig:square",          "construct/primitives.zig:circle",
    "construct/primitives.zig:polygonsEvenOdd", "construct/primitives.zig:outlines",
    "construct/primitives.zig:polyhedron",      "construct/hull.zig:hull",
    "construct/hull.zig:hullOf",                "construct/sweep.zig:extrude",
    "construct/sweep.zig:revolve",              "construct/transform.zig:transform",
    "boolean/pipeline.zig:boolean",             "boolean/pipeline.zig:chain",
    "boolean/trim.zig:trimByPlane",             "boolean/trim.zig:splitByPlane",
    "boolean/section.zig:slice",                "sketch/boolean.zig:boolean",
    "sketch/boolean.zig:evenOdd",               "sketch/boolean.zig:evenOddEdges",
    "sketch/boolean.zig:build",                 "sketch/hull.zig:hull",
    "sketch/offset.zig:offset",                 "construct/decompose.zig:decompose",
    "io/body_json.zig:load",                    "topology/body.zig:init",
    "topology/body.zig:empty",                  "topology/body.zig:clone",
    "topology/beside.zig:place",                "topology/extract.zig:of",
};

/// The moves of a sketch in z = 0: the test moves that keep the plane and its facing (all
/// but the mirror in z), far out within it.
const PLANE_MOVES = planeMoves();
/// The test moves' index of the mirror in z.
const MIRROR_Z = 5;

fn planeMoves() [test_moves.MOVES.len - 1]test_moves.Move {
    const all = test_moves.movesAt(.{ 3e5, -3e5, 0 });
    var out: [all.len - 1]test_moves.Move = undefined;
    var k: usize = 0;
    for (all, 0..) |m, i| {
        if (i == MIRROR_Z) continue;
        out[k] = m;
        k += 1;
    }
    return out;
}

/// `body` graded by the checker at `.global`, its first finding printed on a failure.
fn expectGraded(body: *const Body, what: []const u8, move: []const u8) !void {
    var report = try check.run(talloc.allocator(), body, .global);
    defer report.deinit(talloc.allocator());
    if (report.first()) |f| {
        std.debug.print("{s}, {s}: {t} at {any}, {e} against {e}\n", .{ what, move, f.code, f.entity, f.measured, f.threshold });
        return error.TestUnexpectedResult;
    }
}

/// `body` moved by `move`.
fn moved(body: *const Body, move: *const Affine, diag: *Diagnostics) !Body {
    return transform.transform(talloc.allocator(), body, move, .{}, diag);
}

/// A 2D point moved by a plane move.
fn moved2(move: *const Affine, p: Vec2) Vec2 {
    const q = move.point(.{ p[0], p[1], 0 });
    return .{ q[0], q[1] };
}

test "producers: the primitives, the empty body and a body read back or cloned pass the checker at its highest level" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var made: [9]Body = .{
        try primitives.box(allocator, tol, 1, 2, 3, false, &diag),
        try primitives.cylinder(allocator, tol, 1, 2, true, &diag),
        try primitives.sphere(allocator, tol, 1, &diag),
        try primitives.cone(allocator, tol, 1, 0.5, 2, false, &diag),
        try primitives.torus(allocator, tol, 3, 1, &diag),
        try primitives.square(allocator, tol, 2, 1, true, &diag),
        try primitives.circle(allocator, tol, 1, &diag),
        Body.empty(allocator, tol),
        Body.init(allocator, tol),
    };
    defer for (&made) |*b| b.deinit();
    for (&made, 0..) |*b, k| {
        errdefer std.debug.print("primitive {d}\n", .{k});
        try expectGraded(b, "a primitive", "in place");
    }
    for (test_moves.MOVES) |move| {
        var box = try moved(&made[0], &move.affine, &diag);
        defer box.deinit();
        var copy = try box.clone(allocator);
        defer copy.deinit();
        try expectGraded(&copy, "clone", move.name);
        var first: [1]u32 = undefined;
        var placed = try beside.place(allocator, &.{&box}, box.tol, &first);
        defer placed.deinit();
        try expectGraded(&placed, "place", move.name);
        const text = try body_json.dump(allocator, &box);
        defer allocator.free(text);
        var read = try body_json.load(allocator, text);
        defer read.deinit();
        try expectGraded(&read, "load", move.name);
    }
}

test "producers: the sketch builders, sketch booleans, hull and offset pass the checker at its highest level, turned, mirrored and far out" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const ell = [_]Vec2{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 }, .{ 1, 2 }, .{ 0, 2 } };
    const hole = [_]Vec2{ .{ 0.25, 0.25 }, .{ 0.75, 0.25 }, .{ 0.75, 0.75 }, .{ 0.25, 0.75 } };
    for (PLANE_MOVES) |move| {
        errdefer std.debug.print("{s}\n", .{move.name});
        const m = &move.affine;
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        var outline: [ell.len]Vec2 = undefined;
        for (&outline, ell) |*q, p| q.* = moved2(m, p);
        var inner: [hole.len]Vec2 = undefined;
        for (&inner, hole) |*q, p| q.* = moved2(m, p);
        // A rounded slot: two lines and two half circles
        const c0 = moved2(m, .{ 0, 0 });
        const c1 = moved2(m, .{ 3, 0 });
        // A mirror turns an arc the other way round
        const ccw = !move.mirrored;
        const slot = [_]overlay.InputEdge{
            .{ .a = moved2(m, .{ 0, -1 }), .b = moved2(m, .{ 3, -1 }) },
            .{ .a = moved2(m, .{ 3, -1 }), .b = moved2(m, .{ 3, 1 }), .arc = .{ .c = c1, .r = 1, .ccw = ccw } },
            .{ .a = moved2(m, .{ 3, 1 }), .b = moved2(m, .{ 0, 1 }) },
            .{ .a = moved2(m, .{ 0, 1 }), .b = moved2(m, .{ 0, -1 }), .arc = .{ .c = c0, .r = 1, .ccw = ccw } },
        };
        var sheets: [5]Body = .{
            try primitives.polygon(allocator, tol, &outline, &diag),
            try primitives.polygonsEvenOdd(allocator, tol, &.{ &outline, &inner }, &diag),
            try primitives.outlines(allocator, tol, &.{&slot}, &diag),
            try sketch_boolean.evenOdd(allocator, tol, &.{ &outline, &inner }, &diag),
            try sketch_boolean.evenOddEdges(allocator, tol, &.{&slot}, &diag),
        };
        defer for (&sheets) |*s| s.deinit();
        for (&sheets) |*s| try expectGraded(s, "a sketch builder", move.name);
        for ([_]sketch_boolean.Op{ .@"union", .difference, .intersection }) |op| {
            var result = try sketch_boolean.boolean(allocator, &.{ &sheets[0], &sheets[2] }, op, .{}, &diag);
            defer result.deinit();
            try expectGraded(&result, "sketch boolean", move.name);
        }
        var hulled = try sketch_hull.hull(allocator, &.{ &sheets[0], &sheets[2] }, .{}, &diag);
        defer hulled.deinit();
        try expectGraded(&hulled, "sketch hull", move.name);
        for ([_]offset.Join{ .round, .miter, .bevel, .square }) |join| for ([_]f64{ 0.2, -0.2 }) |delta| {
            var grown = try offset.offset(allocator, &sheets[1], delta, join, 2, .{}, &diag);
            defer grown.deinit();
            try expectGraded(&grown, "offset", move.name);
        };
        var prism = try sweep.extrude(allocator, &sheets[1], .{ 0, 0, 1.5 }, .{}, &diag);
        defer prism.deinit();
        try expectGraded(&prism, "extrude", move.name);
    }
}

/// The tetrahedron's corners and its triangles wound outward.
const TETRA = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
const TETRA_FACES = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 0, 3, 2 }, .{ 1, 2, 3 } };

test "producers: the solid makers, the booleans, trims, slices and parts pass the checker at its highest level under every test move" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    for (test_moves.MOVES) |move| {
        errdefer std.debug.print("{s}\n", .{move.name});
        const m = &move.affine;
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        // The polyhedron and the hull of moved points, a mirror winding the triangles back
        var corners: [TETRA.len]Vec3 = undefined;
        for (&corners, TETRA) |*q, p| q.* = m.point(p);
        var faces = TETRA_FACES;
        if (move.mirrored) for (&faces) |*f| std.mem.swap(u32, &f[1], &f[2]);
        var tetra = try primitives.polyhedron(allocator, tol, &corners, &faces, &diag);
        defer tetra.deinit();
        try expectGraded(&tetra, "polyhedron", move.name);
        var cloud: [TETRA.len + 2]Vec3 = undefined;
        for (cloud[0..TETRA.len], corners) |*q, p| q.* = p;
        cloud[TETRA.len] = m.point(.{ 0.2, 0.2, 0.2 });
        cloud[TETRA.len + 1] = m.point(.{ 1, 1, 1 });
        var hulled = try hull.hull(allocator, tol, &cloud, &diag);
        defer hulled.deinit();
        try expectGraded(&hulled, "hull", move.name);
        // A ring with a void: a square with a hole stood up off the axis, revolved
        const outer = [_]Vec2{ .{ 1, 0 }, .{ 5, 0 }, .{ 5, 4 }, .{ 1, 4 } };
        const hole = [_]Vec2{ .{ 2, 1 }, .{ 4, 1 }, .{ 4, 3 }, .{ 2, 3 } };
        var flat = try primitives.polygonsEvenOdd(allocator, tol, &.{ &outer, &hole }, &diag);
        defer flat.deinit();
        var profile = try moved(&flat, &m.compose(&Affine.rotate(vec.X3, std.math.pi / 2.0)), &diag);
        defer profile.deinit();
        // The profile lies on the side of the axis its normal and the axis give (`z × n`),
        // a turn that a mirror reverses: a mirrored case is revolved about the axis reversed
        const axis_point = m.point(vec.ZERO3);
        const axis = vec.scale(vec.sub(m.point(vec.Z3), axis_point), if (move.mirrored) -1 else 1);
        for ([_]f64{ 2 * std.math.pi, std.math.pi / 2.0 }) |angle| {
            var ring = try sweep.revolve(allocator, &profile, axis_point, axis, angle, .{}, &diag);
            defer ring.deinit();
            try expectGraded(&ring, "revolve", move.name);
        }
        // Booleans of two boxes overlapping, and a chain of three
        var unit = try primitives.box(allocator, tol, 1, 1, 1, false, &diag);
        defer unit.deinit();
        var a = try moved(&unit, m, &diag);
        defer a.deinit();
        try expectGraded(&a, "transform", move.name);
        var b = try moved(&unit, &m.compose(&Affine.translate(.{ 0.5, 0.25, 0.125 })), &diag);
        defer b.deinit();
        var c = try moved(&unit, &m.compose(&Affine.translate(.{ -0.5, 0.5, 0.25 })), &diag);
        defer c.deinit();
        for ([_]pipeline.Op{ .@"union", .difference, .intersection }) |op| {
            var result = try pipeline.boolean(allocator, &a, &b, op, .{}, &diag, null);
            defer result.deinit();
            try expectGraded(&result, "boolean", move.name);
            var chained = try pipeline.chain(allocator, &.{ &a, &b, &c }, op, .{}, &diag, null);
            defer chained.deinit();
            try expectGraded(&chained, "chain", move.name);
        }
        // Trimmed and split by a slanted plane through the union, and sliced across it
        var joined = try pipeline.boolean(allocator, &a, &b, .@"union", .{}, &diag, null);
        defer joined.deinit();
        const normal = vec.sub(m.point(.{ 1, 2, 3 }), m.point(vec.ZERO3));
        const through = m.point(.{ 0.75, 0.5, 0.5 });
        var trimmed = try trim.trimByPlane(allocator, &joined, normal, vec.dot(vec.normalized(normal).?, through), .{}, &diag, null);
        defer trimmed.deinit();
        try expectGraded(&trimmed, "trimByPlane", move.name);
        var halves = try trim.splitByPlane(allocator, &joined, normal, vec.dot(vec.normalized(normal).?, through), .{}, &diag);
        defer for (&halves) |*h| h.deinit();
        for (&halves) |*h| try expectGraded(h, "splitByPlane", move.name);
        // A slice across z, where the move keeps z an axis
        const up = vec.sub(m.point(vec.Z3), m.point(vec.ZERO3));
        if (@abs(up[2]) == 1) {
            var level = try section.slice(allocator, &joined, m.point(.{ 0.5, 0.5, 0.5 })[2], .{}, &diag);
            defer level.deinit();
            try expectGraded(&level, "slice", move.name);
        }
        // The parts of two boxes apart
        var far_box = try moved(&unit, &m.compose(&Affine.translate(.{ 3, 0, 0 })), &diag);
        defer far_box.deinit();
        var pair = try pipeline.boolean(allocator, &a, &far_box, .@"union", .{}, &diag, null);
        defer pair.deinit();
        const parts = try decompose.decompose(allocator, &pair, .{}, &diag);
        defer {
            for (parts) |*p| p.deinit();
            allocator.free(parts);
        }
        try testing.expectEqual(@as(usize, 2), parts.len);
        for (parts) |*p| try expectGraded(p, "decompose", move.name);
    }
}
