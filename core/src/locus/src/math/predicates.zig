//! Exact geometric predicates: the sign of `orient2d`, `incircle` and `orient3d` is always
//! right, however close the points are to degenerate. A port of Jonathan Shewchuk's
//! adaptive-precision predicates (`predicates.c`, public domain, 1996): each predicate
//! computes a floating-point estimate with an error bound and returns it when the sign is
//! certain; otherwise it re-computes with floating-point expansions (sums of doubles that
//! represent a value exactly) in stages, each stage reusing the last, until the sign is
//! certain. The expansion arithmetic needs round-to-nearest `f64` with no fused
//! multiply-add, which `@setFloatMode(.strict)` and the no-`@mulAdd` rule keep (architecture
//! §6, D6).
//!
//! The expansions are exact while the arithmetic neither overflows nor underflows, down
//! to their lowest components (about 2^-53 per factor below the products of two
//! (`orient2d`), three (`orient3d`) or four (`incircle`, the radical predicates)
//! coordinate differences): for coordinates that are zero or between 2^-200 and 2^200 in
//! magnitude (`expansionsHold`; models, in mm, lie far inside). Every predicate here is
//! exact for every finite input besides, as CGAL's filtered predicates are, a static
//! filter's range checked and exact numbers behind it: out of that range the same formula
//! runs on integers times a power of two (`Wide`, for `incircle`, `orient3d` and the
//! radical predicates; `orient2dTiny` for `orient2d`, which tells its range by its
//! products). A coordinate the least double off zero is a rounding the 2D fuzzers draw
//! (the overlay fuzz target, 2026-11-22, db), and a predicate that is exact only in a
//! range nothing enforces is wrong without a sign of it (the audit of 2026-11-22: a point
//! the least double beside a circle's top read on it).
//!
//! Costs: the certain cases are a few multiplications; the adaptive stages run only near
//! degeneracy, and the last (exact) stage of `incircle` is a few thousand operations.
//!
//! The second half of the file holds the **radical predicates** the 2D overlay's circles
//! need (`inCircle`, `lineCircleDiscriminant`, `lineCircleCrossing`, `compareArcX`,
//! `compareArcXWithLine`; research/li-chen-egc.md §2, D26), and those of the hull of a
//! sketch's arcs (`outerTangents`, `tangentSign`, `directionSign`). Each expression there has
//! bounded depth and `f64` leaves, so its sign is exact without big numbers or root
//! bounds: a floating evaluation carrying an error bound (`Approx`, forward error analysis)
//! decides the easy cases, and otherwise the same formula runs on expansions (`Exact`),
//! with square roots removed by squaring once the sign of what they are added to is known
//! (`signPlusSqrt`). Each formula is written once, generic over the number type.

const std = @import("std");

comptime {
    @setFloatMode(.strict);
}

/// 2^27 + 1: `split` multiplies by it to cut a double into two halves of 26 bits.
const SPLITTER: f64 = 134217729.0;
/// 2^-53, the largest relative error of a rounded `f64` operation.
const EPSILON: f64 = 1.1102230246251565e-16;
/// Below this sum of `orient2d`'s two products, the expansions' lowest components may be
/// subnormal or lost (each stage reaches about 2^-106 below the products), and the sign is
/// decided exactly another way (`orient2dTiny`).
const ORIENT_UNDERFLOW: f64 = 0x1p-800;
/// Below this, a nonzero rounding tail of a coordinate difference makes the later stages'
/// products underflow (a tail times a tail reaches its square, and the products' own
/// rounding 2^-53 below that), and the sign is decided exactly another way
/// (`orient2dTiny`): (0.25 + 5e-324) − 0 is 0.25 and a tail of 5e-324, which times 0.25
/// is nothing, where it is the whole determinant.
const ORIENT_TAIL_UNDERFLOW: f64 = 0x1p-450;
/// The bits of a double's significand, as `orient2dTiny` takes it for an integer.
const SIGNIFICAND_BITS: i32 = 53;
/// The bits of a coordinate as an integer at the least exponent of six doubles: 53 bits
/// shifted by up to 971 + 1126.
const TINY_COORDINATE_BITS: usize = 53 + 971 + 1126;
/// Limbs of such a coordinate, and of a product of two differences of such: the bits in
/// limbs of the target's word (64 bits natively, 32 on wasm32, where 36 limbs held 1152
/// bits and the least double beside a coordinate of 2^26 ran out of the buffer; the audit
/// of 2026-11-22), and the two limbs more `shiftLeft` asks for.
const TINY_COORDINATE_LIMBS: usize = (TINY_COORDINATE_BITS + @bitSizeOf(std.math.big.Limb) - 1) / @bitSizeOf(std.math.big.Limb) + 2;
const TINY_PRODUCT_LIMBS: usize = 2 * TINY_COORDINATE_LIMBS + 2;
/// The least and the greatest magnitude of a nonzero coordinate the expansions are exact
/// for: such doubles are whole multiples of 2^-252, a product of four of them or of their
/// differences' rounding tails a multiple of 2^-1008, which a double holds, and at most
/// 2^804.
const EXPANSION_LEAST: f64 = 0x1p-200;
const EXPANSION_MOST: f64 = 0x1p200;
/// The bits of a `Wide`: a polynomial of degree four in coordinates of any finite doubles
/// (each `TINY_COORDINATE_BITS` at most beside another), and room for its sums and small
/// factors.
const WIDE_BITS: usize = 4 * TINY_COORDINATE_BITS + 256;
const WIDE_LIMBS: usize = (WIDE_BITS + @bitSizeOf(std.math.big.Limb) - 1) / @bitSizeOf(std.math.big.Limb) + 2;
/// Below this computed bound an `Approx` product's error terms may have rounded to less
/// than they are (a product of two doubles below the least double is nothing), and the
/// bound takes `FILTER_UNDERFLOW` more: the most four such terms lose, with room.
const FILTER_FLOOR: f64 = 0x1p-1000;
const FILTER_UNDERFLOW: f64 = 0x1p-1070;
/// The magnitudes of an `Approx` quotient's operands and their bounds the quotient's own
/// bound is computed for: its products and quotients stay clear of the underflow and the
/// overflow between them.
const DIVISION_LEAST: f64 = 0x1p-250;
const DIVISION_MOST: f64 = 0x1p250;

// The error bounds of the estimates (Shewchuk's, derived in the paper for each stage).
const RESULT_ERR_BOUND: f64 = (3.0 + 8.0 * EPSILON) * EPSILON;
const CCW_ERR_BOUND_A: f64 = (3.0 + 16.0 * EPSILON) * EPSILON;
const CCW_ERR_BOUND_B: f64 = (2.0 + 12.0 * EPSILON) * EPSILON;
const CCW_ERR_BOUND_C: f64 = (9.0 + 64.0 * EPSILON) * EPSILON * EPSILON;
const O3D_ERR_BOUND_A: f64 = (7.0 + 56.0 * EPSILON) * EPSILON;
const O3D_ERR_BOUND_B: f64 = (3.0 + 28.0 * EPSILON) * EPSILON;
const O3D_ERR_BOUND_C: f64 = (26.0 + 288.0 * EPSILON) * EPSILON * EPSILON;
const ICC_ERR_BOUND_A: f64 = (10.0 + 96.0 * EPSILON) * EPSILON;
const ICC_ERR_BOUND_B: f64 = (4.0 + 48.0 * EPSILON) * EPSILON;
const ICC_ERR_BOUND_C: f64 = (44.0 + 576.0 * EPSILON) * EPSILON * EPSILON;

/// The absolute error of one rounded operation, as a share of its rounded result:
/// `|fl(x) − x| ≤ ε|x| ≤ ε|fl(x)| / (1 − ε)`.
const ROUNDING: f64 = EPSILON * (1.0 + 2.0 * EPSILON);
/// What an `Approx` error bound is multiplied by to cover the roundings of computing the
/// bound itself (at most a dozen operations, each within `ε`).
const ERR_INFLATE: f64 = 1.0 + 16.0 * EPSILON;
// The expansion capacities of the radical predicates' exact paths: the bound on the
// components of each formula's longest expression (a difference of two doubles has two,
// a product of expansions of `m` and `n` at most `2mn`, a sum `m + n`).
/// `r² − |p − c|²`: 2 + 16.
const IN_CIRCLE_CAP: usize = 18;
/// `(b − a)·(d − c)` and the cross product alike: two products of 8.
const DOT_CAP: usize = 16;
/// `r²·|d|² − (f × d)²`: 2·2·16 + 2·16·16.
const DISCRIMINANT_CAP: usize = 576;
/// `4e²b₁ − (e² + b₁ − b₂)²` of `compareArcX`: 2·(2·8·10) + 2·28·28.
const COMPARE_ARC_CAP: usize = 1888;
/// `h²B − A²` of `compareArcXWithLine`: 2·8·10 + 2·16·16.
const ARC_LINE_CAP: usize = 672;
/// `h₂N₁ − h₁N₂` of `compareLineX`, each `N` of 12: 2·2·12 + 2·2·12.
const LINE_X_CAP: usize = 96;
/// `d² − (r₁ ± r₂)²`: two squared differences (8 components each) and a squared sum (8).
const CIRCLE_PAIR_CAP: usize = 32;
/// `k²|w|² + 2km(w·d) + m²|d|² − (w·d⊥)²` of `tangentSign`: 2·8·16 + 2·(2·8·16) + 2·8·16
/// + 2·16·16.
const TANGENT_CAP: usize = 1536;
/// `m²|v|² − (w·v)²` of `directionSign`: 2·8·16 + 2·16·16.
const DIRECTION_CAP: usize = 768;

/// A sum or product as the rounded result `hi` and the exact remainder `lo`: `hi + lo` is
/// the exact value.
const Pair = struct { hi: f64, lo: f64 };

/// `a + b` exactly, when `|a| >= |b|`.
inline fn fastTwoSum(a: f64, b: f64) Pair {
    const x = a + b;
    const bvirt = x - a;
    return .{ .hi = x, .lo = b - bvirt };
}

/// `a + b` exactly.
inline fn twoSum(a: f64, b: f64) Pair {
    const x = a + b;
    const bvirt = x - a;
    const avirt = x - bvirt;
    const bround = b - bvirt;
    const around = a - avirt;
    return .{ .hi = x, .lo = around + bround };
}

/// `a - b` exactly.
inline fn twoDiff(a: f64, b: f64) Pair {
    const x = a - b;
    return .{ .hi = x, .lo = twoDiffTail(a, b, x) };
}

/// The remainder of `a - b` given its rounded result `x`.
inline fn twoDiffTail(a: f64, b: f64, x: f64) f64 {
    const bvirt = a - x;
    const avirt = x + bvirt;
    const bround = bvirt - b;
    const around = a - avirt;
    return around + bround;
}

