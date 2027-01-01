//! Outlines shrunk past their middle and short of it: triangles, rings, drops and lenses, turned,
//! mirrored, moved and from every start corner. Past it nothing is left, short of it the area is the one
//! the shape's own form gives, never the kernel's: how deep each is, and what is left of it, are
//! worked out here. A place exactly on an arc's chord or its radius, a ring's own middle circle and
//! joins that meet at a limit outside of a triangle are all among them (`cells.coversAll`).

const std = @import("std");
const vec = @import("../math/vec.zig");
const body_mod = @import("../topology/body.zig");
const diagnostics = @import("../diagnostics.zig");
const mass = @import("../measure/mass.zig");
const boolean = @import("boolean.zig");
const cells = @import("cells.zig");
const offset = @import("offset.zig");
const overlay = @import("overlay.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Body = body_mod.Body;
const Diagnostics = diagnostics.Diagnostics;
const InputEdge = overlay.InputEdge;
const Vec2 = vec.Vec2;
const testing = std.testing;

const PI: f64 = std.math.pi;
const tol: Tolerance = .fromZone(1e-5);
/// Shrunk by these shares of how deep the middle is: something is left, and nothing.
const SHORT = [_]f64{ 0.3, 0.75, 0.83, 0.95, 0.999 };
const PAST = [_]f64{ 1.05, 1.1, 1.3, 1.6, 2, 2.5, 4, 9 };
/// From this share on each is told covered in the squares `cells.coversAll` may ask; a thin ring nearer
/// its depth takes more, and is left to its regions.
const TOLD: f64 = 1.3;
/// Turns, in quarters: the level and upright chords, and none of them.
const TURNS = [_]f64{ 0, 1, 2, 3, 0.37 };
const PLACES = [_]Vec2{ .{ 0, 0 }, .{ 9743.81317, 4304.39855 } };
/// Steps a drop's area is summed in.
const STEPS: usize = 20000;
const MOST_EDGES: usize = 4;

const Shape = union(enum) {
    /// Its corners.
    triangle: [3]Vec2,
    /// Its radii, the angle each circle is split at and how far on the second split is.
    ring: struct { out: f64, in: f64, from: [2]f64, on: [2]f64 },
    /// Half a circle of radius `r` about the origin, below a level chord, and a tip `tip` over it.
    drop: struct { r: f64, tip: f64 },
    /// What two circles of radius `r` about points `apart` from each other share.
    lens: struct { r: f64, apart: f64 },

    fn edges(self: Shape, buffer: *[MOST_EDGES]InputEdge) []InputEdge {
        switch (self) {
            .triangle => |p| for (buffer[0..3], 0..) |*e, i| {
                e.* = .{ .a = p[i], .b = p[(i + 1) % 3] };
            },
            .ring => |ring| {
                for ([_]f64{ ring.out, ring.in }, ring.from, ring.on, 0..) |r, from, on, i| {
                    const p: Vec2 = .{ r * @cos(from), r * @sin(from) };
                    const q: Vec2 = .{ r * @cos(from + on), r * @sin(from + on) };
                    const arc: overlay.Arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = i == 0 };
                    buffer[2 * i] = if (i == 0) .{ .a = p, .b = q, .arc = arc } else .{ .a = q, .b = p, .arc = arc };
                    buffer[2 * i + 1] = if (i == 0) .{ .a = q, .b = p, .arc = arc } else .{ .a = p, .b = q, .arc = arc };
                }
                return buffer[0..4];
            },
            .drop => |drop| {
                buffer[0] = .{ .a = .{ -drop.r, 0 }, .b = .{ drop.r, 0 }, .arc = .{ .c = .{ 0, 0 }, .r = drop.r, .ccw = true } };
                buffer[1] = .{ .a = .{ drop.r, 0 }, .b = .{ 0, drop.tip } };
                buffer[2] = .{ .a = .{ 0, drop.tip }, .b = .{ -drop.r, 0 } };
            },
            .lens => |lens| {
                const half = lens.apart / 2;
                const top = @sqrt(lens.r * lens.r - half * half);
                buffer[0] = .{ .a = .{ 0, -top }, .b = .{ 0, top }, .arc = .{ .c = .{ -half, 0 }, .r = lens.r, .ccw = true } };
                buffer[1] = .{ .a = .{ 0, top }, .b = .{ 0, -top }, .arc = .{ .c = .{ half, 0 }, .r = lens.r, .ccw = true } };
                return buffer[0..2];
            },
        }
        return buffer[0..3];
    }

    /// The edges of each closed loop, in turn.
    fn loops(self: Shape) []const usize {
        return switch (self) {
            .triangle, .drop => &.{3},
            .ring => &.{ 2, 2 },
            .lens => &.{2},
        };
    }

    /// How far the farthest point inside is from the outline.
    fn depth(self: Shape) f64 {
        switch (self) {
            .triangle => |p| {
                const around = vec.distance2(p[0], p[1]) + vec.distance2(p[1], p[2]) + vec.distance2(p[2], p[0]);
                return 2 * triangleArea(p) / around;
            },
            .ring => |ring| return (ring.out - ring.in) / 2,
            .drop => |drop| {
                // On its axis, `down` under the centre: as far from the arc as from the flanks
                const k = drop.r / std.math.hypot(drop.r, drop.tip);
                const down = @max(0, (drop.r - drop.tip * k) / (1 + k));
                return @min(drop.r - down, (drop.tip + down) * k);
            },
            .lens => |lens| return lens.r - lens.apart / 2,
        }
    }

    /// The area left of it shrunk by `by`, less than it is deep.
    fn left(self: Shape, by: f64) f64 {
        switch (self) {
            .triangle => |p| {
                const share = 1 - by / self.depth();
                return triangleArea(p) * share * share;
            },
            .ring => |ring| return PI * ((ring.out - by) * (ring.out - by) - (ring.in + by) * (ring.in + by)),
            .drop => |drop| {
                // Half as wide at each height as the nearer of the arc's side and the flank lets it be
                const r = drop.r - by;
                const step = (drop.tip + r) / @as(f64, @floatFromInt(STEPS));
                var sum: f64 = 0;
                for (0..STEPS) |i| {
                    const y = -r + step * (@as(f64, @floatFromInt(i)) + 0.5);
                    const arc = if (y < 0) @sqrt(r * r - y * y) else r;
                    const flank = (drop.tip - y) * drop.r / drop.tip - by * std.math.hypot(drop.r, drop.tip) / drop.tip;
                    sum += 2 * step * @max(0, @min(arc, flank));
                }
                return sum;
            },
            .lens => |lens| {
                const r = lens.r - by;
                const half = lens.apart / 2;
                return 2 * (r * r * std.math.acos(half / r) - half * @sqrt(r * r - half * half));
            },
        }
    }
};

