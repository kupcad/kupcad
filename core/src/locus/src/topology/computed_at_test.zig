//! What a corner was computed at (`types.Vertex.computed_at`, find lp), once per maker and once per
//! carrier: a corner cut on a circle R about, or on a line that long, is off by that size's rounding
//! and says so, and a slice the zone under it, more or less by a share of that, is refused in every
//! turn of the drawing, where it was made in some and empty in others; past it made or empty. A corner
//! given on the same circle is read at the solid's own size (find le). Then the readers other than the
//! slice, the paves and the overlay, asked once the circle is gone.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Affine = @import("../math/mat.zig").Affine;
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const canonical = @import("../geometry/canonical.zig");
const Body = @import("body.zig").Body;
const types = @import("types.zig");
const euler = @import("euler.zig");
const content = @import("content.zig");
const body_json = @import("../io/body_json.zig");
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const hull = @import("../construct/hull.zig");
const transform = @import("../construct/transform.zig");
const pipeline = @import("../boolean/pipeline.zig");
const trim = @import("../boolean/trim.zig");
const section = @import("../boolean/section.zig");
const sketch_boolean = @import("../sketch/boolean.zig");
const sketch_hull = @import("../sketch/hull.zig");
const offset = @import("../sketch/offset.zig");
const InputEdge = @import("../sketch/overlay.zig").InputEdge;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

const tol = Tolerance.fromZone(1e-5);
/// How far the circle's radius or the line's ends are.
const REACHES = [_]f64{ 1e2, 1e4, 1e5 };
/// The drawing's turns, none along an axis.
const TURNS = [_]f64{ 0.167, 1.109, 2.679, 4.249 };
/// Where the corner is along the arc, and where the next one is.
const NEAR: f64 = 0.4;
const FAR: f64 = 1;
/// How much of the reach's rounding the slice is off the zone: within the corner's, whose circle's far
/// side is two radii away; and past it.
const WITHIN: f64 = 0.3;
const PAST: f64 = 6;
/// A corner's size is its circle's reach, two radii, and more by what lies between.
const MOST_REACHES: f64 = 4;
/// What an offset takes the arc in by. Not 0.1: the arc's radial at `FAR` is then 0.1/1e4, the zone,
/// off the strip's side, and is refused as such.
const TAKEN_IN: f64 = 0.12;
/// The scaling of the similar body, and of the stretched one upwards.
const GROWN: f64 = 8;
/// The least radius a chord takes the arc's place at (its bow within the zone).
const FLAT_ENOUGH: f64 = 1e4;
/// The radius of the arc whose chord the paves and the overlay read against a box.
const READER_RADIUS: f64 = 1e4;

const Maker = enum { arc, far_line, far_line_disc, offset_miter, offset_round, offset_bevel, offset_square, hull, hull_chord, slice, revolve, extrude_solids, trim, solid_line, hull_solid, json, similar, stretched, level };

