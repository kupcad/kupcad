//! A circle whose reach (its centre's length and its radius) passes the scale guard while
//! its vertices stay near the origin (find lh): a shallow cap of a huge radius, in a sketch
//! union, an extrusion of it and a revolve about a far axis. Each ends as the correct
//! result, both operands kept, or refused `too_large_for_tolerance`; never one operand
//! silently lost, and no solid made holding such a circle. The operand was lost by the
//! order of the cap's arc and its chord about their shared end (`overlay.orderAbout`), not
//! by the guard: the small caps under it are here too.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const Body = @import("../topology/body.zig").Body;
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const transform = @import("../construct/transform.zig");
const boolean = @import("boolean.zig");
const overlay = @import("overlay.zig");
const offset = @import("offset.zig");
const Interner = @import("../spatial/intern.zig").Interner;
const Geometry = @import("../geometry/arena.zig").Geometry;
const Affine = @import("../math/mat.zig").Affine;
const check = @import("../topology/check.zig");
const test_helpers = @import("../test_helpers.zig");
const areaOf = test_helpers.areaOf;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

const tol = Tolerance.fromZone(1e-5);
/// The caps' radii: under the scale guard's 1e7 at reach 1e7 (5e6), past it (6e6 to 9.9e6),
/// and past it by the radius alone (2e7).
const LH_RADII = [_]f64{ 5e6, 6e6, 7e6, 9.9e6, 2e7 };
/// The turns of the family: `LH_TURNS` steps of `LH_STEP`.
const LH_TURNS: usize = 40;
const LH_STEP: f64 = 0.157;
/// The extrusions' turns, fewer.
const LH_SOLID_TURNS: usize = 8;
/// The cap's half width: its ends at x = ±`LH_HALF`, its top at the origin.
const LH_HALF: f64 = 1e3;
/// The small caps' radii, all within the guard: from where none was lost (3e5) up.
const LH_SMALL_RADII = [_]f64{ 1e5, 3e5, 5e5, 1e6, 3e6, 4.9e6 };
/// The small caps' heights: from just past the minimum feature size (2e-5) up.
const LH_SAGITTAS = [_]f64{ 2.5e-5, 1e-4, 2e-3, 1e-2 };
/// The boxes beside a small cap, their corners in its half widths, and their side.
const LH_SMALL_AT = [_]Vec2{ .{ 0.1, -0.3 }, .{ 0.3, 0.1 }, .{ -0.5, 0.05 } };
const LH_SMALL_SIDE: f64 = 0.1;
/// How far under and over the guard a circle's reach is put.
const LH_HAIR: f64 = 1e-9;
/// The box beside the cap: its corner, width and height.
const LH_BOX_AT: Vec2 = .{ 3, 10 };
const LH_BOX_W: f64 = 0.2;
const LH_BOX_H: f64 = 1;
/// How close a made union's area (or volume) is to the sum of its operands': well under
/// the box's (its loss would be 0.2).
const LH_CLOSE: f64 = 0.02;

const LhFrame = struct { turn: f64, mirrored: bool };

fn lhPlace(frame: LhFrame, p: Vec2) Vec2 {
    const x = if (frame.mirrored) -p[0] else p[0];
    return .{ @cos(frame.turn) * x - @sin(frame.turn) * p[1], @sin(frame.turn) * x + @cos(frame.turn) * p[1] };
}

fn lhCap(r: f64, frame: LhFrame, diag: *Diagnostics) !Body {
    return lhCapOf(r, LH_HALF, frame, diag);
}

/// The cap of radius `r`, centre (0, −r), top at the origin, ends at x = ±`half`, placed
/// by `frame`.
fn lhCapOf(r: f64, half: f64, frame: LhFrame, diag: *Diagnostics) !Body {
    const y = -half * half / (r + @sqrt(r * r - half * half));
    const a = lhPlace(frame, .{ half, y });
    const b = lhPlace(frame, .{ -half, y });
    // A mirror turns a counter-clockwise arc clockwise
    const cap = [_]primitives.OutlineEdge{
        .{ .a = a, .b = b, .arc = .{ .c = lhPlace(frame, .{ 0, -r }), .r = r, .ccw = !frame.mirrored } },
        .{ .a = b, .b = a },
    };
    return primitives.outlines(talloc.allocator(), tol, &.{&cap}, diag);
}

