//! A probe to copy: hulls of a few points on a long thin box, their volume judged by the box
//! they are drawn from, each asked turned, mirrored, far out and with its points listed in
//! another order. Run it, and compare it with a commit, from the repository root:
//!
//!     python3 core/scripts/locus-probe.py run core/src/locus/test/probe/example.zig
//!     python3 core/scripts/locus-probe.py compare core/src/locus/test/probe/example.zig HEAD~1

const std = @import("std");
const probe = @import("probe");
const Vec3 = probe.Vec3;

/// The box's corners and points inside it.
const CORNERS = 8;
const POINTS = 12;

pub fn main(init: std.process.Init.Minimal) !void {
    const run = try probe.Probe.init(init);
    for (0..run.count) |k| {
        if (!run.asks(k)) continue;
        var draw = probe.Draw.of(run.seed, k);
        const size: Vec3 = .{ draw.size(1, 1e4), draw.size(1e-2, 1), draw.size(1e-2, 1) };
        var points: [POINTS]Vec3 = undefined;
        for (&points, 0..) |*p, i| for (p, size, 0..) |*x, s, axis| {
            x.* = if (i >= CORNERS) draw.between(0, s) else if (i >> @intCast(axis) & 1 == 1) s else 0;
        };
        const volume = @as(f128, size[0]) * size[1] * size[2];
        // The hull may be off by the zone all over the box's faces
        const within = 2 * probe.ZONE * (size[0] * size[1] + size[1] * size[2] + size[2] * size[0]);
        for (probe.MOVES) |move| {
            var moved: [POINTS]Vec3 = undefined;
            for (points, &moved) |p, *q| q.* = move.affine.point(p);
            build(run, k, move.name, &moved, volume, within);
        }
        draw.shuffle(Vec3, &points);
        build(run, k, "reordered", &points, volume, within);
    }
}

fn build(run: probe.Probe, k: u64, way: []const u8, points: []const Vec3, volume: f128, within: f64) void {
    var diag = probe.Diagnostics.init(probe.allocator);
    defer diag.deinit();
    const made = probe.hull(probe.allocator, probe.TOLERANCE, points, &diag);
    run.report("thin box", k, way, made, &diag, .{ .volume = .{ .is = volume, .within = within } });
}
