//! Distances and centroids from the stored numbers themselves, exactly but for `f128`'s
//! rounding: what the kernel's owners of them are judged by (rounding_oracle_test.zig and the
//! owners' own tests), one formula each, never the kernel's.

const std = @import("std");
const vec = @import("math/vec.zig");
const Vec3 = vec.Vec3;

pub const Q3 = [3]f128;

pub fn quad(p: Vec3) Q3 {
    return .{ p[0], p[1], p[2] };
}

fn plus(a: Q3, k: f128, b: Q3) Q3 {
    return .{ a[0] + k * b[0], a[1] + k * b[1], a[2] + k * b[2] };
}

fn dot(a: Q3, b: Q3) f128 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn cross(a: Q3, b: Q3) Q3 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

/// The height of `p` over the plane of `t`.
pub fn height(t: [3]Vec3, p: Vec3) f128 {
    const o = quad(t[0]);
    const n = cross(plus(quad(t[1]), -1, o), plus(quad(t[2]), -1, o));
    return dot(n, plus(quad(p), -1, o)) / @sqrt(dot(n, n));
}

/// How far `p` is from the segment between `a` and `b`.
pub fn pointSegment(p: Vec3, a: Vec3, b: Vec3) f128 {
    const o = quad(a);
    const d = plus(quad(b), -1, o);
    const w = plus(quad(p), -1, o);
    const s = @max(0, @min(1, dot(w, d) / dot(d, d)));
    const off = plus(w, -s, d);
    return @sqrt(dot(off, off));
}

/// How far apart the segments `s[0]` to `s[1]` and `s[2]` to `s[3]` are: the least of their
/// ends' and, where the common perpendicular falls inside both, its length, `(c − a)·n / |n|`.
pub fn segments(s: [4]Vec3) f128 {
    const a, const b, const c, const e = s;
    const least = @min(@min(pointSegment(a, c, e), pointSegment(b, c, e)), @min(pointSegment(c, a, b), pointSegment(e, a, b)));
    const u = plus(quad(b), -1, quad(a));
    const v = plus(quad(e), -1, quad(c));
    const w = plus(quad(c), -1, quad(a));
    const n = cross(u, v);
    const nn = dot(n, n);
    if (!(nn > 0)) return least;
    const x = dot(cross(w, v), n) / nn;
    const y = dot(cross(w, u), n) / nn;
    if (!(x > 0 and x < 1 and y > 0 and y < 1)) return least;
    return @min(least, @abs(dot(w, n)) / @sqrt(nn));
}

/// The centroid of a flat convex quadrilateral, from the areas of its two triangles.
pub fn centroid(p: [4]Vec3) Vec3 {
    const o = quad(p[0]);
    var sum: Q3 = .{ 0, 0, 0 };
    var total: f128 = 0;
    for ([_][2]usize{ .{ 1, 2 }, .{ 2, 3 } }) |k| {
        const u = plus(quad(p[k[0]]), -1, o);
        const v = plus(quad(p[k[1]]), -1, o);
        const n = cross(u, v);
        const area = @sqrt(dot(n, n));
        sum = plus(sum, area / 3, plus(u, 1, v));
        total += area;
    }
    var out: Vec3 = undefined;
    for (&out, sum, o) |*x, s, b| x.* = @floatCast(s / total + b);
    return out;
}

/// The wall of a cone about the z axis from radius `[0]` at 0 to `[1]` at the height `[2]`, or
/// of a ring round it of radius `[0]` and tube `[1]`.
pub const Wall = union(enum) {
    cone: [3]f64,
    ring: [2]f64,

    /// How far `p` is outside it.
    pub fn off(self: Wall, p: Vec3) f64 {
        const z: f128 = p[2];
        const rho = @sqrt(@as(f128, p[0]) * p[0] + @as(f128, p[1]) * p[1]);
        switch (self) {
            .cone => |c| {
                const slope = (@as(f128, c[1]) - c[0]) / c[2];
                return @floatCast((rho - (c[0] + slope * z)) / @sqrt(1 + slope * slope));
            },
            .ring => |t| return @floatCast(@sqrt((rho - t[0]) * (rho - t[0]) + z * z) - t[1]),
        }
    }

    /// The point `out` outside it, `turn` about the axis, at `at` of 0 to 1 up the cone or
    /// round the tube.
    pub fn point(self: Wall, turn: f64, at: f64, out: f64) Vec3 {
        const rho, const z = switch (self) {
            .cone => |c| .{ c[0] + (c[1] - c[0]) * at + out, c[2] * at },
            .ring => |t| .{ t[0] + (t[1] + out) * @cos(2 * std.math.pi * at), (t[1] + out) * @sin(2 * std.math.pi * at) },
        };
        return .{ rho * @cos(turn), rho * @sin(turn), z };
    }
};
