//! An offset's band is the sum of its parts, whatever the cells leave out of each (`cells.zig`): the
//! rectangle each side sweeps, and at each corner that opens a gap its join. Outlines of lines are drawn
//! at random, teeth that lean over their neighbours and channels among them, grown and shrunk with
//! each join, and the sheet made is asked at points whether it holds what the sheet given and the
//! parts, each taken whole, say.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const incidence = @import("../geometry/incidence.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const primitives = @import("../construct/primitives.zig");
const offset = @import("offset.zig");
const query = @import("query.zig");
const Vec2 = vec.Vec2;

const tol = Tolerance.fromZone(1e-5);
const MOST: usize = 24;
const CASES: usize = 150;
const POINTS: usize = 150;
/// No point is asked this near, in zones, to an edge of a part or of the outlines; nor is an outline two
/// of whose sides come as near but at a corner of both.
const CLEAR: f64 = 20 * 1e-5;
/// A miter reaches no farther than this many times the offset: past it a corner is capped, and the
/// outline left out.
const MITER_LIMIT: f64 = 6;
/// Of the offsets asked, one in how many at most is refused, a distance at a limit to rounding.
const REFUSED_MOST: usize = 50;
/// A plate the outline is a hole of.
const PLATE = [4]Vec2{ .{ -40, -40 }, .{ 40, -40 }, .{ 40, 40 }, .{ -40, 40 } };

const Outlines = struct {
    /// Each with the sheet on its left
    rings: [2][]const Vec2,
    count: usize,

    fn all(self: *const Outlines) []const []const Vec2 {
        return self.rings[0..self.count];
    }

    fn holds(self: *const Outlines, p: Vec2) bool {
        var odd = false;
        for (self.all()) |ring| for (ring, 0..) |a, i| {
            const b = ring[(i + 1) % ring.len];
            if ((a[1] > p[1]) != (b[1] > p[1]) and a[0] + (p[1] - a[1]) / (b[1] - a[1]) * (b[0] - a[0]) > p[0]) odd = !odd;
        };
        return odd;
    }
};

/// A star of `n` corners at any depth.
fn star(random: std.Random, out: *[MOST]Vec2) []Vec2 {
    const n = random.intRangeAtMost(usize, 3, 16);
    for (out[0..n], 0..) |*p, i| {
        const t = 2 * std.math.pi * (@as(f64, @floatFromInt(i)) + 0.7 * random.float(f64)) / @as(f64, @floatFromInt(n));
        const r = 0.3 + 5 * random.float(f64);
        p.* = .{ r * @cos(t), r * @sin(t) };
    }
    return out[0..n];
}

/// A side with its two neighbours leaning over it, the one over the other.
fn channel(random: std.Random, out: *[MOST]Vec2) []Vec2 {
    const x = 3 + 6 * random.float(f64);
    const h = 0.3 + 2 * random.float(f64);
    const under = x + (10 - x) * (0.9 * random.float(f64) - 0.2);
    out[0..7].* = .{ .{ 0, 0 }, .{ 10, 0 }, .{ x, h }, .{ 1, 14 }, .{ -14, 14 }, .{ -14, 1 + random.float(f64) }, .{ under, (0.1 + 0.8 * random.float(f64)) * h * @min(1, (10 - under) / (10 - x)) } };
    return out[0..7];
}

/// A comb on a base line, its teeth leaning.
fn comb(random: std.Random, out: *[MOST]Vec2) []Vec2 {
    const teeth = random.intRangeAtMost(usize, 1, 8);
    const lean = 3 * (random.float(f64) - 0.5);
    const high = 0.2 + 4 * random.float(f64);
    const wide = 10 / @as(f64, @floatFromInt(teeth));
    out[0..2].* = .{ .{ 0, -1 - random.float(f64) }, .{ 10, -1 - random.float(f64) } };
    for (0..teeth) |k| {
        const right = 10 - wide * @as(f64, @floatFromInt(k));
        out[2 + 2 * k] = .{ right, 0.3 * random.float(f64) };
        out[3 + 2 * k] = .{ right - wide * (0.1 + 0.8 * random.float(f64)) + lean, high };
    }
    out[2 + 2 * teeth] = .{ 0, 0 };
    return out[0 .. 3 + 2 * teeth];
}

/// Whether no two sides of `ring` come near each other but at their common corner, and no corner is
/// nearly straight or turned back.
fn isPlain(ring: []const Vec2) bool {
    for (ring, 0..) |a, i| {
        const b = ring[(i + 1) % ring.len];
        const u = vec.normalized2(vec.sub2(b, a)) orelse return false;
        const w = vec.normalized2(vec.sub2(ring[(i + 2) % ring.len], b)) orelse return false;
        if (@abs(vec.cross2(u, w)) < 1e-2 or vec.distance2(a, b) < CLEAR) return false;
        for (i + 1..ring.len) |j| {
            const c = ring[j];
            const d = ring[(j + 1) % ring.len];
            if (j == i + 1 or (j + 1) % ring.len == i) continue;
            if (vec.cross2(u, vec.sub2(c, a)) * vec.cross2(u, vec.sub2(d, a)) < 0 and vec.cross2(vec.sub2(d, c), vec.sub2(a, c)) * vec.cross2(vec.sub2(d, c), vec.sub2(b, c)) < 0) return false;
            const near = @min(@min(incidence.segmentDistance2(a, b, c), incidence.segmentDistance2(a, b, d)), @min(incidence.segmentDistance2(c, d, a), incidence.segmentDistance2(c, d, b)));
            if (near < CLEAR) return false;
        }
    }
    return true;
}

