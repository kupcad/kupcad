//! Integrals over an interval with an account of their error: the Gauss–Kronrod pair of 10 and
//! 21 points (Kronrod 1965; the nodes as QUADPACK's `qk21` lists them, checked against
//! polynomials in the tests), the interval halved until its rules agree (`integrate`). The one
//! adaptive rule of the measures (`topology/integrals.zig`).
//!
//! **When a piece is done.** Either its two rules differ by no more than the rounding of what
//! they summed, which no halving mends; or they differ by no more than the caller allows and
//! its two halves say the same: one agreement alone is an accident where the integrand has a
//! corner, whose error changes sign as the corner moves between the nodes. How much is
//! rounding is worked out, never guessed from halvings that brought nothing: the integrand says
//! what a last digit does to each value (`Value.rough`), and the rule adds the rounding of
//! its own sums and of the places it asked at. A narrow peak brings nothing for as many
//! halvings as it is narrow, and by their count one was taken for rounding (an ellipse a
//! ten-thousandth flat, refused in 590 placements of 600).
//!
//! **Across the middle.** A corner within a 460th of a half of the middle lies before the outermost
//! node of either half: both see a smooth integrand, and what the whole saw is nowhere. Where both
//! are clean and the whole parts from them by more than its own error explains, a rule is laid
//! across the middle and the interval cut in three (`hidden`). Without it a corner in up to 39 of
//! 1,000 places was off by more than the error said.
//!
//! **Not at the ends.** A corner that near an end of the whole interval has no such neighbour: within
//! 0.12 % of the interval's length of either end hardly one is seen, out to 0.5 % about a quarter are
//! missed, and the value is then off by any number of times the error said. The rule cannot tell, so
//! this is the caller's: an interval ends at a corner or well away from one, never just past it.
//!
//! **What the error is.** An estimate, not a proof: the most that the rules over the piece and its
//! halves part by, one rounding more, and once what the caller allowed where any piece was found
//! within that. No rule sees a peak between its nodes, so the caller cuts where it knows one to be.

const std = @import("std");
const Compensated = @import("area.zig").Compensated;

/// Kronrod's nodes in (0, 1] from the outermost; every second one is Gauss's.
const NODES = [10]f64{
    0.995657163025808080735527280689003, 0.973906528517171720077964012084452,
    0.930157491355708226001207180059508, 0.865063366688984510732096688423493,
    0.780817726586416897063717578345042, 0.679409568299024406234327365114874,
    0.562757134668604683339000099272694, 0.433395394129247190799265943165784,
    0.294392862701460198131126603103866, 0.148874338981631210884826001129720,
};
const KRONROD = [10]f64{
    0.011694638867371874278064396062192, 0.032558162307964727478818972459390,
    0.054755896574351996031381300244580, 0.075039674810919952767043140916190,
    0.093125454583697605535065465083366, 0.109387158802297641899210590325805,
    0.123491976262065851077958109585166, 0.134709217311473325928054001771707,
    0.142775938577060080797094273138717, 0.147739104901338491374841515972068,
};
const KRONROD_MIDDLE: f64 = 0.149445554002916905664936468389821;
/// Gauss's weights at every second node of `NODES`, from the second.
const GAUSS = [5]f64{
    0.066671344308688137593568809893332, 0.149451349150580593145871339696,
    0.219086362515982043995534934228163, 0.269266719309996355091226921569469,
    0.295524224714752870173815619188769,
};
/// How many times one rounding of what they sum two rules may differ by and it be rounding: a
/// value is worked out in a few steps, and the rules weigh theirs differently.
const ROUNDINGS: f64 = 16;
/// A smooth integrand's finer rule errs by far less than the two rules differ by. Where an
/// interval and its halves part by more than this share of it and the halves see nothing, a corner
/// lies by the middle, before the outermost node of either.
const CORNER_SHARE: f64 = 0.01;
/// How much of a half either side of the middle is asked across: the corners its rule misses,
/// nearer the middle than a 460th of it, then lie before the first node off the middle's own.
const ACROSS: f64 = 1.0 / 16.0;

/// What an integrand is at a place: `n` functions' values, and what one rounding of the numbers
/// each is worked out from changes it by.
pub fn Value(comptime n: usize) type {
    return struct { value: [n]f64, rough: [n]f64 = @splat(0) };
}

