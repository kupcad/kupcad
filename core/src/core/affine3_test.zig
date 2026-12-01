const std = @import("std");
const testing = std.testing;
const affine3 = @import("affine3.zig");

fn expectPoint(expected: [3]f64, actual: [3]f64) !void {
    errdefer std.debug.print("expected {any}, got {any}\n", .{ expected, actual });
    for (expected, actual) |e, a| try testing.expectApproxEqAbs(e, a, 1e-12);
}

fn expectMatrix(expected: affine3.Matrix, actual: affine3.Matrix) !void {
    errdefer std.debug.print("expected {any}\n     got {any}\n", .{ expected, actual });
    for (expected, actual) |e, a| try testing.expectApproxEqAbs(e, a, 1e-12);
}

test "affine3: a move, a scale, a turn and a mirror place a point as their names say" {
    try expectPoint(.{ 4, 7, 9 }, affine3.apply(affine3.translation(.{ 3, 5, 6 }), .{ 1, 2, 3 }));
    try expectPoint(.{ 2, 6, 12 }, affine3.apply(affine3.scaling(.{ 2, 3, 4 }), .{ 1, 2, 3 }));
    // A quarter turn about each axis, right-handed, exact
    try testing.expectEqual([3]f64{ 0, 1, 0 }, affine3.apply(affine3.rotation(.{ 0, 0, 90 }), .{ 1, 0, 0 }));
    try testing.expectEqual([3]f64{ 0, 0, 1 }, affine3.apply(affine3.rotation(.{ 90, 0, 0 }), .{ 0, 1, 0 }));
    try testing.expectEqual([3]f64{ 1, 0, 0 }, affine3.apply(affine3.rotation(.{ 0, 90, 0 }), .{ 0, 0, 1 }));
    // About x first, then y, then z, as `rotate(x, y, z)` turns a shape: z goes to -y, stays
    // there about y, and then to x
    try expectPoint(.{ 1, 0, 0 }, affine3.apply(affine3.rotation(.{ 90, 90, 90 }), .{ 0, 0, 1 }));
    // Across the plane x = 0, and across one whose normal is any length
    try expectPoint(.{ -1, 2, 3 }, affine3.apply(affine3.reflection(.{ 1, 0, 0 }), .{ 1, 2, 3 }));
    try expectPoint(.{ 0, -1, 5 }, affine3.apply(affine3.reflection(.{ 3, 3, 0 }), .{ 1, 0, 5 }));
    try expectPoint(.{ 1, 2, 3 }, affine3.apply(affine3.identity, .{ 1, 2, 3 }));
}

test "affine3: compose applies the outer transform after the inner one" {
    const turn = affine3.rotation(.{ 0, 0, 90 });
    const move = affine3.translation(.{ 10, 0, 0 });
    // Turned to (0, 1, 0), then moved; the other way round, moved to (11, 0, 0), then turned
    try expectPoint(.{ 10, 1, 0 }, affine3.apply(affine3.compose(move, turn), .{ 1, 0, 0 }));
    try expectPoint(.{ 0, 11, 0 }, affine3.apply(affine3.compose(turn, move), .{ 1, 0, 0 }));
    try expectMatrix(move, affine3.compose(move, affine3.identity));
    try expectMatrix(move, affine3.compose(affine3.identity, move));
}

test "affine3: a direction is turned, scaled and mirrored, and never moved" {
    const m = affine3.compose(affine3.translation(.{ 10, 20, 30 }), affine3.compose(affine3.rotation(.{ 0, 0, 90 }), affine3.scaling(.{ 2, 2, 2 })));
    try expectPoint(.{ 0, 2, 0 }, affine3.applyDirection(m, .{ 1, 0, 0 }));
    try expectPoint(.{ 10, 22, 30 }, affine3.apply(m, .{ 1, 0, 0 }));
}