/// `a` as two non-overlapping halves of 26 bits each (Dekker's split).
inline fn split(a: f64) Pair {
    const c = SPLITTER * a;
    const abig = c - a;
    const hi = c - abig;
    return .{ .hi = hi, .lo = a - hi };
}

/// `a * b` exactly.
inline fn twoProduct(a: f64, b: f64) Pair {
    const x = a * b;
    const as = split(a);
    const bs = split(b);
    return .{ .hi = x, .lo = productTail(as, bs, x) };
}

/// `a * b` exactly, `b` split already.
inline fn twoProductPresplit(a: f64, b: f64, bs: Pair) Pair {
    const x = a * b;
    return .{ .hi = x, .lo = productTail(split(a), bs, x) };
}

inline fn productTail(as: Pair, bs: Pair, x: f64) f64 {
    const err1 = x - (as.hi * bs.hi);
    const err2 = err1 - (as.lo * bs.hi);
    const err3 = err2 - (as.hi * bs.lo);
    return (as.lo * bs.lo) - err3;
}

/// `a * a` exactly.
inline fn square(a: f64) Pair {
    const x = a * a;
    const as = split(a);
    const err1 = x - (as.hi * as.hi);
    const err3 = err1 - ((as.hi + as.hi) * as.lo);
    return .{ .hi = x, .lo = (as.lo * as.lo) - err3 };
}

/// `(a1 + a0) + b` as three components, least significant first.
inline fn twoOneSum(a1: f64, a0: f64, b: f64) [3]f64 {
    const i = twoSum(a0, b);
    const x = twoSum(a1, i.hi);
    return .{ i.lo, x.lo, x.hi };
}

/// `(a1 + a0) - b` as three components, least significant first.
inline fn twoOneDiff(a1: f64, a0: f64, b: f64) [3]f64 {
    const i = twoDiff(a0, b);
    const x = twoSum(a1, i.hi);
    return .{ i.lo, x.lo, x.hi };
}

/// `(a1 + a0) + (b1 + b0)` as a four-component expansion, least significant first.
inline fn twoTwoSum(a1: f64, a0: f64, b1: f64, b0: f64) [4]f64 {
    const j = twoOneSum(a1, a0, b0);
    const x = twoOneSum(j[2], j[1], b1);
    return .{ j[0], x[0], x[1], x[2] };
}

/// `(a1 + a0) - (b1 + b0)` as a four-component expansion, least significant first.
inline fn twoTwoDiff(a1: f64, a0: f64, b1: f64, b0: f64) [4]f64 {
    const j = twoOneDiff(a1, a0, b0);
    const x = twoOneDiff(j[2], j[1], b1);
    return .{ j[0], x[0], x[1], x[2] };
}

/// `(a1 + a0) * b` as a four-component expansion, least significant first.
inline fn twoOneProduct(a1: f64, a0: f64, b: f64) [4]f64 {
    const bs = split(b);
    const i = twoProductPresplit(a0, b, bs);
    const j = twoProductPresplit(a1, b, bs);
    const k = twoSum(i.hi, j.lo);
    const x = fastTwoSum(j.hi, k.hi);
    return .{ i.lo, k.lo, x.lo, x.hi };
}

/// The sum of the expansions `e` and `f` into `h`, zero components dropped; the number of
/// components written. `h` holds at least `e.len + f.len`.
fn expansionSum(e: []const f64, f: []const f64, h: []f64) usize {
    var eindex: usize = 0;
    var findex: usize = 0;
    var hindex: usize = 0;
    var enow = e[0];
    var fnow = f[0];
    var q: f64 = undefined;
    if ((fnow > enow) == (fnow > -enow)) {
        q = enow;
        eindex = 1;
        if (eindex < e.len) enow = e[eindex];
    } else {
        q = fnow;
        findex = 1;
        if (findex < f.len) fnow = f[findex];
    }
    if (eindex < e.len and findex < f.len) {
        var s: Pair = undefined;
        if ((fnow > enow) == (fnow > -enow)) {
            s = fastTwoSum(enow, q);
            eindex += 1;
            if (eindex < e.len) enow = e[eindex];
        } else {
            s = fastTwoSum(fnow, q);
            findex += 1;
            if (findex < f.len) fnow = f[findex];
        }
        q = s.hi;
        if (s.lo != 0.0) {
            h[hindex] = s.lo;
            hindex += 1;
        }
        while (eindex < e.len and findex < f.len) {
            if ((fnow > enow) == (fnow > -enow)) {
                s = twoSum(q, enow);
                eindex += 1;
                if (eindex < e.len) enow = e[eindex];
            } else {
                s = twoSum(q, fnow);
                findex += 1;
                if (findex < f.len) fnow = f[findex];
            }
            q = s.hi;
            if (s.lo != 0.0) {
                h[hindex] = s.lo;
                hindex += 1;
            }
        }
    }
    while (eindex < e.len) {
        const s = twoSum(q, enow);
        eindex += 1;
        if (eindex < e.len) enow = e[eindex];
        q = s.hi;
        if (s.lo != 0.0) {
            h[hindex] = s.lo;
            hindex += 1;
        }
    }
    while (findex < f.len) {
        const s = twoSum(q, fnow);
        findex += 1;
        if (findex < f.len) fnow = f[findex];
        q = s.hi;
        if (s.lo != 0.0) {
            h[hindex] = s.lo;
            hindex += 1;
        }
    }
    if (q != 0.0 or hindex == 0) {
        h[hindex] = q;
        hindex += 1;
    }
    return hindex;
}

/// The expansion `e` times `b` into `h`, zero components dropped; the number of components
/// written. `h` holds at least `2 * e.len`.
fn scaleExpansion(e: []const f64, b: f64, h: []f64) usize {
    const bs = split(b);
    var hindex: usize = 0;
    const first = twoProductPresplit(e[0], b, bs);
    var q = first.hi;
    if (first.lo != 0.0) {
        h[hindex] = first.lo;
        hindex += 1;
    }
    var eindex: usize = 1;
    while (eindex < e.len) : (eindex += 1) {
        const product = twoProductPresplit(e[eindex], b, bs);
        const sum = twoSum(q, product.lo);
        if (sum.lo != 0.0) {
            h[hindex] = sum.lo;
            hindex += 1;
        }
        const next = fastTwoSum(product.hi, sum.hi);
        q = next.hi;
        if (next.lo != 0.0) {
            h[hindex] = next.lo;
            hindex += 1;
        }
    }
    if (q != 0.0 or hindex == 0) {
        h[hindex] = q;
        hindex += 1;
    }
    return hindex;
}

/// The expansion's approximate value: its components summed.
fn estimate(e: []const f64) f64 {
    var q = e[0];
    for (e[1..]) |component| q += component;
    return q;
}

/// The sum of `values` correctly rounded: the double nearest the exact sum, ties to even,
/// so the same whatever order the values come in and the negation of the sum of their
/// negations (a mirror rounds it alike; a sum taken in order is neither). Shewchuk's grow-
/// expansion into `partials` (at least `values.len` long; the exact sum as non-overlapping
/// components, least first) and the rounding of the result as Python's `math.fsum`, which
/// corrects the half-way case the top components alone would round the wrong way. Finite
/// values whose sum does not overflow.
pub fn roundedSum(values: []const f64, partials: []f64) f64 {
    std.debug.assert(partials.len >= values.len);
    var n: usize = 0;
    for (values) |value| {
        var x = value;
        var kept: usize = 0;
        for (partials[0..n]) |y| {
            const s = if (@abs(x) < @abs(y)) fastTwoSum(y, x) else fastTwoSum(x, y);
            if (s.lo != 0) {
                partials[kept] = s.lo;
                kept += 1;
            }
            x = s.hi;
        }
        partials[kept] = x;
        n = kept + 1;
    }
    if (n == 0) return 0;
    n -= 1;
    var hi = partials[n];
    var lo: f64 = 0;
    while (n > 0) {
        n -= 1;
        const s = fastTwoSum(hi, partials[n]);
        hi = s.hi;
        lo = s.lo;
        if (lo != 0) break;
    }
    // Half-way between two doubles by the top components, the rest past it on lo's side
    if (n > 0 and ((lo < 0 and partials[n - 1] < 0) or (lo > 0 and partials[n - 1] > 0))) {
        const y = lo * 2;
        const x = hi + y;
        if (y == x - hi) hi = x;
    }
    return hi;
}

/// The normal of the plane through `a`, `b` and `c`, `(b − a) × (c − a)`: each coordinate
/// the exact cross product's, rounded once (`roundedSum` of its six products, each exact).
/// Crossed in floats, a long thin triangle's is the rounding its long sides' products
/// leave where they cancel. The same whichever corner is first, and negated exactly run
/// the other way or mirrored; zero only when the three lie on one line. For coordinates
/// whose products neither overflow nor underflow (`expansionsHold`; a model's do not).
pub fn planeNormal(a: [3]f64, b: [3]f64, c: [3]f64) [3]f64 {
    var n: [3]f64 = undefined;
    for (0..3) |k| {
        const i = (k + 1) % 3;
        const j = (k + 2) % 3;
        var terms: [12]f64 = undefined;
        for ([_][2][3]f64{ .{ a, b }, .{ b, c }, .{ c, a } }, 0..) |side, s| {
            const p = twoProduct(side[0][i], side[1][j]);
            const q = twoProduct(-side[0][j], side[1][i]);
            terms[4 * s ..][0..4].* = .{ p.hi, p.lo, q.hi, q.lo };
        }
        var partials: [12]f64 = undefined;
        n[k] = roundedSum(&terms, &partials);
    }
    return n;
}

/// An expansion of up to `capacity` components, with its length.
fn Expansion(comptime capacity: usize) type {
    return struct {
        items: [capacity]f64 = undefined,
        len: usize = 0,

        const Self = @This();

        fn slice(self: *const Self) []const f64 {
            return self.items[0..self.len];
        }

        fn fromFour(components: [4]f64) Self {
            var self: Self = .{ .len = 4 };
            self.items[0..4].* = components;
            return self;
        }

        fn one(value: f64) Self {
            var self: Self = .{ .len = 1 };
            self.items[0] = value;
            return self;
        }

        fn sum(e: []const f64, f: []const f64) Self {
            var self: Self = .{};
            self.len = expansionSum(e, f, &self.items);
            return self;
        }

        fn scaled(e: []const f64, b: f64) Self {
            var self: Self = .{};
            self.len = scaleExpansion(e, b, &self.items);
            return self;
        }

        fn last(self: *const Self) f64 {
            return self.items[self.len - 1];
        }
    };
}