/// The integrals of `n` functions taken together: how far each is off, and of that what one
/// rounding is; and the integrals of their magnitudes.
pub fn Result(comptime n: usize) type {
    return struct {
        value: [n]f64 = @splat(0),
        off: [n]f64 = @splat(0),
        rounding: [n]f64 = @splat(0),
        size: [n]f64 = @splat(0),

        const Self = @This();

        pub fn add(self: *Self, other: Self) void {
            inline for (.{ "value", "off", "rounding", "size" }) |name| {
                for (&@field(self, name), @field(other, name)) |*a, b| a.* += b;
            }
        }
    };
}

/// Results summed over the pieces of a curve or a face, compensated: a spline of 250 spans is
/// some thousand pieces, and the bounds of the measures count no rounding by their number.
pub fn Sum(comptime n: usize) type {
    return struct {
        values: [n]Compensated = @splat(.{}),
        rest: Result(n) = .{},

        pub fn add(self: *@This(), part: Result(n)) void {
            for (&self.values, part.value) |*sum, v| sum.add(v);
            self.rest.add(part);
        }

        pub fn result(self: *const @This()) Result(n) {
            var out = self.rest;
            for (&out.value, self.values) |*v, sum| v.* = sum.value();
            return out;
        }
    };
}

/// How much the calls that share it may work: `left` applications of the rule in all, `depth`
/// halvings of an interval. A call that would pass either, or meets a value that is no number,
/// keeps the disagreement as the error and sets `spent`, for the caller to refuse by.
pub const Budget = struct { left: u32, depth: u32, spent: bool = false };

/// The integral from `a` to `b` (either way) of `of.at(t) Value(n)`, smooth inside: the caller
/// cuts it at every kink, and measures `t` from a place its integrand is sharp at (a rounding is
/// in proportion to `t`). `of.allowed(size) [n]f64` is what the rules may differ by on an
/// interval, for the magnitudes' integrals over the whole one; a halving's parts are held to
/// the same, so a corner of the integrand is halved until what is left of it is small, not
/// for ever.
pub fn integrate(comptime n: usize, of: anytype, a: f64, b: f64, budget: *Budget) Result(n) {
    budget.left -|= 1;
    const whole = rule(n, of, a, b);
    var loose = false;
    var out = refine(n, of, a, b, whole, of.allowed(whole.size), 0, budget, &loose);
    // Rules agree by accident too, and then by any amount: what was allowed, once
    if (loose) for (&out.off, of.allowed(out.size)) |*off, allowed| if (std.math.isFinite(allowed)) {
        off.* += allowed;
    };
    return out;
}

fn refine(comptime n: usize, of: anytype, a: f64, b: f64, whole: Result(n), asked: [n]f64, depth: u32, budget: *Budget, loose: *bool) Result(n) {
    if (rounded(n, whole)) return kept(n, whole, whole);
    const middle = a + (b - a) / 2;
    if (!finite(n, whole) or depth >= budget.depth or budget.left < 2 or middle == a or middle == b) {
        budget.spent = true;
        return kept(n, whole, whole);
    }
    budget.left -= 2;
    const halves = [2]Result(n){ rule(n, of, a, middle), rule(n, of, middle, b) };
    var both: Result(n) = .{};
    for (halves) |h| both.add(h);
    // The halves see more of the integrand's size than the whole did, where it has a peak
    var allowed = of.allowed(both.size);
    for (&allowed, asked) |*x, y| x.* = @max(x.*, y);
    if (agree(n, whole, both, allowed)) {
        loose.* = true;
        return kept(n, whole, both);
    }
    // Both halves clean at once: what the whole saw is gone, or by the middle, where they miss it
    if (within(n, both, allowed)) loose.* = true;
    if (hidden(n, whole, both, allowed) and budget.left > 0) {
        const near = (b - a) / 2 * ACROSS;
        const low = middle - near;
        const high = middle + near;
        budget.left -= 1;
        const across = rule(n, of, low, high);
        if (!within(n, across, allowed) and budget.left >= 2) {
            budget.left -= 2;
            var out = refine(n, of, a, low, rule(n, of, a, low), allowed, depth + 1, budget, loose);
            out.add(refine(n, of, low, high, across, allowed, depth + 1, budget, loose));
            out.add(refine(n, of, high, b, rule(n, of, high, b), allowed, depth + 1, budget, loose));
            return out;
        }
    }
    var out = refine(n, of, a, middle, halves[0], allowed, depth + 1, budget, loose);
    out.add(refine(n, of, middle, b, halves[1], allowed, depth + 1, budget, loose));
    return out;
}

