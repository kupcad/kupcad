//! The moves the test families run a case under (only tests import it): in place, turned,
//! mirrored in x, y and z, far out, far out mirrored, and far out turned and mirrored. A
//! family moves its case whole by each and compares the outcomes: a mirror rounds nothing,
//! so a mirrored case's outcome is its unmirrored one's exactly; a turn or a move far out
//! rounds every coordinate, so a distance at the band's edge may round into it (D27) and a
//! turned case may be refused where its base was made. Mirrors in all three axes: the
//! tests' models are axis-aligned and share many x-coordinates, so a mirror in x alone
//! never reverses a tie broken on y or z (`pointBefore`'s second key, a line's largest
//! component; the audit of 2026-12-06, H9).
//!
//! The scale moves (`SCALES`, the research of 2026-12-13: brep-conformance's `scaled`
//! family, springrep's `MODEL_SIZE`) scale a case about the origin by a power of two, its
//! tolerance with it (`transform` scales a body's tolerance with a similarity,
//! `Tolerance.scaled`): a power of two rounds nothing, and every distance the kernel compares
//! scales with the tolerance it is compared with, so the outcome, a refusal's code included,
//! is the case's own, and the result scaled back is the case's bit for bit. A difference is
//! a decision resting on an absolute constant, not on the tolerance. Only a family whose
//! operands are moved by `transform` takes them: one that builds its moved solids at a fixed
//! tolerance would scale its distances and not its tolerance.

const std = @import("std");
const vec = @import("math/vec.zig");
const Affine = @import("math/mat.zig").Affine;
const Tolerance = @import("tolerance.zig").Tolerance;
const Vec3 = vec.Vec3;

/// Where "far out" is: 3e5 from the origin along each axis, past where the rounding of a
/// coordinate (6e-11) reaches the band of a model in place.
pub const FAR: Vec3 = .{ 3e5, -3e5, 3e5 };
/// The index of the move far out, the base of the moves far out.
pub const FAR_BASE = 6;
/// The power of two the scale moves scale by, up and down: 2^20 takes a model 10 across to
/// 1e7 and its zone of 1e-5 to 10, 2^-20 to 1e-5 and 1e-11, far from overflow and from the
/// subnormals either way.
pub const SCALE_POWER = 20;

/// A move of the list: its name, what it does, the move its outcome is compared with
/// (`base`: in place, or far out), and whether it mirrors and whether it turns.
pub const Move = struct {
    name: []const u8,
    affine: Affine,
    base: usize,
    mirrored: bool = false,
    turned: bool = false,
    /// The factor it scales by about the origin (a power of two, `SCALES`), 1 for none.
    scale: f64 = 1,

    /// Compared with its base exactly: a mirror or a scale by a power of two alone, which
    /// round nothing.
    pub fn exact(self: Move) bool {
        return !self.turned;
    }

    /// The tolerance of a solid built in this move's frame from points it moved, where the
    /// case built it at `t`: scaled with the move as `transform` scales a moved body's
    /// (`Tolerance.scaled`), `t` itself for a rigid move or a mirror.
    pub fn tolerance(self: Move, t: Tolerance) Tolerance {
        return t.scaled(self.scale);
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

/// The scale moves: by 2^`SCALE_POWER` and by its inverse, about the origin, compared with in
/// place exactly. For a family whose operands `transform` moves (the tolerance scaled
/// alike), and the edge matrix's every case (`oracle.expectScaled`).
pub const SCALES = [2]Move{ scaleMove(std.math.ldexp(@as(f64, 1), SCALE_POWER)), scaleMove(std.math.ldexp(@as(f64, 1), -SCALE_POWER)) };

/// `MOVES` and the scale moves after them, for a family that moves its operands by
/// `transform` and compares outcomes alone.
pub const WITH_SCALES = MOVES ++ SCALES;

fn scaleMove(factor: f64) Move {
    return .{ .name = if (factor > 1) "scaled up by a power of two" else "scaled down by a power of two", .affine = Affine.scaleBy(@splat(factor)), .base = 0, .scale = factor };
}

/// In place and mirrored in x, y and z, about the origin: for a family with moves of its
/// own (a find's turn and shift) that runs each mirrored too and compares the outcome with
/// its unmirrored one exactly, a mirror rounding nothing.
pub const MIRRORS = [4]Affine{ Affine.identity, Affine.mirror(vec.X3), Affine.mirror(vec.Y3), Affine.mirror(vec.Z3) };
/// In place and mirrored in x and y: `MIRRORS` for a sheet in the xy plane, which a mirror
/// in z would turn over.
pub const PLANE_MIRRORS = MIRRORS[0..3].*;