/// A drawing turned about the origin, its y the solid's height.
const Drawn = struct {
    angle: f64,
    c: f64,
    s: f64,

    fn turned(angle: f64) Drawn {
        return .{ .angle = angle, .c = @cos(angle), .s = @sin(angle) };
    }

    fn at(self: Drawn, x: f64, y: f64) Vec2 {
        return .{ x * self.c - y * self.s, x * self.s + y * self.c };
    }

    fn polygon(self: Drawn, points: []const Vec2, diag: *Diagnostics) !Body {
        var out: [8]Vec2 = undefined;
        for (points, 0..) |p, i| out[i] = self.at(p[0], p[1]);
        return primitives.polygon(talloc.allocator(), tol, out[0..points.len], diag);
    }

    /// The disc of radius `r` whose highest point is (0, `top`), its ends off every corner.
    fn disc(self: Drawn, r: f64, top: f64, diag: *Diagnostics) !Body {
        const a = self.at(r, top - r);
        const b = self.at(-r, top - r);
        const c = self.at(0, top - r);
        return primitives.outlines(talloc.allocator(), tol, &.{&.{
            .{ .a = a, .b = b, .arc = .{ .c = c, .r = r, .ccw = true } },
            .{ .a = b, .b = a, .arc = .{ .c = c, .r = r, .ccw = true } },
        }}, diag);
    }

    /// The strip between `x0` and `x1` under the circle of radius `r`, its corners given on it.
    fn capped(self: Drawn, r: f64, x0: f64, x1: f64, diag: *Diagnostics) !Body {
        const p = [4]Vec2{ self.at(x0, -1), self.at(x1, -1), self.at(x1, heightOn(r, x1)), self.at(x0, heightOn(r, x0)) };
        return primitives.outlines(talloc.allocator(), tol, &.{&.{
            .{ .a = p[0], .b = p[1] },
            .{ .a = p[1], .b = p[2] },
            .{ .a = p[2], .b = p[3], .arc = .{ .c = self.at(0, -r), .r = r, .ccw = true } },
            .{ .a = p[3], .b = p[0] },
        }}, diag);
    }

    /// The same strip, cut from the disc: its corners computed.
    fn cut(self: Drawn, r: f64, diag: *Diagnostics) !Body {
        var whole = try self.disc(r, 0, diag);
        defer whole.deinit();
        return self.within(&whole, diag);
    }

    /// `sheet` less all but the strip between `NEAR` and `FAR`.
    fn within(self: Drawn, sheet: *const Body, diag: *Diagnostics) !Body {
        var box = try self.polygon(&.{ .{ NEAR, -1 }, .{ FAR, -1 }, .{ FAR, 1 }, .{ NEAR, 1 } }, diag);
        defer box.deinit();
        return sketch_boolean.boolean(talloc.allocator(), &.{ sheet, &box }, .intersection, .{}, diag);
    }

    /// The side y = -x/10 out to `r`, no end of it as far as the other, all under it.
    fn under(self: Drawn, r: f64, diag: *Diagnostics) !Body {
        return self.polygon(&.{ .{ -r, -r }, .{ 0.7 * r, -r }, .{ 0.7 * r, -0.07 * r }, .{ -r, 0.1 * r } }, diag);
    }

    /// The solid of `sheet` 1 deep, laid so the drawing's y is up.
    fn up(self: Drawn, sheet: *const Body, diag: *Diagnostics) !Body {
        var solid = try sweep.extrude(talloc.allocator(), sheet, vec.Z3, .{}, diag);
        defer solid.deinit();
        return transform.transform(talloc.allocator(), &solid, &self.laid(), .{}, diag);
    }

    fn laid(self: Drawn) Affine {
        return Affine.rotate(vec.X3, std.math.pi / 2.0).compose(&Affine.rotate(vec.Z3, -self.angle));
    }
};

fn vec3Of(p: Vec2) Vec3 {
    return .{ p[0], p[1], 0 };
}

/// How high the circle of radius `r` whose highest point is the origin is at `x`.
fn heightOn(r: f64, x: f64) f64 {
    return -x * x / (@sqrt(r * r - x * x) + r);
}

/// A solid, how high its highest corner is, and how much the size it was computed at has grown.
const Made = struct { body: Body, top: f64, grown: f64 = 1 };