/// Whether what `whole` and `both`, its halves, part by is of a corner the halves do not see.
fn hidden(comptime n: usize, whole: Result(n), both: Result(n), allowed: [n]f64) bool {
    if (!within(n, both, allowed)) return false;
    for (0..n) |k| {
        const apart = @abs(whole.value[k] - both.value[k]);
        if (apart > @max(allowed[k], ROUNDINGS * both.rounding[k], CORNER_SHARE * whole.off[k])) return true;
    }
    return false;
}

/// Whether an interval's two rules agree to what is allowed or to rounding.
fn within(comptime n: usize, r: Result(n), allowed: [n]f64) bool {
    for (r.off, r.rounding, allowed) |off, rounding, most| if (!(off <= @max(most, ROUNDINGS * rounding))) return false;
    return true;
}

/// Whether what the two rules differ by is rounding, all of it.
fn rounded(comptime n: usize, r: Result(n)) bool {
    for (r.off, r.rounding) |off, one| if (!(off <= ROUNDINGS * one)) return false;
    return true;
}

fn finite(comptime n: usize, r: Result(n)) bool {
    for (r.off) |off| if (!std.math.isFinite(off)) return false;
    return true;
}

/// Whether an interval's rules agree to what is allowed, its halves' too, and it with them.
fn agree(comptime n: usize, whole: Result(n), both: Result(n), allowed: [n]f64) bool {
    for (0..n) |k| {
        const most = @max(allowed[k], ROUNDINGS * whole.rounding[k], ROUNDINGS * both.rounding[k]);
        if (!(whole.off[k] <= most and both.off[k] <= most and @abs(whole.value[k] - both.value[k]) <= most)) return false;
    }
    return true;
}

/// `both`, the finest reading of an interval, off by the most its rules part by and a rounding.
fn kept(comptime n: usize, whole: Result(n), both: Result(n)) Result(n) {
    var out = both;
    for (&out.off, whole.value, both.value, both.rounding) |*off, x, y, rounding| off.* = @max(off.*, @abs(x - y)) + rounding;
    return out;
}

/// The pair of rules on one interval: the finer one's value, how far the coarser lies off, and
/// one rounding of both: the values' own, their sums', and, by how much the values change over
/// the interval, that of the places they are asked at.
fn rule(comptime n: usize, of: anytype, a: f64, b: f64) Result(n) {
    const middle = a + (b - a) / 2;
    const half = (b - a) / 2;
    const first = of.at(middle);
    var fine: [n]f64 = undefined;
    var coarse: [n]f64 = @splat(0);
    var size: [n]f64 = undefined;
    var rough: [n]f64 = undefined;
    for (0..n) |k| {
        fine[k] = KRONROD_MIDDLE * first.value[k];
        size[k] = KRONROD_MIDDLE * @abs(first.value[k]);
        rough[k] = KRONROD_MIDDLE * first.rough[k];
    }
    var change: [n]f64 = @splat(0);
    var before: [2][n]f64 = undefined;
    for (NODES, KRONROD, 0..) |x, w, i| {
        const low = of.at(middle - half * x);
        const high = of.at(middle + half * x);
        for (0..n) |k| {
            const pair = low.value[k] + high.value[k];
            fine[k] += w * pair;
            size[k] += w * (@abs(low.value[k]) + @abs(high.value[k]));
            rough[k] += w * (low.rough[k] + high.rough[k]);
            if (i % 2 == 1) coarse[k] += GAUSS[i / 2] * pair;
            if (i > 0) change[k] += @abs(low.value[k] - before[0][k]) + @abs(high.value[k] - before[1][k]);
        }
        before = .{ low.value, high.value };
    }
    const place = std.math.floatEps(f64) * @max(@abs(a), @abs(b));
    var out: Result(n) = undefined;
    for (0..n) |k| {
        change[k] += @abs(before[0][k] - first.value[k]) + @abs(before[1][k] - first.value[k]);
        out.value[k] = half * fine[k];
        out.off[k] = @abs(half * (fine[k] - coarse[k]));
        out.size[k] = @abs(half) * size[k];
        out.rounding[k] = @abs(half) * rough[k] + std.math.floatEps(f64) * out.size[k] + place * change[k];
    }
    return out;
}
