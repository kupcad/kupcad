//! 3D affine transforms as 3×4 matrices, flat and column-major: the images of x, y and z,
//! then the translation (`[m00, m10, m20, m01, m11, m21, m02, m12, m22, tx, ty, tz]`), as
//! `solid.transform` takes one and the kernels apply it. What a script's `Transform` holds
//! (stdlib/classes/transform.zig). A rotation is the one `rotate(x, y, z)` gives a shape
//! (placement.zig, which builds it as the mesh engine does), so a point moved by a
//! Transform lands where the shape moved the same way does.

const std = @import("std");
const Placement = @import("placement.zig").Placement;
const affine2 = @import("affine2.zig");

pub const LEN = 12;
pub const Matrix = [LEN]f64;

pub const identity: Matrix = .{ 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0 };

pub fn translation(v: [3]f64) Matrix {
    return .{ 1, 0, 0, 0, 1, 0, 0, 0, 1, v[0], v[1], v[2] };
}

pub fn scaling(v: [3]f64) Matrix {
    return .{ v[0], 0, 0, 0, v[1], 0, 0, 0, v[2], 0, 0, 0 };
}

/// About x by `degrees[0]`, then y, then z, as `rotate(x, y, z)` turns a shape.
pub fn rotation(degrees: [3]f64) Matrix {
    return ofPlacement(Placement.rotation(degrees[0], degrees[1], degrees[2]));
}

/// Across the plane through the origin whose normal is `normal` (any length but zero), as
/// `mirror` flips a shape: I − 2·n·nᵀ of the unit normal.
pub fn reflection(normal: [3]f64) Matrix {
    const len2 = normal[0] * normal[0] + normal[1] * normal[1] + normal[2] * normal[2];
    var m = identity;
    for (0..3) |col| {
        for (0..3) |row| m[col * 3 + row] -= 2.0 * normal[row] * normal[col] / len2;
    }
    return m;
}

/// `outer` after `inner`: the transform that moves a point as `inner` does, then as `outer`.
pub fn compose(outer: Matrix, inner: Matrix) Matrix {
    return ofPlacement(toPlacement(outer).then(toPlacement(inner)));
}

/// Where `m` puts the point `p`.
pub fn apply(m: Matrix, p: [3]f64) [3]f64 {
    return toPlacement(m).apply(p);
}

/// Where `m` points the direction `d`: its linear part alone, without the translation.
pub fn applyDirection(m: Matrix, d: [3]f64) [3]f64 {
    var out: [3]f64 = @splat(0);
    for (0..3) |row| {
        for (0..3) |k| out[row] += m[k * 3 + row] * d[k];
    }
    return out;
}

/// The determinant of the linear part: the factor volumes grow by, negative for a mirror.
pub fn determinant(m: Matrix) f64 {
    // Columns c0, c1, c2: c0 · (c1 × c2)
    return m[0] * (m[4] * m[8] - m[5] * m[7]) -
        m[3] * (m[1] * m[8] - m[2] * m[7]) +
        m[6] * (m[1] * m[5] - m[2] * m[4]);
}

/// Whether `m` flattens what it moves (as a zero scale does): a determinant that is zero,
/// subnormal, or no number at all (inf − inf of huge entries).
pub fn isSingular(m: Matrix) bool {
    return !(@abs(determinant(m)) >= std.math.floatMin(f64));
}

/// The transform that undoes `m`, or null when it has none (isSingular).
pub fn inverse(m: Matrix) ?Matrix {
    if (isSingular(m)) return null;
    const det = determinant(m);
    // The linear part's inverse is its adjugate over the determinant; r[row][col]
    const a = [3][3]f64{
        .{ m[0], m[3], m[6] },
        .{ m[1], m[4], m[7] },
        .{ m[2], m[5], m[8] },
    };
    var inv: [3][3]f64 = undefined;
    for (0..3) |row| {
        for (0..3) |col| {
            // The cofactor of a[col][row] (the adjugate is the cofactors' transpose)
            const r1 = (col + 1) % 3;
            const r2 = (col + 2) % 3;
            const c1 = (row + 1) % 3;
            const c2 = (row + 2) % 3;
            inv[row][col] = (a[r1][c1] * a[r2][c2] - a[r1][c2] * a[r2][c1]) / det;
        }
    }
    var out: Matrix = undefined;
    for (0..3) |col| {
        for (0..3) |row| out[col * 3 + row] = inv[row][col] + 0.0;
    }
    // The translation: −A⁻¹·t
    for (0..3) |row| {
        var sum: f64 = 0;
        for (0..3) |k| sum += inv[row][k] * m[9 + k];
        out[9 + row] = -sum + 0.0;
    }
    return out;
}

/// Whether `m` keeps the XY plane in itself and z apart (no entry mixes z with x or y, and
/// it moves nothing along z): what a Sketch, which lies in that plane, can be moved by.
pub fn isPlanar(m: Matrix) bool {
    return m[2] == 0 and m[5] == 0 and m[6] == 0 and m[7] == 0 and m[11] == 0;
}

/// The 2D transform a planar `m` (isPlanar) is in the XY plane.
pub fn planarPart(m: Matrix) affine2.Matrix {
    return .{ m[0], m[1], m[3], m[4], m[9], m[10] };
}

fn toPlacement(m: Matrix) Placement {
    return .{ .m = .{ m[0..3].*, m[3..6].*, m[6..9].*, m[9..12].* } };
}

fn ofPlacement(p: Placement) Matrix {
    var m: Matrix = undefined;
    for (p.m, 0..) |column, col| {
        for (column, 0..) |entry, row| m[col * 3 + row] = entry;
    }
    return m;
}