test "affine3: the determinant is the factor volumes grow by, negative for a mirror" {
    try testing.expectEqual(@as(f64, 1), affine3.determinant(affine3.identity));
    try testing.expectEqual(@as(f64, 24), affine3.determinant(affine3.scaling(.{ 2, 3, 4 })));
    try testing.expectApproxEqAbs(@as(f64, 1), affine3.determinant(affine3.rotation(.{ 10, 20, 30 })), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, -1), affine3.determinant(affine3.reflection(.{ 1, 2, 3 })), 1e-12);
    try testing.expectEqual(@as(f64, 1), affine3.determinant(affine3.translation(.{ 5, 6, 7 })));
}

test "affine3: the inverse undoes a transform, and a flattening one has none" {
    const steps = [_]affine3.Matrix{
        affine3.translation(.{ 3, -5, 7 }),
        affine3.rotation(.{ 10, 20, 30 }),
        affine3.scaling(.{ 2, 0.5, -3 }),
        affine3.reflection(.{ 1, 2, 3 }),
        // A shear, which none of the steps makes
        .{ 1, 0, 0, 2, 1, 0, 0.5, -1, 1, 4, 5, 6 },
    };
    var all = affine3.identity;
    for (steps) |step| {
        const inverse = affine3.inverse(step).?;
        try expectMatrix(affine3.identity, affine3.compose(step, inverse));
        try expectMatrix(affine3.identity, affine3.compose(inverse, step));
        all = affine3.compose(step, all);
    }
    const back = affine3.inverse(all).?;
    try expectMatrix(affine3.identity, affine3.compose(back, all));
    try expectPoint(.{ 1, 2, 3 }, affine3.apply(back, affine3.apply(all, .{ 1, 2, 3 })));
    // The identity's is the identity, with no -0 in it
    try testing.expectEqual(affine3.identity, affine3.inverse(affine3.identity).?);

    // Onto a plane, a line, or by numbers that aren't: nothing undoes it
    try testing.expectEqual(@as(?affine3.Matrix, null), affine3.inverse(affine3.scaling(.{ 1, 1, 0 })));
    try testing.expectEqual(@as(?affine3.Matrix, null), affine3.inverse(.{ 1, 0, 0, 2, 0, 0, 0, 0, 1, 0, 0, 0 }));
    try testing.expectEqual(@as(?affine3.Matrix, null), affine3.inverse(affine3.scaling(.{ 1e-200, 1e-200, 1 })));
    const nan = std.math.nan(f64);
    try testing.expect(affine3.isSingular(.{ nan, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0 }));
    try testing.expect(!affine3.isSingular(affine3.scaling(.{ 1e-100, 1, 1 })));
}

test "affine3: a planar transform keeps the XY plane, and its part there is the 2D one" {
    const affine2 = @import("affine2.zig");
    const planar = affine3.compose(affine3.translation(.{ 5, 6, 0 }), affine3.compose(affine3.rotation(.{ 0, 0, 30 }), affine3.scaling(.{ 2, 3, 7 })));
    try testing.expect(affine3.isPlanar(planar));
    const flat = affine3.planarPart(planar);
    const expected = affine2.compose(affine2.translation(5, 6), affine2.compose(affine2.rotation(30), affine2.scaling(2, 3)));
    for (expected, flat) |e, a| try testing.expectApproxEqAbs(e, a, 1e-12);
    const moved = affine3.apply(planar, .{ 1, 2, 0 });
    const moved2 = affine2.apply(flat, .{ 1, 2 });
    try expectPoint(.{ moved2[0], moved2[1], 0 }, moved);

    try testing.expect(affine3.isPlanar(affine3.identity));
    try testing.expect(affine3.isPlanar(affine3.reflection(.{ 1, 1, 0 })));
    // Tilted, lifted, or sheared out of the plane
    try testing.expect(!affine3.isPlanar(affine3.rotation(.{ 30, 0, 0 })));
    try testing.expect(!affine3.isPlanar(affine3.rotation(.{ 0, 30, 0 })));
    try testing.expect(!affine3.isPlanar(affine3.translation(.{ 0, 0, 1 })));
    try testing.expect(!affine3.isPlanar(.{ 1, 0, 1, 0, 1, 0, 0, 0, 1, 0, 0, 0 }));
}