fn lhBox(frame: LhFrame, diag: *Diagnostics) !Body {
    return lhBoxOf(LH_BOX_AT, LH_BOX_W, LH_BOX_H, frame, diag);
}

fn lhBoxOf(o: Vec2, w: f64, h: f64, frame: LhFrame, diag: *Diagnostics) !Body {
    const corners = [4]Vec2{ o, .{ o[0] + w, o[1] }, .{ o[0] + w, o[1] + h }, .{ o[0], o[1] + h } };
    var placed: [4]Vec2 = undefined;
    for (corners, &placed) |c, *q| q.* = lhPlace(frame, c);
    return primitives.polygon(talloc.allocator(), tol, &placed, diag);
}

/// Whether `diag` holds the scale guard's refusal; any other refusal is printed.
fn lhTooLarge(diag: *const Diagnostics, what: []const u8, r: f64, frame: LhFrame) bool {
    const f = diag.first().?;
    if (f.code == .too_large_for_tolerance) return true;
    std.debug.print("{s} r {e} {any}: refused {s} '{s}'\n", .{ what, r, frame, @tagName(f.code), f.label });
    return false;
}

/// A made body passes the checker.
fn lhChecked(body: *const Body) !bool {
    var report = try check.run(talloc.allocator(), body, .global);
    defer report.deinit(talloc.allocator());
    return report.ok();
}

test "sketch union: a shallow cap whose circle reaches past the scale guard and a box beside it keep both or are refused too large, in every turn and mirror (find lh)" {
    // At radius 6e6 the circle's centre and radius each pass the interner's guard on their
    // own while their sum, how far the circle's points are computed from, does not; the
    // union came back as the cap alone in 7 of 40 turns (19 of 40 at 7e6 to 9.9e6)
    talloc.begin();
    defer talloc.end();
    var failed: usize = 0;
    for (LH_RADII) |r| for ([_]bool{ false, true }) |mirrored| for (0..LH_TURNS) |k| {
        const frame: LhFrame = .{ .turn = LH_STEP * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var cap = lhCap(r, frame, &diag) catch |e| {
            if (e != error.InvalidInput) return e;
            if (!lhTooLarge(&diag, "cap", r, frame)) failed += 1;
            continue;
        };
        defer cap.deinit();
        var box = try lhBox(frame, &diag);
        defer box.deinit();
        var made = boolean.boolean(talloc.allocator(), &.{ &cap, &box }, .@"union", .{}, &diag) catch |e| {
            if (e == error.OutOfMemory or e == error.NotValid) return e;
            if (!lhTooLarge(&diag, "union", r, frame)) failed += 1;
            continue;
        };
        defer made.deinit();
        const want = (try areaOf(&cap)) + LH_BOX_W * LH_BOX_H;
        const got = try areaOf(&made);
        const ok = try lhChecked(&made);
        if (ok and @abs(got - want) <= LH_CLOSE) continue;
        std.debug.print("union r {e} {any}: area {d}, want {d}, checked {}\n", .{ r, frame, got, want, ok });
        failed += 1;
    };
    try testing.expectEqual(0, failed);
}

/// A made body is valid only where each of its circles reaches no further than the scale
/// guard allows (zone / `SCALE_GUARD`): its centre's length and its radius, how far from
/// the origin its points are computed. A body past it, or failing the checker, is printed.
fn lhSolidMade(body: *const Body, what: []const u8, r: f64, frame: LhFrame) !bool {
    var reach: f64 = 0;
    for (body.edges.items) |e| {
        if (e.flags.tombstone) continue;
        switch (body.geometry.curve(e.curve)) {
            .circle => |c| reach = @max(reach, vec.length(c.c) + c.r),
            .line, .ellipse, .nurbs => {},
        }
    }
    const ok = try lhChecked(body);
    if (ok and reach <= tol.zone / diagnostics.SCALE_GUARD) return true;
    std.debug.print("{s} r {e} {any}: made, circles' reach {e}, checked {}\n", .{ what, r, frame, reach, ok });
    return false;
}

test "extrusion: the cap whose circle reaches past the scale guard is refused too large or made within it, in every turn and mirror (find lh)" {
    // A solid boolean of curved operands is not implemented yet: the extrusion is where a
    // circle past the guard reaches the solids
    talloc.begin();
    defer talloc.end();
    var failed: usize = 0;
    for (LH_RADII) |r| for ([_]bool{ false, true }) |mirrored| for (0..LH_SOLID_TURNS) |k| {
        const frame: LhFrame = .{ .turn = 5 * LH_STEP * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = lhCap(r, frame, &diag) catch |e| {
            if (e != error.InvalidInput) return e;
            if (!lhTooLarge(&diag, "cap", r, frame)) failed += 1;
            continue;
        };
        defer sheet.deinit();
        var solid = sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 1 }, .{}, &diag) catch |e| {
            if (e == error.OutOfMemory) return e;
            if (!lhTooLarge(&diag, "extrude", r, frame)) failed += 1;
            continue;
        };
        defer solid.deinit();
        if (!try lhSolidMade(&solid, "extrude", r, frame)) failed += 1;
    };
    try testing.expectEqual(0, failed);
}

