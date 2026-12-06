//! The moves the test families run a case under (only tests import it): in place, turned,
//! mirrored in x, y and z, far out, far out mirrored, and far out turned and mirrored. A
//! family moves its case whole by each and compares the outcomes: a mirror rounds nothing,
//! so a mirrored case's outcome is its unmirrored one's exactly; a turn or a move far out
//! rounds every coordinate, so a distance at the band's edge may round into it (D27) and a
//! turned case may be refused where its base was made. Mirrors in all three axes: the
//! tests' models are axis-aligned and share many x-coordinates, so a mirror in x alone
//! never reverses a tie broken on y or z (`pointBefore`'s second key, a line's largest
//! component; the audit of 2026-12-06, H9).

const std = @import("std");
const vec = @import("math/vec.zig");
const Affine = @import("math/mat.zig").Affine;
const Vec3 = vec.Vec3;

/// Where "far out" is: 3e5 from the origin along each axis, past where the rounding of a
/// coordinate (6e-11) reaches the band of a model in place.
pub const FAR: Vec3 = .{ 3e5, -3e5, 3e5 };
/// The index of the move far out, the base of the moves far out.
pub const FAR_BASE = 6;

/// A move of the list: its name, what it does, the move its outcome is compared with
/// (`base`: in place, or far out), and whether it mirrors and whether it turns.
pub const Move = struct {
    name: []const u8,
    affine: Affine,
    base: usize,
    mirrored: bool = false,
    turned: bool = false,

    /// Compared with its base exactly: a mirror alone, which rounds nothing.
    pub fn exact(self: Move) bool {
        return !self.turned;
    }
};

/// The moves, far out at `far`: in place first, `FAR_BASE` far out.
pub fn movesAt(far: Vec3) [9]Move {
    const quarter = Affine.rotate(vec.Z3, std.math.pi / 2.0);
    const out = Affine.translate(far);
    return .{
        .{ .name = "in place", .affine = Affine.identity, .base = 0 },
        .{ .name = "turned a quarter about z", .affine = quarter, .base = 0, .turned = true },
        .{ .name = "turned a half about z", .affine = Affine.rotate(vec.Z3, std.math.pi), .base = 0, .turned = true },
        .{ .name = "mirrored in x", .affine = Affine.mirror(vec.X3), .base = 0, .mirrored = true },
        .{ .name = "mirrored in y", .affine = Affine.mirror(vec.Y3), .base = 0, .mirrored = true },
        .{ .name = "mirrored in z", .affine = Affine.mirror(vec.Z3), .base = 0, .mirrored = true },
        .{ .name = "far out", .affine = out, .base = FAR_BASE },
        .{ .name = "far out mirrored in x", .affine = out.compose(&Affine.mirror(vec.X3)), .base = FAR_BASE, .mirrored = true },
        .{ .name = "far out turned a quarter about z and mirrored in y", .affine = out.compose(&quarter.compose(&Affine.mirror(vec.Y3))), .base = FAR_BASE, .mirrored = true, .turned = true },
    };
}

/// The moves far out at `FAR`.
pub const MOVES = movesAt(FAR);

/// The moves' affine maps alone, far out at `far`, for a family that loops over them.
pub fn affinesAt(far: Vec3) [MOVES.len]Affine {
    var out: [MOVES.len]Affine = undefined;
    for (movesAt(far), &out) |move, *a| a.* = move.affine;
    return out;
}

/// `MOVES`' affine maps.
pub const AFFINES = affinesAt(FAR);

/// Move `m` of a family's list: one of `MOVES`, or past them a family's own placement,
/// taken for a turn compared with in place.
pub fn of(m: usize) Move {
    if (m < MOVES.len) return MOVES[m];
    return .{ .name = "the family's own placement", .affine = Affine.identity, .base = 0, .turned = true };
}

/// In place and mirrored in x, y and z, about the origin: for a family with moves of its
/// own (a find's turn and shift) that runs each mirrored too and compares the outcome with
/// its unmirrored one exactly, a mirror rounding nothing.
pub const MIRRORS = [4]Affine{ Affine.identity, Affine.mirror(vec.X3), Affine.mirror(vec.Y3), Affine.mirror(vec.Z3) };
/// In place and mirrored in x and y: `MIRRORS` for a sheet in the xy plane, which a mirror
/// in z would turn over.
pub const PLANE_MIRRORS = MIRRORS[0..3].*;