/// The solid whose highest corner `maker` computed at the reach `r`; null where it makes none there.
fn made(maker: Maker, d: Drawn, r: f64, diag: *Diagnostics) !?Made {
    const allocator = talloc.allocator();
    const top = heightOn(r, NEAR);
    switch (maker) {
        .far_line => {
            var side = try d.under(r, diag);
            defer side.deinit();
            var sheet = try d.within(&side, diag);
            defer sheet.deinit();
            return .{ .body = try d.up(&sheet, diag), .top = -NEAR / 10 };
        },
        .far_line_disc => {
            var side = try d.under(r, diag);
            defer side.deinit();
            var disc = try d.disc(1, 1, diag);
            defer disc.deinit();
            var sheet = try sketch_boolean.boolean(allocator, &.{ &side, &disc }, .intersection, .{}, diag);
            defer sheet.deinit();
            return .{ .body = try d.up(&sheet, diag), .top = 0.1 / @sqrt(1.01) };
        },
        .offset_miter, .offset_round, .offset_bevel, .offset_square => {
            var strip = try d.capped(r, NEAR - TAKEN_IN, FAR, diag);
            defer strip.deinit();
            const join: offset.Join = switch (maker) {
                .offset_round => .round,
                .offset_bevel => .bevel,
                .offset_square => .square,
                else => .miter,
            };
            var sheet = try offset.offset(allocator, &strip, -TAKEN_IN, join, offset.LEAST_MITER_LIMIT, .{}, diag);
            defer sheet.deinit();
            return .{ .body = try d.up(&sheet, diag), .top = heightOn(r - TAKEN_IN, NEAR) - TAKEN_IN };
        },
        .solid_line => {
            var side = try d.under(r, diag);
            defer side.deinit();
            var wedge = try d.up(&side, diag);
            defer wedge.deinit();
            var strip = try d.polygon(&.{ .{ NEAR, -1 }, .{ FAR, -1 }, .{ FAR, 1 }, .{ NEAR, 1 } }, diag);
            defer strip.deinit();
            var box = try d.up(&strip, diag);
            defer box.deinit();
            return .{ .body = try pipeline.boolean(allocator, &wedge, &box, .intersection, .{}, diag, null), .top = -NEAR / 10 };
        },
        else => {},
    }
    var sheet = try d.cut(r, diag);
    defer sheet.deinit();
    switch (maker) {
        .arc => return .{ .body = try d.up(&sheet, diag), .top = top },
        .hull => {
            var out = try sketch_hull.hull(allocator, &.{&sheet}, .{}, diag);
            defer out.deinit();
            return .{ .body = try d.up(&out, diag), .top = top };
        },
        .slice => {
            var solid = try sweep.extrude(allocator, &sheet, vec.Z3, .{}, diag);
            defer solid.deinit();
            var out = try section.slice(allocator, &solid, 0.5, .{}, diag);
            defer out.deinit();
            return .{ .body = try d.up(&out, diag), .top = top };
        },
        .revolve => {
            const axis = d.at(0, 1);
            var solid = try sweep.revolve(allocator, &sheet, vec.ZERO3, .{ axis[0], axis[1], 0 }, 1, .{}, diag);
            defer solid.deinit();
            return .{ .body = try transform.transform(allocator, &solid, &d.laid(), .{}, diag), .top = top };
        },
        .json => {
            var solid = try d.up(&sheet, diag);
            defer solid.deinit();
            const text = try body_json.dump(allocator, &solid);
            defer allocator.free(text);
            return .{ .body = try body_json.load(allocator, text), .top = top };
        },
        .similar => {
            var solid = try d.up(&sheet, diag);
            defer solid.deinit();
            return .{ .body = try transform.transform(allocator, &solid, &Affine.scaleBy(@splat(GROWN)), .{}, diag), .top = GROWN * top, .grown = GROWN };
        },
        else => {},
    }
    // The rest are flat-sided: of the strip's chord, the arc's circle gone
    if (r < FLAT_ENOUGH) return null;
    var flat = try sketch_hull.hull(allocator, &.{&sheet}, .{}, diag);
    defer flat.deinit();
    const across = top + (heightOn(r, FAR) - top) * 0.5;
    switch (maker) {
        // Its chord crossed half way: made of a line between two computed corners
        .hull_chord => {
            const middle = (NEAR + FAR) / 2;
            var box = try d.polygon(&.{ .{ middle, -0.9 }, .{ 0.9, -0.9 }, .{ 0.9, 1 }, .{ middle, 1 } }, diag);
            defer box.deinit();
            var out = try sketch_boolean.boolean(allocator, &.{ &flat, &box }, .intersection, .{}, diag);
            defer out.deinit();
            return .{ .body = try d.up(&out, diag), .top = across };
        },
        // Turned about the strip's lower side's line, lying: the top's line, across the axis within
        // the zone, is put level, the corners of it on one value between them
        .level => {
            var solid = try sweep.revolve(allocator, &flat, vec.ZERO3, .{ d.at(0, 1)[0], d.at(0, 1)[1], 0 }, 1, .{}, diag);
            defer solid.deinit();
            for (solid.vertices.items) |v| {
                if (!v.tombstone and vec.dot2(.{ solid.geometry.point(v.point)[0], solid.geometry.point(v.point)[1] }, d.at(0, 1)) > -0.5) try testing.expect(v.computed_at >= r);
            }
            return null;
        },
        else => {},
    }
    var solid = try d.up(&flat, diag);
    defer solid.deinit();
    switch (maker) {
        .extrude_solids => {
            var box = try primitives.box(allocator, tol, 4, 0.5, 4, true, diag);
            defer box.deinit();
            var about = try transform.transform(allocator, &box, &Affine.translate(.{ 0, -0.5, 0 }), .{}, diag);
            defer about.deinit();
            return .{ .body = try pipeline.boolean(allocator, &solid, &about, .intersection, .{}, diag, null), .top = top };
        },
        .trim => return .{ .body = try trim.trimByPlane(allocator, &solid, vec.X3, (NEAR + FAR) / 2, .{}, diag, null), .top = across },
        .hull_solid => {
            var points: std.ArrayList(Vec3) = .empty;
            defer points.deinit(allocator);
            var computed_at: std.ArrayList(f64) = .empty;
            defer computed_at.deinit(allocator);
            // Each corner twice, a copy of it given
            for (solid.vertices.items) |v| for ([_]f64{ 0, v.computed_at }) |at| {
                if (v.tombstone) continue;
                try points.append(allocator, solid.geometry.point(v.point));
                try computed_at.append(allocator, at);
            };
            return .{ .body = try hull.hullOf(allocator, tol, points.items, computed_at.items, diag), .top = top };
        },
        .stretched => return .{ .body = try transform.transform(allocator, &solid, &Affine.scaleBy(.{ 1, 1, GROWN }), .{}, diag), .top = GROWN * top, .grown = GROWN },
        else => unreachable,
    }
}

