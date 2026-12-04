//! Overlay cases from the audit of 2026-12-04 (filters against the decisions they guard,
//! first matches among several candidates): arcs' circles and boxes, lens merges, cuts at
//! one foot.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const Body = @import("../topology/body.zig").Body;
const primitives = @import("../construct/primitives.zig");
const transform = @import("../construct/transform.zig");
const mass = @import("../measure/mass.zig");
const boolean = @import("boolean.zig");
const overlap = @import("overlap.zig");
const check = @import("../topology/check.zig");
const Vec2 = vec.Vec2;

const tol = Tolerance.fromZone(1e-5);
const PI = std.math.pi;

const Outcome = struct { made: bool, code: ?diagnostics.Code = null, faces: usize = 0, loops: usize = 0, edges: usize = 0, vertices: usize = 0, area: f64 = 0, checker_ok: bool = false, sheet_rule: ?diagnostics.Code = null };

fn areaOf(body: *const Body) !f64 {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return (try mass.mass(body, .{}, &diag)).area;
}

fn sheetRule(sheet: *const Body) !?diagnostics.Code {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    overlap.check(talloc.allocator(), sheet, &diag) catch |e| {
        if (e == error.OutOfMemory) return e;
        return diag.first().?.code;
    };
    return null;
}

fn outcomeOf(made: *const Body) !Outcome {
    var report = try check.run(talloc.allocator(), made, .global);
    defer report.deinit(talloc.allocator());
    const c = made.counts();
    return .{ .made = true, .faces = c.faces, .loops = c.loops, .edges = c.edges, .vertices = c.vertices, .area = if (made.isEmpty()) 0 else try areaOf(made), .checker_ok = report.ok(), .sheet_rule = try sheetRule(made) };
}

fn booleanOutcome(sheets: []const *const Body, op: boolean.Op) !Outcome {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var made = boolean.boolean(talloc.allocator(), sheets, op, .{}, &diag) catch |e| {
        if (e == error.OutOfMemory) return e;
        return .{ .made = false, .code = diag.first().?.code };
    };
    defer made.deinit();
    return outcomeOf(&made);
}

fn onCircle(c: Vec2, r: f64, angle: f64) Vec2 {
    return .{ c[0] + r * @cos(angle), c[1] + r * @sin(angle) };
}

fn turned(sheet: *const Body, angle: f64, diag: *Diagnostics) !Body {
    return transform.transform(talloc.allocator(), sheet, &mat.Affine.rotate(vec.Z3, angle), .{}, diag);
}

/// A circular segment: the arc about `c` of radius `r` from angle `from` counter-clockwise
/// to `to`, closed by its chord.
fn segment(c: Vec2, r: f64, from: f64, to: f64, diag: *Diagnostics) !Body {
    const a = onCircle(c, r, from);
    const b = onCircle(c, r, to);
    return primitives.outlines(talloc.allocator(), tol, &.{&.{ .{ .a = a, .b = b, .arc = .{ .c = c, .r = r, .ccw = true } }, .{ .a = b, .b = a } }}, diag);
}

test "overlay: an arc whose circle lies 0.9 zones off another input's in centre and in radius keeps its own, and its box holds it; the union is alike in place and turned (audit 2026-12-04, A3 and B2)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const z = tol.zone;
    // A: a segment on the far side of a circle 0.9 zones off B's in centre and in radius
    var a = try segment(.{ 0.9 * z, 0 }, 1 + 0.9 * z, 2.0 * PI / 3.0, 4.0 * PI / 3.0, &diag);
    defer a.deinit();
    // B: a segment of the unit circle from 1e-3 rad to 60°
    var b = try segment(.{ 0, 0 }, 1, 1e-3, PI / 3.0, &diag);
    defer b.deinit();
    // C: a rectangle whose left side is 1.4 zones right of B's own arc
    const x = 1 + 1.4 * z;
    var c = try primitives.polygon(talloc.allocator(), tol, &.{ .{ x, -1 }, .{ 2, -1 }, .{ 2, 1 }, .{ x, 1 } }, &diag);
    defer c.deinit();
    var outcomes: [2]Outcome = undefined;
    var without_a: [2]Outcome = undefined;
    for ([_]f64{ 0, PI / 4.0 }, 0..) |angle, k| {
        var ta = try turned(&a, angle, &diag);
        defer ta.deinit();
        var tb = try turned(&b, angle, &diag);
        defer tb.deinit();
        var tc = try turned(&c, angle, &diag);
        defer tc.deinit();
        outcomes[k] = try booleanOutcome(&.{ &ta, &tb, &tc }, .@"union");
        without_a[k] = try booleanOutcome(&.{ &tb, &tc }, .@"union");
    }
    // B's end 1.4 zones from C's side: refused alike in place and turned, below the
    // minimum feature size (Leo 2026-12-04)
    for (outcomes) |o| try testing.expectEqual(diagnostics.Code.below_feature_size, o.code.?);
    try testing.expectEqual(without_a[0].edges, without_a[1].edges);
}

