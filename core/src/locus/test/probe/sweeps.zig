//! Extrusions and revolutions against volumes computed another way: an outline's exact area
//! times its rise, straight, askew and about a limit high; and the way its middle goes round the
//! axis (Pappus), whole turns and parts of one, far from the axis and about a limit from it. One
//! of the probes `locus-probe.py oracles` runs.

const std = @import("std");
const probe = @import("probe");
const shapes = probe.shapes;
const exact = probe.exact;
const Outline = shapes.Outline;
const Vec3 = probe.Vec3;

/// How far off its place a face may be, in zones, all over.
const SLACK = 2;
const WHOLE: f64 = 2.0 * std.math.pi;

pub fn main(init: std.process.Init.Minimal) !void {
    const run = try probe.Probe.init(init);
    for (0..run.count) |k| {
        if (!run.asks(k)) continue;
        var draw = probe.Draw.of(run.seed, k);
        const r = draw.size(0.5, 100);
        switch (k % 4) {
            0, 1 => {
                const low = k % 4 == 1;
                const a = try shapes.star(&draw, .{ 0, 0 }, r);
                const rise = if (low) @abs(shapes.step(&draw)) else r * draw.size(0.05, 5);
                const lean: [2]f64 = if (draw.below(2) == 0) .{ 0, 0 } else .{ rise * draw.between(-1, 1), rise * draw.between(-1, 1) };
                extruded(run, if (low) "low" else "extrude", k, &a, .{ lean[0], lean[1], rise });
            },
            else => {
                // Beside the axis x = 0, or a rectangle a step from it
                const by_axis = k % 4 == 3;
                const gap = @abs(shapes.step(&draw));
                const a = if (by_axis) shapes.rectangle(.{ gap, 0 }, .{ gap + r, r * draw.size(0.1, 3) }, if (draw.below(2) == 0) 0 else 0.2) else try shapes.star(&draw, .{ r * draw.size(1.5, 10), 0 }, r);
                revolved(run, if (by_axis) "by axis" else "revolve", k, &a, if (draw.below(2) == 0) WHOLE else draw.between(0.05, WHOLE - 0.05));
            },
        }
    }
}

fn extruded(run: probe.Probe, family: []const u8, k: u64, a: *const Outline, d: Vec3) void {
    const area = exact.region(a.edges()).area;
    const surface = 2 * @as(f64, @floatCast(area)) + a.perimeter() * std.math.hypot(std.math.hypot(d[0], d[1]), d[2]);
    for (shapes.FLAT_MOVES) |move| {
        const o = probe.flat(&move.affine, .{ 0, 0 });
        const to = probe.flat(&move.affine, .{ d[0], d[1] });
        var diag = probe.Diagnostics.init(probe.allocator);
        defer diag.deinit();
        run.report(family, k, move.name, extrude(&a.moved(&move.affine), .{ to[0] - o[0], to[1] - o[1], d[2] }, &diag), &diag, .{ .volume = .{ .is = area * d[2], .within = SLACK * probe.ZONE * surface } });
    }
}

fn extrude(a: *const Outline, d: Vec3, diag: *probe.Diagnostics) !probe.Body {
    var x = try a.sheet(diag);
    defer x.deinit();
    return probe.sweep.extrude(probe.allocator, &x, d, .{}, diag);
}

fn revolved(run: probe.Probe, family: []const u8, k: u64, a: *const Outline, angle: f64) void {
    const region = exact.region(a.edges());
    var far: f64 = 0;
    for (a.edges()) |e| far = @max(far, @max(e.a[0], if (e.turn == 0) 0 else e.c[0] + e.r));
    const surface = 2 * @as(f64, @floatCast(region.area)) + a.perimeter() * far * angle;
    for (shapes.FLAT_MOVES) |move| {
        const o = probe.flat(&move.affine, .{ 0, 0 });
        // The axis whose right hand the outline lies to, mirrored or not
        const out = probe.flat(&move.affine, .{ 1, 0 });
        var diag = probe.Diagnostics.init(probe.allocator);
        defer diag.deinit();
        run.report(family, k, move.name, revolve(&a.moved(&move.affine), .{ o[1] - out[1], out[0] - o[0], 0 }, angle, &diag), &diag, .{ .volume = .{ .is = region.revolved(angle), .within = SLACK * probe.ZONE * surface } });
    }
}

fn revolve(a: *const Outline, axis: Vec3, angle: f64, diag: *probe.Diagnostics) !probe.Body {
    var x = try a.sheet(diag);
    defer x.deinit();
    return probe.sweep.revolve(probe.allocator, &x, .{ 0, 0, 0 }, axis, angle, .{}, diag);
}