/// The running total of an adaptive stage: two buffers, the sum written into the other.
fn Accumulator(comptime capacity: usize) type {
    return struct {
        buffers: [2]Expansion(capacity),
        current: u1 = 0,

        const Self = @This();

        fn init(start: Expansion(capacity)) Self {
            return .{ .buffers = .{ start, .{} } };
        }

        fn add(self: *Self, term: []const f64) void {
            const other = self.current ^ 1;
            self.buffers[other].len = expansionSum(self.buffers[self.current].slice(), term, &self.buffers[other].items);
            self.current = other;
        }

        fn value(self: *const Self) f64 {
            return self.buffers[self.current].last();
        }
    };
}

// ---------------------------------------------------------------------------------------
// orient2d

/// Positive when `a`, `b`, `c` turn counter-clockwise, negative when clockwise, zero when
/// collinear: the sign of the determinant `| ax-cx ay-cy ; bx-cx by-cy |`, always exact
/// (the value is exact only when the quick estimate was certain).
pub fn orient2d(a: [2]f64, b: [2]f64, c: [2]f64) f64 {
    const detleft = (a[0] - c[0]) * (b[1] - c[1]);
    const detright = (a[1] - c[1]) * (b[0] - c[0]);
    if (@abs(detleft) + @abs(detright) < ORIENT_UNDERFLOW) return orient2dTiny(a, b, c);
    return orient2dNormal(a, b, c, detleft, detright);
}

/// `orient2d` where its products are clear of the underflow: Shewchuk's stages.
fn orient2dNormal(a: [2]f64, b: [2]f64, c: [2]f64, detleft: f64, detright: f64) f64 {
    const det = detleft - detright;
    var detsum: f64 = undefined;
    if (detleft > 0.0) {
        if (detright <= 0.0) return det;
        detsum = detleft + detright;
    } else if (detleft < 0.0) {
        if (detright >= 0.0) return det;
        detsum = -detleft - detright;
    } else {
        return det;
    }
    const errbound = CCW_ERR_BOUND_A * detsum;
    if (det >= errbound or -det >= errbound) return det;
    return orient2dAdapt(a, b, c, detsum);
}

/// `orient2d` where its products near the underflow (a coordinate the least double off
/// zero: 0.625 times 5e-324 and 1.25 times it both round to 5e-324, and their difference
/// read collinear three points that turn clockwise; the overlay fuzz target's arc from a
/// circle's highest point down its west half to the least double east of its lowest point,
/// read as a half circle and its lowest point not cut, 2026-11-22, db). No scaling of the
/// points serves: their two products can cancel to the square of a difference 2^1076
/// times smaller than another, (0, 0), (5e-324, 0), (5, 5e-324). Each coordinate is an
/// integer times 2 to the least exponent of the six, and the determinant is computed in
/// those integers, exactly, in fixed buffers (Shewchuk's expansions assume no underflow;
/// exact integers, as CGAL's filtered predicates fall back to, assume nothing). The value
/// is the sign times the least double: the determinant is below every area a caller sums.
fn orient2dTiny(a: [2]f64, b: [2]f64, c: [2]f64) f64 {
    const Limb = std.math.big.Limb;
    const Mutable = std.math.big.int.Mutable;
    const coordinates = [6]f64{ a[0], a[1], b[0], b[1], c[0], c[1] };
    var least: i32 = std.math.maxInt(i32);
    for (coordinates) |x| {
        if (x != 0) least = @min(least, std.math.frexp(x).exponent - SIGNIFICAND_BITS);
    }
    if (least == std.math.maxInt(i32)) return 0;
    var limbs: [6][TINY_COORDINATE_LIMBS]Limb = undefined;
    var ints: [6]Mutable = undefined;
    for (coordinates, &limbs, &ints) |x, *buffer, *int| {
        const parts = std.math.frexp(x);
        const significand: i64 = @intFromFloat(std.math.ldexp(parts.significand, SIGNIFICAND_BITS));
        var small: [2]Limb = undefined;
        const m = Mutable.init(&small, significand);
        int.* = Mutable.init(buffer, 0);
        if (x != 0) int.shiftLeft(m.toConst(), @intCast(parts.exponent - SIGNIFICAND_BITS - least));
    }
    // The differences acx, acy, bcx, bcy, and the products acx·bcy, acy·bcx
    var difference_limbs: [4][TINY_COORDINATE_LIMBS + 1]Limb = undefined;
    var differences: [4]Mutable = undefined;
    for ([4][2]usize{ .{ 0, 4 }, .{ 1, 5 }, .{ 2, 4 }, .{ 3, 5 } }, &difference_limbs, &differences) |pair, *buffer, *d| {
        d.* = Mutable.init(buffer, 0);
        d.sub(ints[pair[0]].toConst(), ints[pair[1]].toConst());
    }
    var left_limbs: [TINY_PRODUCT_LIMBS]Limb = undefined;
    var right_limbs: [TINY_PRODUCT_LIMBS]Limb = undefined;
    var det_limbs: [TINY_PRODUCT_LIMBS + 1]Limb = undefined;
    var left = Mutable.init(&left_limbs, 0);
    var right = Mutable.init(&right_limbs, 0);
    var det = Mutable.init(&det_limbs, 0);
    left.mul(differences[0].toConst(), differences[3].toConst(), &.{}, null);
    right.mul(differences[1].toConst(), differences[2].toConst(), &.{}, null);
    det.sub(left.toConst(), right.toConst());
    if (det.toConst().eqlZero()) return 0;
    return if (det.positive) std.math.floatTrueMin(f64) else -std.math.floatTrueMin(f64);
}

fn orient2dAdapt(a: [2]f64, b: [2]f64, c: [2]f64, detsum: f64) f64 {
    const acx = a[0] - c[0];
    const bcx = b[0] - c[0];
    const acy = a[1] - c[1];
    const bcy = b[1] - c[1];

    const detleft = twoProduct(acx, bcy);
    const detright = twoProduct(acy, bcx);
    const bexp = twoTwoDiff(detleft.hi, detleft.lo, detright.hi, detright.lo);
    var det = estimate(&bexp);
    var errbound = CCW_ERR_BOUND_B * detsum;
    if (det >= errbound or -det >= errbound) return det;

    const acxtail = twoDiffTail(a[0], c[0], acx);
    const bcxtail = twoDiffTail(b[0], c[0], bcx);
    const acytail = twoDiffTail(a[1], c[1], acy);
    const bcytail = twoDiffTail(b[1], c[1], bcy);
    if (acxtail == 0.0 and acytail == 0.0 and bcxtail == 0.0 and bcytail == 0.0) return det;
    for ([_]f64{ acxtail, acytail, bcxtail, bcytail }) |tail| {
        if (tail != 0.0 and @abs(tail) < ORIENT_TAIL_UNDERFLOW) return orient2dTiny(a, b, c);
    }

    errbound = CCW_ERR_BOUND_C * detsum + RESULT_ERR_BOUND * @abs(det);
    det += (acx * bcytail + bcy * acxtail) - (acy * bcxtail + bcx * acytail);
    if (det >= errbound or -det >= errbound) return det;

    var s = twoProduct(acxtail, bcy);
    var t = twoProduct(acytail, bcx);
    var u = twoTwoDiff(s.hi, s.lo, t.hi, t.lo);
    const c1 = Expansion(8).sum(&bexp, &u);

    s = twoProduct(acx, bcytail);
    t = twoProduct(acy, bcxtail);
    u = twoTwoDiff(s.hi, s.lo, t.hi, t.lo);
    const c2 = Expansion(12).sum(c1.slice(), &u);

    s = twoProduct(acxtail, bcytail);
    t = twoProduct(acytail, bcxtail);
    u = twoTwoDiff(s.hi, s.lo, t.hi, t.lo);
    const d = Expansion(16).sum(c2.slice(), &u);
    return d.last();
}

// ---------------------------------------------------------------------------------------
// orient3d

/// Positive when `d` lies below the plane through `a`, `b`, `c` (the three seen
/// counter-clockwise from above), negative when above, zero when coplanar: the sign of the
/// 3×3 determinant of `a-d`, `b-d`, `c-d`, always exact.
pub fn orient3d(a: [3]f64, b: [3]f64, c: [3]f64, d: [3]f64) f64 {
    if (!expansionsHold(&.{ a[0], a[1], a[2], b[0], b[1], b[2], c[0], c[1], c[2], d[0], d[1], d[2] })) return orient3dWide(a, b, c, d);
    const adx = a[0] - d[0];
    const bdx = b[0] - d[0];
    const cdx = c[0] - d[0];
    const ady = a[1] - d[1];
    const bdy = b[1] - d[1];
    const cdy = c[1] - d[1];
    const adz = a[2] - d[2];
    const bdz = b[2] - d[2];
    const cdz = c[2] - d[2];

    const bdxcdy = bdx * cdy;
    const cdxbdy = cdx * bdy;
    const cdxady = cdx * ady;
    const adxcdy = adx * cdy;
    const adxbdy = adx * bdy;
    const bdxady = bdx * ady;

    const det = adz * (bdxcdy - cdxbdy) + bdz * (cdxady - adxcdy) + cdz * (adxbdy - bdxady);
    const permanent = (@abs(bdxcdy) + @abs(cdxbdy)) * @abs(adz) +
        (@abs(cdxady) + @abs(adxcdy)) * @abs(bdz) +
        (@abs(adxbdy) + @abs(bdxady)) * @abs(cdz);
    const errbound = O3D_ERR_BOUND_A * permanent;
    if (det > errbound or -det > errbound) return det;
    // Every product has a coordinate's difference that is exactly zero: the four in a plane
    // square to an axis, say (a cap's points against its triangles)
    if (permanent == 0) return 0;
    return orient3dAdapt(a, b, c, d, permanent);
}

/// The products of one point's tails with the others' coordinates (`at_b`, `at_c` and the
/// like of the C): up to four components.
fn tailProducts(xtail: f64, ytail: f64, px: f64, py: f64, qx: f64, qy: f64) [2]Expansion(4) {
    // The first: xtail·py − ytail·px; the second: ytail·qx − xtail·qy.
    if (xtail == 0.0) {
        if (ytail == 0.0) return .{ Expansion(4).one(0.0), Expansion(4).one(0.0) };
        const first = twoProduct(-ytail, px);
        const second = twoProduct(ytail, qx);
        var f: Expansion(4) = .{ .len = 2 };
        f.items[0] = first.lo;
        f.items[1] = first.hi;
        var s: Expansion(4) = .{ .len = 2 };
        s.items[0] = second.lo;
        s.items[1] = second.hi;
        return .{ f, s };
    }
    if (ytail == 0.0) {
        const first = twoProduct(xtail, py);
        const second = twoProduct(-xtail, qy);
        var f: Expansion(4) = .{ .len = 2 };
        f.items[0] = first.lo;
        f.items[1] = first.hi;
        var s: Expansion(4) = .{ .len = 2 };
        s.items[0] = second.lo;
        s.items[1] = second.hi;
        return .{ f, s };
    }
    const xp = twoProduct(xtail, py);
    const yp = twoProduct(ytail, px);
    const yq = twoProduct(ytail, qx);
    const xq = twoProduct(xtail, qy);
    return .{
        Expansion(4).fromFour(twoTwoDiff(xp.hi, xp.lo, yp.hi, yp.lo)),
        Expansion(4).fromFour(twoTwoDiff(yq.hi, yq.lo, xq.hi, xq.lo)),
    };
}

