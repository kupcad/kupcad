//! The order of two operands' faces about an edge (boolean/about_edge.zig) against every order there
//! is: fans drawn about a line, their faces on a few angles so that many coincide, and their classes
//! read off a random order of them, in which each face lies where its class says. The pairs made are
//! those of an order that turns the faces least, the same whichever operand comes first.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const about_edge = @import("about_edge.zig");
const select = @import("select.zig");
const Side = about_edge.Side;

const DRAWN = 3000;
/// The angles the faces lie at, in the first half turn, so that the cut falls past them all.
const ANGLES = 9;
const STEP: f64 = std.math.pi / @as(f64, ANGLES);
const MOST = 4;

/// The pairs of one order, sorted; `n` of them.
const Pairs = struct {
    of: [MOST][2]u32 = @splat(.{ 0, 0 }),
    n: usize = 0,
};

/// Every order of `first` and `second` that holds, by what it costs.
const Orders = struct {
    first: []const Side,
    second: []const Side,
    least: u64 = std.math.maxInt(u64),
    /// The pairs of the first order found at `least`, and whether another there has others.
    pairs: Pairs = .{},
    differ: bool = false,
    path: [2 * MOST]Side = undefined,

    fn steps(s: Side) u64 {
        return @intFromFloat(@round(s.angle / STEP));
    }

    fn walk(self: *Orders, i: usize, j: usize, cost: u64) void {
        if (i == self.first.len and j == self.second.len) return self.found(cost);
        if (i < self.first.len) self.take(self.first[i], self.second, j, i + 1, j, i + j, cost);
        if (j < self.second.len) self.take(self.second[j], self.first, i, i, j + 1, i + j, cost);
    }

    fn take(self: *Orders, s: Side, others: []const Side, behind: usize, i: usize, j: usize, at: usize, cost: u64) void {
        if (s.inside.? != others[(behind + others.len - 1) % others.len].back) return;
        var sum = cost;
        for (others[behind..]) |o| sum += steps(s) -| steps(o);
        self.path[at] = s;
        self.walk(i, j, sum);
    }

    fn found(self: *Orders, cost: u64) void {
        if (cost > self.least) return;
        // Each kept side the result's material starts at with the next kept one about the line
        const n = self.first.len + self.second.len;
        var pairs: Pairs = .{};
        for (self.path[0..n], 0..) |s, k| {
            if (s.use == null or s.back == s.flipped) continue;
            const next = for (1..n) |d| {
                if (self.path[(k + d) % n].use) |u| break u;
            } else unreachable;
            pairs.of[pairs.n] = .{ s.use.?, next };
            pairs.n += 1;
        }
        std.mem.sort([2]u32, pairs.of[0..pairs.n], {}, vec.pairBefore);
        if (cost == self.least) {
            self.differ = self.differ or !std.meta.eql(pairs, self.pairs);
            return;
        }
        self.least = cost;
        self.pairs = pairs;
        self.differ = false;
    }
};

test "about edge: two fans about a line are paired as the order that holds to both and turns the faces least pairs them, alike whichever comes first" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(1);
    const random = prng.random();
    var tied: usize = 0;
    var sure: usize = 0;
    for (0..DRAWN) |drawn| {
        errdefer std.debug.print("drawn {d}\n", .{drawn});
        var sides: [2 * MOST]Side = undefined;
        const counts = [2]usize{ 2 * @as(usize, @intCast(random.intRangeAtMost(u64, 1, 2))), 2 * @as(usize, @intCast(random.intRangeAtMost(u64, 1, 2))) };
        const n = counts[0] + counts[1];
        for (0..2) |k| {
            const own = sides[if (k == 0) 0 else counts[0]..][0..counts[k]];
            var angles: [MOST]u64 = undefined;
            for (angles[0..own.len]) |*a| a.* = random.uintLessThan(u64, ANGLES);
            std.mem.sort(u64, angles[0..own.len], {}, std.sort.asc(u64));
            const starts = random.boolean();
            for (own, angles[0..own.len], 0..) |*s, a, i| s.* = .{
                .operand = @intCast(k),
                .face = @intCast(i),
                .fragment = @intCast(i),
                .back = (i % 2 == 0) == starts,
                .inside = false,
                .twin = std.math.maxInt(u32),
                .use = null,
                .flipped = false,
                .angle = STEP * @as(f64, @floatFromInt(a)),
            };
        }
        const first = sides[0..counts[0]];
        const second = sides[counts[0]..n];
        // The classes a random order of them gives
        var i: usize = 0;
        var j: usize = 0;
        while (i + j < n) {
            if (j == second.len or (i < first.len and random.boolean())) {
                first[i].inside = second[(j + second.len - 1) % second.len].back;
                i += 1;
            } else {
                second[j].inside = first[(i + first.len - 1) % first.len].back;
                j += 1;
            }
        }
        for ([_]select.Op{ .@"union", .difference, .intersection }) |op| {
            var kept: usize = 0;
            for (sides[0..n], 0..) |*s, u| {
                const fate = select.keep(op, s.operand, if (s.inside.?) .inside else .outside);
                s.use = if (fate == .drop) null else @intCast(u);
                s.flipped = fate == .flip;
                kept += @intFromBool(fate != .drop);
            }
            var orders: Orders = .{ .first = first, .second = second };
            orders.walk(0, 0, 0);
            // The second operand first
            var turned: [2 * MOST]Side = undefined;
            @memcpy(turned[0..counts[1]], second);
            @memcpy(turned[counts[1]..n], first);
            var back: std.ArrayList([2]u32) = .empty;
            defer back.deinit(talloc.allocator());
            const paired_back = try about_edge.pairOrdered(talloc.allocator(), turned[0..n], counts[1], &back);
            var given = sides;
            var out: std.ArrayList([2]u32) = .empty;
            defer out.deinit(talloc.allocator());
            const paired = try about_edge.pairOrdered(talloc.allocator(), given[0..n], counts[0], &out);
            try testing.expectEqual(paired, paired_back);
            if (paired == .tied) {
                try testing.expect(orders.differ);
                tied += 1;
                continue;
            }
            try testing.expectEqual(about_edge.Paired.paired, paired);
            try testing.expectEqual(kept, 2 * out.items.len);
            std.mem.sort([2]u32, out.items, {}, vec.pairBefore);
            std.mem.sort([2]u32, back.items, {}, vec.pairBefore);
            try testing.expectEqualSlices([2]u32, out.items, back.items);
            // A third as near may pair them otherwise where the two at either end agree
            if (orders.differ) continue;
            sure += 1;
            try testing.expectEqualSlices([2]u32, orders.pairs.of[0..orders.pairs.n], out.items);
        }
    }
    try testing.expect(tied > 0 and sure > 2 * DRAWN);
}
