//! The sketch operations against areas computed another way (regions.zig): the booleans of two
//! outlines of lines and arcs, at ordinary places and with two sides about a limit from each
//! other; round offsets, the outline with a disc run along its boundary; mitred ones of convex
//! polygons, by formula. One of the probes `locus-probe.py oracles` runs.

const std = @import("std");
const probe = @import("probe");
const shapes = probe.shapes;
const regions = probe.regions;
const exact = probe.exact;
const sketch = probe.locus.sketch;
const Outline = shapes.Outline;
const Vec2 = probe.Vec2;

/// How far off its place a boundary may be, in zones, all round.
const SLACK = 2;
const OPS = [_]struct { op: sketch.boolean.Op, rule: regions.Rule }{
    .{ .op = .@"union", .rule = .any },
    .{ .op = .difference, .rule = .first_only },
    .{ .op = .intersection, .rule = .every },
};

pub fn main(init: std.process.Init.Minimal) !void {
    const run = try probe.Probe.init(init);
    for (0..run.count) |k| {
        if (!run.asks(k)) continue;
        var draw = probe.Draw.of(run.seed, k);
        switch (k % 4) {
            0 => {
                const a = try shapes.star(&draw, .{ 0, 0 }, draw.size(1, 100));
                const near = a.perimeter() / 8;
                try booleans(run, "stars", k, &a, &try shapes.star(&draw, .{ draw.between(-near, near), draw.between(-near, near) }, near * draw.size(0.3, 2)));
            },
            1 => {
                // Side by side, or one's end on the other's, off by a step in each
                const w = draw.size(0.5, 50);
                const h = draw.size(0.5, 50);
                const a = shapes.rectangle(.{ 0, 0 }, .{ w, h }, 0);
                const low: Vec2 = .{ w + shapes.step(&draw), if (draw.below(2) == 0) shapes.step(&draw) else draw.between(-h, h / 2) };
                const bow: f64 = if (draw.below(2) == 0) 0 else draw.between(0.02, 0.4);
                try booleans(run, "sides", k, &a, &shapes.rectangle(low, .{ low[0] + draw.size(0.5, 50), if (draw.below(2) == 0) h + shapes.step(&draw) else low[1] + h }, bow));
            },
            2 => {
                var points: [shapes.MOST]Vec2 = undefined;
                const n: usize = @intCast(3 + draw.below(shapes.MOST - 2));
                const r = draw.size(1, 100);
                shapes.corners(&draw, .{ 0, 0 }, r, 0.3, points[0..n]);
                try rounded(run, k, &.of(points[0..n], (&@as([shapes.MOST]f64, @splat(0)))[0..n]), r * draw.size(1e-3, 0.5));
            },
            else => try mitred(run, k, &draw),
        }
    }
}

fn booleans(run: probe.Probe, family: []const u8, k: u64, a: *const Outline, b: *const Outline) !void {
    const within = SLACK * probe.ZONE * (a.perimeter() + b.perimeter());
    for (OPS) |case| {
        const area = try regions.area(probe.allocator, &.{ &.{a.edges()}, &.{b.edges()} }, case.rule);
        for (shapes.FLAT_MOVES) |move| {
            var diag = probe.Diagnostics.init(probe.allocator);
            defer diag.deinit();
            run.report(name(&.{ family, @tagName(case.op) }), k, move.name, boolean(&a.moved(&move.affine), &b.moved(&move.affine), case.op, &diag), &diag, .{ .area = .{ .is = area, .within = within } });
        }
    }
}

fn boolean(a: *const Outline, b: *const Outline, op: sketch.boolean.Op, diag: *probe.Diagnostics) !probe.Body {
    var x = try a.sheet(diag);
    defer x.deinit();
    var y = try b.sheet(diag);
    defer y.deinit();
    return sketch.boolean.boolean(probe.allocator, &.{ &x, &y }, op, .{}, diag);
}