fn orient3dAdapt(a: [3]f64, b: [3]f64, c: [3]f64, d: [3]f64, permanent: f64) f64 {
    const adx = a[0] - d[0];
    const bdx = b[0] - d[0];
    const cdx = c[0] - d[0];
    const ady = a[1] - d[1];
    const bdy = b[1] - d[1];
    const cdy = c[1] - d[1];
    const adz = a[2] - d[2];
    const bdz = b[2] - d[2];
    const cdz = c[2] - d[2];

    var p = twoProduct(bdx, cdy);
    var q = twoProduct(cdx, bdy);
    const bc = twoTwoDiff(p.hi, p.lo, q.hi, q.lo);
    const adet = Expansion(8).scaled(&bc, adz);

    p = twoProduct(cdx, ady);
    q = twoProduct(adx, cdy);
    const ca = twoTwoDiff(p.hi, p.lo, q.hi, q.lo);
    const bdet = Expansion(8).scaled(&ca, bdz);

    p = twoProduct(adx, bdy);
    q = twoProduct(bdx, ady);
    const ab = twoTwoDiff(p.hi, p.lo, q.hi, q.lo);
    const cdet = Expansion(8).scaled(&ab, cdz);

    const abdet = Expansion(16).sum(adet.slice(), bdet.slice());
    var fin = Accumulator(192).init(Expansion(192).sum(abdet.slice(), cdet.slice()));

    var det = estimate(fin.buffers[fin.current].slice());
    var errbound = O3D_ERR_BOUND_B * permanent;
    if (det >= errbound or -det >= errbound) return det;

    const adxtail = twoDiffTail(a[0], d[0], adx);
    const bdxtail = twoDiffTail(b[0], d[0], bdx);
    const cdxtail = twoDiffTail(c[0], d[0], cdx);
    const adytail = twoDiffTail(a[1], d[1], ady);
    const bdytail = twoDiffTail(b[1], d[1], bdy);
    const cdytail = twoDiffTail(c[1], d[1], cdy);
    const adztail = twoDiffTail(a[2], d[2], adz);
    const bdztail = twoDiffTail(b[2], d[2], bdz);
    const cdztail = twoDiffTail(c[2], d[2], cdz);
    if (adxtail == 0.0 and bdxtail == 0.0 and cdxtail == 0.0 and
        adytail == 0.0 and bdytail == 0.0 and cdytail == 0.0 and
        adztail == 0.0 and bdztail == 0.0 and cdztail == 0.0) return det;

    errbound = O3D_ERR_BOUND_C * permanent + RESULT_ERR_BOUND * @abs(det);
    det += (adz * ((bdx * cdytail + cdy * bdxtail) - (bdy * cdxtail + cdx * bdytail)) + adztail * (bdx * cdy - bdy * cdx)) +
        (bdz * ((cdx * adytail + ady * cdxtail) - (cdy * adxtail + adx * cdytail)) + bdztail * (cdx * ady - cdy * adx)) +
        (cdz * ((adx * bdytail + bdy * adxtail) - (ady * bdxtail + bdx * adytail)) + cdztail * (adx * bdy - ady * bdx));
    if (det >= errbound or -det >= errbound) return det;

    const at = tailProducts(adxtail, adytail, bdx, bdy, cdx, cdy); // at_b, at_c
    const bt = tailProducts(bdxtail, bdytail, cdx, cdy, adx, ady); // bt_c, bt_a
    const ct = tailProducts(cdxtail, cdytail, adx, ady, bdx, bdy); // ct_a, ct_b

    const bct = Expansion(8).sum(bt[0].slice(), ct[1].slice());
    fin.add(Expansion(16).scaled(bct.slice(), adz).slice());
    const cat = Expansion(8).sum(ct[0].slice(), at[1].slice());
    fin.add(Expansion(16).scaled(cat.slice(), bdz).slice());
    const abt = Expansion(8).sum(at[0].slice(), bt[1].slice());
    fin.add(Expansion(16).scaled(abt.slice(), cdz).slice());

    if (adztail != 0.0) fin.add(Expansion(8).scaled(&bc, adztail).slice());
    if (bdztail != 0.0) fin.add(Expansion(8).scaled(&ca, bdztail).slice());
    if (cdztail != 0.0) fin.add(Expansion(8).scaled(&ab, cdztail).slice());

    if (adxtail != 0.0) {
        if (bdytail != 0.0) {
            const pr = twoProduct(adxtail, bdytail);
            fin.add(&twoOneProduct(pr.hi, pr.lo, cdz));
            if (cdztail != 0.0) fin.add(&twoOneProduct(pr.hi, pr.lo, cdztail));
        }
        if (cdytail != 0.0) {
            const pr = twoProduct(-adxtail, cdytail);
            fin.add(&twoOneProduct(pr.hi, pr.lo, bdz));
            if (bdztail != 0.0) fin.add(&twoOneProduct(pr.hi, pr.lo, bdztail));
        }
    }
    if (bdxtail != 0.0) {
        if (cdytail != 0.0) {
            const pr = twoProduct(bdxtail, cdytail);
            fin.add(&twoOneProduct(pr.hi, pr.lo, adz));
            if (adztail != 0.0) fin.add(&twoOneProduct(pr.hi, pr.lo, adztail));
        }
        if (adytail != 0.0) {
            const pr = twoProduct(-bdxtail, adytail);
            fin.add(&twoOneProduct(pr.hi, pr.lo, cdz));
            if (cdztail != 0.0) fin.add(&twoOneProduct(pr.hi, pr.lo, cdztail));
        }
    }
    if (cdxtail != 0.0) {
        if (adytail != 0.0) {
            const pr = twoProduct(cdxtail, adytail);
            fin.add(&twoOneProduct(pr.hi, pr.lo, bdz));
            if (bdztail != 0.0) fin.add(&twoOneProduct(pr.hi, pr.lo, bdztail));
        }
        if (bdytail != 0.0) {
            const pr = twoProduct(-cdxtail, bdytail);
            fin.add(&twoOneProduct(pr.hi, pr.lo, adz));
            if (adztail != 0.0) fin.add(&twoOneProduct(pr.hi, pr.lo, adztail));
        }
    }

    if (adztail != 0.0) fin.add(Expansion(16).scaled(bct.slice(), adztail).slice());
    if (bdztail != 0.0) fin.add(Expansion(16).scaled(cat.slice(), bdztail).slice());
    if (cdztail != 0.0) fin.add(Expansion(16).scaled(abt.slice(), cdztail).slice());

    return fin.value();
}

// ---------------------------------------------------------------------------------------
// incircle

/// Positive when `d` lies inside the circle through `a`, `b`, `c` (given counter-clockwise),
/// negative when outside, zero when on it, always exact. With `a`, `b`, `c` clockwise the
/// sign is reversed.
pub fn incircle(a: [2]f64, b: [2]f64, c: [2]f64, d: [2]f64) f64 {
    if (!expansionsHold(&.{ a[0], a[1], b[0], b[1], c[0], c[1], d[0], d[1] })) return incircleWide(a, b, c, d);
    const adx = a[0] - d[0];
    const bdx = b[0] - d[0];
    const cdx = c[0] - d[0];
    const ady = a[1] - d[1];
    const bdy = b[1] - d[1];
    const cdy = c[1] - d[1];

    const bdxcdy = bdx * cdy;
    const cdxbdy = cdx * bdy;
    const alift = adx * adx + ady * ady;
    const cdxady = cdx * ady;
    const adxcdy = adx * cdy;
    const blift = bdx * bdx + bdy * bdy;
    const adxbdy = adx * bdy;
    const bdxady = bdx * ady;
    const clift = cdx * cdx + cdy * cdy;

    const det = alift * (bdxcdy - cdxbdy) + blift * (cdxady - adxcdy) + clift * (adxbdy - bdxady);
    const permanent = (@abs(bdxcdy) + @abs(cdxbdy)) * alift +
        (@abs(cdxady) + @abs(adxcdy)) * blift +
        (@abs(adxbdy) + @abs(bdxady)) * clift;
    const errbound = ICC_ERR_BOUND_A * permanent;
    if (det > errbound or -det > errbound) return det;
    return incircleAdapt(a, b, c, d, permanent);
}

/// `x² + y²` as a four-component expansion.
fn lift(x: f64, y: f64) [4]f64 {
    const xx = square(x);
    const yy = square(y);
    return twoTwoSum(xx.hi, xx.lo, yy.hi, yy.lo);
}

/// The 2D cross product `px·qy − qx·py` as a four-component expansion.
fn crossExpansion(px: f64, py: f64, qx: f64, qy: f64) [4]f64 {
    const p = twoProduct(px, qy);
    const q = twoProduct(qx, py);
    return twoTwoDiff(p.hi, p.lo, q.hi, q.lo);
}

/// One point's contribution `(x² + y²) · cross` as an expansion of up to 32 components.
fn liftedCross(cross: *const [4]f64, x: f64, y: f64) Expansion(32) {
    const xc = Expansion(8).scaled(cross, x);
    const xxc = Expansion(16).scaled(xc.slice(), x);
    const yc = Expansion(8).scaled(cross, y);
    const yyc = Expansion(16).scaled(yc.slice(), y);
    return Expansion(32).sum(xxc.slice(), yyc.slice());
}

/// The `bct`, `bctt` pair of the C (and `cat`/`catt`, `abt`/`abtt`): the cross products of
/// two points' tails with their coordinates.
const TailCross = struct { first: Expansion(8), second: Expansion(4) };

fn tailCross(pxtail: f64, pytail: f64, px: f64, py: f64, qxtail: f64, qytail: f64, qx: f64, qy: f64) TailCross {
    var ti = twoProduct(pxtail, qy);
    var tj = twoProduct(px, qytail);
    const u = twoTwoSum(ti.hi, ti.lo, tj.hi, tj.lo);
    ti = twoProduct(qxtail, -py);
    tj = twoProduct(qx, -pytail);
    const v = twoTwoSum(ti.hi, ti.lo, tj.hi, tj.lo);
    ti = twoProduct(pxtail, qytail);
    tj = twoProduct(qxtail, pytail);
    return .{
        .first = Expansion(8).sum(&u, &v),
        .second = Expansion(4).fromFour(twoTwoDiff(ti.hi, ti.lo, tj.hi, tj.lo)),
    };
}

