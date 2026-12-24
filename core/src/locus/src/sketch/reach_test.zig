//! A circle whose reach (`Circle.coordinateReach`) passes the scale guard while
//! its vertices stay near the origin (find lh): a shallow cap of a huge radius, in a sketch
//! union, an extrusion of it and a revolve about a far axis. Each ends as the correct
//! result, both operands kept, or refused `too_large_for_tolerance`; never one operand
//! silently lost, and no solid made holding such a circle. The operand was lost by the
//! order of the cap's arc and its chord about their shared end (`overlay.orderAbout`), not
//! by the guard: the small caps under it are here too, through every boolean, with exact
//! areas.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const curves = @import("../geometry/curves.zig");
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
const ray_crossing = @import("../math/ray_crossing.zig");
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
/// The small caps' turns, fewer: each runs every boolean.
const LH_SMALL_TURNS: usize = 20;
/// The boxes beside a small cap, their corners in its half widths, and their side.
const LH_SMALL_AT = [_]Vec2{ .{ 0.1, -0.3 }, .{ 0.3, 0.1 }, .{ -0.5, 0.05 } };
const LH_SMALL_SIDE: f64 = 0.1;
/// How many roundings of the coordinates, by the boundary's length, an area may be off by.
const LH_ROUNDINGS: f64 = 4;
/// The sweep of the arcs leaving a vertex the opposite ways.
const LH_ARC_SWEEP: f64 = 0.01;
/// The three curves about one vertex, each leaving it along one line: two long ones the one
/// way (their bends and lengths; the second within the zone of its chord), and a short side
/// the other way.
const LH_LONG_BENDS = [_]f64{ 1.8307879935944682e-5, 1e-4 };
const LH_LONG_REACHES = [_]f64{ 311.19777128336466, 60 };
const LH_MIDDLE_BENDS = [_]f64{ 0, 8.13042560756501e-7, -8.13042560756501e-7 };
const LH_MIDDLE_REACHES = [_]f64{ 5.5911230810960415, 9 };
const LH_SHORT_BENDS = [_]f64{ 0, -1.2083485276931274e-4, 1.2083485276931274e-4 };
const LH_SHORT_REACHES = [_]f64{ 0.01910597070901022, 0.5 };
/// Their turns, and how far over their line the two operands reach.
const LH_VERTEX_TURNS: usize = 8;
const LH_VERTEX_TURN: f64 = 0.7;
const LH_VERTEX_HEIGHT: f64 = 2;
/// The caps on a box's top turned by quarters: their radii and half widths, how far the
/// box goes past the cap's end (short of it, the box's side cuts the arc under the zone
/// off its chord, near it, or well over), and the placements' offsets.
const LN_RADII = [_]f64{ 8576.35816322898, 1e5, 1e6 };
const LN_HALVES = [_]f64{ 1.083064150935577, 3, 10 };
const LN_OVERHANGS = [_]f64{ -0.5, -0.05, -0.02, -0.002, 0, 0.002, 0.05, 1.5 };
const LN_AT = [_]Vec2{ .{ 0, 0 }, .{ 3, -7 }, .{ -40.1, 13.7 } };
/// How far the box goes past the cap's other end, and its height.
const LN_PAST: f64 = 2.7265873983008213;
const LN_DEEP: f64 = 1.6837887575874917;
/// Where the small shapes of the guard's one rule stand: each coordinate within it, the
/// distance from the origin past it.
const LH_CORNER: Vec2 = .{ 8e6, 8e6 };
/// How far under and over the guard a circle's reach is put.
const LH_HAIR: f64 = 1e-9;
/// A cylinder's radius and height, wide enough that the two add past the guard high up.
const LH_WIDE: f64 = 2e5;
const LH_TALL: f64 = 10;
/// The box beside the cap: its corner, width and height.
const LH_BOX_AT: Vec2 = .{ 3, 10 };
const LH_BOX_W: f64 = 0.2;
const LH_BOX_H: f64 = 1;

const LhFrame = struct { turn: f64, mirrored: bool, at: Vec2 = .{ 0, 0 } };

fn lhPlace(frame: LhFrame, p: Vec2) Vec2 {
    const x = if (frame.mirrored) -p[0] else p[0];
    return .{ frame.at[0] + @cos(frame.turn) * x - @sin(frame.turn) * p[1], frame.at[1] + @sin(frame.turn) * x + @cos(frame.turn) * p[1] };
}

fn lhCap(r: f64, frame: LhFrame, diag: *Diagnostics) !Body {
    return lhCapOf(r, LH_HALF, frame, diag);
}

/// The cap of radius `r`, centre (0, −r), top at the origin, ends at x = ±`half`, placed
/// by `frame`.
fn lhCapOf(r: f64, half: f64, frame: LhFrame, diag: *Diagnostics) !Body {
    return lhCapOn(r, half, .{ .chord = -lhSagitta(r, half), .up = true }, frame, diag);
}