fn bow(sagitta: f64, from_left: bool) primitives.OutlineEdge {
    const r = (1 + sagitta * sagitta) / (2 * sagitta);
    const c: Vec2 = .{ 0, sagitta - r };
    const p: Vec2 = .{ -1, 0 };
    const q: Vec2 = .{ 1, 0 };
    return if (from_left) .{ .a = p, .b = q, .arc = .{ .c = c, .r = r, .ccw = false } } else .{ .a = q, .b = p, .arc = .{ .c = c, .r = r, .ccw = true } };
}

test "overlay: three arcs over one chord, each within the zone of the next and the outer two not, are one edge on the middle arc, which holds both: a lens and the region over the middle arc either way round alike (audit 2026-12-04, B4)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const z = tol.zone;
    const step = 0.95 * z;
    // A: the lens between the lowest arc and the highest
    var a = try primitives.outlines(talloc.allocator(), tol, &.{&.{ bow(0.5, true), bow(0.5 + 2 * step, false) }}, &diag);
    defer a.deinit();
    // B: the region over the middle arc, up to y = 3
    var b = try primitives.outlines(talloc.allocator(), tol, &.{&.{ bow(0.5 + step, true), .{ .a = .{ 1, 0 }, .b = .{ 1, 3 } }, .{ .a = .{ 1, 3 }, .b = .{ -1, 3 } }, .{ .a = .{ -1, 3 }, .b = .{ -1, 0 } } }}, &diag);
    defer b.deinit();
    var either: [2][2]Outcome = undefined;
    for ([_]boolean.Op{ .intersection, .@"union" }, 0..) |op, i| {
        either[i][0] = try booleanOutcome(&.{ &a, &b }, op);
        either[i][1] = try booleanOutcome(&.{ &b, &a }, op);
    }
    for (either) |pair| {
        try testing.expectEqual(pair[0].made, pair[1].made);
        try testing.expectEqual(pair[0].faces, pair[1].faces);
        try testing.expectEqual(pair[0].edges, pair[1].edges);
    }
}

fn turnedPoints(comptime n: usize, points: [n]Vec2, angle: f64, by: Vec2) [n]Vec2 {
    var out: [n]Vec2 = undefined;
    for (points, &out) |p, *q| q.* = .{ @cos(angle) * p[0] - @sin(angle) * p[1] + by[0], @sin(angle) * p[0] + @cos(angle) * p[1] + by[1] };
    return out;
}

test "overlay: an arc whose end is within the zone inside its circle, and a corner within the zone outside the circle just past that end, cut alike in every frame: the arc's box holds its circle at its ends (audit 2026-12-04, A3)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const z = tol.zone;
    var outcomes: [3][4]Outcome = undefined;
    // How far inside its circle the arc's first end is: nothing, half the zone, 0.9 of it
    for ([_]f64{ 0, 0.5 * z, 0.9 * z }, 0..) |inside, i| {
        const a = onCircle(.{ 0, 0 }, 1 - inside, 1e-3);
        const b_end = onCircle(.{ 0, 0 }, 1, PI / 3.0);
        var b = try primitives.outlines(talloc.allocator(), tol, &.{&.{ .{ .a = a, .b = b_end, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } }, .{ .a = b_end, .b = a } }}, &diag);
        defer b.deinit();
        // A triangle whose corner is half the zone outside the circle, 1e-3 rad past the end
        const v = onCircle(.{ 0, 0 }, 1 + 0.5 * z, 2e-3);
        var c = try primitives.polygon(talloc.allocator(), tol, &.{ v, .{ 2, -1 }, .{ 2, 1 } }, &diag);
        defer c.deinit();
        for ([_]f64{ 0, PI / 2.0, PI / 4.0, 0.3 }, 0..) |angle, k| {
            var tb = try turned(&b, angle, &diag);
            defer tb.deinit();
            var tc = try turned(&c, angle, &diag);
            defer tc.deinit();
            outcomes[i][k] = try booleanOutcome(&.{ &tb, &tc }, .@"union");
        }
    }
    for (outcomes) |row| for (row) |x| {
        try testing.expectEqual(row[0].faces, x.faces);
        try testing.expectEqual(row[0].edges, x.edges);
    };
}

