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

const std = @import("std");
const vec = @import("vec.zig");
const Vec2 = vec.Vec2;

/// How near nothing an area may be and its sign be no sign, in ulps of the products it is
/// summed from (D27's 64).
pub const ROUNDING_ULPS: f64 = 64;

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
    if (ring.len == 0) return .{ .value = 0, .size = 0 };
    var twice: f64 = 0;
    var size: f64 = 0;
    const from = ring[0];
    for (ring, 0..) |p, i| {
        const u = vec.sub2(p, from);
        const v = vec.sub2(ring[(i + 1) % ring.len], from);
        twice += vec.cross2(u, v);
        size += vec.length2(u) * vec.length2(v);
    }
    return .{ .value = twice / 2, .size = size / 2 };
}

/// The signed area of the rings, ring `r` being `points[starts[r]..starts[r + 1]]`
/// (`starts` as `triangulate.Polygon`'s: the ring count plus one entries).
pub fn ofRings(points: []const Vec2, starts: []const u32) Area {
    var total: Area = .{ .value = 0, .size = 0 };
    if (starts.len < 2) return total;
    for (0..starts.len - 1) |r| {
        const one = ofRing(points[starts[r]..starts[r + 1]]);
        total.value += one.value;
        total.size += one.size;
    }
    return total;
}