/// How high the arc of radius `r` over a chord of half width `half` bows.
fn lhSagitta(r: f64, half: f64) f64 {
    return half * half / (r + @sqrt(r * r - half * half));
}

/// The cap of radius `r` on the chord from (−`half`, `on.chord`) to (`half`, `on.chord`),
/// bowing up or down, placed by `frame`.
fn lhCapOn(r: f64, half: f64, on: struct { chord: f64, up: bool }, frame: LhFrame, diag: *Diagnostics) !Body {
    const a = lhPlace(frame, .{ half, on.chord });
    const b = lhPlace(frame, .{ -half, on.chord });
    const depth = r - lhSagitta(r, half);
    // A mirror turns a counter-clockwise arc clockwise, and so does bowing down
    const cap = [_]primitives.OutlineEdge{
        .{ .a = a, .b = b, .arc = .{ .c = lhPlace(frame, .{ 0, if (on.up) on.chord - depth else on.chord + depth }), .r = r, .ccw = on.up != frame.mirrored } },
        .{ .a = b, .b = a },
    };
    return primitives.outlines(talloc.allocator(), tol, &.{&cap}, diag);
}

/// The exact area of a cap of radius `r` and half width `half`.
fn lhCapArea(r: f64, half: f64) f64 {
    return r * r / 2 * curves.segmentTerm(2 * std.math.asin(half / r));
}

/// Whether `body` passes the checker and its area is `want`, to the rounding of
/// coordinates of size `size` along a boundary `around` long; else printed.
fn lhExact(body: *const Body, want: f64, size: f64, around: f64, what: []const u8, r: f64, half: f64, frame: LhFrame) !bool {
    const got = if (body.isEmpty()) 0 else try areaOf(body);
    const ok = try lhChecked(body);
    const off = @abs(got - want) / (std.math.floatEps(f64) * size * around);
    if (ok and off <= LH_ROUNDINGS) return true;
    std.debug.print("{s} r {e} half {d} {any}: area {e}, want {e}, {d} roundings off, checked {}\n", .{ what, r, half, frame, got, want, off, ok });
    return false;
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
        // A cap within the guard, its union with a box beside it is too
        var made = try boolean.boolean(talloc.allocator(), &.{ &cap, &box }, .@"union", .{}, &diag);
        defer made.deinit();
        if (!try lhExact(&made, lhCapArea(r, LH_HALF) + LH_BOX_W * LH_BOX_H, 2 * r, 4 * LH_HALF, "union", r, LH_HALF, frame)) failed += 1;
    };
    try testing.expectEqual(0, failed);
}