/// What a slice answers: `too_fine`, that the corner is under the plane's zone and the solid's top too
/// near the plane there (`below_feature_size`), a side taken as much as `made` is.
const Answer = enum { made, too_fine, empty, refused };

/// What the slice of `body` at `height` is.
fn sliced(body: *const Body, height: f64) !Answer {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = section.slice(talloc.allocator(), body, height, .{}, &diag) catch |err| {
        if (err != error.Degenerate) return err;
        return switch (diag.first().?.code) {
            .at_tolerance => .refused,
            .below_feature_size => .too_fine,
            else => err,
        };
    };
    defer sheet.deinit();
    return if (sheet.isEmpty()) .empty else .made;
}

test "computed at: a corner cut on a far circle or a far line says so whoever makes or carries it, and a slice the zone under it is refused in every turn, made or empty past the corner's rounding (find lp)" {
    talloc.begin();
    defer talloc.end();
    for (std.enums.values(Maker)) |maker| for (REACHES) |r| for (TURNS) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{t}, reach {e}, turned {d}: {f}\n", .{ maker, r, angle, diag });
        var it = try made(maker, Drawn.turned(angle), r, &diag) orelse continue;
        defer it.body.deinit();
        var highest: types.Vertex = it.body.vertices.items[0];
        for (it.body.vertices.items) |v| {
            if (!v.tombstone and it.body.geometry.point(v.point)[2] > it.body.geometry.point(highest.point)[2]) highest = v;
        }
        errdefer std.debug.print("computed at {e}\n", .{highest.computed_at});
        // A solid cut of given corners keeps the far lines' and planes' own records, which say it
        if (maker == .solid_line) try testing.expectEqual(0, highest.computed_at) else try testing.expect(highest.computed_at >= 0.7 * r * it.grown and highest.computed_at <= MOST_REACHES * r * it.grown);
        const rounding = canonical.roundingAt(r * it.grown);
        const height = it.top - it.body.tol.zone;
        for ([_]f64{ 0, WITHIN, -WITHIN }) |share| try testing.expectEqual(Answer.refused, try sliced(&it.body, height + share * rounding));
        // A chord 7e-5 off level (or 5.6e-5, stretched) is over the plane by less than the features' least where it crosses it
        const inside = try sliced(&it.body, height - PAST * rounding);
        try testing.expect(inside == .made or (inside == .too_fine and r >= FLAT_ENOUGH));
        try testing.expectEqual(Answer.empty, try sliced(&it.body, height + PAST * rounding));
    };
}