const SHAPES = [_]Shape{
    .{ .triangle = .{ .{ 0, 0 }, .{ 4.70271, 9 }, .{ 0, 9 } } },
    .{ .triangle = .{ .{ 0, 0 }, .{ 3, 0 }, .{ 0, 4 } } },
    .{ .triangle = .{ .{ -2, 0 }, .{ 2, 0 }, .{ 0, 5 } } },
    .{ .triangle = .{ .{ 0, 0 }, .{ 10, 0 }, .{ 9, 0.5 } } },
    .{ .ring = .{ .out = 5, .in = 2, .from = .{ 0, 0 }, .on = .{ PI, PI } } },
    .{ .ring = .{ .out = 5, .in = 4, .from = .{ 0.4, 2 }, .on = .{ 1, 4.5 } } },
    .{ .ring = .{ .out = 8, .in = 0.5, .from = .{ 1, 5 }, .on = .{ 2.5, PI } } },
    .{ .drop = .{ .r = 3, .tip = 5 } },
    .{ .drop = .{ .r = 3, .tip = 3 } },
    .{ .drop = .{ .r = 1, .tip = 8 } },
    .{ .lens = .{ .r = 4, .apart = 1 } },
    .{ .lens = .{ .r = 4, .apart = 4 } },
    .{ .lens = .{ .r = 9, .apart = 15 } },
};