/// A made body is valid only where each of its circles reaches no further than the scale
/// guard allows (zone / `SCALE_GUARD`). A body past it, or failing the checker, is printed.
fn lhSolidMade(body: *const Body, what: []const u8, r: f64, frame: LhFrame) !bool {
    var reach: f64 = 0;
    for (body.edges.items) |e| {
        if (e.flags.tombstone) continue;
        switch (body.geometry.curve(e.curve)) {
            .circle => |c| reach = @max(reach, c.coordinateReach()),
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
            if (e != error.InvalidInput) return e;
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

test "sketch booleans: a small cap of a large radius within the scale guard with a box beside it, its twin across the chord and a cap of half the radius on the chord have exact areas, in every turn and mirror (find lh)" {
    // The arc stands off its chord at the order's sample by less than the sample's
    // rounding: ordered by its bend, which points back to the chord, the cap was walked
    // inside out by the ray from the box and the box was lost, 44 of 100 at radius 1e6;
    // the twins' and the two radii's arcs, sharing both ends, were ordered so too
    talloc.begin();
    defer talloc.end();
    const Pair = struct { what: []const u8, a: *const Body, b: *const Body, op: boolean.Op, want: f64 };
    var failed: usize = 0;
    for (LH_SMALL_RADII) |r| for (LH_SAGITTAS) |sagitta| for ([_]bool{ false, true }) |mirrored| for (0..LH_SMALL_TURNS) |k| {
        const frame: LhFrame = .{ .turn = 2 * LH_STEP * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        const half = @sqrt(2 * r * sagitta);
        const box_area = LH_SMALL_SIDE * LH_SMALL_SIDE;
        const area = lhCapArea(r, half);
        const taller = lhCapArea(r / 2, half);
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var cap = try lhCapOn(r, half, .{ .chord = 0, .up = true }, frame, &diag);
        defer cap.deinit();
        var twin = try lhCapOn(r, half, .{ .chord = 0, .up = false }, frame, &diag);
        defer twin.deinit();
        var tall = try lhCapOn(r / 2, half, .{ .chord = 0, .up = true }, frame, &diag);
        defer tall.deinit();
        var boxes: [LH_SMALL_AT.len]Body = undefined;
        for (LH_SMALL_AT, &boxes) |at, *box| box.* = try lhBoxOf(.{ at[0] * half, at[1] * half }, LH_SMALL_SIDE, LH_SMALL_SIDE, frame, &diag);
        defer for (&boxes) |*box| box.deinit();
        const pairs = [_]Pair{
            .{ .what = "twins' union", .a = &cap, .b = &twin, .op = .@"union", .want = 2 * area },
            .{ .what = "twins' difference", .a = &cap, .b = &twin, .op = .difference, .want = area },
            .{ .what = "twins' intersection", .a = &cap, .b = &twin, .op = .intersection, .want = 0 },
            .{ .what = "two radii's union", .a = &cap, .b = &tall, .op = .@"union", .want = taller },
            .{ .what = "two radii's difference", .a = &tall, .b = &cap, .op = .difference, .want = taller - area },
            .{ .what = "two radii's intersection", .a = &cap, .b = &tall, .op = .intersection, .want = area },
            .{ .what = "box's union 0", .a = &cap, .b = &boxes[0], .op = .@"union", .want = area + box_area },
            .{ .what = "box's union 1", .a = &cap, .b = &boxes[1], .op = .@"union", .want = area + box_area },
            .{ .what = "box's union 2", .a = &cap, .b = &boxes[2], .op = .@"union", .want = area + box_area },
            .{ .what = "box's difference", .a = &cap, .b = &boxes[0], .op = .difference, .want = area },
            .{ .what = "box's less the cap", .a = &boxes[1], .b = &cap, .op = .difference, .want = box_area },
            .{ .what = "box's intersection", .a = &cap, .b = &boxes[2], .op = .intersection, .want = 0 },
        };
        for (pairs) |pair| {
            var made = boolean.boolean(talloc.allocator(), &.{ pair.a, pair.b }, pair.op, .{}, &diag) catch |e| {
                if (e == error.OutOfMemory) return e;
                std.debug.print("{s} r {e} half {d} {any}: {s} {s}\n", .{ pair.what, r, half, frame, @errorName(e), @tagName(diag.first().?.code) });
                failed += 1;
                continue;
            };
            defer made.deinit();
            if (!try lhExact(&made, pair.want, 2 * r, 8 * half, pair.what, r, half, frame)) failed += 1;
        }
    };
    try testing.expectEqual(0, failed);
}

test "sketch booleans: a small cap of a large radius whose chord lies on a longer side joins it, bites it and fills its own bite with exact areas, in every turn and mirror (find lh)" {
    // At the chord's ends the arc leaves the side's rest the opposite way to within its
    // sample's rounding, and the chord apart from both: read straight on from the rest,
    // the three had no one order and 9 turns of 10 were refused at the tolerance
    talloc.begin();
    defer talloc.end();
    const Pair = struct { what: []const u8, a: *const Body, b: *const Body, op: boolean.Op, want: f64 };
    var failed: usize = 0;
    for (LH_SMALL_RADII) |r| for (LH_SAGITTAS) |sagitta| for ([_]bool{ false, true }) |mirrored| for (0..LH_SMALL_TURNS) |k| {
        const frame: LhFrame = .{ .turn = 2 * LH_STEP * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        const half = @sqrt(2 * r * sagitta);
        const area = lhCapArea(r, half);
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var cap = try lhCapOn(r, half, .{ .chord = 0, .up = true }, frame, &diag);
        defer cap.deinit();
        // The chord on the lower box's top and on the upper one's bottom, half of it
        // longer either side
        var under = try lhBoxOf(.{ -1.5 * half, -half }, 3 * half, half, frame, &diag);
        defer under.deinit();
        var over = try lhBoxOf(.{ -1.5 * half, 0 }, 3 * half, half, frame, &diag);
        defer over.deinit();
        const box = 3 * half * half;
        const pairs = [_]Pair{
            .{ .what = "side's union", .a = &under, .b = &cap, .op = .@"union", .want = box + area },
            .{ .what = "side's union, the cap first", .a = &cap, .b = &under, .op = .@"union", .want = box + area },
            .{ .what = "side's bite", .a = &over, .b = &cap, .op = .difference, .want = box - area },
            .{ .what = "side's intersection", .a = &over, .b = &cap, .op = .intersection, .want = area },
            .{ .what = "side's touch", .a = &under, .b = &cap, .op = .intersection, .want = 0 },
            .{ .what = "side's own part", .a = &over, .b = &cap, .op = .@"union", .want = box },
        };
        for (pairs) |pair| {
            var made = boolean.boolean(talloc.allocator(), &.{ pair.a, pair.b }, pair.op, .{}, &diag) catch |e| {
                if (e == error.OutOfMemory) return e;
                std.debug.print("{s} r {e} half {d} {any}: {s} {s}\n", .{ pair.what, r, half, frame, @errorName(e), @tagName(diag.first().?.code) });
                failed += 1;
                continue;
            };
            defer made.deinit();
            if (!try lhExact(&made, pair.want, 2 * r, 16 * half, pair.what, r, half, frame)) failed += 1;
        }
    };
    try testing.expectEqual(0, failed);
}

test "order about a vertex: curves leaving the opposite ways along one line are opposite, and where one bends off it told by its bend (find lh)" {
    // Two arcs of `r` leaving (0, 0) to the east and to the west, each bending up or down,
    // and lines either way
    const Leaves = struct {
        fn arc(r: f64, east: bool, up: bool) overlay.Leaving {
            const x: f64 = if (east) LH_ARC_SWEEP else -LH_ARC_SWEEP;
            const y: f64 = if (up) 1 else -1;
            const end: Vec2 = .{ r * @sin(x), y * r * (1 - @cos(x)) };
            return overlay.leaving(.{ 0, 0 }, end, .{ .c = .{ 0, y * r }, .r = r, .ccw = east == up }, tol.zone);
        }
        fn line(east: bool, length: f64) overlay.Leaving {
            return overlay.leaving(.{ 0, 0 }, .{ if (east) length else -length, 0 }, null, tol.zone);
        }
    };
    const v: Vec2 = .{ 0, 0 };
    // A straight continuation
    try testing.expectEqual(overlay.Turn.along_opposite, overlay.orderAbout(v, Leaves.line(true, 70), Leaves.line(false, 50)));
    for ([_]f64{ 1e3, 1e5, 1e6, 4.9e6 }) |r| {
        // An S of two arcs turns nowhere: opposite as far as they go
        try testing.expectEqual(overlay.Turn.along_opposite, overlay.orderAbout(v, Leaves.arc(r, true, true), Leaves.arc(r, false, false)));
        // Both bending up, the west one is under a half turn counter-clockwise of the east
        // one; both down, over it; and a line against either alike
        try testing.expectEqual(overlay.Turn.ccw, overlay.orderAbout(v, Leaves.arc(r, true, true), Leaves.arc(r, false, true)));
        try testing.expectEqual(overlay.Turn.cw, overlay.orderAbout(v, Leaves.arc(r, true, false), Leaves.arc(r, false, false)));
        try testing.expectEqual(overlay.Turn.ccw, overlay.orderAbout(v, Leaves.line(true, 70), Leaves.arc(r, false, true)));
        try testing.expectEqual(overlay.Turn.cw, overlay.orderAbout(v, Leaves.line(true, 70), Leaves.arc(r, false, false)));
        // A line as far as which the arc stays within the zone of it (0.6 of it) says no side
        const near = @sqrt(1.2 * r * tol.zone);
        try testing.expectEqual(overlay.Turn.along_opposite, overlay.orderAbout(v, Leaves.line(true, near), Leaves.arc(r, false, true)));
        try testing.expectEqual(overlay.Turn.along_opposite, overlay.orderAbout(v, Leaves.arc(r, false, true), Leaves.line(true, near)));
        // All six about one vertex have one order, from the east line round
        const ls = [_]overlay.Leaving{ Leaves.line(true, 70), Leaves.arc(r, false, false), Leaves.arc(r, true, true), Leaves.line(false, 50), Leaves.arc(r, true, false), Leaves.arc(r, false, true) };
        var order: [ls.len]u32 = undefined;
        try overlay.sortAbout(testing.allocator, v, &ls, &order);
        try testing.expectEqual([ls.len]u32{ 0, 2, 5, 3, 1, 4 }, order);
    }
}

/// The height over its chord, at `x` from the chord's middle, of the arc of radius `r` over
/// a chord of half width `half`.
fn lnHeight(r: f64, half: f64, x: f64) f64 {
    return (half - x) * (half + x) / (@sqrt(r * r - x * x) + @sqrt(r * r - half * half));
}

/// The area between the chord of a cap of radius `r` and half width `half`, centred on
/// x = 0, and its arc from x = `from` to `to`: the trapezium of the arc's heights there and
/// the segment past it.
fn lnUnder(r: f64, half: f64, from: f64, to: f64) f64 {
    if (to <= from) return 0;
    const swept = std.math.asin(to / r) - std.math.asin(from / r);
    return (lnHeight(r, half, from) + lnHeight(r, half, to)) / 2 * (to - from) + r * r / 2 * curves.segmentTerm(swept);
}

test "sketch booleans: a shallow cap on a box's top, turned by quarters whose computed sines leave the top level to a rounding, joins it, bites it and meets it with exact areas (find ln)" {
    // The box ending short of the cap leaves the cap's tip past it, one piece with its
    // chord; a hole's ray from the tip met the arc, whose welded end is off its circle,
    // on the circle west of the tip
    talloc.begin();
    defer talloc.end();
    var failed: usize = 0;
    for (LN_RADII) |r| for (LN_HALVES) |half| for (LN_OVERHANGS) |over| for (LN_AT) |at| for ([_]bool{ false, true }) |up| for ([_]bool{ false, true }) |mirrored| for (0..5) |quarter| {
        const frame: LhFrame = .{ .turn = @as(f64, @floatFromInt(quarter)) * std.math.pi / 2.0, .mirrored = mirrored, .at = at };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const right = half + over;
        var box = try lhBoxOf(.{ -half - LN_PAST, -LN_DEEP }, right + half + LN_PAST, LN_DEEP, frame, &diag);
        defer box.deinit();
        // A cap no higher than the least feature is refused, and is no case here
        if (lhSagitta(r, half) <= tol.xsect) continue;
        var cap = try lhCapOn(r, half, .{ .chord = 0, .up = up }, frame, &diag);
        defer cap.deinit();
        const area_box = (right + half + LN_PAST) * LN_DEEP;
        const area_cap = lnUnder(r, half, -half, half);
        const both = if (up) 0 else lnUnder(r, half, -half, @min(right, half));
        const cases = [_]struct { op: boolean.Op, a: *const Body, b: *const Body, want: f64 }{
            .{ .op = .@"union", .a = &box, .b = &cap, .want = area_box + area_cap - both },
            .{ .op = .@"union", .a = &cap, .b = &box, .want = area_box + area_cap - both },
            .{ .op = .difference, .a = &box, .b = &cap, .want = area_box - both },
            .{ .op = .difference, .a = &cap, .b = &box, .want = area_cap - both },
            .{ .op = .intersection, .a = &box, .b = &cap, .want = both },
        };
        for (cases) |case| {
            var made = boolean.boolean(talloc.allocator(), &.{ case.a, case.b }, case.op, .{}, &diag) catch |e| {
                if (e == error.OutOfMemory) return e;
                // The box's side cut within the least feature's length of its corner: too
                // short an edge, refused in every frame alike
                const rise = lnHeight(r, half, right);
                if (case.op != .@"union" and !up and right < half and rise > tol.zone and rise <= tol.xsect and diag.first().?.code == .edge_too_short) {
                    diag.clear();
                    continue;
                }
                std.debug.print("{s} r {d} half {d} over {d} up {} {any}: {s} {s}\n", .{ @tagName(case.op), r, half, over, up, frame, @errorName(e), @tagName(diag.first().?.code) });
                diag.clear();
                failed += 1;
                continue;
            };
            defer made.deinit();
            const got = if (made.isEmpty()) 0 else try areaOf(&made);
            // The tip within the zone of its chord is left out: the zone along the cap
            if (!try lhChecked(&made) or @abs(got - case.want) > tol.zone * 2 * half) {
                std.debug.print("{s} r {d} half {d} over {d} up {} {any}: {d} for {d}\n", .{ @tagName(case.op), r, half, over, up, frame, got, case.want });
                failed += 1;
            }
        }
    };
    try testing.expectEqual(0, failed);
}

test "nesting: a ray level with an arc's end that stands off its circle meets the arc at that end, never on the circle past it (find ln)" {
    // A box's side meets a cap's arc 6e-6 off the chord's line, welded to the box's corner
    // on the line: the arc from the corner, 0.05 along the chord, to the chord's other end.
    // On its circle it would cross the line at the chord's first end
    const r: f64 = 8576.35816322898;
    const half: f64 = 1.083064150935577;
    const short: f64 = 1.033064150935577;
    const depth = @sqrt((r - half) * (r + half));
    for ([_]f64{ 6e-18, 1e-12 }) |hair| for ([_]f64{ 1, -1 }) |east| for ([_]f64{ 1, -1 }) |up| for ([_]bool{ false, true }) |back| {
        const corner: Vec2 = .{ short * east, 0 };
        const far: Vec2 = .{ -half * east, 0 };
        const arc: overlay.Arc = .{ .c = .{ 0, -depth * up }, .r = r, .ccw = ((east > 0) == (up > 0)) != back };
        const a = if (back) far else corner;
        const b = if (back) corner else far;
        // A hair to the side the arc bows to: both ends met, or neither, from past them
        // either way, and one from between them; the containment queries' count, by the
        // arc's radii to its ends, alike
        for ([_]f64{ -5, -1.09, 1.04, 1.08, 5, -1.08, 0, 1.03 }, 0..) |x, i| {
            const p: Vec2 = .{ x * east, hair * up };
            try testing.expectEqual(i >= 5, overlay.arcCrossings(a, b, arc, p));
            try testing.expectEqual(i >= 5, ray_crossing.arc(a, b, arc.c, arc.r, arc.ccw, p));
        }
    };
}

/// A curve leaving (0, 0) along the x axis, east or west, rising by `bend·x²/2` to nothing
/// of the second order: an arc of radius `1/|bend|`, or a line; its end at x = ±`reach`.
const LhRising = struct {
    bend: f64,
    reach: f64,
    east: bool,

    fn end(self: LhRising) Vec2 {
        const x = if (self.east) self.reach else -self.reach;
        if (self.bend == 0) return .{ x, 0 };
        const r = 1 / @abs(self.bend);
        const rise = lhSagitta(r, self.reach);
        return .{ x, if (self.bend > 0) rise else -rise };
    }

    /// Its arc from (0, 0), or to it where `back`, placed by `frame`; null for a line.
    fn arc(self: LhRising, back: bool, frame: LhFrame) ?overlay.Arc {
        if (self.bend == 0) return null;
        const ccw = (self.bend > 0) == self.east;
        return .{ .c = lhPlace(frame, .{ 0, 1 / self.bend }), .r = 1 / @abs(self.bend), .ccw = (ccw != back) != frame.mirrored };
    }

    /// The area under it, over the x axis, from (0, 0) as far as `reach`: the triangle to
    /// its point there less the segment past that chord.
    fn under(self: LhRising, reach: f64) f64 {
        if (self.bend == 0) return 0;
        const r = 1 / @abs(self.bend);
        const area = reach * lhSagitta(r, reach) / 2 - r * r / 2 * curves.segmentTerm(std.math.asin(reach / r));
        return if (self.bend > 0) area else -area;
    }
};

/// The sheet over `west` and `east`, two curves leaving (0, 0), and under
/// y = `LH_VERTEX_HEIGHT`, placed by `frame`.
fn lhOver(west: LhRising, east: LhRising, frame: LhFrame, diag: *Diagnostics) !Body {
    const v = lhPlace(frame, .{ 0, 0 });
    const a = lhPlace(frame, east.end());
    const b = lhPlace(frame, .{ east.end()[0], LH_VERTEX_HEIGHT });
    const c = lhPlace(frame, .{ west.end()[0], LH_VERTEX_HEIGHT });
    const d = lhPlace(frame, west.end());
    const outline = [_]primitives.OutlineEdge{
        .{ .a = v, .b = a, .arc = east.arc(false, frame) },
        .{ .a = a, .b = b },
        .{ .a = b, .b = c },
        .{ .a = c, .b = d },
        .{ .a = d, .b = v, .arc = west.arc(true, frame) },
    };
    return primitives.outlines(talloc.allocator(), tol, &.{&outline}, diag);
}

test "sketch booleans: two sheets on one short side, their longer curves leaving its end the opposite way one over the other, keep both operands in every turn and mirror (find lh)" {
    // The short side's sample stands under the zone off both curves' lines, and one of the
    // two is read as its chord: with a side for each pair there the three had an order no
    // reading denied and that was false, and the union lost an operand (790.17 for 806.37)
    talloc.begin();
    defer talloc.end();
    var failed: usize = 0;
    for (LH_LONG_BENDS, LH_LONG_REACHES) |long_bend, long_reach| for (LH_MIDDLE_BENDS) |middle_bend| for (LH_MIDDLE_REACHES) |middle_reach| for (LH_SHORT_BENDS) |short_bend| for (LH_SHORT_REACHES) |short_reach| for ([_]bool{ false, true }) |mirrored| for (0..LH_VERTEX_TURNS) |k| {
        const frame: LhFrame = .{ .turn = LH_VERTEX_TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        const long: LhRising = .{ .bend = long_bend, .reach = long_reach, .east = false };
        const middle: LhRising = .{ .bend = middle_bend, .reach = middle_reach, .east = false };
        const short: LhRising = .{ .bend = short_bend, .reach = short_reach, .east = true };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var a = try lhOver(long, short, frame, &diag);
        defer a.deinit();
        var b = try lhOver(middle, short, frame, &diag);
        defer b.deinit();
        // The long curve is the higher as far as the middle one goes
        const east = short_reach * LH_VERTEX_HEIGHT - short.under(short_reach);
        const area_a = long_reach * LH_VERTEX_HEIGHT - long.under(long_reach) + east;
        const area_b = middle_reach * LH_VERTEX_HEIGHT - middle.under(middle_reach) + east;
        const both = middle_reach * LH_VERTEX_HEIGHT - long.under(middle_reach) + east;
        const cases = [_]struct { op: boolean.Op, a: *const Body, b: *const Body, want: f64 }{
            .{ .op = .@"union", .a = &a, .b = &b, .want = area_a + area_b - both },
            .{ .op = .difference, .a = &a, .b = &b, .want = area_a - both },
            .{ .op = .difference, .a = &b, .b = &a, .want = area_b - both },
            .{ .op = .intersection, .a = &a, .b = &b, .want = both },
        };
        for (cases) |case| {
            var made = boolean.boolean(talloc.allocator(), &.{ case.a, case.b }, case.op, .{}, &diag) catch |e| {
                if (e == error.OutOfMemory) return e;
                std.debug.print("{s} {any} {any} {any} {any}: {s} {s}\n", .{ @tagName(case.op), long, middle, short, frame, @errorName(e), @tagName(diag.first().?.code) });
                failed += 1;
                continue;
            };
            defer made.deinit();
            const got = if (made.isEmpty()) 0 else try areaOf(&made);
            // Curves within the zone of each other are one: the zone along what they share
            const slack = tol.zone * (middle_reach + short_reach);
            if (!try lhChecked(&made) or @abs(got - case.want) > slack) {
                std.debug.print("{s} {any} {any} {any} {any}: {d} for {d}\n", .{ @tagName(case.op), long, middle, short, frame, got, case.want });
                failed += 1;
            }
        }
    };
    try testing.expectEqual(0, failed);
}

test "order about a vertex: a curve leaving the opposite way of two others, over their line first and then under it, is opposite both, and the three are refused or in their true order (find lh)" {
    // `c` bows up to the zone to one side of the line it leaves by and ends past the zone to
    // the other; `a` and `b` leave the other way, `a` under `b` as far as they go, one read as
    // its chord. Told by the first side past the zone alone, `c` parted from `a` on the one
    // side and from `b` on the other, and the order was `a` past `b`
    const Leaves = struct {
        /// Leaving (0, 0) at `angle` off the x axis, bending by `bend` to the left
        fn at(turn: f64, west: bool, angle: f64, bend: f64, length: f64) overlay.Leaving {
            const way = turn + angle + if (west) @as(f64, std.math.pi) else 0;
            if (bend == 0) return overlay.leaving(.{ 0, 0 }, .{ length * @cos(way), length * @sin(way) }, null, tol.zone);
            const r = 1 / @abs(bend);
            const left: f64 = if (bend > 0) 1 else -1;
            const c: Vec2 = .{ -left * r * @sin(way), left * r * @cos(way) };
            const chord = 2 * r * @sin(length / (2 * r));
            const along = way + bend * length / 2;
            return overlay.leaving(.{ 0, 0 }, .{ chord * @cos(along), chord * @sin(along) }, .{ .c = c, .r = r, .ccw = bend > 0 }, tol.zone);
        }
    };
    const Triple = struct { c: [3]f64, a: [3]f64, b: [3]f64 };
    const triples = [_]Triple{
        .{ .c = .{ 4.422527767779575e-6, -1.1784295370886836e-6, 37.04484764315515 }, .a = .{ -1.4593752542225424e-6, 7.789336681110664e-8, 27.63681963162818 }, .b = .{ -1.1519991487595027e-6, 1.2530894669453826e-7, 28.140159271156204 } },
        .{ .c = .{ -1.473679450677356e-4, 9.733336414044233e-4, 1.0134744973008114 }, .a = .{ 1.4132401760758092e-6, -1.2859151025904913e-4, 0.8350288312570847 }, .b = .{ 3.657137126549567e-5, -1.2608489667211437e-4, 0.7032130579196488 } },
        .{ .c = .{ 1.8863522890619105e-3, -0.1263539478393857, 0.08141586405286932 }, .a = .{ -3.9111106068968475e-4, 0.028268852491346353, 0.05064889755079107 }, .b = .{ -3.5552317610496476e-4, 0.06359056932309412, 0.04260376243637702 } },
    };
    for (triples) |triple| for ([_]f64{ 1, -1 }) |mirror| for (0..LH_TURNS) |k| {
        const turn = LH_STEP * @as(f64, @floatFromInt(k));
        const c = Leaves.at(turn, false, mirror * triple.c[0], mirror * triple.c[1], triple.c[2]);
        const a = Leaves.at(turn, true, mirror * triple.a[0], mirror * triple.a[1], triple.a[2]);
        const b = Leaves.at(turn, true, mirror * triple.b[0], mirror * triple.b[1], triple.b[2]);
        var order: [3]u32 = undefined;
        overlay.sortAbout(testing.allocator, .{ 0, 0 }, &.{ c, a, b }, &order) catch |e| {
            try testing.expectEqual(error.AtTolerance, e);
            continue;
        };
        try testing.expectEqual(if (mirror > 0) [3]u32{ 0, 1, 2 } else .{ 0, 2, 1 }, order);
    };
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
    // The centre's share of the reach, its largest coordinate's: none, some, half, most
    for ([_]f64{ 0, 0.3, 0.5, 0.9 }) |share| for ([_]f64{ -LH_HAIR, LH_HAIR }) |hair| {
        const reach = guard * (1 + hair);
        const at = vec.scale(Vec3{ 0.5, -1, 1 }, share * reach);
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
    try testing.expectError(error.InvalidInput, transform.transform(talloc.allocator(), &cap, &place, .{}, &diag));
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

/// The circle of radius 1 about `at`, two half arcs.
fn lhDisc(at: Vec2, diag: *Diagnostics) !Body {
    const a: Vec2 = .{ at[0] + 1, at[1] };
    const b: Vec2 = .{ at[0] - 1, at[1] };
    const arc: primitives.OutlineArc = .{ .c = at, .r = 1, .ccw = true };
    return primitives.outlines(talloc.allocator(), tol, &.{&.{ .{ .a = a, .b = b, .arc = arc }, .{ .a = b, .b = a, .arc = arc } }}, diag);
}

test "scale guard: a disc, a cylinder and a square whose coordinates are each within it are made and moved alike, their distance from the origin past it (find lh)" {
    // The guard reads a vertex by its largest coordinate; a circle read by its centre's
    // length was refused where the square was made
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const frame: LhFrame = .{ .turn = 0, .mirrored = false };
    const there = Affine.translate(.{ LH_CORNER[0], LH_CORNER[1], 0 });
    const shapes = [2]struct { built: Body, origin: Body, area: f64 }{
        .{ .built = try lhDisc(LH_CORNER, &diag), .origin = try primitives.circle(allocator, tol, 1, &diag), .area = std.math.pi },
        .{ .built = try lhBoxOf(LH_CORNER, 1, 1, frame, &diag), .origin = try lhBoxOf(.{ 0, 0 }, 1, 1, frame, &diag), .area = 1 },
    };
    defer for (shapes) |shape| {
        var built = shape.built;
        built.deinit();
        var origin = shape.origin;
        origin.deinit();
    };
    for (shapes, [_][]const u8{ "disc", "square" }) |shape, what| {
        try testing.expect(try lhExact(&shape.built, shape.area, LH_CORNER[0], 8, what, 1, 1, frame));
        var moved = try transform.transform(allocator, &shape.origin, &there, .{}, &diag);
        defer moved.deinit();
        try testing.expect(try lhExact(&moved, shape.area, LH_CORNER[0], 8, what, 1, 1, frame));
        // The prism over it: the disc's a cylinder
        var prism = try sweep.extrude(allocator, &shape.built, .{ 0, 0, 1 }, .{}, &diag);
        defer prism.deinit();
        try testing.expect(try lhSolidMade(&prism, what, 1, frame));
    }
    var cylinder = try primitives.cylinder(allocator, tol, 1, 1, false, &diag);
    defer cylinder.deinit();
    var moved = try transform.transform(allocator, &cylinder, &there, .{}, &diag);
    defer moved.deinit();
    try testing.expect(try lhSolidMade(&moved, "cylinder", 1, frame));
    // One rule: past it by a coordinate, each is refused as the other
    const past = Affine.translate(.{ 1e7, 0, 0 });
    for (shapes) |shape| {
        try testing.expectError(error.InvalidInput, transform.transform(allocator, &shape.origin, &past, .{}, &diag));
        try testing.expectEqual(.too_large_for_tolerance, diag.first().?.code);
    }
}

test "scale guard: a cylinder high up its own axis is made where a box as wide is, its radius no part of its height, and refused where a point of it passes the guard (find lh)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const frame: LhFrame = .{ .turn = 0, .mirrored = false };
    var wide = try primitives.cylinder(allocator, tol, LH_WIDE, LH_TALL, false, &diag);
    defer wide.deinit();
    var square = try lhBoxOf(.{ -LH_WIDE, -LH_WIDE }, 2 * LH_WIDE, 2 * LH_WIDE, frame, &diag);
    defer square.deinit();
    var box = try sweep.extrude(allocator, &square, .{ 0, 0, LH_TALL }, .{}, &diag);
    defer box.deinit();
    var thin = try primitives.cylinder(allocator, tol, 1, LH_TALL, false, &diag);
    defer thin.deinit();
    const Case = struct { what: []const u8, body: *const Body, by: Vec3, made: bool };
    for ([_]Case{
        .{ .what = "cylinder", .body = &wide, .by = .{ 0, 0, 9.9e6 }, .made = true },
        .{ .what = "box", .body = &box, .by = .{ 0, 0, 9.9e6 }, .made = true },
        .{ .what = "thin cylinder", .body = &thin, .by = .{ 0, 0, 9999989.5 }, .made = true },
        // Past it up the axis, and across it by the radius
        .{ .what = "thin cylinder over", .body = &thin, .by = .{ 0, 0, 9999990.5 }, .made = false },
        .{ .what = "cylinder aside", .body = &wide, .by = .{ 9.9e6, 0, 0 }, .made = false },
        .{ .what = "box aside", .body = &box, .by = .{ 9.9e6, 0, 0 }, .made = false },
    }) |case| {
        var moved = transform.transform(allocator, case.body, &Affine.translate(case.by), .{}, &diag) catch |e| {
            if (e == error.OutOfMemory) return e;
            if (case.made) std.debug.print("{s}: {s}\n", .{ case.what, @errorName(e) });
            try testing.expect(!case.made);
            try testing.expectEqual(error.InvalidInput, e);
            try testing.expectEqual(.too_large_for_tolerance, diag.first().?.code);
            diag.clear();
            continue;
        };
        defer moved.deinit();
        try testing.expect(case.made and try lhChecked(&moved));
    }
}
