//! The runs' dynamic programme against its definition: over every way along a short chain, holds
//! drawn at random, the least count of pieces and, of those, the least stray; a count that a run held
//! to rounding would lower, or two ways as few and as near, refused.

const std = @import("std");
const testing = std.testing;
const canonical = @import("canonical.zig");
const runs = @import("runs.zig");

/// Chains drawn, and their most pieces.
const CHAINS = 4000;
const MOST = 9;
/// A stray's unit: strays are whole numbers of it, so ties are common and exact.
const UNIT: f64 = 1e-6;

/// What a line does with each run of a chain, by its first vertex and its length.
const Holds = struct {
    const Kind = enum { held, apart, apart_beyond, at_tolerance };

    kind: [MOST][MOST + 1]Kind = undefined,
    stray: [MOST][MOST + 1]f64 = undefined,

    fn drawn(random: std.Random, n: usize) Holds {
        var h: Holds = .{};
        const beyond = 0.2 * random.float(f64);
        const tied = if (random.boolean()) 0 else 0.1 * random.float(f64);
        const held = random.float(f64);
        for (2..n + 1) |length| for (0..n + 1 - length) |lo| {
            // Every run that contains one apart beyond is apart (`runs.Hold`)
            const within = length > 2 and (h.kind[lo][length - 1] == .apart_beyond or h.kind[lo + 1][length - 1] == .apart_beyond);
            h.kind[lo][length] = if (within or random.float(f64) < beyond) .apart_beyond else if (random.float(f64) < tied) .at_tolerance else if (random.float(f64) < held) .held else .apart;
            h.stray[lo][length] = UNIT * @as(f64, @floatFromInt(random.uintLessThan(u32, 4)));
        };
        return h;
    }

    pub fn holdRun(self: *const Holds, lo: usize, hi: usize) error{OutOfMemory}!runs.Hold(void) {
        return switch (self.kind[lo][hi - lo]) {
            .held => .{ .held = .{ .line = {}, .stray = .{ .sum = self.stray[lo][hi - lo] } } },
            .apart => .apart,
            .apart_beyond => .apart_beyond,
            .at_tolerance => .{ .at_tolerance = canonical.Comparison.distance(0, UNIT, 1) },
        };
    }

    /// The least count and stray of a way that keeps the vertices of `kept` (bit `k` the vertex
    /// `k + 1`); null where a run of it is not held.
    fn wayOf(self: *const Holds, n: usize, kept: usize, rounding: bool) ?struct { count: usize, stray: f64 } {
        var from: usize = 0;
        var count: usize = 0;
        var stray: f64 = 0;
        for (1..n + 1) |k| {
            if (k < n and kept >> @intCast(k - 1) & 1 == 0) continue;
            if (k - from > 1) switch (self.kind[from][k - from]) {
                .held => stray += self.stray[from][k - from],
                .at_tolerance => if (!rounding) return null,
                .apart, .apart_beyond => return null,
            };
            count += 1;
            from = k;
        }
        return .{ .count = count, .stray = stray };
    }
};

test "runs: a chain's fewest pieces, the nearest of ways as few, and its refusals are those of all its ways" {
    var prng = std.Random.DefaultPrng.init(11);
    var refused: usize = 0;
    for (0..CHAINS) |chain| {
        errdefer std.debug.print("chain {d}\n", .{chain});
        const n = 2 + prng.random().uintLessThan(usize, MOST - 1);
        const holds: Holds = .drawn(prng.random(), n);
        var count: usize = n;
        var fewer: usize = n;
        var stray: f64 = std.math.inf(f64);
        var best: usize = 0;
        var alike: usize = 0;
        for (0..@as(usize, 1) << @intCast(n - 1)) |kept| {
            if (holds.wayOf(n, kept, true)) |way| fewer = @min(fewer, way.count);
            const way = holds.wayOf(n, kept, false) orelse continue;
            if (way.count > count) continue;
            if (way.count < count or way.stray < stray - UNIT / 2) {
                count = way.count;
                stray = way.stray;
                best = kept;
                alike = 1;
            } else if (way.stray < stray + UNIT / 2) alike += 1;
        }
        var made: std.ArrayList(runs.Run(void)) = .empty;
        defer made.deinit(testing.allocator);
        const refusal = try runs.decide(void, testing.allocator, n, &holds, &made);
        if (fewer < count or alike > 1) {
            refused += 1;
            try testing.expect(refusal != null);
            try testing.expectEqual(fewer < count, refusal.?.reason == .count_at_rounding);
            continue;
        }
        try testing.expectEqual(null, refusal);
        var kept = (@as(usize, 1) << @intCast(n - 1)) - 1;
        for (made.items) |run| for (run.lo + 1..run.hi) |k| {
            kept &= ~(@as(usize, 1) << @intCast(k - 1));
        };
        try testing.expectEqual(best, kept);
    }
    // Both answers are common
    try testing.expect(refused > CHAINS / 20 and refused < CHAINS * 19 / 20);
}
