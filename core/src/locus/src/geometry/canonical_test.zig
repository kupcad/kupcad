const std = @import("std");
const canonical = @import("canonical.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const SCALE_GUARD = @import("../diagnostics.zig").SCALE_GUARD;

const ZONES = [_]f64{ 1e-6, 1e-5, 1e-4, 1e-3 };

test "canonical: the largest band holds this placement's band at every coordinate the tolerance takes" {
    for (ZONES) |zone| {
        const tol = Tolerance.fromZone(zone);
        const largest = canonical.largestBand(tol);
        var m: f64 = 1e-3;
        while (m <= zone / SCALE_GUARD) : (m *= 10) {
            try std.testing.expect(largest >= canonical.Comparison.distance(0, zone, m).band);
        }
        // The largest coordinate itself
        try std.testing.expectEqual(largest, canonical.Comparison.distance(0, zone, zone / SCALE_GUARD).band);
    }
}

test "canonical: a tie for a choice is alike wherever the model lies, this placement's band is not" {
    const tol = Tolerance.fromZone(1e-5);
    const band = canonical.largestBand(tol);
    // Two measures 1e-12 apart: told apart at unit size, one 3e5 out, to this placement's
    // rounding; a tie for a choice at both
    const a: f64 = 1e-5;
    const b = a + 1e-12;
    try std.testing.expect(!canonical.sameToRounding(a, b, 1));
    try std.testing.expect(canonical.sameToRounding(a, b, 3e5));
    try std.testing.expect(canonical.tieToRounding(tol, a, b));
    try std.testing.expect(canonical.tieToRounding(tol, b, a));
    // Zero to rounding, either sign, and the band's edges
    try std.testing.expect(canonical.tieToRounding(tol, 1e-12, 0));
    try std.testing.expect(canonical.tieToRounding(tol, -1e-12, 0));
    try std.testing.expect(canonical.tieToRounding(tol, band, 0));
    try std.testing.expect(!canonical.tieToRounding(tol, 2 * band, 0));
    try std.testing.expect(!canonical.tieToRounding(tol, a, a + 2 * band));
    // A NaN ties nothing
    try std.testing.expect(!canonical.tieToRounding(tol, std.math.nan(f64), 0));
    // The band scales with the zone
    try std.testing.expectApproxEqRel(10 * band, canonical.largestBand(Tolerance.fromZone(1e-4)), 1e-12);
}
