//! Real roots of a polynomial of low degree (a ray against a plane, a quadric or a torus,
//! docs/architecture.md §7.6) on a closed interval, by derivative isolation: the roots of
//! `p'` cut the interval into pieces on which `p` is monotone, and each piece whose ends
//! differ in sign holds exactly one root, found by bisection to the last bit. No closed
//! formula, so no cancellation in a discriminant and no complex detour for the quartic
//! (Ferrari's is notoriously ill-conditioned); a double root (a tangent ray) is a critical
//! point where `p` vanishes, which `criticalPoints` hands the caller to judge by distance.
//! One set of functions for each highest degree (`UpTo`), its polynomials no larger than it:
//! a ray's are quartic at most, the nearest points of two circles' of degree 8.

const std = @import("std");

/// The highest degree a ray's crossings need: a torus is quartic.
pub const MAX_DEGREE: usize = 4;
/// Bisection steps at most: past the 64 a double's bits allow, a guard.
const MAX_BISECTIONS: usize = 200;

/// The polynomials of degree up to `MAX_DEGREE`.
const Quartics = UpTo(MAX_DEGREE);
pub const Poly = Quartics.Polynomial;
pub const Roots = Quartics.Zeros;
pub const roots = Quartics.zeros;
pub const signChanges = Quartics.changes;
pub const criticalPoints = Quartics.turns;

/// The polynomials of degree up to `max_degree`, and their roots.
pub fn UpTo(comptime max_degree: usize) type {
    return struct {
        /// A polynomial `c[0] + c[1] t + … + c[degree] t^degree`.
        pub const Polynomial = struct {
            c: [max_degree + 1]f64 = @splat(0),
            degree: usize = 0,

            pub fn of(coefficients: []const f64) Polynomial {
                std.debug.assert(coefficients.len >= 1 and coefficients.len <= max_degree + 1);
                var p: Polynomial = .{ .degree = coefficients.len - 1 };
                @memcpy(p.c[0..coefficients.len], coefficients);
                return p.trimmed();
            }

            /// The same polynomial with leading zero coefficients dropped.
            fn trimmed(self: Polynomial) Polynomial {
                var p = self;
                while (p.degree > 0 and p.c[p.degree] == 0) p.degree -= 1;
                return p;
            }

            /// Horner's rule.
            pub fn eval(self: Polynomial, t: f64) f64 {
                var v = self.c[self.degree];
                var i = self.degree;
                while (i > 0) {
                    i -= 1;
                    v = v * t + self.c[i];
                }
                return v;
            }

            pub fn derivative(self: Polynomial) Polynomial {
                if (self.degree == 0) return .{};
                var d: Polynomial = .{ .degree = self.degree - 1 };
                for (1..self.degree + 1) |i| d.c[i - 1] = self.c[i] * @as(f64, @floatFromInt(i));
                return d.trimmed();
            }

            pub fn mul(a: Polynomial, b: Polynomial) Polynomial {
                std.debug.assert(a.degree + b.degree <= max_degree);
                var p: Polynomial = .{ .degree = a.degree + b.degree };
                for (0..a.degree + 1) |i| {
                    for (0..b.degree + 1) |j| p.c[i + j] += a.c[i] * b.c[j];
                }
                return p.trimmed();
            }

            pub fn add(a: Polynomial, b: Polynomial) Polynomial {
                var p: Polynomial = .{ .degree = @max(a.degree, b.degree) };
                for (0..p.degree + 1) |i| p.c[i] = (if (i <= a.degree) a.c[i] else 0) + (if (i <= b.degree) b.c[i] else 0);
                return p.trimmed();
            }

            pub fn scale(a: Polynomial, k: f64) Polynomial {
                var p = a;
                for (0..p.degree + 1) |i| p.c[i] *= k;
                return p.trimmed();
            }
        };

        /// Up to `max_degree` values in increasing order.
        pub const Zeros = struct {
            t: [max_degree]f64 = undefined,
            len: usize = 0,

            pub fn slice(self: *const Zeros) []const f64 {
                return self.t[0..self.len];
            }

            fn push(self: *Zeros, t: f64) void {
                if (self.len > 0 and self.t[self.len - 1] == t) return;
                std.debug.assert(self.len < max_degree);
                self.t[self.len] = t;
                self.len += 1;
            }
        };

        /// The real roots of `p` in `[lo, hi]`, in increasing order, each once; none for the zero
        /// polynomial (no isolated root to report) or a constant.
        pub fn zeros(p: Polynomial, lo: f64, hi: f64) Zeros {
            var out: Zeros = .{};
            if (!(lo <= hi) or p.degree == 0) return out;
            if (p.degree == 1) {
                const t = -p.c[0] / p.c[1];
                if (t >= lo and t <= hi) out.push(t);
                return out;
            }
            return changes(p, Polynomial.eval, p, lo, hi);
        }

        /// The roots in `[lo, hi]`, in increasing order, of `value(context, t)`, a continuous
        /// function every root of which is one of `p`'s: between two critical points of `p`, where
        /// `p` has one root at most, `value` has one where its sign changes and none where it does
        /// not. For a function `p` is a product with: `p`'s other roots are never looked for, however
        /// near the function's they lie, and rounding puts a critical point on one side or the other
        /// of a root, never loses the root.
        pub fn changes(context: anytype, comptime value: fn (@TypeOf(context), f64) f64, p: Polynomial, lo: f64, hi: f64) Zeros {
            var out: Zeros = .{};
            if (!(lo <= hi) or p.degree == 0) return out;
            // The pieces between the derivative's roots, on each of which `p` is monotone
            const crit = turns(p, lo, hi);
            var cuts: [max_degree + 2]f64 = undefined;
            var n: usize = 0;
            cuts[n] = lo;
            n += 1;
            for (crit.slice()) |t| {
                if (t > cuts[n - 1] and t < hi) {
                    cuts[n] = t;
                    n += 1;
                }
            }
            cuts[n] = hi;
            n += 1;
            for (0..n - 1) |i| {
                const a = cuts[i];
                const b = cuts[i + 1];
                const fa = value(context, a);
                const fb = value(context, b);
                if (fa == 0) {
                    out.push(a);
                    continue;
                }
                if (fb == 0) {
                    out.push(b);
                    continue;
                }
                if ((fa < 0) == (fb < 0)) continue;
                out.push(bisect(context, value, a, b, fa));
            }
            return out;
        }

        /// The critical points of `p` (the roots of `p'`) in `[lo, hi]`: where a double root, a
        /// tangency, can only be.
        pub fn turns(p: Polynomial, lo: f64, hi: f64) Zeros {
            return zeros(p.derivative(), lo, hi);
        }
    };
}

/// The root of `value` in `[a, b]`, one there with a sign change, `fa0` its value at `a`.
fn bisect(context: anytype, comptime value: fn (@TypeOf(context), f64) f64, a0: f64, b0: f64, fa0: f64) f64 {
    var a = a0;
    var b = b0;
    const a_negative = fa0 < 0;
    var step: usize = 0;
    while (step < MAX_BISECTIONS) : (step += 1) {
        const m = a + (b - a) / 2;
        if (m == a or m == b) break;
        const fm = value(context, m);
        if (fm == 0) return m;
        if ((fm < 0) == a_negative) a = m else b = m;
    }
    return a + (b - a) / 2;
}
