//! Slices against areas computed another way: a prism of lines and arcs tilted, whose cut is
//! what of its outline lies between two lines, seen along the prism (regions.zig); lying, whose
//! cut is as long as the outline is across; upright, cut about a limit from its ends; a ball; a
//! ring and a roof (a cylinder lying) ended by a wall beside their crowns, leaning by about the
//! zone, whose cut is summed over how deep under the crown the plane runs. One of the probes
//! `locus-probe.py oracles` runs.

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
/// How far from the plane a crown's cut may be taken, in zones: a point within the zone of the
/// plane is on it, and from such a point at one end the cut runs straight to where a leaning
/// crown is cut at the other, its own edge bending off that line by a part of a zone in height.
/// From two such points on one side of the crown that is 1.25 zones. From a corner on the plane past
/// the crown it is up to about 1.6, rare enough (2 of 80,000 lying roofs over 1.3) that the area
/// judged here has not shown it: a find of a hair over the allowance may be that.
const CROWN_SLACK = 1.25;
/// The strips a crown's cut is summed over.
const STRIPS = 4000;

pub fn main(init: std.process.Init.Minimal) !void {
    const run = try probe.Probe.init(init);
    for (0..run.count) |k| {
        if (!run.asks(k)) continue;
        var draw = probe.Draw.of(run.seed, k);
        const r = draw.size(0.5, 100);
        switch (k % 6) {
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
            3 => try crowned(run, k, &draw, r, .ring),
            4 => try crowned(run, k, &draw, r, .roof),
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

/// A tube of radius `r`, bent round an axis `major` from its middle or straight, ended by a wall
/// `at` across it from its crown, beyond it (`outside`) or within, `long` its turn or its length.
const Crown = struct {
    r: f64,
    major: ?f64,
    at: f64,
    outside: bool,
    long: f64,
    /// How much it rises: a ring over its `major` towards `way` of its turn, a roof over its length.
    lean: f64,
    way: f64,

    /// What is over the plane `under` under the crown, there where it does not lean.
    fn area(self: Crown, under: f64) f64 {
        var sum: f64 = 0;
        for (0..STRIPS) |i| {
            const share = (@as(f64, @floatFromInt(i)) + 0.5) / STRIPS;
            const deep = under + self.lean * if (self.major != null) @cos(share * self.long - self.way) else share;
            if (deep <= 0) continue;
            const half = @sqrt(deep * (2 * self.r - deep));
            const low = if (self.outside) @max(self.at, -half) else -half;
            const high = if (self.outside) half else @min(self.at, half);
            if (high > low) sum += (high - low) * if (self.major) |major| major + (high + low) / 2 else 1;
        }
        return sum * self.long / STRIPS;
    }

    /// Its section across: the tube's upper half beyond the wall or within it, squared off under it.
    fn outline(self: Crown) Outline {
        const c = self.major orelse 0;
        const at: Vec2 = .{ c + self.at, @sqrt((self.r - self.at) * (self.r + self.at)) };
        const side: Vec2 = .{ c + if (self.outside) self.r else -self.r, 0 };
        const turn = if (self.outside) std.math.acos(self.at / self.r) else std.math.acos(-self.at / self.r);
        const from, const to = if (self.outside) .{ side, at } else .{ at, side };
        var out: Outline = .of(&.{ from, to, .{ to[0], -self.r }, .{ from[0], -self.r } }, &.{ 0, 0, 0, 0 });
        out.held[0] = .{ .a = from, .b = to, .c = .{ c, 0 }, .r = self.r, .turn = turn };
        return out;
    }

    /// It standing with its crown up, leaning, its section's x along x at the start.
    fn stood(self: Crown) Affine {
        const up: Affine = .rotate(.{ 1, 0, 0 }, std.math.pi / 2.0);
        const major = self.major orelse return Affine.rotate(.{ 1, 0, 0 }, -self.lean / self.long).compose(&up);
        return Affine.rotate(.{ 0, 1, 0 }, -self.lean / major).compose(&Affine.rotate(.{ 0, 0, 1 }, -self.way)).compose(&up);
    }

    fn solid(self: Crown, diag: *probe.Diagnostics) !probe.Body {
        var x = try self.outline().sheet(diag);
        defer x.deinit();
        if (self.major == null) return probe.sweep.extrude(probe.allocator, &x, .{ 0, 0, self.long }, .{}, diag);
        return probe.sweep.revolve(probe.allocator, &x, .{ 0, 0, 0 }, .{ 0, 1, 0 }, self.long, .{}, diag);
    }
};

/// A ring or a roof whose wall is beside its crown or anywhere across it, cut about a limit
/// under its crown or far under it, seen from over the plane or from under it.
fn crowned(run: probe.Probe, k: u64, draw: *probe.Draw, r: f64, kind: enum { ring, roof }) !void {
    const major: ?f64 = if (kind == .ring) r * draw.size(1.2, 10) else null;
    const reach = @sqrt(2 * r * probe.ZONE);
    const whole = kind == .ring and draw.below(2) == 0;
    var it: Crown = .{
        .r = r,
        .major = major,
        .at = if (draw.below(4) == 0) r * draw.between(-0.9, 0.9) else reach * draw.between(-2, 2),
        .outside = draw.below(2) == 0,
        .long = if (kind == .roof) r * draw.size(0.1, 10) else if (whole) 2 * std.math.pi else draw.between(0.05, 2 * std.math.pi - 0.05),
        .lean = probe.ZONE * draw.between(-1.1, 1.1),
        .way = draw.between(0, 2 * std.math.pi),
    };
    if (draw.below(4) == 0) it.at = 0;
    if (draw.below(4) == 0) it.lean = 0;
    // A ring's outer rim no more than that over its middle
    if (major) |m| it.lean *= m / (2 * (m + r));
    const under = if (draw.below(4) == 0) r * draw.between(0.01, 0.9) else @abs(shapes.step(draw));
    const over = draw.below(2) == 0;
    const slack = CROWN_SLACK * probe.ZONE;
    const least = it.area(under - slack);
    const most = it.area(under + slack);
    const round = if (major) |m| 8 * std.math.pi * (m + r) else 2 * it.long + 4 * r;
    const want: probe.Want = .{ .area = .{ .is = (least + most) / 2, .within = (most - least) / 2 + SLACK * probe.ZONE * round } };
    for (shapes.FLAT_MOVES) |move| {
        var place = move.affine.compose(&it.stood());
        if (!over) place = Affine.mirror(.{ 0, 0, 1 }).compose(&place);
        var diag = probe.Diagnostics.init(probe.allocator);
        defer diag.deinit();
        run.report(@tagName(kind), k, move.name, crownSlice(it, &place, if (over) r - under else under - r, &diag), &diag, want);
    }
}

fn crownSlice(it: Crown, place: *const Affine, height: f64, diag: *probe.Diagnostics) !probe.Body {
    var x = try it.solid(diag);
    defer x.deinit();
    var put = try probe.transform(probe.allocator, &x, place, .{}, diag);
    defer put.deinit();
    return probe.locus.boolean.section.slice(probe.allocator, &put, height, .{}, diag);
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
