//! The adaptive rule against integrals known in closed form: exact to the finer rule's degree,
//! its error held to what it says, a corner found by halving, noise not chased.

const std = @import("std");
const testing = std.testing;
const quadrature = @import("quadrature.zig");

const Budget = quadrature.Budget;

fn Power(comptime degree: comptime_int) type {
    return struct {
        pub fn at(_: @This(), t: f64) quadrature.Value(1) {
            return .{ .value = .{std.math.pow(f64, t, degree)} };
        }
        pub fn allowed(_: @This(), _: [1]f64) [1]f64 {
            return .{0};
        }
    };
}

test "quadrature: both rules are exact on polynomials to their degrees, either way along the interval" {
    // Kronrod's 21 points to degree 32 and Gauss's 10 to 19, so that far with no halving
    inline for (0..20) |degree| {
        var budget: Budget = .{ .left = 0, .depth = 0 };
        const r = quadrature.integrate(1, Power(degree){}, -0.5, 1.5, &budget);
        const primitive = struct {
            fn of(t: f64) f64 {
                return std.math.pow(f64, t, degree + 1) / (degree + 1);
            }
        }.of;
        try testing.expect(!budget.spent);
        try testing.expectApproxEqRel(primitive(1.5) - primitive(-0.5), r.value[0], 1e-14);
        const back = quadrature.integrate(1, Power(degree){}, 1.5, -0.5, &budget);
        try testing.expectApproxEqRel(-r.value[0], back.value[0], 1e-15);
        try testing.expectApproxEqRel(r.size[0], back.size[0], 1e-15);
    }
    // Past Gauss's degree the finer rule is still exact and the difference shows
    var none: Budget = .{ .left = 0, .depth = 0 };
    const past = quadrature.integrate(1, Power(30){}, 0, 1, &none);
    try testing.expectApproxEqRel(1.0 / 31.0, past.value[0], 1e-14);
    try testing.expect(past.off[0] > 1e-10);
    try testing.expect(none.spent);
}

const Corner = struct {
    asked: *u32,
    pub fn at(self: @This(), t: f64) quadrature.Value(2) {
        self.asked.* += 1;
        return .{ .value = .{ @abs(t - 0.3), t } };
    }
    pub fn allowed(_: @This(), size: [2]f64) [2]f64 {
        return .{ 1e-12 * size[0], 1e-12 * size[1] };
    }
};

test "quadrature: a corner inside is halved down to what is allowed, its error held to what is said" {
    var asked: u32 = 0;
    var budget: Budget = .{ .left = 1000, .depth = 64 };
    const r = quadrature.integrate(2, Corner{ .asked = &asked }, 0, 1, &budget);
    const want = (0.09 + 0.49) / 2.0;
    try testing.expect(!budget.spent);
    try testing.expect(r.off[0] <= 4e-12 * want);
    try testing.expect(@abs(r.value[0] - want) <= r.off[0] + 1e-16);
    try testing.expectApproxEqRel(0.5, r.value[1], 1e-15);
    // About 20 halvings, two rules each
    try testing.expect(asked < 21 * 60);
}

const Noise = struct {
    asked: *u32,
    pub fn at(self: @This(), t: f64) quadrature.Value(1) {
        self.asked.* += 1;
        // A millionth of it no function of `t` that halving would smooth
        const mixed = @as(u64, @bitCast(t)) *% 0x9e3779b97f4a7c15;
        return .{ .value = .{1 + 1e-6 * @as(f64, @floatFromInt(mixed >> 60))}, .rough = .{1e-6} };
    }
    pub fn allowed(_: @This(), _: [1]f64) [1]f64 {
        return .{0};
    }
};

test "quadrature: rounding in the integrand is kept as the error, not halved for ever" {
    var asked: u32 = 0;
    var budget: Budget = .{ .left = 100_000, .depth = 64 };
    const r = quadrature.integrate(1, Noise{ .asked = &asked }, 0, 1, &budget);
    try testing.expect(!budget.spent);
    try testing.expect(r.off[0] > 1e-8);
    try testing.expectApproxEqAbs(1 + 7.5e-6, r.value[0], 7.5e-6);
    try testing.expect(asked < 21 * 400);
}

