//! Outlines the probes of the operations draw, each as the kernel takes it and as the judges do.

const std = @import("std");
const probe = @import("probe.zig");
const exact = @import("exact.zig");
const regions = @import("regions.zig");
const Vec2 = probe.Vec2;

/// The most corners an outline is drawn with.
pub const MOST = 10;
/// The most an arc rises over its chord, of the chord's length.
const BOW = 0.3;
/// How far an outline's area run round may lie from its area even-odd, of the first, and the
/// outline cross itself nowhere.
const UNCROSSED = 1e-9;

/// The moves that keep a sketch in its plane, near the origin.
pub const FLAT_MOVES = probe.MOVES[0..5];

pub const Outline = struct {
    held: [MOST]exact.Edge = undefined,
    n: usize = 0,

    pub fn edges(self: *const Outline) []const exact.Edge {
        return self.held[0..self.n];
    }

    /// The points joined one to the next, each side an arc rising `bows[i]` of its length to its
    /// right (outside of an outline run counter-clockwise), a line where it is 0.
    pub fn of(points: []const Vec2, bows: []const f64) Outline {
        var self: Outline = .{ .n = points.len };
        for (points, bows, 0..) |a, bow, i| {
            const b = points[(i + 1) % points.len];
            self.held[i] = .{ .a = a, .b = b };
            if (bow == 0) continue;
            // A circle through both ends: its middle off the chord's by (1 − 4b²)/8b of its length
            const turn = 4 * std.math.atan(2 * bow);
            const back = (1 - 4 * bow * bow) / (8 * bow);
            const d: Vec2 = .{ b[0] - a[0], b[1] - a[1] };
            const c: Vec2 = .{ (a[0] + b[0]) / 2 - back * d[1], (a[1] + b[1]) / 2 + back * d[0] };
            self.held[i] = .{ .a = a, .b = b, .c = c, .r = std.math.hypot(a[0] - c[0], a[1] - c[1]), .turn = turn };
        }
        return self;
    }

    pub fn moved(self: *const Outline, move: *const probe.Affine) Outline {
        const o = probe.flat(move, .{ 0, 0 });
        const x = probe.flat(move, .{ 1, 0 });
        const y = probe.flat(move, .{ 0, 1 });
        const mirrored = (x[0] - o[0]) * (y[1] - o[1]) - (x[1] - o[1]) * (y[0] - o[0]) < 0;
        var out = self.*;
        for (out.held[0..out.n]) |*e| {
            e.a = probe.flat(move, e.a);
            e.b = probe.flat(move, e.b);
            if (e.turn == 0) continue;
            e.c = probe.flat(move, e.c);
        }
        // Mirrored, it is run the other way, to stay counter-clockwise: each arc turns as before
        if (mirrored) {
            std.mem.reverse(exact.Edge, out.held[0..out.n]);
            for (out.held[0..out.n]) |*e| std.mem.swap(Vec2, &e.a, &e.b);
        }
        return out;
    }

    /// The sheet the kernel makes of it.
    pub fn sheet(self: *const Outline, diag: *probe.Diagnostics) probe.locus.Error!probe.Body {
        var given: [MOST]probe.Edge = undefined;
        for (self.edges(), given[0..self.n]) |e, *g| {
            g.* = .{ .a = e.a, .b = e.b, .arc = if (e.turn == 0) null else .{ .c = e.c, .r = e.r, .ccw = e.turn > 0 } };
        }
        return probe.sheet(given[0..self.n], diag);
    }

    pub fn perimeter(self: *const Outline) f64 {
        var sum: f64 = 0;
        for (self.edges()) |e| sum += if (e.turn == 0) std.math.hypot(e.b[0] - e.a[0], e.b[1] - e.a[1]) else @abs(e.turn) * e.r;
        return sum;
    }
};

/// Corners round `c`, their distances from it between `least` and 1 of `r`.
pub fn corners(draw: *probe.Draw, c: Vec2, r: f64, least: f64, out: []Vec2) void {
    const each = 2 * std.math.pi / @as(f64, @floatFromInt(out.len));
    const from = draw.between(0, 2 * std.math.pi);
    for (out, 0..) |*p, i| {
        const angle = from + each * (@as(f64, @floatFromInt(i)) + draw.between(0, 0.8));
        const far = r * draw.between(least, 1);
        p.* = .{ c[0] + far * @cos(angle), c[1] + far * @sin(angle) };
    }
}

/// A star of 3 to `MOST` corners about `c`, half of them with some of their sides arcs, that
/// crosses itself nowhere: two arcs about a slender corner may, and it is drawn again.
pub fn star(draw: *probe.Draw, c: Vec2, r: f64) error{OutOfMemory}!Outline {
    while (true) {
        const self = anyStar(draw, c, r);
        const area = exact.region(self.edges()).area;
        if (@abs(try regions.area(probe.allocator, &.{&.{self.edges()}}, .any) - area) <= UNCROSSED * area) return self;
    }
}

fn anyStar(draw: *probe.Draw, c: Vec2, r: f64) Outline {
    var points: [MOST]Vec2 = undefined;
    const n: usize = @intCast(3 + draw.below(MOST - 2));
    corners(draw, c, r, 0.4, points[0..n]);
    var bows: [MOST]f64 = @splat(0);
    if (draw.below(2) == 0) for (bows[0..n]) |*bow| if (draw.below(2) == 0) {
        bow.* = draw.between(0.02, BOW);
    };
    return .of(points[0..n], bows[0..n]);
}

/// The rectangle from `low` to `high`, its side to the right an arc rising `bow` of its length.
pub fn rectangle(low: Vec2, high: Vec2, bow: f64) Outline {
    return .of(&.{ low, .{ high[0], low[1] }, high, .{ low[0], high[1] } }, &.{ 0, bow, 0, 0 });
}

/// A distance about a limit (`probe.LADDER`), on either side of 0.
pub fn step(draw: *probe.Draw) f64 {
    const d = draw.pick(f64, &probe.LADDER) * probe.ZONE;
    return if (draw.below(2) == 0) d else -d;
}