test "overlay: two corners at one foot to rounding along two overlapping collinear sides, within the zone either side, have no order along them and are refused at_tolerance at every turn; feet apart, or corners clear or welded, made (audit 2026-12-04, B3)" {
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    const above = [_]Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } };
    const below = [_]Vec2{ .{ 1, -2 }, .{ 3, -2 }, .{ 3, 0 }, .{ 1, 0 } };
    const steps: usize = 720;
    // The lower tip's foot along the sides from the upper tip's (the one foot, or apart),
    // and how far each tip stands off the sides (within the zone, or clear of it)
    const Variant = struct { apart: f64, off: f64 };
    const variants = [_]Variant{ .{ .apart = 0, .off = 0.9 * z }, .{ .apart = 0.1, .off = 0.9 * z }, .{ .apart = 0, .off = 3 * z }, .{ .apart = 0, .off = 0.4 * z } };
    var refused: [variants.len]usize = @splat(0);
    var unsound: [variants.len]usize = @splat(0);
    for (variants, 0..) |variant, v| {
        const tip_up = [_]Vec2{ .{ 2.3, variant.off }, .{ 2.8, 1 }, .{ 1.8, 1 } };
        const tip_down = [_]Vec2{ .{ 2.3 + variant.apart, -variant.off }, .{ 1.8, -1 }, .{ 2.8, -1 } };
        for (0..steps) |k| {
            const angle = 2.0 * PI * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(steps)) + 1e-3;
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var sheets: [4]Body = undefined;
            var made: usize = 0;
            defer for (sheets[0..made]) |*s| s.deinit();
            inline for (.{ above, below, tip_up, tip_down }) |ring| {
                const placed = turnedPoints(ring.len, ring, angle, .{ 0, 0 });
                sheets[made] = try primitives.polygon(talloc.allocator(), tol, &placed, &diag);
                made += 1;
            }
            const all = try booleanOutcome(&.{ &sheets[0], &sheets[1], &sheets[2], &sheets[3] }, .@"union");
            if (!all.made) {
                try testing.expectEqual(diagnostics.Code.at_tolerance, all.code.?);
                refused[v] += 1;
                continue;
            }
            if (all.faces != 1 or all.loops != 1 or all.edges != 8 or !all.checker_ok or all.sheet_rule != null or @abs(all.area - 20) > 1e-3) {
                unsound[v] += 1;
            }
        }
    }
    try testing.expectEqual(@as(usize, steps), refused[0]);
    for (refused[1..]) |r| try testing.expectEqual(@as(usize, 0), r);
    for (unsound) |u| try testing.expectEqual(@as(usize, 0), u);
}

test "sketch booleans: a triangle's tip outside a square's side, between the zone and twice it refused below the minimum feature size, past twice it made; at every turn, mirrored or not (Leo 2026-12-04)" {
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    const Case = struct { off: f64, refused: bool };
    const cases = [_]Case{ .{ .off = 1.2 * z, .refused = true }, .{ .off = 1.9 * z, .refused = true }, .{ .off = 2.1 * z, .refused = false }, .{ .off = 3 * z, .refused = false } };
    for (cases) |case| for ([_]f64{ 0, PI / 2.0, PI / 4.0, 0.3 }) |angle| for ([_]bool{ false, true }) |mirrored| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const sign: f64 = if (mirrored) -1 else 1;
        var square_pts = [_]Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } };
        var tip_pts = [_]Vec2{ .{ 2, -case.off }, .{ 1, -2 }, .{ 3, -2 } };
        for (&square_pts) |*p| p.* = .{ sign * p[0], p[1] };
        for (&tip_pts) |*p| p.* = .{ sign * p[0], p[1] };
        if (mirrored) {
            std.mem.reverse(Vec2, &square_pts);
            std.mem.reverse(Vec2, &tip_pts);
        }
        var square = try primitives.polygon(talloc.allocator(), tol, &square_pts, &diag);
        defer square.deinit();
        var tip = try primitives.polygon(talloc.allocator(), tol, &tip_pts, &diag);
        defer tip.deinit();
        var a = try turned(&square, angle, &diag);
        defer a.deinit();
        var b = try turned(&tip, angle, &diag);
        defer b.deinit();
        for ([_]boolean.Op{ .@"union", .difference, .intersection }) |op| {
            errdefer std.debug.print("off {e}, turned {d}, mirrored {}, {t}\n", .{ case.off, angle, mirrored, op });
            const got = try booleanOutcome(&.{ &a, &b }, op);
            try testing.expectEqual(!case.refused, got.made);
            if (case.refused) try testing.expectEqual(diagnostics.Code.below_feature_size, got.code.?) else try testing.expect(got.checker_ok);
        }
    };
}