test "computed at: a corner given on a far circle is read at the solid's own size, however far the circle (finds le and lp)" {
    talloc.begin();
    defer talloc.end();
    for (REACHES) |r| for (TURNS) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("reach {e}, turned {d}: {f}\n", .{ r, angle, diag });
        const d = Drawn.turned(angle);
        var strip = try d.capped(r, NEAR, FAR, &diag);
        defer strip.deinit();
        var solid = try d.up(&strip, &diag);
        defer solid.deinit();
        for (solid.vertices.items) |v| try testing.expectEqual(0, v.computed_at);
        const rounding = WITHIN * canonical.roundingAt(r);
        const height = heightOn(r, NEAR) - tol.zone;
        try testing.expectEqual(Answer.made, try sliced(&solid, height - rounding));
        try testing.expectEqual(Answer.empty, try sliced(&solid, height + rounding));
    };
}

test "computed at: a hull's chord whose circle is gone, against a box a limit away, is refused in every turn by the paves and by the overlay (find lp's readers)" {
    talloc.begin();
    defer talloc.end();
    for (TURNS) |angle| for ([_]f64{ 0, WITHIN, -WITHIN }) |share| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("turned {d}, off by {d}: {f}\n", .{ angle, share, diag });
        const d = Drawn.turned(angle);
        var sheet = try d.cut(READER_RADIUS, &diag);
        defer sheet.deinit();
        var flat = try sketch_hull.hull(talloc.allocator(), &.{&sheet}, .{}, &diag);
        defer flat.deinit();
        const over = heightOn(READER_RADIUS, NEAR) + tol.xsect + share * canonical.roundingAt(READER_RADIUS);
        var above = try d.polygon(&.{ .{ -1, over }, .{ 2, over }, .{ 2, 3 }, .{ -1, 3 } }, &diag);
        defer above.deinit();
        try testing.expectError(error.Degenerate, sketch_boolean.boolean(talloc.allocator(), &.{ &above, &flat }, .@"union", .{}, &diag));
        try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
        diag.clear();
        var solid = try d.up(&flat, &diag);
        defer solid.deinit();
        // The box wider than the prism's depth, so its bottom alone is near the corner
        var box = try primitives.box(talloc.allocator(), tol, 6, 6, 2, true, &diag);
        defer box.deinit();
        var lifted = try transform.transform(talloc.allocator(), &box, &Affine.translate(.{ 0, 0, over + 1 }), .{}, &diag);
        defer lifted.deinit();
        try testing.expectError(error.Degenerate, pipeline.boolean(talloc.allocator(), &lifted, &solid, .@"union", .{}, &diag, null));
        try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
    };
}

test "computed at: a hull's chord whose circle is gone is refused in every turn by the 3D hull, an offset's miter limit, an extrusion and a revolution a limit away, as it is by a slice (the review of find lp)" {
    // Each read the corner at its own coordinates' size: made one way in some turns and another in the
    // rest, and a height was refused as none under its limit and by the checker over it
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const r = READER_RADIUS;
    const top = heightOn(r, NEAR);
    const leaning: f64 = 50.0 * std.math.pi / 180.0;
    const out = 0.05;
    for (TURNS) |angle| for ([_]f64{ 0, WITHIN, -WITHIN }) |share| {
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        errdefer std.debug.print("turned {d}, off by {d}: {f}\n", .{ angle, share, diag });
        const d = Drawn.turned(angle);
        const by = share * canonical.roundingAt(r);
        var cut = try d.cut(r, &diag);
        defer cut.deinit();
        var flat = try sketch_hull.hull(allocator, &.{&cut}, .{}, &diag);
        defer flat.deinit();
        try testing.expectError(error.Degenerate, sweep.extrude(allocator, &flat, .{ 0, 0, tol.xsect + by }, .{}, &diag));
        try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
        diag.clear();
        // Turned about a line beside it until its caps are the tolerance apart at its near side
        const foot_of = d.at(NEAR - 1, 0);
        const up_way = vec.sub(vec3Of(d.at(NEAR - 1, 1)), vec3Of(foot_of));
        try testing.expectError(error.Degenerate, sweep.revolve(allocator, &flat, vec3Of(foot_of), up_way, 2 * std.math.asin((tol.xsect + by) / 2), .{}, &diag));
        try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
        diag.clear();
        // Beside points whose side runs the zone under its corner
        var points: std.ArrayList(Vec3) = .empty;
        defer points.deinit(allocator);
        var computed: std.ArrayList(f64) = .empty;
        defer computed.deinit(allocator);
        for ([_]f64{ 0, 1 }) |z| for (flat.vertices.items) |v| {
            if (v.tombstone) continue;
            const p = flat.geometry.point(v.point);
            try points.append(allocator, .{ p[0], p[1], z });
            try computed.append(allocator, v.computed_at);
        };
        for ([_]f64{ -1, 2 }) |x| for ([_]f64{ -1, top - tol.zone - by }) |y| for ([_]f64{ -1, 2 }) |z| {
            const p = d.at(x, y);
            try points.append(allocator, .{ p[0], p[1], z });
            try computed.append(allocator, 0);
        };
        try testing.expectError(error.Degenerate, hull.hullOf(allocator, tol, points.items, computed.items, &diag));
        try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
        diag.clear();
        // A sharp corner on the circle, its miter the limit and the zone long
        var whole = try d.disc(r, 0, &diag);
        defer whole.deinit();
        const foot = [2]f64{ NEAR + 0.1 / @tan(leaning), top - 0.1 };
        var wedge = try d.polygon(&.{ foot, .{ FAR, foot[1] }, .{ FAR, 1 }, .{ NEAR - @cos(leaning), top + @sin(leaning) } }, &diag);
        defer wedge.deinit();
        var sharp = try sketch_boolean.boolean(allocator, &.{ &whole, &wedge }, .intersection, .{}, &diag);
        defer sharp.deinit();
        var tip = try sketch_hull.hull(allocator, &.{&sharp}, .{}, &diag);
        defer tip.deinit();
        const half = (leaning + std.math.atan((heightOn(r, FAR) - top) / (FAR - NEAR))) / 2;
        try testing.expectError(error.Degenerate, offset.offset(allocator, &tip, out, .miter, (out / @sin(half) - tol.zone - by) / out, .{}, &diag));
        try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
    };
}

