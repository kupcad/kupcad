//! The shoelace (`area.zig`): a ring's area and way round alike wherever it lies in its
//! coordinates, turned, mirrored, its holes counted, and no sign within its rounding.

const std = @import("std");
const testing = std.testing;
const area = @import("area.zig");

const Vec2 = [2]f64;

/// The squares' sides and how far out their corners are put (the audit of 2026-12-06, G1:
/// about the coordinates' origin a 1e-3 square 1.2e5 out summed to -3.8e-6 for +2e-6).
const SIDES = [_]f64{ 1, 1e-2, 1e-3, 1e-4 };
const FAR = [_]f64{ 0, 1e3, 12345.678, 9e4, 123456.789, 3e5 };
/// The directions the squares are moved out along.
const TOWARD = [_]Vec2{ .{ 1, 1 }, .{ 1, -0.7 }, .{ -0.3, 1 }, .{ -1, -0.9 } };
/// The angles the squares are turned by about their corner.
const TURNS = [_]f64{ 0, 0.3, std.math.pi / 2.0, 2.5 };
/// How close to its true value a far square's area must be, relative.
const CLOSE: f64 = 1e-6;

/// A square `side` wide, counter-clockwise, its corner at `at`, turned `turn` about it.
fn square(at: Vec2, side: f64, turn: f64) [4]Vec2 {
    const c = @cos(turn) * side;
    const s = @sin(turn) * side;
    return .{ at, .{ at[0] + c, at[1] + s }, .{ at[0] + c - s, at[1] + s + c }, .{ at[0] - s, at[1] + c } };
}

test "area: a small square far from the origin has its area and way round, turned and mirrored" {
    for (SIDES) |side| for (FAR) |far| for (TOWARD) |toward| for (TURNS) |turn| {
        errdefer std.debug.print("side {d}, {d} out along ({d}, {d}), turned {d}\n", .{ side, far, toward[0], toward[1], turn });
        var ring = square(.{ far * toward[0], far * toward[1] }, side, turn);
        const ccw = area.ofRing(&ring);
        try testing.expectApproxEqRel(side * side, ccw.value, CLOSE);
        try testing.expectEqual(@as(?bool, true), ccw.sign());
        // Reversed: the other way round, the same size
        std.mem.reverse(Vec2, &ring);
        const cw = area.ofRing(&ring);
        try testing.expectApproxEqRel(-side * side, cw.value, CLOSE);
        try testing.expectEqual(@as(?bool, false), cw.sign());
        // Mirrored in x and in y: the other way round
        for (0..2) |axis| {
            var mirrored = square(.{ far * toward[0], far * toward[1] }, side, turn);
            for (&mirrored) |*p| p[axis] = -p[axis];
            try testing.expectEqual(@as(?bool, false), area.ofRing(&mirrored).sign());
        }
    };
}

test "area: rings summed with their holes, each about its own first point, the outer ring not always first" {
    for (FAR) |far| {
        const at: Vec2 = .{ far, -far };
        const outer = square(at, 1, 0.3);
        var hole = square(.{ at[0] + 0.2, at[1] + 0.5 }, 0.25, 0.3);
        std.mem.reverse(Vec2, &hole);
        const in_order = outer ++ hole;
        const hole_first = hole ++ outer;
        const starts = [_]u32{ 0, 4, 8 };
        for ([_][8]Vec2{ in_order, hole_first }) |points| {
            const a = area.ofRings(&points, &starts);
            try testing.expectApproxEqRel(1 - 0.0625, a.value, CLOSE);
            try testing.expectEqual(@as(?bool, true), a.sign());
        }
    }
}

test "area: a ring of no area, a spur or a slit, has no sign however far out or turned" {
    for (FAR) |far| for (TURNS) |turn| {
        errdefer std.debug.print("{d} out, turned {d}\n", .{ far, turn });
        const at: Vec2 = .{ far, far / 3 };
        const d: Vec2 = .{ @cos(turn), @sin(turn) };
        // Out and back along one line, through the same points
        const slit = [_]Vec2{ at, .{ at[0] + d[0], at[1] + d[1] }, .{ at[0] + 2 * d[0], at[1] + 2 * d[1] }, .{ at[0] + d[0], at[1] + d[1] } };
        const a = area.ofRing(&slit);
        try testing.expect(@abs(a.value) <= a.rounding());
        try testing.expectEqual(@as(?bool, null), a.sign());
    };
    // No points, or one: nothing
    try testing.expectEqual(@as(?bool, null), area.ofRing(&.{}).sign());
    try testing.expectEqual(@as(?bool, null), area.ofRing(&.{.{ 3e5, 3e5 }}).sign());
}