fn incircleAdapt(a: [2]f64, b: [2]f64, c: [2]f64, d: [2]f64, permanent: f64) f64 {
    const adx = a[0] - d[0];
    const bdx = b[0] - d[0];
    const cdx = c[0] - d[0];
    const ady = a[1] - d[1];
    const bdy = b[1] - d[1];
    const cdy = c[1] - d[1];

    const bc = crossExpansion(bdx, bdy, cdx, cdy);
    const adet = liftedCross(&bc, adx, ady);
    const ca = crossExpansion(cdx, cdy, adx, ady);
    const bdet = liftedCross(&ca, bdx, bdy);
    const ab = crossExpansion(adx, ady, bdx, bdy);
    const cdet = liftedCross(&ab, cdx, cdy);

    const abdet = Expansion(64).sum(adet.slice(), bdet.slice());
    var fin = Accumulator(1152).init(Expansion(1152).sum(abdet.slice(), cdet.slice()));

    var det = estimate(fin.buffers[fin.current].slice());
    var errbound = ICC_ERR_BOUND_B * permanent;
    if (det >= errbound or -det >= errbound) return det;

    const adxtail = twoDiffTail(a[0], d[0], adx);
    const adytail = twoDiffTail(a[1], d[1], ady);
    const bdxtail = twoDiffTail(b[0], d[0], bdx);
    const bdytail = twoDiffTail(b[1], d[1], bdy);
    const cdxtail = twoDiffTail(c[0], d[0], cdx);
    const cdytail = twoDiffTail(c[1], d[1], cdy);
    if (adxtail == 0.0 and bdxtail == 0.0 and cdxtail == 0.0 and
        adytail == 0.0 and bdytail == 0.0 and cdytail == 0.0) return det;

    errbound = ICC_ERR_BOUND_C * permanent + RESULT_ERR_BOUND * @abs(det);
    det += ((adx * adx + ady * ady) * ((bdx * cdytail + cdy * bdxtail) - (bdy * cdxtail + cdx * bdytail)) +
        2.0 * (adx * adxtail + ady * adytail) * (bdx * cdy - bdy * cdx)) +
        ((bdx * bdx + bdy * bdy) * ((cdx * adytail + ady * cdxtail) - (cdy * adxtail + adx * cdytail)) +
            2.0 * (bdx * bdxtail + bdy * bdytail) * (cdx * ady - cdy * adx)) +
        ((cdx * cdx + cdy * cdy) * ((adx * bdytail + bdy * adxtail) - (ady * bdxtail + bdx * adytail)) +
            2.0 * (cdx * cdxtail + cdy * cdytail) * (adx * bdy - ady * bdx));
    if (det >= errbound or -det >= errbound) return det;

    const a_moves = adxtail != 0.0 or adytail != 0.0;
    const b_moves = bdxtail != 0.0 or bdytail != 0.0;
    const c_moves = cdxtail != 0.0 or cdytail != 0.0;
    const aa: [4]f64 = if (b_moves or c_moves) lift(adx, ady) else undefined;
    const bb: [4]f64 = if (c_moves or a_moves) lift(bdx, bdy) else undefined;
    const cc: [4]f64 = if (a_moves or b_moves) lift(cdx, cdy) else undefined;

    // The first-order terms of each tail: `tail · (2x · cross + lift_q · other_y − lift_p · other_y')`.
    var axtbc: Expansion(8) = undefined;
    var aytbc: Expansion(8) = undefined;
    var bxtca: Expansion(8) = undefined;
    var bytca: Expansion(8) = undefined;
    var cxtab: Expansion(8) = undefined;
    var cytab: Expansion(8) = undefined;
    if (adxtail != 0.0) {
        axtbc = Expansion(8).scaled(&bc, adxtail);
        firstOrder(&fin, &axtbc, 2.0 * adx, &cc, adxtail, bdy, &bb, -cdy);
    }
    if (adytail != 0.0) {
        aytbc = Expansion(8).scaled(&bc, adytail);
        firstOrder(&fin, &aytbc, 2.0 * ady, &bb, adytail, cdx, &cc, -bdx);
    }
    if (bdxtail != 0.0) {
        bxtca = Expansion(8).scaled(&ca, bdxtail);
        firstOrder(&fin, &bxtca, 2.0 * bdx, &aa, bdxtail, cdy, &cc, -ady);
    }
    if (bdytail != 0.0) {
        bytca = Expansion(8).scaled(&ca, bdytail);
        firstOrder(&fin, &bytca, 2.0 * bdy, &cc, bdytail, adx, &aa, -cdx);
    }
    if (cdxtail != 0.0) {
        cxtab = Expansion(8).scaled(&ab, cdxtail);
        firstOrder(&fin, &cxtab, 2.0 * cdx, &bb, cdxtail, ady, &aa, -bdy);
    }
    if (cdytail != 0.0) {
        cytab = Expansion(8).scaled(&ab, cdytail);
        firstOrder(&fin, &cytab, 2.0 * cdy, &aa, cdytail, bdx, &bb, -adx);
    }

    if (a_moves) {
        const t: TailCross = if (b_moves or c_moves)
            tailCross(bdxtail, bdytail, bdx, bdy, cdxtail, cdytail, cdx, cdy)
        else
            .{ .first = Expansion(8).one(0.0), .second = Expansion(4).one(0.0) };
        if (adxtail != 0.0) {
            secondOrder(&fin, &axtbc, adxtail, &t, 2.0 * adx);
            if (bdytail != 0.0) crossTail(&fin, &cc, adxtail, bdytail);
            if (cdytail != 0.0) crossTail(&fin, &bb, -adxtail, cdytail);
            thirdOrder(&fin, &t, adxtail, 2.0 * adx);
        }
        if (adytail != 0.0) {
            secondOrder(&fin, &aytbc, adytail, &t, 2.0 * ady);
            thirdOrder(&fin, &t, adytail, 2.0 * ady);
        }
    }
    if (b_moves) {
        const t: TailCross = if (c_moves or a_moves)
            tailCross(cdxtail, cdytail, cdx, cdy, adxtail, adytail, adx, ady)
        else
            .{ .first = Expansion(8).one(0.0), .second = Expansion(4).one(0.0) };
        if (bdxtail != 0.0) {
            secondOrder(&fin, &bxtca, bdxtail, &t, 2.0 * bdx);
            if (cdytail != 0.0) crossTail(&fin, &aa, bdxtail, cdytail);
            if (adytail != 0.0) crossTail(&fin, &cc, -bdxtail, adytail);
            thirdOrder(&fin, &t, bdxtail, 2.0 * bdx);
        }
        if (bdytail != 0.0) {
            secondOrder(&fin, &bytca, bdytail, &t, 2.0 * bdy);
            thirdOrder(&fin, &t, bdytail, 2.0 * bdy);
        }
    }
    if (c_moves) {
        const t: TailCross = if (a_moves or b_moves)
            tailCross(adxtail, adytail, adx, ady, bdxtail, bdytail, bdx, bdy)
        else
            .{ .first = Expansion(8).one(0.0), .second = Expansion(4).one(0.0) };
        if (cdxtail != 0.0) {
            secondOrder(&fin, &cxtab, cdxtail, &t, 2.0 * cdx);
            if (adytail != 0.0) crossTail(&fin, &bb, cdxtail, adytail);
            if (bdytail != 0.0) crossTail(&fin, &aa, -cdxtail, bdytail);
            thirdOrder(&fin, &t, cdxtail, 2.0 * cdx);
        }
        if (cdytail != 0.0) {
            secondOrder(&fin, &cytab, cdytail, &t, 2.0 * cdy);
            thirdOrder(&fin, &t, cdytail, 2.0 * cdy);
        }
    }

    return fin.value();
}

/// Adds `xtbc · twice + (lift_a · tail) · s_a + (lift_b · tail) · s_b` to `fin`.
fn firstOrder(fin: *Accumulator(1152), xtbc: *const Expansion(8), twice: f64, lift_a: *const [4]f64, tail: f64, s_a: f64, lift_b: *const [4]f64, s_b: f64) void {
    const temp16a = Expansion(16).scaled(xtbc.slice(), twice);
    const xta = Expansion(8).scaled(lift_a, tail);
    const temp16b = Expansion(16).scaled(xta.slice(), s_a);
    const xtb = Expansion(8).scaled(lift_b, tail);
    const temp16c = Expansion(16).scaled(xtb.slice(), s_b);
    const temp32a = Expansion(32).sum(temp16a.slice(), temp16b.slice());
    const temp48 = Expansion(48).sum(temp16c.slice(), temp32a.slice());
    fin.add(temp48.slice());
}

/// Adds `xtbc · tail + (t.first · tail) · twice` to `fin`.
fn secondOrder(fin: *Accumulator(1152), xtbc: *const Expansion(8), tail: f64, t: *const TailCross, twice: f64) void {
    const temp16a = Expansion(16).scaled(xtbc.slice(), tail);
    const xtbct = Expansion(16).scaled(t.first.slice(), tail);
    const temp32a = Expansion(32).scaled(xtbct.slice(), twice);
    const temp48 = Expansion(48).sum(temp16a.slice(), temp32a.slice());
    fin.add(temp48.slice());
}

/// Adds `(lift · tail_x) · tail_y` to `fin`.
fn crossTail(fin: *Accumulator(1152), lift_q: *const [4]f64, tail_x: f64, tail_y: f64) void {
    const temp8 = Expansion(8).scaled(lift_q, tail_x);
    const temp16a = Expansion(16).scaled(temp8.slice(), tail_y);
    fin.add(temp16a.slice());
}

/// Adds `(t.first · tail) · tail + (t.second · tail) · (twice + tail)` to `fin`.
fn thirdOrder(fin: *Accumulator(1152), t: *const TailCross, tail: f64, twice: f64) void {
    const xtbct = Expansion(16).scaled(t.first.slice(), tail);
    const temp32a = Expansion(32).scaled(xtbct.slice(), tail);
    const xtbctt = Expansion(8).scaled(t.second.slice(), tail);
    const temp16a = Expansion(16).scaled(xtbctt.slice(), twice);
    const temp16b = Expansion(16).scaled(xtbctt.slice(), tail);
    const temp32b = Expansion(32).sum(temp16a.slice(), temp16b.slice());
    const temp64 = Expansion(64).sum(temp32a.slice(), temp32b.slice());
    fin.add(temp64.slice());
}

// ---------------------------------------------------------------------------------------
// The range of the expansions, and exact numbers out of it

/// Whether the expansions are exact on these coordinates: each zero, or between
/// `EXPANSION_LEAST` and `EXPANSION_MOST` in magnitude.
inline fn expansionsHold(coordinates: []const f64) bool {
    var held = true;
    for (coordinates) |x| {
        const magnitude = @abs(x);
        held = held and (magnitude == 0 or (magnitude >= EXPANSION_LEAST and magnitude <= EXPANSION_MOST));
    }
    return held;
}