test "computed at: every join of a far arc's offset, and of a hull's chord whose circle is gone, says what it was computed at (find lp)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    for (std.enums.values(offset.Join)) |join| for ([_]bool{ false, true }) |chord| {
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        errdefer std.debug.print("{t}, chord {}: {f}\n", .{ join, chord, diag });
        const d = Drawn.turned(TURNS[0]);
        var given = try d.capped(READER_RADIUS, NEAR, FAR, &diag);
        defer given.deinit();
        var cut = try d.cut(READER_RADIUS, &diag);
        defer cut.deinit();
        var flat = try sketch_hull.hull(allocator, &.{&cut}, .{}, &diag);
        defer flat.deinit();
        var grown = try offset.offset(allocator, if (chord) &flat else &given, TAKEN_IN, join, offset.LEAST_MITER_LIMIT, .{}, &diag);
        defer grown.deinit();
        // Over the strip's top every corner is the far curve's; beside it, a side's own end moved
        // out, which the chord's ends are ends of too
        var over: usize = 0;
        for (grown.vertices.items) |v| {
            if (v.tombstone) continue;
            const p = grown.geometry.point(v.point);
            const y = p[1] * d.c - p[0] * d.s;
            if (y < -0.5) continue;
            const far = y > 0.01;
            if (far) over += 1;
            errdefer std.debug.print("at {d} up, computed at {e}\n", .{ y, v.computed_at });
            try testing.expect(if (far or chord) v.computed_at >= READER_RADIUS else v.computed_at == 0);
        }
        try testing.expect(over >= 2);
    };
}

test "computed at: a hull's points of touch on a far circle say its reach (find lp)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const d = Drawn.turned(TURNS[0]);
    var disc = try d.disc(READER_RADIUS, 0, &diag);
    defer disc.deinit();
    const side = 3 * READER_RADIUS;
    var away = try d.polygon(&.{ .{ side, -1 }, .{ side + 1, 0 }, .{ side, 1 } }, &diag);
    defer away.deinit();
    var sheet = try sketch_hull.hull(testing.allocator, &.{ &disc, &away }, .{}, &diag);
    defer sheet.deinit();
    var touching: usize = 0;
    for (sheet.edges.items) |e| {
        if (e.flags.tombstone or e.curve.kind != .line) continue;
        for ([_]types.VertexIndex{ e.start, e.end }) |v| {
            const p = sheet.point(v);
            if (p[0] * d.c + p[1] * d.s > side / 2) continue;
            touching += 1;
            try testing.expect(sheet.vertex(v).computed_at >= READER_RADIUS);
        }
    }
    try testing.expectEqual(2, touching);
}