const Bend = struct {
    at_place: f64,
    rough: f64 = 0,
    share: f64 = 1e-5,

    pub fn at(self: @This(), t: f64) quadrature.Value(1) {
        return .{ .value = .{@abs(t - self.at_place)}, .rough = .{self.rough} };
    }
    pub fn allowed(self: @This(), size: [1]f64) [1]f64 {
        return .{self.share * size[0]};
    }
};

test "quadrature: a corner is within the error said wherever it lies, by a middle too, where neither half sees it, and where the rules agree by accident" {
    // Not nearer an end than the outermost node, where no rule sees it
    for ([_]f64{ 1e-3, 1e-5, 1e-8, 1e-12 }) |share| for (10..1990) |i| {
        const bend = (@as(f64, @floatFromInt(i)) + 0.5) / 2000;
        errdefer std.debug.print("corner at {d}\n", .{bend});
        var budget: Budget = .{ .left = 1000, .depth = 64 };
        const r = quadrature.integrate(1, Bend{ .at_place = bend, .share = share }, 0, 1, &budget);
        const want = (bend * bend + (1 - bend) * (1 - bend)) / 2;
        try testing.expect(!budget.spent);
        try testing.expect(@abs(r.value[0] - want) <= r.off[0] + 1e-15);
        // The rules' own and the allowance for what they agree on by accident: by one agreement
        // up to 600 times what is allowed was left standing
        try testing.expect(r.off[0] <= 2 * share * want);
    };
}

test "quadrature: what the values round by is in the error where the rules agree to the last digit" {
    var budget: Budget = .{ .left = 1000, .depth = 64 };
    const r = quadrature.integrate(1, Bend{ .at_place = -1, .rough = 1e-6 }, 0, 2, &budget);
    try testing.expectApproxEqRel(4, r.value[0], 1e-15);
    try testing.expect(r.off[0] >= 2e-6 and r.off[0] < 3e-6);
}

const Peak = struct {
    width: f64,
    /// Where it is no number.
    hole: ?f64 = null,

    pub fn at(self: @This(), t: f64) quadrature.Value(1) {
        if (self.hole) |h| if (@abs(t - h) < 0.01) return .{ .value = .{std.math.nan(f64)} };
        return .{ .value = .{@sqrt(t * t + self.width * self.width)} };
    }
    pub fn allowed(_: @This(), size: [1]f64) [1]f64 {
        return .{1e-12 * size[0]};
    }
};

test "quadrature: a corner rounded off as narrowly as may be is halved down to, never taken for rounding by how many halvings bring nothing" {
    var width: f64 = 1;
    while (width > 1e-14) : (width /= 7) {
        errdefer std.debug.print("width {e}\n", .{width});
        var budget: Budget = .{ .left = 1000, .depth = 64 };
        // Off the middle of every halving
        const r = quadrature.integrate(1, Peak{ .width = width }, -0.3, 1, &budget);
        var want: f64 = 0;
        for ([_]f64{ 0.3, 1 }) |end| want += (end * std.math.hypot(end, width) + width * width * std.math.asinh(end / width)) / 2;
        try testing.expect(!budget.spent);
        try testing.expect(@abs(r.value[0] - want) <= r.off[0]);
        try testing.expect(r.off[0] <= 1e-11 * want);
    }
}

test "quadrature: a value that is no number and a budget run out are said, and never an error that is none" {
    var budget: Budget = .{ .left = 1000, .depth = 64 };
    const r = quadrature.integrate(1, Peak{ .width = 0.1, .hole = 0.4 }, 0, 1, &budget);
    try testing.expect(budget.spent);
    try testing.expect(!(r.off[0] <= 1));
    var few: Budget = .{ .left = 5, .depth = 64 };
    const cut = quadrature.integrate(1, Peak{ .width = 1e-6 }, -0.3, 1, &few);
    try testing.expect(few.spent);
    try testing.expect(cut.off[0] > 1e-11);
}