/// An integer times a power of two, in a fixed buffer: the exact number a predicate's
/// formula runs on where the expansions do not hold, with the operations of `Exact` (the
/// formulas are written once over the number type). Any finite double is one; a sum
/// aligns the two at the lesser exponent; nothing rounds, overflows or underflows. A
/// thousand times slower than an expansion and reached only out of the expansions'
/// range. A double that is not finite counts as zero (the predicates take finite input).
const Wide = struct {
    limbs: [WIDE_LIMBS]std.math.big.Limb = undefined,
    len: usize = 1,
    positive: bool = true,
    exponent: i32 = 0,

    const Mutable = std.math.big.int.Mutable;
    const Const = std.math.big.int.Const;

    fn constant(self: *const Wide) Const {
        return .{ .limbs = self.limbs[0..self.len], .positive = self.positive };
    }

    fn keep(self: *Wide, m: Mutable) void {
        self.len = m.len;
        self.positive = m.positive;
    }

    fn of(x: f64) Wide {
        var r: Wide = .{};
        var m = Mutable.init(&r.limbs, 0);
        if (x != 0 and std.math.isFinite(x)) {
            const parts = std.math.frexp(x);
            const significand: i64 = @intFromFloat(std.math.ldexp(parts.significand, SIGNIFICAND_BITS));
            m.set(significand);
            r.exponent = parts.exponent - SIGNIFICAND_BITS;
        }
        r.keep(m);
        return r;
    }

    fn isZero(self: *const Wide) bool {
        return self.constant().eqlZero();
    }

    /// The same number as an integer times 2^`exponent`, `exponent` no greater than its own.
    fn at(self: *const Wide, exponent: i32) Wide {
        var r: Wide = .{ .exponent = exponent };
        var m = Mutable.init(&r.limbs, 0);
        m.shiftLeft(self.constant(), @intCast(self.exponent - exponent));
        r.keep(m);
        return r;
    }

    fn add(a: Wide, b: Wide) Wide {
        if (a.isZero()) return b;
        if (b.isZero()) return a;
        const exponent = @min(a.exponent, b.exponent);
        const x = a.at(exponent);
        const y = b.at(exponent);
        var r: Wide = .{ .exponent = exponent };
        var m = Mutable.init(&r.limbs, 0);
        m.add(x.constant(), y.constant());
        r.keep(m);
        return r;
    }

    fn neg(a: Wide) Wide {
        var r = a;
        if (!r.isZero()) r.positive = !r.positive;
        return r;
    }

    fn sub(a: Wide, b: Wide) Wide {
        return a.add(b.neg());
    }

    fn diff(a: f64, b: f64) Wide {
        return of(a).sub(of(b));
    }

    fn mul(a: Wide, b: Wide) Wide {
        var r: Wide = .{ .exponent = a.exponent + b.exponent };
        var m = Mutable.init(&r.limbs, 0);
        m.mul(a.constant(), b.constant(), &.{}, null);
        r.keep(m);
        if (r.isZero()) r.exponent = 0;
        return r;
    }

    fn square(a: Wide) Wide {
        return a.mul(a);
    }

    fn sign(a: Wide) f64 {
        if (a.isZero()) return 0;
        return if (a.positive) 1 else -1;
    }
};

/// `orient3d` in exact numbers: the determinant of `a − d`, `b − d`, `c − d`.
fn orient3dWide(a: [3]f64, b: [3]f64, c: [3]f64, d: [3]f64) f64 {
    const adx = Wide.diff(a[0], d[0]);
    const ady = Wide.diff(a[1], d[1]);
    const adz = Wide.diff(a[2], d[2]);
    const bdx = Wide.diff(b[0], d[0]);
    const bdy = Wide.diff(b[1], d[1]);
    const bdz = Wide.diff(b[2], d[2]);
    const cdx = Wide.diff(c[0], d[0]);
    const cdy = Wide.diff(c[1], d[1]);
    const cdz = Wide.diff(c[2], d[2]);
    const det = adz.mul(bdx.mul(cdy).sub(cdx.mul(bdy)))
        .add(bdz.mul(cdx.mul(ady).sub(adx.mul(cdy))))
        .add(cdz.mul(adx.mul(bdy).sub(bdx.mul(ady))));
    return det.sign() * std.math.floatTrueMin(f64);
}

/// `incircle` in exact numbers: the determinant of the three points about `d`, lifted.
fn incircleWide(a: [2]f64, b: [2]f64, c: [2]f64, d: [2]f64) f64 {
    const adx = Wide.diff(a[0], d[0]);
    const ady = Wide.diff(a[1], d[1]);
    const bdx = Wide.diff(b[0], d[0]);
    const bdy = Wide.diff(b[1], d[1]);
    const cdx = Wide.diff(c[0], d[0]);
    const cdy = Wide.diff(c[1], d[1]);
    const alift = adx.square().add(ady.square());
    const blift = bdx.square().add(bdy.square());
    const clift = cdx.square().add(cdy.square());
    const det = alift.mul(bdx.mul(cdy).sub(cdx.mul(bdy)))
        .add(blift.mul(cdx.mul(ady).sub(adx.mul(cdy))))
        .add(clift.mul(adx.mul(bdy).sub(bdx.mul(ady))));
    return det.sign() * std.math.floatTrueMin(f64);
}

// ---------------------------------------------------------------------------------------
// Radical predicates: the overlay's circles (research/li-chen-egc.md §2, D26)

/// Which crossing of a horizontal line with a circle: `east` is `cx + √…`, `west` is
/// `cx − √…`.
pub const Side = enum { west, east };

/// Which crossing of a segment with a circle along the segment: `first` has the lesser
/// parameter (the `−√` root), `second` the greater.
pub const Root = enum { first, second };

/// Where a crossing's parameter lies against the segment `[0, 1]`.
pub const Place = enum { before, start, inside, end, after };

/// A floating-point value with a bound on its absolute error, carried through the
/// operations by forward error analysis: the filter of the radical predicates. A sign is
/// certain when the value's magnitude exceeds the bound (or the bound is zero). The bound
/// holds through an underflow too: a product below the least double is nothing, with no
/// relative error to show it, and its bound takes an absolute term there (a point the
/// least double beside a circle's top squared to nothing, and the filter read it on the
/// circle for certain; the audit of 2026-11-22). An overflow leaves a bound that is not a
/// number, and no sign is certain.
const Approx = struct {
    v: f64,
    err: f64,

    /// Zero, and known to be: what a product with it is too.
    fn exactZero(a: Approx) bool {
        return a.v == 0 and a.err == 0;
    }

    fn of(x: f64) Approx {
        return .{ .v = x, .err = 0 };
    }

    fn diff(a: f64, b: f64) Approx {
        const v = a - b;
        return .{ .v = v, .err = ROUNDING * @abs(v) * ERR_INFLATE };
    }

    fn add(a: Approx, b: Approx) Approx {
        const v = a.v + b.v;
        return .{ .v = v, .err = (a.err + b.err + ROUNDING * @abs(v)) * ERR_INFLATE };
    }

    fn sub(a: Approx, b: Approx) Approx {
        return a.add(.{ .v = -b.v, .err = b.err });
    }

    fn mul(a: Approx, b: Approx) Approx {
        const v = a.v * b.v;
        var err = (@abs(a.v) * b.err + @abs(b.v) * a.err + a.err * b.err + ROUNDING * @abs(v)) * ERR_INFLATE;
        if (err < FILTER_FLOOR and !a.exactZero() and !b.exactZero()) err += FILTER_UNDERFLOW;
        return .{ .v = v, .err = err };
    }

    fn square(a: Approx) Approx {
        return a.mul(a);
    }

    /// `a / b`, when `b` is certainly not zero.
    fn div(a: Approx, b: Approx) ?Approx {
        if (!(@abs(b.v) > b.err)) return null;
        const v = a.v / b.v;
        const least = @abs(b.v) - b.err;
        // Out of a range its terms neither underflow nor overflow in, no bound is given
        for ([_]f64{ a.v, a.err, b.v, b.err }) |x| {
            if (x != 0 and !(@abs(x) >= DIVISION_LEAST and @abs(x) <= DIVISION_MOST)) return null;
        }
        const err = ((@abs(a.v) * b.err + @abs(b.v) * a.err) / (@abs(b.v) * least) + ROUNDING * @abs(v)) * ERR_INFLATE;
        return .{ .v = v, .err = if (a.exactZero()) 0 else err + FILTER_UNDERFLOW };
    }

    /// `√a`, when `a`'s sign is certain; a negative `a` counts as zero (its square root is
    /// taken as the circle's nearest point, as the callers mean it).
    fn sqrt(a: Approx) ?Approx {
        const s = a.sign() orelse return null;
        if (s <= 0) return .{ .v = 0, .err = 0 };
        const v = @sqrt(a.v);
        // The true root lies between the roots of the bounds; three more roundings
        const width = @sqrt(a.v + a.err) - @sqrt(a.v - a.err);
        return .{ .v = v, .err = (width + 4.0 * ROUNDING * v) * ERR_INFLATE };
    }

    fn signed(a: Approx, s: f64) Approx {
        return .{ .v = s * a.v, .err = a.err };
    }

    fn neg(a: Approx) Approx {
        return a.signed(-1);
    }

    /// The sign, when certain.
    fn sign(a: Approx) ?f64 {
        if (@abs(a.v) > a.err) return if (a.v > 0) 1 else -1;
        if (a.err == 0) return 0;
        return null;
    }
};

/// The exact arithmetic a radical predicate falls back to: expansions of up to `capacity`
/// components, with sums (`expansionSum`) and products (`scaleExpansion` per component of
/// one factor, summed). The capacity is the bound on the predicate's longest expression,
/// asserted at each operation.
fn Exact(comptime capacity: usize) type {
    return struct {
        e: Expansion(capacity),

        const Self = @This();

        fn of(x: f64) Self {
            return .{ .e = Expansion(capacity).one(x) };
        }

        fn diff(a: f64, b: f64) Self {
            const d = twoDiff(a, b);
            var self: Self = .{ .e = .{ .len = 2 } };
            self.e.items[0] = d.lo;
            self.e.items[1] = d.hi;
            return self;
        }

        fn add(a: Self, b: Self) Self {
            std.debug.assert(a.e.len + b.e.len <= capacity);
            var r: Self = .{ .e = .{} };
            r.e.len = expansionSum(a.e.slice(), b.e.slice(), &r.e.items);
            return r;
        }

        fn neg(a: Self) Self {
            var r = a;
            for (r.e.items[0..r.e.len]) |*x| x.* = -x.*;
            return r;
        }

        fn sub(a: Self, b: Self) Self {
            return a.add(b.neg());
        }

        fn mul(a: Self, b: Self) Self {
            std.debug.assert(2 * a.e.len * b.e.len <= capacity);
            var acc = Accumulator(capacity).init(Expansion(capacity).scaled(a.e.slice(), b.e.items[0]));
            var scaled: Expansion(capacity) = .{};
            for (b.e.items[1..b.e.len]) |component| {
                scaled.len = scaleExpansion(a.e.slice(), component, &scaled.items);
                acc.add(scaled.slice());
            }
            return .{ .e = acc.buffers[acc.current] };
        }

        fn square(a: Self) Self {
            return a.mul(a);
        }

        /// The sign: that of the last (largest) component.
        fn sign(a: Self) f64 {
            return signOf(a.e.last());
        }
    };
}