test "revolve about a far axis by a small angle: circles whose reach passes the scale guard, their vertices near the origin, are refused too large or made within it (find lh)" {
    // A unit square on the sketch's plane, turned about the line y = −r along −x (the
    // square on its positive side) by an angle that sweeps it `LH_HALF` out: its vertices
    // stay within about `LH_HALF` of the origin, its circles' centres on the axis, r from
    // the origin, their radii r and more
    talloc.begin();
    defer talloc.end();
    const frame: LhFrame = .{ .turn = 0, .mirrored = false };
    var failed: usize = 0;
    for (LH_RADII) |r| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = try primitives.polygon(talloc.allocator(), tol, &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }, &diag);
        defer sheet.deinit();
        var solid = sweep.revolve(talloc.allocator(), &sheet, .{ 0, -r, 0 }, .{ -1, 0, 0 }, LH_HALF / r, .{}, &diag) catch |e| {
            if (e != error.InvalidInput) return e;
            if (!lhTooLarge(&diag, "revolve", r, frame)) failed += 1;
            continue;
        };
        defer solid.deinit();
        if (!try lhSolidMade(&solid, "revolve", r, frame)) failed += 1;
    }
    try testing.expectEqual(0, failed);
}

test "sketch union: a small cap of a large radius within the scale guard and a box beside it keep both, in every turn and mirror (find lh)" {
    // The arc stands off its chord at the order's sample by less than the sample's
    // rounding: ordered by its bend, which points back to the chord, the cap was walked
    // inside out by the ray from the box and the box was lost, 44 of 100 at radius 1e6
    talloc.begin();
    defer talloc.end();
    var failed: usize = 0;
    for (LH_SMALL_RADII) |r| for (LH_SAGITTAS) |sagitta| for ([_]bool{ false, true }) |mirrored| for (0..LH_TURNS) |k| {
        const frame: LhFrame = .{ .turn = LH_STEP * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        const half = @sqrt(2 * r * sagitta);
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var cap = try lhCapOf(r, half, frame, &diag);
        defer cap.deinit();
        for (LH_SMALL_AT) |at| {
            var box = try lhBoxOf(.{ at[0] * half, at[1] * half }, LH_SMALL_SIDE, LH_SMALL_SIDE, frame, &diag);
            defer box.deinit();
            var made = try boolean.boolean(talloc.allocator(), &.{ &cap, &box }, .@"union", .{}, &diag);
            defer made.deinit();
            const area = LH_SMALL_SIDE * LH_SMALL_SIDE;
            const want = (try areaOf(&cap)) + area;
            const got = try areaOf(&made);
            const ok = try lhChecked(&made);
            if (ok and @abs(got - want) <= area / 10) continue;
            std.debug.print("small cap r {e} sagitta {e} box {any} {any}: area {d}, want {d}, checked {}\n", .{ r, sagitta, at, frame, got, want, ok });
            failed += 1;
        }
    };
    try testing.expectEqual(0, failed);
}

test "order about a vertex: a shallow arc leaves its chord on the side it bows to, either way round, wherever its bend is under its sample's rounding (find lh)" {
    for (LH_SMALL_RADII) |r| for (LH_SAGITTAS) |sagitta| for ([_]bool{ false, true }) |ccw| {
        // From (0, 0) to (2·half, 0): counter-clockwise, about a centre above, it bows below
        const half = @sqrt(2 * r * sagitta);
        const height = @sqrt(r * r - half * half);
        const v: Vec2 = .{ 0, 0 };
        const end: Vec2 = .{ 2 * half, 0 };
        const arc = overlay.leaving(v, end, .{ .c = .{ half, if (ccw) height else -height }, .r = r, .ccw = ccw }, tol.zone);
        const chord = overlay.leaving(v, end, null, tol.zone);
        try testing.expectEqual(if (ccw) overlay.Turn.cw else .ccw, overlay.orderAbout(v, chord, arc));
        try testing.expectEqual(if (ccw) overlay.Turn.ccw else .cw, overlay.orderAbout(v, arc, chord));
    };
}

test "interner: a circle is kept with its reach a hair under the scale guard and refused a hair over it, its centre and its radius far within it (find lh)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const guard = tol.zone / diagnostics.SCALE_GUARD;
    // The centre's share of the reach: none, some, half, most
    for ([_]f64{ 0, 0.3, 0.5, 0.9 }) |share| for ([_]f64{ -LH_HAIR, LH_HAIR }) |hair| {
        const reach = guard * (1 + hair);
        const at = vec.scale(vec.normalized(Vec3{ 1, -2, 2 }).?, share * reach);
        var g: Geometry = .{};
        defer g.deinit(allocator);
        var interner = Interner.init(tol);
        defer interner.deinit(allocator);
        const made = interner.circle(allocator, &g, .{ .c = at, .x = vec.X3, .y = vec.Y3, .r = (1 - share) * reach });
        if (hair < 0) _ = try made else try testing.expectError(error.OutOfRange, made);
    };
}