test "computed at: a corner put on a level run by a sweep takes the run's largest" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // The top's line, half a zone off level: both its ends are put on one height
    var sheet = try primitives.polygon(testing.allocator, tol, &.{ .{ 1, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 + 0.5 * tol.zone } }, &diag);
    defer sheet.deinit();
    for (sheet.vertices.items) |*v| {
        const p = sheet.geometry.point(v.point);
        if (p[0] == 2 and p[1] == 1) v.computed_at = READER_RADIUS;
    }
    var solid = try sweep.revolve(testing.allocator, &sheet, vec.ZERO3, vec.Y3, 1, .{}, &diag);
    defer solid.deinit();
    var tops: usize = 0;
    for (solid.vertices.items) |v| {
        if (v.tombstone) continue;
        const high = solid.geometry.point(v.point)[1] > 0.5;
        if (high) tops += 1;
        try testing.expectEqual(@as(f64, if (high) READER_RADIUS else 0), v.computed_at);
    }
    try testing.expectEqual(4, tops);
}

/// What the vertex of `body` at `p` was computed at.
fn computedAt(body: *const Body, p: Vec3) !f64 {
    for (body.vertices.items) |v| {
        if (!v.tombstone and vec.distance(body.geometry.point(v.point), p) <= body.tol.zone) return v.computed_at;
    }
    return error.NoVertexThere;
}

/// The box between `least` and `most`, every corner computed at `at`.
fn boxAt(least: Vec3, most: Vec3, at: f64, diag: *Diagnostics) !Body {
    const size = vec.sub(most, least);
    var box = try primitives.box(testing.allocator, tol, size[0], size[1], size[2], false, diag);
    defer box.deinit();
    for (box.vertices.items) |*v| v.computed_at = at;
    return transform.transform(testing.allocator, &box, &Affine.translate(least), .{}, diag);
}

test "computed at: a solid boolean keeps its operands' corners' sizes, the larger where two are one, and gives a crossing its faces' corners'" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const at = READER_RADIUS;
    var computed = try boxAt(.{ 0, 0, 0 }, .{ 2, 2, 2 }, at, &diag);
    defer computed.deinit();
    // Its own corner at (1, 1, 1), in the other; the other's edges through its faces
    var given = try boxAt(.{ 1, 1, 1 }, .{ 3, 3, 3 }, 0, &diag);
    defer given.deinit();
    // One corner of it the first's at the origin, the rest on the first's edges and in its faces
    var within = try boxAt(.{ 0, 0, 0 }, .{ 1, 1, 1 }, 0, &diag);
    defer within.deinit();
    for ([_]bool{ false, true }) |swapped| {
        errdefer std.debug.print("swapped {}: {f}\n", .{ swapped, diag });
        var out = try pipeline.boolean(testing.allocator, if (swapped) &given else &computed, if (swapped) &computed else &given, .@"union", .{}, &diag, null);
        defer out.deinit();
        try testing.expectEqual(at, try computedAt(&out, .{ 0, 0, 0 }));
        try testing.expectEqual(0, try computedAt(&out, .{ 3, 3, 3 }));
        try testing.expectEqual(at, try computedAt(&out, .{ 2, 1, 1 }));
        var both = try pipeline.boolean(testing.allocator, if (swapped) &within else &computed, if (swapped) &computed else &within, .intersection, .{}, &diag, null);
        defer both.deinit();
        try testing.expectEqual(at, try computedAt(&both, .{ 0, 0, 0 }));
        try testing.expectEqual(0, try computedAt(&both, .{ 1, 1, 1 }));
        // The second's corner on the first's edge keeps its place, so its own
        try testing.expectEqual(0, try computedAt(&both, .{ 1, 0, 0 }));
    }
}

