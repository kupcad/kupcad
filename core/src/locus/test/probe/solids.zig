//! The booleans of solids with flat faces against volumes computed another way: two convex
//! prisms anyhow in space, and two boxes with faces about a limit from each other, by one cut with
//! the other's planes (convex.zig); two star prisms along one axis, by their outlines' areas
//! (regions.zig) between their ends. One of the probes `locus-probe.py oracles` runs.

const std = @import("std");
const probe = @import("probe");
const shapes = probe.shapes;
const regions = probe.regions;
const convex = probe.convex;
const Outline = shapes.Outline;
const Affine = probe.Affine;
const Op = probe.locus.boolean.pipeline.Op;

/// How far off its place a face may be, in zones, all over.
const SLACK = 2;
const OPS = [_]Op{ .@"union", .difference, .intersection };

/// A straight prism in its own place.
const Prism = struct {
    outline: Outline,
    low: f64,
    high: f64,
    at: Affine = .identity,

    fn body(self: *const Prism, move: *const Affine, diag: *probe.Diagnostics) !probe.Body {
        var x = try self.outline.sheet(diag);
        defer x.deinit();
        var up = try probe.sweep.extrude(probe.allocator, &x, .{ 0, 0, self.high - self.low }, .{}, diag);
        defer up.deinit();
        const put = move.compose(&self.at).compose(&.translate(.{ 0, 0, self.low }));
        return probe.transform(probe.allocator, &up, &put, .{}, diag);
    }

    fn judged(self: *const Prism) !convex.Solid {
        var low: [shapes.MOST][3]f64 = undefined;
        var high: [shapes.MOST][3]f64 = undefined;
        const n = self.outline.n;
        for (self.outline.edges(), low[0..n], high[0..n]) |e, *l, *h| {
            l.* = self.at.point(.{ e.a[0], e.a[1], self.low });
            h.* = self.at.point(.{ e.a[0], e.a[1], self.high });
        }
        return .prism(probe.allocator, low[0..n], high[0..n]);
    }
};

pub fn main(init: std.process.Init.Minimal) !void {
    const run = try probe.Probe.init(init);
    for (0..run.count) |k| {
        if (!run.asks(k)) continue;
        var draw = probe.Draw.of(run.seed, k);
        const r = draw.size(1, 100);
        switch (k % 3) {
            0 => {
                const a: Prism = .{ .outline = round(&draw, r), .low = 0, .high = r * draw.size(0.2, 3) };
                const s = r * draw.size(0.2, 2);
                const axis = [3]f64{ draw.between(-1, 1), draw.between(-1, 1), draw.between(0.1, 1) };
                const long = @sqrt(axis[0] * axis[0] + axis[1] * axis[1] + axis[2] * axis[2]);
                const turn: Affine = .rotate(.{ axis[0] / long, axis[1] / long, axis[2] / long }, draw.between(0, 6));
                const put: Affine = .translate(.{ draw.between(-r, r), draw.between(-r, r), draw.between(0, a.high) });
                try convexes(run, "anyhow", k, &a, &.{ .outline = round(&draw, s), .low = -s, .high = s * draw.size(0.2, 3), .at = put.compose(&turn) });
            },
            1 => {
                const size = [3]f64{ draw.size(0.5, 50), draw.size(0.5, 50), draw.size(0.5, 50) };
                var low: [3]f64 = undefined;
                var high: [3]f64 = undefined;
                for (size, &low, &high) |w, *l, *h| {
                    // On its near side, across it, or against its far one, in each axis
                    l.*, h.* = switch (draw.below(4)) {
                        0 => .{ shapes.step(&draw), w + shapes.step(&draw) },
                        1 => .{ shapes.step(&draw), w * draw.between(0.2, 0.8) },
                        2 => .{ -w * draw.between(0.1, 1), w * draw.between(0.2, 1.5) },
                        else => .{ w + shapes.step(&draw), w * draw.between(1.5, 3) },
                    };
                }
                const a: Prism = .{ .outline = shapes.rectangle(.{ 0, 0 }, .{ size[0], size[1] }, 0), .low = 0, .high = size[2] };
                try convexes(run, "boxes", k, &a, &.{ .outline = shapes.rectangle(.{ low[0], low[1] }, .{ high[0], high[1] }, 0), .low = low[2], .high = high[2] });
            },
            else => {
                const h = r * draw.size(0.2, 2);
                const a: Prism = .{ .outline = polygon(&draw, .{ 0, 0 }, r), .low = 0, .high = h };
                const near = r / 2;
                const low = if (draw.below(3) == 0) shapes.step(&draw) else draw.between(-h, 0.9 * h);
                try stars(run, k, &a, &.{ .outline = polygon(&draw, .{ draw.between(-near, near), draw.between(-near, near) }, r * draw.size(0.3, 2)), .low = low, .high = low + h * draw.size(0.2, 2) });
            },
        }
    }
}