fn areaOf(ring: []const Vec2) f64 {
    var twice: f64 = 0;
    for (ring, 0..) |a, i| twice += vec.cross2(a, ring[(i + 1) % ring.len]);
    return twice / 2;
}

/// What a part of the band says of a point: in it, out of it, or too near its edge.
const Says = enum { in, out, near };

/// Of a convex part, its corners either way round.
fn inConvex(corners: []const Vec2, p: Vec2) Says {
    var least = std.math.inf(f64);
    var left: usize = 0;
    for (corners, 0..) |a, i| {
        const b = corners[(i + 1) % corners.len];
        least = @min(least, incidence.segmentDistance2(a, b, p));
        left += @intFromBool(vec.cross2(vec.sub2(b, a), vec.sub2(p, a)) > 0);
    }
    if (least < CLEAR) return .near;
    return if (left == 0 or left == corners.len) .in else .out;
}

/// Whether the band of `outlines` by `delta` holds `p`; null too near an edge of it, or with a miter
/// past the limit.
fn inBand(outlines: *const Outlines, delta: f64, join: offset.Join, p: Vec2) ?bool {
    var in = false;
    for (outlines.all()) |ring| for (ring, 0..) |a, i| {
        const b = ring[(i + 1) % ring.len];
        const c = ring[(i + 2) % ring.len];
        if (incidence.segmentDistance2(a, b, p) < CLEAR) return null;
        const t1 = vec.normalized2(vec.sub2(b, a)).?;
        const t2 = vec.normalized2(vec.sub2(c, b)).?;
        const n1 = vec.scale2(vec.perp2(t1), -delta);
        const n2 = vec.scale2(vec.perp2(t2), -delta);
        const end = vec.add2(b, n1);
        const start = vec.add2(b, n2);
        var said = inConvex(&.{ a, b, end, vec.add2(a, n1) }, p);
        if (said == .near) return null;
        in = in or said == .in;
        if (vec.cross2(t1, t2) * delta <= 0) continue;
        said = switch (join) {
            .round => blk: {
                const off = vec.distance2(p, b) - @abs(delta);
                break :blk if (@abs(off) < CLEAR) .near else if (off < 0) .in else .out;
            },
            .bevel => inConvex(&.{ b, end, start }, p),
            .miter => blk: {
                const across = 1 + vec.dot2(t1, t2);
                if (@sqrt(2 / across) > 0.9 * MITER_LIMIT) return null;
                break :blk inConvex(&.{ b, end, vec.addScaled2(b, vec.add2(n1, n2), 1 / across), start }, p);
            },
            .square => unreachable,
        };
        if (said == .near) return null;
        in = in or said == .in;
    };
    return in;
}

test "offset: what the sheet made holds is what the sides' sweeps and the corners' joins say, each whole, of outlines drawn at random" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(5);
    const random = prng.random();
    var asked: usize = 0;
    var refused: usize = 0;
    var held: [2]usize = .{ 0, 0 };
    for (0..CASES) |case| {
        errdefer std.debug.print("case {d}\n", .{case});
        var buffer: [MOST]Vec2 = undefined;
        const ring = switch (random.intRangeLessThan(u8, 0, 3)) {
            0 => star(random, &buffer),
            1 => channel(random, &buffer),
            else => comb(random, &buffer),
        };
        if (!isPlain(ring)) continue;
        if (random.boolean()) for (ring) |*p| {
            p[0] = -p[0];
        };
        const as_hole = random.boolean();
        if ((areaOf(ring) > 0) == as_hole) std.mem.reverse(Vec2, ring);
        const outlines: Outlines = .{ .rings = .{ ring, &PLATE }, .count = if (as_hole) 2 else 1 };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = try primitives.polygonsEvenOdd(talloc.allocator(), tol, outlines.all(), &diag);
        defer sheet.deinit();
        for ([_]offset.Join{ .round, .bevel, .miter }) |join| for ([_]f64{ 1, -1 }) |way| {
            const delta = way * 0.05 * std.math.pow(f64, 100, random.float(f64));
            errdefer std.debug.print("{any}\na hole {}, by {d}, {s}: {f}\n", .{ ring, as_hole, delta, @tagName(join), diag });
            asked += 1;
            var made = offset.offset(talloc.allocator(), &sheet, delta, join, MITER_LIMIT, .{}, &diag) catch {
                if (diag.first()) |f| if (f.code != .at_tolerance and f.code != .below_feature_size and f.code != .edge_too_short and f.code != .sliver_face) return error.Refused;
                diag.clear();
                refused += 1;
                continue;
            };
            defer made.deinit();
            for (0..POINTS) |_| {
                // About a side, out to twice the offset past it either way
                const i = random.uintLessThan(usize, ring.len);
                const along = vec.lerp2(ring[i], ring[(i + 1) % ring.len], random.float(f64));
                const p: Vec2 = .{ along[0] + 4 * delta * (random.float(f64) - 0.5), along[1] + 4 * delta * (random.float(f64) - 0.5) };
                const band = inBand(&outlines, delta, join, p) orelse continue;
                const want = if (delta > 0) outlines.holds(p) or band else outlines.holds(p) and !band;
                errdefer std.debug.print("at {any}\n", .{p});
                try testing.expectEqual(want, try query.contains(&made, p, 0, &diag));
                held[@intFromBool(want)] += 1;
            }
        };
    }
    try testing.expect(asked > CASES and refused * REFUSED_MOST < asked);
    for (held) |n| try testing.expect(n > CASES * POINTS / 10);
}