fn rounded(run: probe.Probe, k: u64, a: *const Outline, by: f64) !void {
    // The outline, and a rectangle along each side and a disc at each corner
    var sides: [shapes.MOST]Outline = undefined;
    var discs: [shapes.MOST][2]exact.Edge = undefined;
    var lists: [2 * shapes.MOST][1][]const exact.Edge = undefined;
    var sets: [1 + 2 * shapes.MOST]regions.Set = undefined;
    sets[0] = &.{a.edges()};
    for (a.edges(), 0..) |e, i| {
        const long = std.math.hypot(e.b[0] - e.a[0], e.b[1] - e.a[1]);
        const n: Vec2 = .{ by * (e.b[1] - e.a[1]) / long, by * (e.a[0] - e.b[0]) / long };
        sides[i] = .of(&.{ .{ e.a[0] - n[0], e.a[1] - n[1] }, .{ e.a[0] + n[0], e.a[1] + n[1] }, .{ e.b[0] + n[0], e.b[1] + n[1] }, .{ e.b[0] - n[0], e.b[1] - n[1] } }, &.{ 0, 0, 0, 0 });
        const right: Vec2 = .{ e.a[0] + by, e.a[1] };
        const left: Vec2 = .{ e.a[0] - by, e.a[1] };
        discs[i] = .{ .{ .a = right, .b = left, .c = e.a, .r = by, .turn = std.math.pi }, .{ .a = left, .b = right, .c = e.a, .r = by, .turn = std.math.pi } };
        lists[2 * i] = .{sides[i].edges()};
        lists[2 * i + 1] = .{&discs[i]};
        sets[1 + 2 * i] = &lists[2 * i];
        sets[2 + 2 * i] = &lists[2 * i + 1];
    }
    const used = sets[0 .. 1 + 2 * a.n];
    for ([_]f64{ by, -by }, [_]regions.Rule{ .any, .first_only }) |delta, rule| {
        const area = try regions.area(probe.allocator, used, rule);
        const within = SLACK * probe.ZONE * (a.perimeter() + 2 * std.math.pi * by * @as(f64, @floatFromInt(a.n)));
        offsets(run, "round", k, a, delta, .round, area, within);
    }
}

/// A convex polygon, its corners on an ellipse: each corner of turn θ adds δ² tan(θ/2).
fn mitred(run: probe.Probe, k: u64, draw: *probe.Draw) !void {
    var points: [shapes.MOST]Vec2 = undefined;
    const n: usize = @intCast(3 + draw.below(shapes.MOST - 2));
    const r = draw.size(1, 100);
    const flat = draw.between(0.3, 1);
    const from = draw.between(0, 6);
    for (points[0..n], 0..) |*p, i| {
        const angle = from + 2 * std.math.pi / @as(f64, @floatFromInt(n)) * (@as(f64, @floatFromInt(i)) + draw.between(0, 0.5));
        p.* = .{ r * @cos(angle), flat * r * @sin(angle) };
    }
    const a: Outline = .of(points[0..n], (&@as([shapes.MOST]f64, @splat(0)))[0..n]);
    const by = r * draw.size(1e-3, 0.5);
    var area = exact.region(a.edges()).area;
    for (a.edges(), 0..) |e, i| {
        const f = a.edges()[(i + 1) % n];
        const u: [2]f128 = .{ @as(f128, e.b[0]) - e.a[0], @as(f128, e.b[1]) - e.a[1] };
        const v: [2]f128 = .{ @as(f128, f.b[0]) - f.a[0], @as(f128, f.b[1]) - f.a[1] };
        const lu = @sqrt(u[0] * u[0] + u[1] * u[1]);
        const lv = @sqrt(v[0] * v[0] + v[1] * v[1]);
        // tan(θ/2) = sin θ / (1 + cos θ)
        area += by * lu + @as(f128, by) * by * (u[0] * v[1] - u[1] * v[0]) / (lu * lv + u[0] * v[0] + u[1] * v[1]);
    }
    offsets(run, "miter", k, &a, by, .miter, area, SLACK * probe.ZONE * (a.perimeter() + 100 * by));
}

fn offsets(run: probe.Probe, family: []const u8, k: u64, a: *const Outline, delta: f64, join: sketch.offset.Join, area: f128, within: f64) void {
    for (shapes.FLAT_MOVES) |move| {
        var diag = probe.Diagnostics.init(probe.allocator);
        defer diag.deinit();
        run.report(name(&.{ family, if (delta > 0) "grown" else "shrunk" }), k, move.name, offset(&a.moved(&move.affine), delta, join, &diag), &diag, .{ .area = .{ .is = area, .within = within } });
    }
}

fn offset(a: *const Outline, delta: f64, join: sketch.offset.Join, diag: *probe.Diagnostics) !probe.Body {
    var x = try a.sheet(diag);
    defer x.deinit();
    return sketch.offset.offset(probe.allocator, &x, delta, join, 1000, .{}, diag);
}

const name = probe.name;