/// A convex outline: corners on a circle.
fn round(draw: *probe.Draw, r: f64) Outline {
    var points: [shapes.MOST]probe.Vec2 = undefined;
    const n: usize = @intCast(3 + draw.below(6));
    shapes.corners(draw, .{ 0, 0 }, r, 1, points[0..n]);
    return .of(points[0..n], (&@as([shapes.MOST]f64, @splat(0)))[0..n]);
}

/// A star of straight sides.
fn polygon(draw: *probe.Draw, c: probe.Vec2, r: f64) Outline {
    var points: [shapes.MOST]probe.Vec2 = undefined;
    const n: usize = @intCast(3 + draw.below(shapes.MOST - 2));
    shapes.corners(draw, c, r, 0.4, points[0..n]);
    return .of(points[0..n], (&@as([shapes.MOST]f64, @splat(0)))[0..n]);
}

fn convexes(run: probe.Probe, family: []const u8, k: u64, a: *const Prism, b: *const Prism) !void {
    var x = try a.judged();
    defer x.deinit();
    var y = try b.judged();
    defer y.deinit();
    const both = try convex.common(probe.allocator, &x, &y);
    const within = SLACK * probe.ZONE * @as(f64, @floatCast(x.surface() + y.surface()));
    combined(run, family, k, a, b, .{ x.volume() + y.volume() - both, x.volume() - both, both }, within);
}

fn stars(run: probe.Probe, k: u64, a: *const Prism, b: *const Prism) !void {
    const sets = [_]regions.Set{ &.{a.outline.edges()}, &.{b.outline.edges()} };
    const own = [2]f128{ try regions.area(probe.allocator, sets[0..1], .any), try regions.area(probe.allocator, sets[1..], .any) };
    const both = try regions.area(probe.allocator, &sets, .every) * @max(0, @as(f128, @min(a.high, b.high)) - @max(a.low, b.low));
    const va = own[0] * (@as(f128, a.high) - a.low);
    const vb = own[1] * (@as(f128, b.high) - b.low);
    const surface = 2 * @as(f64, @floatCast(own[0] + own[1])) + a.outline.perimeter() * (a.high - a.low) + b.outline.perimeter() * (b.high - b.low);
    combined(run, "stars", k, a, b, .{ va + vb - both, va - both, both }, SLACK * probe.ZONE * surface);
}

fn combined(run: probe.Probe, family: []const u8, k: u64, a: *const Prism, b: *const Prism, volumes: [3]f128, within: f64) void {
    for (OPS, volumes) |op, volume| for (probe.MOVES) |move| {
        var diag = probe.Diagnostics.init(probe.allocator);
        defer diag.deinit();
        run.report(probe.name(&.{ family, @tagName(op) }), k, move.name, boolean(a, b, op, &move.affine, &diag), &diag, .{ .volume = .{ .is = volume, .within = within } });
    };
}

fn boolean(a: *const Prism, b: *const Prism, op: Op, move: *const Affine, diag: *probe.Diagnostics) !probe.Body {
    var x = try a.body(move, diag);
    defer x.deinit();
    var y = try b.body(move, diag);
    defer y.deinit();
    return probe.boolean(&x, &y, op, diag);
}
