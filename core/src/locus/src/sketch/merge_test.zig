//! The fill of fine outlines drawn at random, no vertex of which every way of merging keeps: rings of
//! short pieces, bent within the zone, in places straight, doubled back or stepped. The sheet made is
//! asked of the outline drawn alone: each drawn vertex lies within the zone of its edges, each of its
//! vertices within the zone of the outline, and the count hangs on no start, direction or mirror.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const incidence = @import("../geometry/incidence.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const traverse = @import("../topology/traverse.zig");
const test_helpers = @import("../test_helpers.zig");
const boolean = @import("boolean.zig");
const Vec2 = vec.Vec2;

const tol = Tolerance.fromZone(1e-5);
const CASES: usize = 400;
const MOST: usize = 3 * 48;
/// How far past the zone a vertex may lie, as a share of it, by rounding.
const CLOSE: f64 = 1e-6;
/// Of the outlines drawn, one in how many at least is made.
const MADE_LEAST: usize = 3;
/// Why one may be refused: a count or a middle at a limit, a side or a neck of it too small.
const REFUSED = [_]diagnostics.Code{ .at_tolerance, .below_feature_size, .edge_too_short, .sliver_face };

fn offOutline(p: Vec2, outline: []const Vec2) f64 {
    var least = std.math.inf(f64);
    for (outline, 0..) |a, i| least = @min(least, incidence.segmentDistance2(a, outline[(i + 1) % outline.len], p));
    return least;
}

/// Whether a corner lies within the zone of another, or of a side it is no end of.
fn isCrowded(outline: []const Vec2) bool {
    const n = outline.len;
    for (outline, 0..) |p, i| for (0..n) |k| {
        if (k == i or (k + 1) % n == i) continue;
        if (incidence.segmentDistance2(outline[k], outline[(k + 1) % n], p) <= tol.zone) return true;
    };
    return false;
}

/// A ring of up to 44 points, its radius such that up to four of its pieces bend by the zone
/// together; here and there one that comes again after each few points, so its ways of merging tie.
fn ring(random: std.Random, out: *[MOST]Vec2) []Vec2 {
    const again = random.boolean();
    const period = random.intRangeAtMost(usize, 2, 6);
    const n = if (again) period * (24 / period + random.uintLessThan(usize, 20 / period + 1)) else random.intRangeAtMost(usize, 20, 44);
    var kinds: [6]u8 = undefined;
    var shares: [6][2]f64 = undefined;
    for (&kinds, &shares) |*kind, *share| {
        kind.* = random.uintLessThan(u8, 12);
        share.* = .{ random.float(f64), random.float(f64) };
    }
    const merged = 1 + 3.5 * random.float(f64);
    const turn = 2 * std.math.pi * merged / @as(f64, @floatFromInt(n));
    const radius = 8 * tol.zone / (turn * turn);
    const squash = if (again or random.boolean()) 1 else 0.6 + 0.4 * random.float(f64);
    const jitter = if (random.boolean()) 0 else 0.5 * random.float(f64);
    const rough = if (random.boolean()) 0 else 0.6 * random.float(f64) * tol.zone;
    const start = random.float(f64);
    var count: usize = 0;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        if (!again) {
            kinds[0] = random.uintLessThan(u8, 24);
            shares[0] = .{ random.float(f64), random.float(f64) };
        }
        const kind = kinds[if (again) i % period else 0];
        const share = shares[if (again) i % period else 0];
        const t = 2 * std.math.pi * (start + @as(f64, @floatFromInt(i)) + jitter * share[0]) / @as(f64, @floatFromInt(n));
        const r = radius + rough * (share[1] - 0.5);
        const p: Vec2 = .{ r * @cos(t), squash * r * @sin(t) };
        if (count > 0 and kind < 3) {
            const q = out[count - 1];
            const along = vec.sub2(p, q);
            switch (kind) {
                // A vertex on the piece
                0 => {
                    out[count] = vec.lerp2(q, p, 0.5);
                    count += 1;
                },
                // A step square to it, as a bevel's corner cut through leaves
                1 => {
                    const up = vec.scale2(vec.perp2(along), 1.6 * tol.zone * (share[0] - 0.5) / vec.length2(along));
                    const middle = vec.lerp2(q, p, 0.5);
                    out[count] = middle;
                    out[count + 1] = vec.add2(middle, up);
                    count += 2;
                },
                // Back a little
                else => {
                    out[count] = vec.lerp2(q, p, 0.7);
                    out[count + 1] = vec.add2(vec.lerp2(q, p, 0.4), vec.scale2(vec.perp2(along), 0.4 * tol.zone / vec.length2(along)));
                    count += 2;
                },
            }
        }
        out[count] = p;
        count += 1;
    }
    return out[0..count];
}

/// The corners of the sheet's one outline in order, none where the outline drawn is refused.
fn filled(drawn: []const Vec2, out: *[MOST]Vec2) !?[]const Vec2 {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = boolean.evenOdd(talloc.allocator(), tol, &.{drawn}, &diag) catch |err| {
        const found = diag.first() orelse return err;
        for (REFUSED) |code| if (found.code == code) return null;
        return err;
    };
    defer sheet.deinit();
    try test_helpers.expectValid(&sheet);
    if (sheet.counts().faces != 1 or sheet.counts().edges != sheet.counts().vertices) return null;
    var faces = traverse.BodyFaces.init(&sheet);
    var loops = traverse.Loops.init(&sheet, (try faces.next()).?);
    var coedges = traverse.Coedges.init(&sheet, (try loops.next()).?);
    var n: usize = 0;
    while (try coedges.next()) |c| : (n += 1) out[n] = sheet.point(sheet.coedgeStart(c))[0..2].*;
    return out[0..n];
}

test "even-odd fill: a fine ring drawn at random, stepped and doubled back in places, is held within the zone by the sheet made, as many edges whatever its start, direction and mirror" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(3);
    const random = prng.random();
    var made: usize = 0;
    var merged: usize = 0;
    for (0..CASES) |case| {
        var buffer: [MOST]Vec2 = undefined;
        const drawn = ring(random, &buffer);
        errdefer std.debug.print("case {d}: {any}\n", .{ case, drawn });
        var count: ?usize = null;
        for (0..4) |way| {
            errdefer std.debug.print("way {d}\n", .{way});
            var moved: [MOST]Vec2 = undefined;
            const from = random.uintLessThan(usize, drawn.len);
            for (moved[0..drawn.len], 0..) |*p, i| {
                p.* = drawn[(from + (if (way % 2 == 1) drawn.len - i else i)) % drawn.len];
                if (way / 2 == 1) p[0] = -p[0];
            }
            const outline = moved[0..drawn.len];
            var places: [MOST]Vec2 = undefined;
            const corners = try filled(outline, &places) orelse continue;
            errdefer std.debug.print("made {any}\n", .{corners});
            // Merged within the zone, and where two of its corners are as near they were welded before
            const zones: f64 = if (isCrowded(outline)) 2 else 1;
            errdefer std.debug.print("zones {d}\n", .{zones});
            for (outline) |p| try testing.expect(offOutline(p, corners) <= tol.zone * (zones + CLOSE));
            for (corners) |p| try testing.expect(offOutline(p, outline) <= tol.zone * (zones + CLOSE));
            made += 1;
            merged += @intFromBool(corners.len < outline.len);
            if (count) |n| try testing.expectEqual(n, corners.len) else count = corners.len;
        }
    }
    if (std.c.getenv("SAY") != null) std.debug.print("made {d} merged {d}\n", .{ made, merged });
    try testing.expect(made * MADE_LEAST > 4 * CASES and merged * 2 > made);
}