test "move: a cap within the scale guard moved until its circle reaches past it is refused too large, its vertices far within it (find lh)" {
    talloc.begin();
    defer talloc.end();
    const frame: LhFrame = .{ .turn = 0, .mirrored = false };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cap = try lhCap(4e6, frame, &diag);
    defer cap.deinit();
    const place = Affine.translate(.{ 0, -3e6, 0 });
    if (transform.transform(talloc.allocator(), &cap, &place, .{}, &diag)) |made| {
        var body = made;
        body.deinit();
        return error.TestUnexpectedResult;
    } else |e| if (e == error.OutOfMemory) return e;
    try testing.expectEqual(.too_large_for_tolerance, diag.first().?.code);
}

test "offset: a cap within the scale guard grown until its circle reaches past it is refused too large (find lh)" {
    talloc.begin();
    defer talloc.end();
    const frame: LhFrame = .{ .turn = 0, .mirrored = false };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // The circle reaches 9.99e6; 2e4 out, 1.001e7
    var cap = try lhCap(4.995e6, frame, &diag);
    defer cap.deinit();
    try testing.expectError(error.InvalidInput, offset.offset(talloc.allocator(), &cap, 2e4, .round, 2, .{}, &diag));
    try testing.expectEqual(.too_large_for_tolerance, diag.first().?.code);
}
