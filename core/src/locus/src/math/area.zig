//! The signed area of a polygon by the shoelace formula, and the size of the products it is
//! summed from, which its rounding is in proportion to: the one measure the triangulator,
//! the checker, the overlap rules' interior points and the outline builders take a ring's
//! area and its way round from.
//!
//! Each ring is summed about its own first point, so that the terms are as small as the
//! ring. Summed about the origin of the coordinates, which may be a plane's frame far from
//! the face, the products are as large as the coordinates: a 1e-3 square 1.2e5 out in its
//! frame summed to -3.8e-6 for a true +2e-6, and its way round came out backwards (the
//! audit of 2026-12-06, G1). Three of four copies of the sum had this; the fourth did not.
//!
//! The size is the products' magnitudes, `|u|·|v|` for each pair of the ring's points `u`,
//! `v` from its first, whatever way the ring is turned in its plane. A caller that decides by
//! the sign refuses a value within its rounding (`Area.sign`, D27's band): neither way round.
//!
//! The rounding is a bound, not a guess, however many terms are summed, since the terms are
//! summed compensated (`Sum`): each is off by a few ulps of its own products at most, and their
//! sum by one ulp of itself and the terms' number squared times the square of an ulp, nothing up
//! to 2^26 of them. Summed in order, the sum's own rounding grows with the number of terms: the
//! 5,600 triangles of a plate's face with 20 by 20 twelve-sided holes, each held to three ulps of
//! its products, came to 332.99999999996993 for 333, past the bound of 64 ulps, and a
//! sound face was no simple polygon (find oc, 2026-12-27).

const std = @import("std");
const vec = @import("vec.zig");
const Vec2 = vec.Vec2;

/// How near nothing an area may be and its sign be no sign, in ulps of the products it is
/// summed from (D27's 64).
pub const ROUNDING_ULPS: f64 = 64;

/// A sum of any number of terms in any order, off by an ulp of itself: what each addition
/// rounds away is kept and added at the end (Neumaier 1974, the Kahan–Babuška sum).
pub const Compensated = struct {
    sum: f64 = 0,
    lost: f64 = 0,

    pub fn add(self: *Compensated, term: f64) void {
        const next = self.sum + term;
        self.lost += if (@abs(self.sum) >= @abs(term)) (self.sum - next) + term else (term - next) + self.sum;
        self.sum = next;
    }

    pub fn value(self: Compensated) f64 {
        return self.sum + self.lost;
    }
};

/// An area as it is summed, term by term, each with the size of the products it is made of:
/// compensated, so that `Area.rounding` holds for any number of terms in any order.
pub const Sum = struct {
    twice: Compensated = .{},
    size: f64 = 0,

    /// Adds `term`, twice an area, the difference of products of size `size` together.
    pub fn add(self: *Sum, term: f64, size: f64) void {
        self.twice.add(term);
        self.size += size;
    }

    pub fn area(self: Sum) Area {
        return .{ .value = self.twice.value() / 2, .size = self.size / 2 };
    }
};

pub const Area = struct {
    /// Positive for the region on the rings' left: an outer ring counter-clockwise, its
    /// holes clockwise.
    value: f64,
    /// The size of the products summed, in the value's units: what its rounding is in
    /// proportion to.
    size: f64,

    /// How far the value may be off by its sum's rounding.
    pub fn rounding(self: Area) f64 {
        return ROUNDING_ULPS * std.math.floatEps(f64) * self.size;
    }

    /// Whether the region lies on the rings' left (true), right (false), or is no area to
    /// rounding (null): neither way round, which a caller that decides by the sign refuses.
    pub fn sign(self: Area) ?bool {
        if (!(@abs(self.value) > self.rounding())) return null;
        return self.value > 0;
    }
};

/// The signed area of one ring, its last point joined to its first.
pub fn ofRing(ring: []const Vec2) Area {
    var sum: Sum = .{};
    addRing(&sum, ring);
    return sum.area();
}

/// Twice the signed area of `ring` added to `sum`.
fn addRing(sum: *Sum, ring: []const Vec2) void {
    if (ring.len == 0) return;
    const from = ring[0];
    for (ring, 0..) |p, i| {
        const u = vec.sub2(p, from);
        const v = vec.sub2(ring[(i + 1) % ring.len], from);
        sum.add(vec.cross2(u, v), vec.length2(u) * vec.length2(v));
    }
}

/// The signed area of the rings, ring `r` being `points[starts[r]..starts[r + 1]]`
/// (`starts` as `triangulate.Polygon`'s: the ring count plus one entries).
pub fn ofRings(points: []const Vec2, starts: []const u32) Area {
    var sum: Sum = .{};
    if (starts.len < 2) return sum.area();
    for (0..starts.len - 1) |r| addRing(&sum, points[starts[r]..starts[r + 1]]);
    return sum.area();
}