test "computed at: the middle two ways of merging a sketch's pieces are taken to keeps the larger of the two ends' sizes" {
    // A tent on a box, its ridge a zone and a half up between two points a tenth apart: merged as
    // well at either, so at their middle (`boolean.mergePieces`)
    const rise = 1.5 * tol.zone;
    const ridge = [2]Vec2{ .{ 0.05, 1 + rise }, .{ -0.05, 1 + rise } };
    for ([2][2]f64{ .{ 0, 1e4 }, .{ 1e4, 0 } }) |at| {
        const outline = [_]InputEdge{
            .{ .a = .{ -1, -1 }, .b = .{ 1, -1 } },
            .{ .a = .{ 1, -1 }, .b = .{ 1, 1 } },
            .{ .a = .{ 1, 1 }, .b = ridge[0], .computed_at = .{ 0, at[0] } },
            .{ .a = ridge[0], .b = ridge[1], .computed_at = at },
            .{ .a = ridge[1], .b = .{ -1, 1 }, .computed_at = .{ at[1], 0 } },
            .{ .a = .{ -1, 1 }, .b = .{ -1, -1 } },
        };
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var sheet = try sketch_boolean.evenOddEdges(testing.allocator, tol, &.{&outline}, &diag);
        defer sheet.deinit();
        try testing.expectEqual(5, sheet.counts().edges);
        for (sheet.vertices.items) |v| {
            const p = sheet.geometry.point(v.point);
            try testing.expectEqual(@as(f64, if (@abs(p[0]) < 0.5) 1e4 else 0), v.computed_at);
        }
    }
}

test "computed at: an edge split in two gives its new vertex the larger of what the edge's ends were computed at, none where both were given" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for ([_]f64{ 0, 1e4 }) |at| {
        var box = try primitives.box(testing.allocator, tol, 2, 3, 6, false, &diag);
        defer box.deinit();
        const e = types.EdgeIndex.of(0);
        const edge = box.edge(e).*;
        box.vertex(edge.end).computed_at = at;
        const t = (edge.t0 + edge.t1) / 2;
        const middle = try box.geometry.addPoint(testing.allocator, box.geometry.curve(edge.curve).eval(t));
        const split = try euler.mevSplitEdge(&box, edge.coedge, t, middle);
        try testing.expectEqual(at, box.vertex(split.vertex).computed_at);
    }
}

test "computed at: written, read back, moved and hashed where a vertex has one, and a body of given corners writes and hashes as before; a size below 0 or none is refused" {
    const allocator = testing.allocator;
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var box = try primitives.box(allocator, tol, 1, 2, 3, false, &diag);
    defer box.deinit();
    const plain = try body_json.dump(allocator, &box);
    defer allocator.free(plain);
    try testing.expect(std.mem.indexOf(u8, plain, "computed_at") == null);
    const given = hashOf(&box);
    box.vertex(.of(3)).computed_at = 1e4;
    try testing.expect(given != hashOf(&box));
    const text = try body_json.dump(allocator, &box);
    defer allocator.free(text);
    try testing.expectEqual(1, std.mem.count(u8, text, "computed_at"));
    var back = try body_json.load(allocator, text);
    defer back.deinit();
    for (box.vertices.items, back.vertices.items) |a, b| try testing.expectEqual(a.computed_at, b.computed_at);
    // By a similarity's factor, by another map's largest stretch
    for ([_]Affine{ Affine.scaleBy(@splat(3)), Affine.rotate(vec.Z3, 0.3).compose(&Affine.scaleBy(.{ 1, 3, 2 })) }) |map| {
        var moved = try transform.transform(allocator, &box, &map, .{}, &diag);
        defer moved.deinit();
        for (moved.vertices.items, 0..) |v, i| try testing.expectApproxEqRel(@as(f64, if (i == 3) 3e4 else 0), v.computed_at, 1e-12);
    }
    for ([_][]const u8{ "-1", "1e999" }) |bad| {
        const from = std.mem.indexOfScalarPos(u8, text, std.mem.indexOf(u8, text, "computed_at").?, ':').? + 1;
        const to = std.mem.indexOfScalarPos(u8, text, from, ',').?;
        const wrong = try std.mem.concat(allocator, u8, &.{ text[0..from], bad, text[to..] });
        defer allocator.free(wrong);
        try testing.expectError(error.Malformed, body_json.load(allocator, wrong));
    }
}

fn hashOf(body: *const Body) u64 {
    var hasher = std.hash.Wyhash.init(0);
    content.feed(&hasher, body);
    return hasher.final();
}