fn signOf(x: f64) f64 {
    if (x > 0) return 1;
    if (x < 0) return -1;
    return 0;
}

fn sideSign(side: Side) f64 {
    return if (side == .east) 1 else -1;
}

// The formulas, each written once over a number type `N` (`Approx` or an `Exact`).

/// `(b − a)·(d − c)`.
fn dotOfDiffs(comptime N: type, a: [2]f64, b: [2]f64, c: [2]f64, d: [2]f64) N {
    return N.diff(b[0], a[0]).mul(N.diff(d[0], c[0])).add(N.diff(b[1], a[1]).mul(N.diff(d[1], c[1])));
}

/// `(b − a) × (d − c)`.
fn crossOfDiffs(comptime N: type, a: [2]f64, b: [2]f64, c: [2]f64, d: [2]f64) N {
    return N.diff(b[0], a[0]).mul(N.diff(d[1], c[1])).sub(N.diff(b[1], a[1]).mul(N.diff(d[0], c[0])));
}

/// `r² − |p − c|²`.
fn inCircleIn(comptime N: type, c: [2]f64, r: f64, p: [2]f64) N {
    return N.of(r).square().sub(dotOfDiffs(N, c, p, c, p));
}

/// `r²·|d|² − (f × d)²` with `d = b − a`, `f = a − c`: a quarter of the discriminant of
/// the line's parameter on the circle, by Lagrange's identity (the line is at distance
/// `|f × d| / |d|` from the centre).
fn discriminantIn(comptime N: type, a: [2]f64, b: [2]f64, c: [2]f64, r: f64) N {
    const dd = dotOfDiffs(N, a, b, a, b);
    const fd = crossOfDiffs(N, c, a, a, b);
    return N.of(r).square().mul(dd).sub(fd.square());
}

/// `r² − (y − cy)²`: the square of the half-chord of the circle at height `y`.
fn radicandIn(comptime N: type, c: [2]f64, r: f64, y: f64) N {
    return N.of(r).square().sub(N.diff(y, c[1]).square());
}

/// `aₓ·h + (y − aᵧ)(bₓ − aₓ)` with `h = bᵧ − aᵧ`: where the line through `a` and `b`
/// crosses height `y`, times `h`.
fn lineXNumeratorIn(comptime N: type, y: f64, a: [2]f64, b: [2]f64) N {
    return N.of(a[0]).mul(N.diff(b[1], a[1])).add(N.diff(y, a[1]).mul(N.diff(b[0], a[0])));
}

/// The sign of `a + s·√b` for exact `a` and `b` and `s = ±1`; a negative `b` counts as
/// zero. Squaring removes the root once the sign of `a` says which side wins.
fn signPlusSqrt(a: anytype, s: f64, b: @TypeOf(a)) f64 {
    if (b.sign() <= 0) return a.sign();
    const sa = a.sign();
    if (s > 0) {
        if (sa >= 0) return 1;
        return b.sub(a.square()).sign();
    }
    if (sa <= 0) return -1;
    return a.square().sub(b).sign();
}

/// Positive when `p` lies inside the circle of centre `c` and radius `r`, negative when
/// outside, zero when on it: the sign of `r² − |p − c|²`, exact.
/// How two circles lie, exact (D26): from the signs of `d² − (r₁ + r₂)²` and
/// `d² − (r₁ − r₂)²`, `d` the distance between their centres, on the given numbers, never
/// on a square root of them.
pub const CirclePair = enum { apart, touching_outside, crossing, touching_inside, nested };

pub fn circlePair(c1: [2]f64, r1: f64, c2: [2]f64, r2: f64) CirclePair {
    const outer = signOfGap(c1, c2, r1, r2);
    if (outer > 0) return .apart;
    if (outer == 0) return .touching_outside;
    const inner = signOfGap(c1, c2, r1, -r2);
    if (inner > 0) return .crossing;
    if (inner == 0) return .touching_inside;
    return .nested;
}

/// The sign of `|c₂ − c₁|² − (r₁ + s)²`, exact.
fn signOfGap(c1: [2]f64, c2: [2]f64, r1: f64, s: f64) f64 {
    if (gapIn(Approx, c1, c2, r1, s).sign()) |sign| return sign;
    if (!expansionsHold(&.{ c1[0], c1[1], c2[0], c2[1], r1, s })) return gapIn(Wide, c1, c2, r1, s).sign();
    return gapIn(Exact(CIRCLE_PAIR_CAP), c1, c2, r1, s).sign();
}

fn gapIn(comptime N: type, c1: [2]f64, c2: [2]f64, r1: f64, s: f64) N {
    const d2 = N.diff(c2[0], c1[0]).square().add(N.diff(c2[1], c1[1]).square());
    return d2.sub(N.of(r1).add(N.of(s)).square());
}

pub fn inCircle(c: [2]f64, r: f64, p: [2]f64) f64 {
    if (inCircleIn(Approx, c, r, p).sign()) |s| return s;
    if (!expansionsHold(&.{ c[0], c[1], r, p[0], p[1] })) return inCircleIn(Wide, c, r, p).sign();
    return inCircleIn(Exact(IN_CIRCLE_CAP), c, r, p).sign();
}

/// Positive when the line through `a` and `b` crosses the circle of centre `c` and radius
/// `r` twice, zero when it is tangent, negative when it misses: the sign of the
/// discriminant of the crossing's parameter, exact. `a` and `b` must differ.
pub fn lineCircleDiscriminant(a: [2]f64, b: [2]f64, c: [2]f64, r: f64) f64 {
    if (discriminantIn(Approx, a, b, c, r).sign()) |s| return s;
    if (!expansionsHold(&.{ a[0], a[1], b[0], b[1], c[0], c[1], r })) return discriminantIn(Wide, a, b, c, r).sign();
    return discriminantIn(Exact(DISCRIMINANT_CAP), a, b, c, r).sign();
}

/// The sign of `(b − a)·(d − c)`, exact.
fn dotSign(a: [2]f64, b: [2]f64, c: [2]f64, d: [2]f64) f64 {
    if (dotOfDiffs(Approx, a, b, c, d).sign()) |s| return s;
    if (!expansionsHold(&.{ a[0], a[1], b[0], b[1], c[0], c[1], d[0], d[1] })) return dotOfDiffs(Wide, a, b, c, d).sign();
    return dotOfDiffs(Exact(DOT_CAP), a, b, c, d).sign();
}

/// Where the crossing `root` of the segment from `a` to `b` with the circle of centre `c`
/// and radius `r` lies along the segment, exact; `null` when the line misses the circle or
/// `a` and `b` coincide. The parameter is `t = (−f·d ± √Δ) / |d|²` with `d = b − a`,
/// `f = a − c`; its sign and its sign against 1 come from the signs of `−f·d`, of
/// `(b − c)·d`, of the discriminant and of `r² − |a − c|²`, `r² − |b − c|²`, since
/// `Δ − (f·d)² = |d|²(r² − |f|²)` (and the same with `b − c`).
pub fn lineCircleCrossing(a: [2]f64, b: [2]f64, c: [2]f64, r: f64, root: Root) ?Place {
    if (a[0] == b[0] and a[1] == b[1]) return null;
    const disc = lineCircleDiscriminant(a, b, c, r);
    if (disc < 0) return null;
    // `−f·d = (c − a)·(b − a)`, `g·d = (b − c)·(b − a)`
    const fd = dotSign(a, c, a, b);
    const gd = dotSign(c, b, a, b);
    const a_in = inCircle(c, r, a);
    const b_in = inCircle(c, r, b);
    // The sign of `t`, then of `1 − t`
    const t_sign: f64 = switch (root) {
        .first => if (fd > 0 and a_in < 0) 1 else if ((fd > 0 and a_in == 0) or (fd == 0 and disc == 0)) 0 else -1,
        .second => if (fd > 0 or (fd == 0 and disc > 0) or (fd < 0 and a_in > 0)) 1 else if ((fd == 0 and disc == 0) or (fd < 0 and a_in == 0)) 0 else -1,
    };
    if (t_sign < 0) return .before;
    if (t_sign == 0) return .start;
    const rest_sign: f64 = switch (root) {
        .first => if (gd > 0 or (gd == 0 and disc > 0) or (gd < 0 and b_in > 0)) 1 else if ((gd == 0 and disc == 0) or (gd < 0 and b_in == 0)) 0 else -1,
        .second => if (gd > 0 and b_in < 0) 1 else if ((gd > 0 and b_in == 0) or (gd == 0 and disc == 0)) 0 else -1,
    };
    if (rest_sign < 0) return .after;
    if (rest_sign == 0) return .end;
    return .inside;
}

/// The `x` of the `side` crossing of the circle with the horizontal line at `y`, with its
/// error, when the filter can say.
fn arcXApprox(c: [2]f64, r: f64, side: Side, y: f64) ?Approx {
    const root = radicandIn(Approx, c, r, y).sqrt() orelse return null;
    return Approx.of(c[0]).add(root.signed(sideSign(side)));
}

/// The sign of `x₁ − x₂`, where `xᵢ = cxᵢ ± √(rᵢ² − (y − cyᵢ)²)` is the `sideᵢ` crossing
/// of circle `i` with the horizontal line at height `y`, exact; a radicand below zero
/// counts as zero (the circle's nearest point to that height). Two square roots: the sign
/// of `e + s₁√b₁` is found first, and when the second root pulls the other way the two are
/// compared squared, `(e + s₁√b₁)² − b₂ = (e² + b₁ − b₂) + s₁·sign(e)·√(4e²b₁)`.
pub fn compareArcX(c1: [2]f64, r1: f64, side1: Side, c2: [2]f64, r2: f64, side2: Side, y: f64) f64 {
    if (arcXApprox(c1, r1, side1, y)) |x1| if (arcXApprox(c2, r2, side2, y)) |x2| if (x1.sub(x2).sign()) |s| return s;
    if (!expansionsHold(&.{ c1[0], c1[1], r1, c2[0], c2[1], r2, y })) return compareArcXIn(Wide, c1, r1, side1, c2, r2, side2, y);
    return compareArcXIn(Exact(COMPARE_ARC_CAP), c1, r1, side1, c2, r2, side2, y);
}