fn triangleArea(p: [3]Vec2) f64 {
    return @abs(vec.cross2(vec.sub2(p[1], p[0]), vec.sub2(p[2], p[0]))) / 2;
}

/// Where a shape is put: mirrored, turned by `quarters`, its start corner `start` on, and moved.
const Move = struct {
    mirrored: bool,
    quarters: f64,
    start: usize,
    to: Vec2,

    fn at(self: Move, p: Vec2) Vec2 {
        const q: Vec2 = .{ if (self.mirrored) -p[0] else p[0], p[1] };
        const whole = @trunc(self.quarters);
        // A quarter turn exactly
        const turn: Vec2 = if (whole == self.quarters) ([_]Vec2{ .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 } })[@intFromFloat(whole)] else .{ @cos(self.quarters * PI / 2), @sin(self.quarters * PI / 2) };
        return .{ self.to[0] + q[0] * turn[0] - q[1] * turn[1], self.to[1] + q[0] * turn[1] + q[1] * turn[0] };
    }

    fn of(self: Move, shape: Shape, buffer: *[MOST_EDGES]InputEdge) []const InputEdge {
        var given: [MOST_EDGES]InputEdge = undefined;
        const edges = shape.edges(&given);
        var first: usize = 0;
        for (shape.loops()) |n| {
            for (0..n) |i| {
                const k = (i + self.start) % n;
                var e = edges[first + if (self.mirrored) n - 1 - k else k];
                if (self.mirrored) e = e.reversed();
                const reach = if (e.arc) |arc| vec.length2(self.to) + vec.length2(arc.c) + arc.r else 0;
                e.a = self.at(e.a);
                e.b = self.at(e.b);
                e.computed_at = @splat(reach);
                // A mirror turns an arc the other way again
                if (e.arc) |*arc| {
                    arc.c = self.at(arc.c);
                    if (self.mirrored) arc.ccw = !arc.ccw;
                }
                buffer[first + i] = e;
            }
            first += n;
        }
        return buffer[0..first];
    }
};

fn areaOf(sheet: *const Body) !f64 {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    return (try mass.mass(sheet, .{}, &diag)).area;
}

fn eachMove(comptime ask: fn (Shape, Move) anyerror!void) !void {
    for (SHAPES, 0..) |shape, i| for (TURNS) |quarters| for ([_]bool{ false, true }) |mirrored| for (PLACES) |to| for (0..shape.loops()[0]) |start| {
        const move: Move = .{ .mirrored = mirrored, .quarters = quarters, .start = start, .to = to };
        errdefer std.debug.print("shape {d}, {any}\n", .{ i, move });
        try ask(shape, move);
    };
}

test "shrunk: triangles, rings, drops and lenses are covered past their middle and never short of it, however they lie and wherever they start" {
    try eachMove(struct {
        fn ask(shape: Shape, move: Move) !void {
            var buffer: [MOST_EDGES]InputEdge = undefined;
            const edges = move.of(shape, &buffer);
            for (SHORT) |share| {
                errdefer std.debug.print("shrunk by {d} of its depth\n", .{share});
                try testing.expect(!try cells.coversAll(testing.allocator, edges, tol.zone, share * shape.depth()));
            }
            for (PAST) |share| {
                if (share < TOLD) continue;
                errdefer std.debug.print("shrunk by {d} of its depth\n", .{share});
                try testing.expect(try cells.coversAll(testing.allocator, edges, tol.zone, share * shape.depth()));
            }
        }
    }.ask);
}

