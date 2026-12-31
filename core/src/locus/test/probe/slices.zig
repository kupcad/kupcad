//! Slices against areas computed another way: a prism of lines and arcs tilted, whose cut is
//! what of its outline lies between two lines, seen along the prism (regions.zig); lying, whose
//! cut is as long as the outline is across; upright, cut about a limit from its ends; a ball. One
//! of the probes `locus-probe.py oracles` runs.

const std = @import("std");
const probe = @import("probe");
const shapes = probe.shapes;
const regions = probe.regions;
const exact = probe.exact;
const Outline = shapes.Outline;
const Affine = probe.Affine;
const Vec2 = probe.Vec2;

/// How far off its place a boundary may be, in zones, all round.
const SLACK = 2;

pub fn main(init: std.process.Init.Minimal) !void {
    const run = try probe.Probe.init(init);
    for (0..run.count) |k| {
        if (!run.asks(k)) continue;
        var draw = probe.Draw.of(run.seed, k);
        const r = draw.size(0.5, 100);
        switch (k % 4) {
            0 => try tilted(run, k, &draw, r),
            1 => try lying(run, k, &draw, r),
            2 => {
                // About a limit under its top or over its bottom
                const a = try shapes.star(&draw, .{ 0, 0 }, r);
                const rise = r * draw.size(0.05, 5);
                const s = shapes.step(&draw);
                const height = if (draw.below(2) == 0) s else rise + s;
                // Within the zone of an end it is on it, and the slice is the solid just above
                const area: f128 = if (height > -probe.ZONE and height < rise - probe.ZONE) exact.region(a.edges()).area else 0;
                for (shapes.FLAT_MOVES) |move| sliced(run, "ends", k, move.name, &a.moved(&move.affine), rise, &.identity, height, area, a.perimeter());
            },
            else => {
                const height = if (draw.below(2) == 0) r + shapes.step(&draw) else draw.between(-r, r);
                const area: f64 = if (@abs(height) < r) std.math.pi * (r - height) * (r + height) else 0;
                var diag = probe.Diagnostics.init(probe.allocator);
                defer diag.deinit();
                run.report("ball", k, "place", ball(r, height, &diag), &diag, .{ .area = .{ .is = area, .within = SLACK * probe.ZONE * 2 * std.math.pi * r } });
            },
        }
    }
}

/// Turned about a level axis by `lean` after a turn about its own. A point `(x, y, z)` of the
/// prism then lies at the height `x sin(lean) + z cos(lean)`, seen in the outline's own turned
/// place, so a cut at the height 0 of the prism raised by `t` is where `z = −(x sin + t)/cos` is
/// between its ends: a band of the outline, wider than the cut by the cosine.
fn tilted(run: probe.Probe, k: u64, draw: *probe.Draw, r: f64) !void {
    const lean = draw.size(1e-3, 0.45 * std.math.pi);
    const a = try shapes.star(draw, .{ 0, 0 }, r);
    const rise = r * draw.size(0.05, 5);
    const move = tilt(lean);
    // The height cut at, through the prism's middle or thereabouts
    const height = (rise / 2 + rise * draw.between(-0.4, 0.4)) * @cos(lean) + r * @sin(lean) * draw.between(-0.4, 0.4);
    const n = [3]f64{ move.point(.{ 1, 0, 0 })[2], move.point(.{ 0, 1, 0 })[2], move.point(.{ 0, 0, 1 })[2] };
    // x between the two places where the cut leaves through the ends
    const x0 = height / n[0];
    const x1 = (height - rise * n[2]) / n[0];
    const low = @max(@min(x0, x1), -2 * r);
    const high = @min(@max(x0, x1), 2 * r);
    const band = shapes.rectangle(.{ low, -2 * r }, .{ @max(low, high), 2 * r }, 0);
    const seen = if (high > low) try regions.area(probe.allocator, &.{ &.{a.edges()}, &.{band.edges()} }, .every) else 0;
    const steep = @min(@abs(n[2]), @abs(n[0]));
    sliced(run, "tilted", k, "place", &a, rise, &move, height, seen / @abs(n[2]), (a.perimeter() + 4 * r) / (steep * @abs(n[2])));
}

/// On its side: the cut is the outline's chord by the prism's length.
fn lying(run: probe.Probe, k: u64, draw: *probe.Draw, r: f64) !void {
    const a = try shapes.star(draw, .{ 0, 0 }, r);
    const rise = r * draw.size(0.05, 5);
    const x = draw.between(-0.5, 0.5) * r;
    const move: Affine = .rotate(.{ 0, 1, 0 }, -std.math.pi / 2.0);
    // The outline's x is the height now, up or down
    const height = move.point(.{ x, 0, 0 })[2];
    const long = try regions.chord(probe.allocator, &.{a.edges()}, x);
    // A side as good as along the cut moves the chord's end by the cosecant of their angle
    var least: f64 = 1;
    for (a.edges()) |e| {
        if ((e.a[0] < x) == (e.b[0] < x) and e.turn == 0) continue;
        const d: Vec2 = .{ e.b[0] - e.a[0], e.b[1] - e.a[1] };
        least = @min(least, if (e.turn == 0) @abs(d[0]) / std.math.hypot(d[0], d[1]) else @sqrt(@max(0, 1 - (x - e.c[0]) * (x - e.c[0]) / (e.r * e.r))));
    }
    sliced(run, "lying", k, "place", &a, rise, &move, height, long * rise, (a.perimeter() + 2 * rise * @as(f64, @floatFromInt(a.n))) / @max(least, 1e-6));
}

fn tilt(lean: f64) Affine {
    return .rotate(.{ 0, 1, 0 }, -lean);
}

fn sliced(run: probe.Probe, family: []const u8, k: u64, way: []const u8, a: *const Outline, rise: f64, move: *const Affine, height: f64, area: f128, round: f64) void {
    var diag = probe.Diagnostics.init(probe.allocator);
    defer diag.deinit();
    run.report(family, k, way, slice(a, rise, move, height, &diag), &diag, .{ .area = .{ .is = area, .within = SLACK * probe.ZONE * round } });
}

fn slice(a: *const Outline, rise: f64, move: *const Affine, height: f64, diag: *probe.Diagnostics) !probe.Body {
    var x = try a.sheet(diag);
    defer x.deinit();
    var up = try probe.sweep.extrude(probe.allocator, &x, .{ 0, 0, rise }, .{}, diag);
    defer up.deinit();
    var put = try probe.transform(probe.allocator, &up, move, .{}, diag);
    defer put.deinit();
    return probe.locus.boolean.section.slice(probe.allocator, &put, height, .{}, diag);
}

fn ball(r: f64, height: f64, diag: *probe.Diagnostics) !probe.Body {
    var x = try probe.primitives.sphere(probe.allocator, probe.TOLERANCE, r, diag);
    defer x.deinit();
    return probe.locus.boolean.section.slice(probe.allocator, &x, height, .{}, diag);
}