fn compareArcXIn(comptime N: type, c1: [2]f64, r1: f64, side1: Side, c2: [2]f64, r2: f64, side2: Side, y: f64) f64 {
    const e = N.diff(c1[0], c2[0]);
    const b1 = radicandIn(N, c1, r1, y);
    const b2 = radicandIn(N, c2, r2, y);
    const s1 = sideSign(side1);
    const s2 = -sideSign(side2);
    const left = signPlusSqrt(e, s1, b1);
    const right: f64 = if (b2.sign() > 0) s2 else 0;
    if (left == 0) return right;
    if (right == 0 or right == left) return left;
    // The two pull against each other: compare them squared. A first radicand at or
    // below zero counted as zero above, so it is zero here too
    const e2 = e.square();
    const se = e.sign();
    const compared = if (b1.sign() <= 0 or se == 0)
        e2.add(if (b1.sign() > 0) b1 else N.of(0)).sub(b2).sign()
    else
        signPlusSqrt(e2.add(b1).sub(b2), s1 * se, N.of(4).mul(e2.mul(b1)));
    if (compared > 0) return left;
    if (compared < 0) return right;
    return 0;
}

/// The sign of `x_arc − x_line` at height `y`: the `side` crossing of the circle against
/// the line through `a` and `b` (`ay ≠ by`, else `null`), exact. Multiplied through by
/// `h = by − ay`: `h(cx − ax) − (y − ay)(bx − ax) + s·h·√B`, with `s·h·√B = s·sign(h)·√(h²B)`.
pub fn compareArcXWithLine(c: [2]f64, r: f64, side: Side, y: f64, a: [2]f64, b: [2]f64) ?f64 {
    if (a[1] == b[1]) return null;
    const s = sideSign(side);
    filter: {
        const x_arc = arcXApprox(c, r, side, y) orelse break :filter;
        const along = Approx.diff(y, a[1]).mul(Approx.diff(b[0], a[0])).div(Approx.diff(b[1], a[1])) orelse break :filter;
        const x_line = Approx.of(a[0]).add(along);
        if (x_arc.sub(x_line).sign()) |sign| return sign;
    }
    if (!expansionsHold(&.{ c[0], c[1], r, y, a[0], a[1], b[0], b[1] })) return compareArcXWithLineIn(Wide, c, r, s, y, a, b);
    return compareArcXWithLineIn(Exact(ARC_LINE_CAP), c, r, s, y, a, b);
}

fn compareArcXWithLineIn(comptime N: type, c: [2]f64, r: f64, s: f64, y: f64, a: [2]f64, b: [2]f64) f64 {
    const h = N.diff(b[1], a[1]);
    const sh = h.sign();
    const lhs = h.mul(N.diff(c[0], a[0])).sub(N.diff(y, a[1]).mul(N.diff(b[0], a[0])));
    const radicand = h.square().mul(radicandIn(N, c, r, y));
    return sh * signPlusSqrt(lhs, s * sh, radicand);
}

/// The sign of `x₁ − x₂` at height `y`, where `xᵢ` is where the line through `aᵢ` and
/// `bᵢ` crosses that height (`null` when either line is horizontal), exact: multiplied
/// through by `h₁h₂`, it is `sign(h₁)·sign(h₂)·sign(h₂N₁ − h₁N₂)`.
pub fn compareLineX(y: f64, a1: [2]f64, b1: [2]f64, a2: [2]f64, b2: [2]f64) ?f64 {
    if (a1[1] == b1[1] or a2[1] == b2[1]) return null;
    filter: {
        const along1 = Approx.diff(y, a1[1]).mul(Approx.diff(b1[0], a1[0])).div(Approx.diff(b1[1], a1[1])) orelse break :filter;
        const along2 = Approx.diff(y, a2[1]).mul(Approx.diff(b2[0], a2[0])).div(Approx.diff(b2[1], a2[1])) orelse break :filter;
        if (Approx.of(a1[0]).add(along1).sub(Approx.of(a2[0]).add(along2)).sign()) |s| return s;
    }
    if (!expansionsHold(&.{ y, a1[0], a1[1], b1[0], b1[1], a2[0], a2[1], b2[0], b2[1] })) return compareLineXIn(Wide, y, a1, b1, a2, b2);
    return compareLineXIn(Exact(LINE_X_CAP), y, a1, b1, a2, b2);
}

fn compareLineXIn(comptime N: type, y: f64, a1: [2]f64, b1: [2]f64, a2: [2]f64, b2: [2]f64) f64 {
    const h1 = N.diff(b1[1], a1[1]);
    const h2 = N.diff(b2[1], a2[1]);
    const lhs = h2.mul(lineXNumeratorIn(N, y, a1, b1)).sub(h1.mul(lineXNumeratorIn(N, y, a2, b2)));
    return h1.sign() * h2.sign() * lhs.sign();
}

// ---------------------------------------------------------------------------------------
// Supporting lines of circles: the hull of a sketch's arcs (sketch/hull.zig)

/// A vector the two predicates below take, given by two points: `to − from`, turned by
/// `turn` (a quarter counter-clockwise, a half, or a quarter clockwise), so that a dot
/// product with it is a cross product when turned a quarter. Exact: the differences are
/// taken in the predicates' own numbers.
pub const Arrow = struct {
    to: [2]f64,
    from: [2]f64 = .{ 0, 0 },
    turn: Turn = .none,

    pub const Turn = enum { none, left, back, right };

    /// The same arrow turned a quarter more counter-clockwise.
    pub fn left(self: Arrow) Arrow {
        var a = self;
        a.turn = switch (self.turn) {
            .none => .left,
            .left => .back,
            .back => .right,
            .right => .none,
        };
        return a;
    }
};

fn arrowIn(comptime N: type, a: Arrow) [2]N {
    const x = N.diff(a.to[0], a.from[0]);
    const y = N.diff(a.to[1], a.from[1]);
    return switch (a.turn) {
        .none => .{ x, y },
        .left => .{ y.neg(), x },
        .back => .{ x.neg(), y.neg() },
        .right => .{ y, x.neg() },
    };
}

fn dotIn(comptime N: type, a: [2]N, b: [2]N) N {
    return a[0].mul(b[0]).add(a[1].mul(b[1]));
}

/// A sign as an optional: certain for exact numbers, `null` where the filter cannot say.
fn certain(x: anytype) ?f64 {
    return x.sign();
}

/// Whether two circles (a radius 0 a point) have their two outer supporting lines apart:
/// `|c₂ − c₁|² > (r₁ − r₂)²`, neither within the other nor touching it from inside, and
/// two points not one. Exact.
pub fn outerTangents(c1: [2]f64, r1: f64, c2: [2]f64, r2: f64) bool {
    return signOfGap(c1, c2, r1, -r2) > 0;
}

/// The sign of `w·n + (m₁ − m₂)`, `n` the unit outward normal of the line supporting the
/// circle about `c1` of radius `r1` and that about `c2` of radius `r2` (a radius 0 a point)
/// on the side where, turning counter-clockwise, the second takes over from the first:
/// `n·(c₂ − c₁) = r₁ − r₂`, `n = (k·d − √D·d⊥) / |d|²` with `d = c₂ − c₁`, `k = r₁ − r₂`,
/// `D = |d|² − k²` and `d⊥` `d` turned a quarter counter-clockwise. Exact, for circles with
/// outer tangents (`outerTangents`). Multiplied by `|d|²`, the value is `A − √D·S` with
/// `A = k(w·d) + m|d|²` and `S = w·d⊥`; where the two pull apart, `A² − D·S²` is `|d|²`
/// times `Q = k²|w|² + 2km(w·d) + m²|d|² − S²` (by `(w·d)² + S² = |w|²|d|²`), of degree
/// four, so the exact path stays within the `Wide` numbers' degree.
pub fn tangentSign(c1: [2]f64, r1: f64, c2: [2]f64, r2: f64, w: Arrow, m1: f64, m2: f64) f64 {
    if (tangentSignIn(Approx, c1, r1, c2, r2, w, m1, m2)) |s| return s;
    if (!expansionsHold(&.{ c1[0], c1[1], r1, c2[0], c2[1], r2, w.to[0], w.to[1], w.from[0], w.from[1], m1, m2 })) return tangentSignIn(Wide, c1, r1, c2, r2, w, m1, m2).?;
    return tangentSignIn(Exact(TANGENT_CAP), c1, r1, c2, r2, w, m1, m2).?;
}

fn tangentSignIn(comptime N: type, c1: [2]f64, r1: f64, c2: [2]f64, r2: f64, w_arrow: Arrow, m1: f64, m2: f64) ?f64 {
    const d = [2]N{ N.diff(c2[0], c1[0]), N.diff(c2[1], c1[1]) };
    const k = N.diff(r1, r2);
    const m = N.diff(m1, m2);
    const w = arrowIn(N, w_arrow);
    const dd = dotIn(N, d, d);
    const wd = dotIn(N, w, d);
    // `w·d⊥`, `d⊥ = (−d_y, d_x)`
    const s_term = w[1].mul(d[0]).sub(w[0].mul(d[1]));
    const a = k.mul(wd).add(m.mul(dd));
    const sa = certain(a) orelse return null;
    const ss = certain(s_term) orelse return null;
    const root = certain(dd.sub(k.square())) orelse return null;
    if (root <= 0 or ss == 0) return sa;
    if (sa == 0) return -ss;
    if (sa != ss) return sa;
    const km = k.mul(m).mul(wd);
    const q = k.square().mul(dotIn(N, w, w)).add(km).add(km).add(m.square().mul(dd)).sub(s_term.square());
    const sq = certain(q) orelse return null;
    return sa * sq;
}

/// The sign of `w·v/|v| + (m₁ − m₂)` for a vector `v` that is not zero: the height over a
/// line of normal `v` measured along it, a support's offset `m` added. Exact.
pub fn directionSign(v: Arrow, w: Arrow, m1: f64, m2: f64) f64 {
    filter: {
        const vv = arrowIn(Approx, v);
        const len = dotIn(Approx, vv, vv).sqrt() orelse break :filter;
        const value = dotIn(Approx, arrowIn(Approx, w), vv).add(Approx.diff(m1, m2).mul(len));
        if (value.sign()) |s| return s;
    }
    if (!expansionsHold(&.{ v.to[0], v.to[1], v.from[0], v.from[1], w.to[0], w.to[1], w.from[0], w.from[1], m1, m2 })) return directionSignIn(Wide, v, w, m1, m2);
    return directionSignIn(Exact(DIRECTION_CAP), v, w, m1, m2);
}

fn directionSignIn(comptime N: type, v_arrow: Arrow, w_arrow: Arrow, m1: f64, m2: f64) f64 {
    const v = arrowIn(N, v_arrow);
    const m = N.diff(m1, m2);
    const wv = dotIn(N, arrowIn(N, w_arrow), v);
    return signPlusSqrt(wv, m.sign(), m.square().mul(dotIn(N, v, v)));
}