test "shrunk: triangles, rings, drops and lenses are nothing past their middle, and short of it have the area their form gives" {
    try eachMove(struct {
        fn ask(shape: Shape, move: Move) !void {
            const allocator = testing.allocator;
            var diag = Diagnostics.init(allocator);
            defer diag.deinit();
            errdefer std.debug.print("{f}\n", .{diag});
            var buffer: [MOST_EDGES]InputEdge = undefined;
            var sheet = try boolean.evenOddEdges(allocator, tol, &.{move.of(shape, &buffer)}, &diag);
            defer sheet.deinit();
            for (SHORT ++ PAST) |share| {
                errdefer std.debug.print("shrunk by {d} of its depth\n", .{share});
                const by = share * shape.depth();
                var shrunk = try offset.offset(allocator, &sheet, -by, .round, 2, .{}, &diag);
                defer shrunk.deinit();
                if (share > 1) {
                    try testing.expectEqual(0, shrunk.counts().faces);
                    continue;
                }
                try testing.expectEqual(1, shrunk.counts().faces);
                // Ten zones along the outline given
                try testing.expectApproxEqAbs(shape.left(by), try areaOf(&shrunk), 10 * tol.zone * 60);
            }
        }
    }.ask);
}

test "shrunk: an edge is as far from a point, and crossed from it, whichever way it runs, an arc's place exactly on its chord or its radius too" {
    const c: Vec2 = .{ 0, 0 };
    // Arcs of a circle of radius 5 between points of whole coordinates on it
    const ends = [_]Vec2{ .{ 5, 0 }, .{ 4, 3 }, .{ 3, 4 }, .{ 0, 5 }, .{ -3, 4 }, .{ -5, 0 }, .{ -4, -3 }, .{ 0, -5 }, .{ 3, -4 } };
    for (ends) |a| for (ends) |b| for ([_]bool{ false, true }) |ccw| {
        if (std.meta.eql(a, b)) continue;
        const e: InputEdge = .{ .a = a, .b = b, .arc = .{ .c = c, .r = 5, .ccw = ccw } };
        const chord: InputEdge = .{ .a = b, .b = a };
        var i: i32 = -14;
        while (i <= 14) : (i += 1) {
            var j: i32 = -14;
            while (j <= 14) : (j += 1) {
                const p: Vec2 = .{ @as(f64, @floatFromInt(i)) / 2, @as(f64, @floatFromInt(j)) / 2 };
                errdefer std.debug.print("{any} from {any}\n", .{ e, p });
                try testing.expectEqual(e.distance(p), e.reversed().distance(p));
                const q: Vec2 = .{ 1.1 * p[0] + 0.07, 0.9 * p[1] - 0.03 };
                try testing.expectEqual(chord.distance(q), chord.reversed().distance(q));
                try testing.expectEqual(e.crossedFrom(p), e.reversed().crossedFrom(p));
                // Sampled along the arc, a step of a thousandth of a radian apart
                var least = @min(vec.distance2(p, a), vec.distance2(p, b));
                const from = std.math.atan2(a[1], a[0]);
                const turn = @mod((if (ccw) @as(f64, 1) else -1) * (std.math.atan2(b[1], b[0]) - from), 2 * PI);
                var s: f64 = 0;
                while (s < turn) : (s += 1e-3) {
                    const angle = if (ccw) from + s else from - s;
                    least = @min(least, std.math.hypot(p[0] - 5 * @cos(angle), p[1] - 5 * @sin(angle)));
                }
                try testing.expect(@abs(e.distance(p) - least) < 5e-3);
                // Clear of the arc and its chord, inside the two is inside the circle and on the
                // arc's side of the chord
                const side = vec.cross2(vec.sub2(b, a), vec.sub2(p, a));
                if (least < 1e-2 or side == 0) continue;
                const inside = vec.length2(p) < 5 and (side < 0) == ccw;
                try testing.expectEqual(inside, e.crossedFrom(p) != chord.crossedFrom(p));
            }
        }
    };
}
