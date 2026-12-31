//! The tests of the boolean's ties (D28): a choice between candidates that measure alike,
//! to rounding or exactly, is made by what does not change when the operands are swapped
//! or the solids are moved whole together, so a boolean and the same boolean the other way
//! round, or moved, make the same solid or refuse it alike.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const check = @import("../topology/check.zig");
const transform = @import("../construct/transform.zig");
const traverse = @import("../topology/traverse.zig");
const types = @import("../topology/types.zig");
const pipeline = @import("pipeline.zig");
const helpers = @import("pipeline_test.zig");
const touchingPair = helpers.touchingPair;
const degeneracy = @import("degeneracy_test.zig");
const hull_mod = @import("../construct/hull.zig");
const test_moves = @import("../test_moves.zig");
const test_renumber = @import("../test_renumber.zig");
const matrix = @import("matrix_test.zig");
const oracle = @import("oracle_test.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;

/// The rigid moves the tests take two solids through together: in place, turns about the
/// axes and skew axes the solids fuzzer turns about (0.3, a quarter, an eighth, a hair),
/// and shifts out to where the coordinates' rounding is a thousand times the origin's.
const MOVES = [_]struct { axis: Vec3, angle: f64, shift: Vec3 }{
    .{ .axis = vec.Z3, .angle = 0, .shift = vec.ZERO3 },
    .{ .axis = vec.X3, .angle = 0.3, .shift = .{ 0.5, -1, 2 } },
    .{ .axis = .{ 1, 2, 3 }, .angle = std.math.pi / 4.0, .shift = vec.ZERO3 },
    .{ .axis = .{ 1, 2, 3 }, .angle = 0.3, .shift = .{ 1e3, -2e3, 500 } },
    .{ .axis = vec.X3, .angle = 1e-6, .shift = vec.ZERO3 },
    .{ .axis = .{ 1, 2, 3 }, .angle = std.math.pi / 2.0, .shift = .{ 0.5, -1, 2 } },
    .{ .axis = .{ 3, -1, 2 }, .angle = 1.1, .shift = vec.ZERO3 },
    .{ .axis = .{ 0, 1, 0 }, .angle = 2.0, .shift = vec.ZERO3 },
    .{ .axis = .{ -2, 1, 1 }, .angle = 0.7, .shift = .{ 1e3, -2e3, 500 } },
};
/// `MOVES` and the solids fuzzer's own far moves, out to 3e5, where D27's band at the
/// coordinates (64 ulps of them, 4e-9) is ten thousand times the origin's: a difference
/// below it there and above it in place is a tie in one place only.
const FAR_MOVES = MOVES ++ [_]@TypeOf(MOVES[0]){
    .{ .axis = .{ 1, 2, 3 }, .angle = 0.014142253476507214, .shift = .{ 1e5, -2e5, 3e5 } },
    .{ .axis = .{ 1, 2, 3 }, .angle = std.math.pi / 4.0, .shift = .{ 1e5, -2e5, 3e5 } },
    .{ .axis = vec.X3, .angle = 0.3, .shift = .{ -3e5, 1e5, 2e5 } },
};
const OPS = [_]pipeline.Op{ .@"union", .intersection, .difference };
/// How far a point of one result may lie from its counterpart in the same result moved
/// whole and moved back, or made the other way round: the rounding of coordinates up to
/// 2e3 and back (a vertex or an edge moved by a tie the tests look for, 1e-5 to 1e-4, is
/// ten thousand times this or more).
const SAME_POINT: f64 = 1e-9;

/// Needles through thin slabs, each its zone and the two hulls' points: edges that cross the
/// other solid's faces at sines a hundredth apart.
const NEEDLES_THROUGH = [_]struct { zone: f64, needle: []const Vec3, slab: []const Vec3 }{
    .{ .zone = 0.0001, .needle = &.{ .{ 0, 0, 0 }, .{ 2.07952, 0.06438, -0.02466 }, .{ 1.99403, 0.01255, 0.03057 }, .{ 2.00423, -0.09596, 0.00385 } }, .slab = &.{ .{ 0.30086, -3.45998, -2.6914 }, .{ 0.31003, -3.45926, -2.69131 }, .{ -0.19559, 2.90858, -3.08517 }, .{ -0.18642, 2.9093, -3.08507 }, .{ 0.20045, -3.06053, 3.89573 }, .{ 0.20963, -3.05981, 3.89583 }, .{ -0.296, 3.30803, 3.50197 }, .{ -0.28682, 3.30875, 3.50207 } } },
    .{ .zone = 0.001, .needle = &.{ .{ 0, 0, 0 }, .{ 2.19284, -0.65685, -0.27999 }, .{ 1.93584, 0.36149, -0.32362 }, .{ 2.01732, 0.38588, 0.33503 } }, .slab = &.{ .{ 0.36565, -3.44512, -2.70207 }, .{ 0.37214, -3.44466, -2.70179 }, .{ -0.0679, 2.92949, -3.07127 }, .{ -0.06141, 2.92995, -3.07099 }, .{ 0.05372, -3.08508, 3.88071 }, .{ 0.06021, -3.08462, 3.881 }, .{ -0.37983, 3.28954, 3.51151 }, .{ -0.37333, 3.29, 3.51179 } } },
    .{ .zone = 0.001, .needle = &.{ .{ 0, 0, 0 }, .{ 2.19679, -0.0147, 0.16685 }, .{ 2.17415, -0.15095, -0.06852 }, .{ 1.86785, 0.09901, -0.10237 } }, .slab = &.{ .{ -0.24083, -3.50791, -2.63207 }, .{ -0.23089, -3.50821, -2.63263 }, .{ -0.07461, 2.87086, -3.12564 }, .{ -0.06467, 2.87056, -3.12621 }, .{ 0.14829, -3.0097, 3.93759 }, .{ 0.15823, -3.01001, 3.93702 }, .{ 0.31451, 3.36907, 3.44401 }, .{ 0.32445, 3.36877, 3.44344 } } },
    // Two edges past two edges as near, at sines a length's band ties at a larger size alone
    .{ .zone = 0.005, .needle = &.{ .{ 0, 0, 0 }, .{ 4.764652306344426, 0.16070964089679823, -0.14148748334427813 }, .{ 4.439801466030741, 0.0682395358000975, 0.09818052452813184 }, .{ 5.898300481667712, -0.12303833489744456, -0.12511732578518303 } }, .slab = &.{ .{ 4.71146454688299, -2.615100997354706, -0.2249293087990496 }, .{ 0.3516342100731636, 0.5063937316142403, -0.2249293087990496 }, .{ 4.359830336809826, -3.1062328523309666, -0.2249293087990496 }, .{ 0, 0.015261876637979803, -0.2249293087990496 }, .{ 4.71146454688299, -2.615100997354706, 0 }, .{ 0.3516342100731636, 0.5063937316142403, 0 }, .{ 4.359830336809826, -3.1062328523309666, 0 }, .{ 0, 0.015261876637979803, 0 } } },
};
/// Powers of two, by which every coordinate and tolerance scales exactly.
const EXACT_SCALES = [_]f64{ 1.0 / 1024.0, 1024, 1024 * 1024 };

/// The hull and the box of the tests of two merged vertices at one position along two
/// faces' line (the locus fuzzer's be, 2026-11-19, reduced to a box): the hull's bottom
/// edge 1e-5 under the box's bottom face, the box's bottom edge 1.4e-5 off the hull's side,
/// their ends at the box's side 3.2e-5 apart across the line.
const BE_HULL = [_]Vec3{ .{ 3, 1, 4 }, .{ 3, 3, 2 }, .{ 0, 3, 0 }, .{ 4, 4, 1 }, .{ 1, 3, 0 } };
const BE_HULL_NUDGE: Vec3 = .{ -2.000000005684342e-5, -1e-5, -1.9999999943156583e-5 };
const BE_BOX = [2]Vec3{ .{ -1.748, 2.00002, -1e-5 }, .{ 0.0020299999999999745, 3.00002, 0.99999 } };

/// The solids of the tests of a shell's probe point at a face's reach to rounding (the
/// audit of order and frame, 2026-11-27; the edge matrix's families "ridge in a face" and
/// "solids touching along a line" run mirrored and swapped): the result's overlap rules
/// count each shell at a point of one of its faces, the centroid of a triangle of it, which
/// a mirror's triangulation or the other operand order's numbering moves. A plate (zone
/// `PROBE_ZONE`) and a wedge on its face y = 0, turned `PROBE_RIDGE_TURNS` about its ridge
/// and lifted `PROBE_RIDGE_LIFTS` intersection tolerances off the face; two boxes touching
/// along x = y = 1 and a box turned 3π/4 about that line, `PROBE_CUTTER_OFFS` tolerances
/// off it, at the zones `PROBE_CUTTER_ZONES`.
const PROBE_ZONE: f64 = 1e-5;
const PROBE_PLATE = [2]Vec3{ .{ -5, -2, -1 }, .{ 5, 0, 3 } };
const PROBE_RIDGE_TURNS = [_]f64{ 1e-5, -1e-5 };
const PROBE_RIDGE_LIFTS = [_]f64{ 0, 0.5 };
const PROBE_CUTTER_TURN: f64 = 3.0 * std.math.pi / 4.0;
const PROBE_CUTTER_OFFS = [_]f64{ 1.5, -1.5 };
const PROBE_CUTTER_ZONES = [_]f64{ 1e-5, 1e-4 };

/// How far the box's side (x) and its bottom edge's line (y) are moved in the family about
/// be: the two ends across the faces' line 3.2e-5 apart in the find, closer and farther by
/// half a zone and a zone.
const BE_SHIFTS = [_]f64{ -1e-5, 0, 1e-5 };

/// The solids of the tests of two merged vertices nearly at one position along two faces'
/// line, the one across from the other (the ReleaseSafe session's cx, 2026-11-22): a hull
/// whose corner lies in a thin plate's thickness, and the plate, 2.1 intersection
/// tolerances thick, as the solids fuzzer drew them (a plate with a gap, turned a hair
/// about an axis through the grid's middle). The hull's edge down from the corner crosses
/// the plate's edge 2.7e-5 across the faces' line from the corner and 7e-10 along it.
const CX_HULL = [_]Vec3{ .{ 1, 0, 0 }, .{ 4, 0, 2 }, .{ 2, 2, 2 }, .{ 1, 2, 1 }, .{ 2, 3, 0 }, .{ 0, 1, 4 } };
const CX_HULL_MOVE: Vec3 = .{ 0.00001, 0, 1 };
const CX_HULL_NUDGE: Vec3 = .{ -1.9999999928945728e-5, -2.0000000071054275e-5, 0 };
const CX_PLATE = [2]Vec3{ .{ 0, 0, 4 }, .{ 2, 3, 4 } };
/// Half the plate's thickness: 2.1 intersection tolerances at zone 1e-5.
const CX_PLATE_HALF: f64 = 2.1 * 2e-5 / 2.0;
const CX_PLATE_AXIS: Vec3 = .{ 1, 2, 3 };
const CX_PLATE_MIDDLE: Vec3 = .{ 2, 2, 2 };
const CX_PLATE_MOVE: Vec3 = .{ 0.5, -1, -1 };
/// The plate's turns in the family: a tenth of the find's (the two 1e-10 apart along the
/// line, above D27's band in place and under it far out), the find's (7e-10), and ten
/// times it (1e-8, a tie at no placement). Unturned, the hull's corner is the tolerance
/// from the plate's side to D27's band, the fuzzer's nudge, refused in place and made once
/// a turn's rounding takes it past the band, which no tie rule decides.
const CX_PLATE_TURNS = [_]f64{ 1e-7, 1e-6, 1e-5 };
/// The hull lifted in z in the family: the find's, and half a zone, the two farther across.
const CX_HULL_LIFTS = [_]f64{ 0, 5e-6 };

/// The solids of the tests of a face within the tolerance of a knife's two faces only
/// along a line (the audit of fixed numbers, 2026-11-22): a flat tetrahedron whose bottom
/// and top meet at 6e-5 rad along its edge on the x axis, and a box beside it, its top in
/// the bottom's plane (or `KNIFE_DROPS` under it) and its top's edge along the knife edge
/// (or `KNIFE_OVERS` past it, under the tetrahedron, or short of it).
const KNIFE_TETRAHEDRON = [_]Vec3{ .{ 0, 0, 0 }, .{ 4, 0, 0 }, .{ 2, 4, 0 }, .{ 2, 4, 2.4e-4 } };
const KNIFE_BOX = [2]Vec3{ .{ 0, -2, -1 }, .{ 4, 0, 0 } };
const KNIFE_DROPS = [_]f64{ 0, 5e-6 };
/// How far the box's top runs past the knife edge: on it, where the footprints only touch
/// (made); ten zones under the tetrahedron, a corner of the box within reach of both its
/// faces, which meet nowhere near it (`pave.featureSize`: refused); and ten zones short of
/// it (made).
const KNIFE_OVERS = [_]struct { by: f64, refused: bool }{ .{ .by = 0, .refused = false }, .{ .by = 1e-4, .refused = true }, .{ .by = -1e-4, .refused = false } };
/// The flat tetrahedron with a side edge of its bottom on the y axis, and the box beside
/// it whose top's edge lies along that side edge (`KNIFE_SIDES`: on it or 5e-6 under the
/// tetrahedron, within reach of its bottom and top over a third of the edge; or 5e-6 short
/// of it, its ends merged with the side's and the edge leaving the top's side at once).
const KNIFE_SIDE_TETRAHEDRON = [_]Vec3{ .{ 0, 0, 0 }, .{ 4, 0, 0 }, .{ 0, 4, 0 }, .{ 0, 4, 2.4e-4 } };
const KNIFE_SIDE_BOX = [2]Vec3{ .{ -2, 0, -1 }, .{ 0, 4, 0 } };
const KNIFE_SIDES = [_]struct { by: f64, drop: f64 }{
    .{ .by = 0, .drop = 0 },
    .{ .by = 0, .drop = 5e-6 },
    .{ .by = 5e-6, .drop = 0 },
    .{ .by = 5e-6, .drop = 5e-6 },
    .{ .by = -5e-6, .drop = 0 },
};
/// The plates of find dp (the oracle extensions' first sessions on 05c27278, locus_solids),
/// as the fuzzer placed them at a zone of 1e-4 (`helpers.fuzzPlaced`: size, lower corner,
/// turn about z, move, nudge): two joined, the second turned 0.3 and its top 2e-4 over
/// the first's, then less a third whose top is a zone under the first's; and the third's
/// drops (the find's 1e-4, the zone's half, the intersection tolerance's three quarters).
const DP_ZONE: f64 = 1e-4;
const DP_FIRST = .{ .size = Vec3{ 50, 150, 4 }, .lo = Vec3{ 52, -48, 0 }, .turn = 0.0, .move = Vec3{ 0, 0, 0 }, .nudge = Vec3{ -2.000000014495072e-4, -1.9999999855049283e-4, 0 } };
const DP_SECOND = .{ .size = Vec3{ 150, 50, 1 }, .lo = Vec3{ -98, 52, 3 }, .turn = 0.3, .move = Vec3{ 0, -0.5, 0 }, .nudge = Vec3{ 1.9999999825084743e-4, 0, 1.9999999825084743e-4 } };
const DP_THIRD = .{ .size = Vec3{ 100, 100, 2 }, .lo = Vec3{ 2, 2, 2 }, .turn = 0.0, .move = Vec3{ 0, 0, 0 }, .nudge = Vec3{ 2e-2, -1.9999999855049283e-4, 0 } };
const DP_DROPS = [_]f64{ 1e-4, 5e-5, 1.5e-4 };

/// What a boolean of two solids gives: a refusal's code, or the made solid's counts, its
/// shells' kinds and its points (each vertex; each edge's curve at the middle of its range,
/// which a joined edge's line decides; each planar face's corners' centroid on its plane,
/// which the plane a group of faces takes decides, its vertices staying within their
/// gaps of it), moved back by the move the operands took, the solid checked sound.
/// The solids of find du (the solids sessions on 9015ab26), as the fuzzer drew them: a box
/// at the zone the chain's plate left it (1e-4) and a hull turned 0.01414 rad about
/// (1, 2, 3), whose base lies 0.0085 rad off the box's top, a corner of the base 5.6e-5
/// over the top and the base's edge from it crossing the top's edge 1e-5 under it.
const DU_BOX = struct { size: Vec3 = .{ 4, 1, 1 }, lo: Vec3 = .{ 0, 3, 0 }, move: Vec3 = .{ -0.5, -1, 0 }, nudge: Vec3 = .{ 0, 0, -1.999999995026201e-5 } }{};
const DU_HULL = [_]Vec3{ .{ 4, 2, 4 }, .{ 1, 2, 1 }, .{ 2, 2, 1 }, .{ 4, 1, 1 }, .{ 0, 1, 1 } };
const DU_HULL_TURN: f64 = 0.014142253478516982;
const DU_HULL_NUDGE: Vec3 = .{ -5e-5, 2.0000000005705623e-4, 0 };

/// The box and the slab of the family about du: the slab's bottom a square `HINGE_SIDE`
/// on a side, turned 45° about z, its corner X `HINGE_CORNER`, 0.005 past the top's front
/// edge (y = 0), and its two edges from X crossing that edge; the bottom's heights over
/// the top from X's by its slopes (`HINGE_CASES`) along the edge from X to +x (the hinge,
/// X to its crossing of the top's edge, both on the top within the reach) and along the
/// other edge from X, which leaves the top's tolerance before the top's edge, so the two
/// faces share X and the hinge's crossing alone.
/// The regular tetrahedron of the tests of crossings as steep to rounding (the audit of
/// 2026-12-06, A4): its apex `REGULAR_APEX_LIFTS` over the apex box's top, its base corners
/// `REGULAR_APEX_SPREADS` from under the apex at 0°, 120° and 240°, two below: three edges
/// alike in exact arithmetic, crossing the top as steep but for rounding.
const REGULAR_APEX_LIFTS = [_]f64{ 3e-5, 2.5e-5 };
const REGULAR_APEX_SPREADS = [_]f64{ 0.3, 0.5 };
const REGULAR_APEX_DEPTH: f64 = 2;
const HINGE_BOX = [2]Vec3{ .{ 0, 0, 0 }, .{ 4, 3, 1 } };
const HINGE_CORNER: Vec3 = .{ 2, 0.005, 1 };
const HINGE_SIDE: f64 = 1;
const HINGE_THICKNESS: f64 = 0.5;
/// Each case: X's height over the top, the bottom's slopes along the hinge (from X) and
/// along the other edge, and whether refused. The planes' heights differ either way at the
/// hinge's ends (X over, its crossing under, or the other way): they cross along it,
/// refused. One sign at both ends: the hinge holds, made; so too past the angular
/// tolerance, where the hinge's crossing is off the top and the planes meet along their
/// own line.
const HINGE_CASES = [_]struct { lift: f64, along: f64, other: f64, refused: bool }{
    .{ .lift = 1.2e-5, .along = -3.1e-3, .other = 3.1e-3, .refused = true },
    .{ .lift = -1.2e-5, .along = 3.1e-3, .other = -3.1e-3, .refused = true },
    .{ .lift = 1.2e-5, .along = -1e-3, .other = 3.1e-3, .refused = false },
    .{ .lift = 1.2e-5, .along = 0, .other = 4.4e-3, .refused = false },
    .{ .lift = 1.2e-5, .along = -HINGE_PAST_ANGLE, .other = HINGE_PAST_ANGLE, .refused = false },
};
/// The family's slope past the angular tolerance. Its crossings at 3e5 lie the
/// coordinates' rounding over the slope from their place (3e-9, past `SAME_POINT`), so it
/// is moved by `MOVES` only, out to 2e3: no tie, the measure's own rounding.
const HINGE_PAST_ANGLE: f64 = 0.02;

/// The solids of find dv (the solids sessions on 9015ab26, locus), as the fuzzer drew them
/// at a zone of 1e-5: a wall with a gap of three intersection tolerances about x = 2, from
/// (0, 1, 0) to (2, 3, 3), united with a hull, both moved down 0.5; then a box, moved down
/// 1. The hull's face and the box's bottom share the box's corner and two merged vertices
/// of the wall's, at y = 1.00002 exactly, 5.5e-5 apart across the faces' line (y).
const DV_WALL_AT: Vec3 = .{ 2, 1, 0 };
const DV_WALL = [2]Vec3{ .{ 0, 1, 0 }, .{ 2, 3, 3 } };
const DV_WALL_XSECTS: f64 = 3;
const DV_WALL_NUDGE: Vec3 = .{ 2e-5, 1.9999999957367437e-5, 0 };
const DV_HULL = [_]Vec3{ .{ 0, 1, 1 }, .{ 4, 3, 4 }, .{ 1, 3, 4 }, .{ 4, 0, 0 }, .{ 0, 4, 1 } };
const DV_HULL_NUDGE: Vec3 = .{ 1e-5, 1e-5, 0 };
const DV_MOVE: Vec3 = .{ 0, 0, -0.5 };
const DV_BOX = [2]Vec3{ .{ 2, 1, 1 }, .{ 4, 4, 3 } };
const DV_BOX_MOVE: Vec3 = .{ 0, 0, -1 };
const DV_BOX_NUDGE: Vec3 = .{ -5e-6, -5e-6, 0 };
/// The family about dv: the box shifted in x (its corner nearer the wall's two vertices
/// across the line, or farther) and in y (its corner past them along the line, or short),
/// by half a zone and a zone.
const DV_BOX_SHIFTS = [_]f64{ -1e-5, -5e-6, 0, 5e-6, 1e-5 };
/// The solids of find ef (the locus_solids session on 4e969adf), as the fuzzer drew them
/// (`helpers.fuzzPlaced`, `degeneracy.fuzzHullPlaced`): a hull whose top lies at z = 3,
/// and a box over it turned 1e-6 about y, its bottom 1.9e-5 to 2.1e-5 over the top, its
/// bottom edge along y = 4 a chord of the top between two merged vertices.
const EF_HULL = [_]Vec3{ .{ 0, 3, 3 }, .{ 3, 3, 1 }, .{ 4, 4, 3 }, .{ 3, 4, 3 } };
const EF_HULL_MOVE: Vec3 = .{ 0.5, 0.5, 0 };
const EF_BOX = struct { size: Vec3 = .{ 2, 1, 1 }, lo: Vec3 = .{ 1, 3, 3 }, turn: f64 = 1e-6, nudge: Vec3 = .{ -1.999999994315657e-5, 5e-6, 2e-5 } }{};
/// The family about ef: the box turned about its bottom edge's middle on the top
/// (`EF_PIVOT`, before the nudge) by `EF_ACROSS` (radians about x, across the edge: none, a
/// hair and a ten-thousandth either way) and `EF_ALONG` (about y, along it: the slope that
/// takes the bottom past the tolerance of the top at one end of the overlap) and lifted
/// `EF_LIFTS` over it, the edge within the tolerance of the top where it crosses it.
const EF_PIVOT: Vec3 = .{ 2, 4, 3 };
const EF_ALONG: f64 = 1e-5;
const EF_ACROSS = [_]f64{ 0, 1e-6, -1e-6, 1e-4, -1e-4 };
const EF_LIFTS = [_]f64{ 1.2e-5, 1.9e-5 };
/// The chain of find eg (the locus session on 4e969adf): a hull turned at the angular
/// tolerance about (1, 2, 3) united with a box 2e-3 under the grid, then less a second
/// box, as the fuzzer drew them (`degeneracy.fuzzHullPlaced`, `helpers.fuzzPlaced`).
const EG_HULL = [_]Vec3{ .{ 2, 3, 2 }, .{ 1, 0, 0 }, .{ 3, 3, 0 }, .{ 2, 0, 1 }, .{ 4, 1, 2 }, .{ 2, 1, 0 }, .{ 1, 1, 4 }, .{ 2, 3, 3 } };
const EG_HULL_TURN: f64 = 0.014142253478516982;
const EG_HULL_MOVE: Vec3 = .{ 0, 1, 0 };
const EG_HULL_NUDGE: Vec3 = .{ -1e-5, 0, 2.0000000057109944e-5 };
const EG_BOX = struct { size: Vec3 = .{ 1, 3, 1 }, lo: Vec3 = .{ 1, 0, 1 }, nudge: Vec3 = .{ -1.9999999957367437e-5, 5e-6, -2e-3 } }{};
const EG_CUT = struct { size: Vec3 = .{ 2, 2, 4 }, lo: Vec3 = .{ 0, 2, 0 }, move: Vec3 = .{ 0, -1, 0 }, nudge: Vec3 = .{ -1e-5, 0, -1e-5 } }{};

/// The plate and the hull corners of the tests of a block lying across its own edge (the
/// audit of the later phases, 2026-11-27: audit-8-9 A2 and A3, a short edge of the hull
/// from the plate's top, `ACROSS_OFFSETS` in from the plate's edge x = 4, z = 1, to its
/// side the same under the edge, `ACROSS_SHIFTS` along it, so the edge's two paves lie
/// across it at one place along it), and the hull's two far corners, over the plate or
/// into it.
const ACROSS_PLATE = [2]Vec3{ .{ 0, 0, 0 }, .{ 4, 4, 1 } };
const ACROSS_OFFSETS = [_]f64{ 1.6e-5, 1.9e-5 };
const ACROSS_SHIFTS = [_]f64{ -5e-6, 0, 5e-6 };
const ACROSS_FAR = [_][2]Vec3{ .{ .{ 5, 1, 2 }, .{ 5, 3, 2 } }, .{ .{ 3, 1, 0.5 }, .{ 3, 3, 0.5 } } };

/// The boxes of the tests of a coplanar group whose planes face apart (Leo, 2026-12-02):
/// `FACING_A`, and `FACING_B` moved `FACING_GAPS` along x, the two touching along the line
/// x = 1, y = 1, their sides x = 1 and x = 1 + gap one group facing apart, their sides
/// y = 1 one plane. `FACING_RAISES` lifts the second's top: 0, the two sides the same
/// area and moved alike by either plane, a tie the operands' order broke; 1, the second's
/// side the larger, its plane moving the group least.
const FACING_A = [2]Vec3{ .{ 0, 0, 0 }, .{ 1, 1, 2 } };
const FACING_B = [2]Vec3{ .{ 1, 1, 0 }, .{ 2, 2, 2 } };
const FACING_GAPS = [_]f64{ 5e-6, 1e-5, 1.5e-5 };
const FACING_RAISES = [_]f64{ 0, 1 };
/// `FACING_B`'s gaps along x that leave the two boxes' edges along the touching line one
/// line to the largest band (1.42e-7 at their zone) and two lines to this placement's
/// rounding (find kf's review), and how near the block's line must be alike either way
/// round, mirrored and moved (the rounding of a coordinate 3e5 out, with room).
const FACING_ONE_LINE_GAPS = [_]f64{ 5e-8, 1e-7, 1.3e-7 };
const FACING_LINE_ALIKE: f64 = 1e-9;
/// The boxes of the tests of a tied common block whose ends are a corner of each
/// (find go): `FACING_A`, and `FACING_B` moved `STAGGER_GAPS` along x or y (its sides
/// there and `FACING_A`'s one group facing apart, apart or into each other) and lifted so
/// they overlap by `STAGGER_OVERLAPS` along the line they touch along: the block from the
/// second's bottom corner, on the first's edge, to the first's top corner, on the
/// second's. 4e-5 and the gap 1e-5 are the find's.
const STAGGER_GAPS = [_]f64{ -1e-5, -5e-6, 5e-6, 1e-5, 1.5e-5 };
const STAGGER_OVERLAPS = [_]f64{ 4e-5, 1e-4, 1 };
/// The overlaps of the tests of find kz, the union of find go's boxes taken as an operand:
/// the find's 4e-5, the second box's top corner then twice the intersection tolerance (at
/// zone 1e-5) to rounding from the first's edge's line, which ends 5e-6 from the second's
/// bottom corner, its vertex; and a zone either side, within that limit and clear past it.
const KZ_OVERLAPS = [_]f64{ 3e-5, 4e-5, 5e-5 };
/// The box beside find kz's union in the boolean that takes the union as an operand: far
/// from it, so that only the operands' own minimum feature size decides.
const KZ_FAR_BOX = [2]Vec3{ .{ 5, 5, 5 }, .{ 6, 6, 6 } };

/// The boxes of the tests of two faces' planes tied by how far each moves the other's face
/// (the audit of the ties, finding 4): side by side, their tops one group, the second's
/// `SIDE_TOP_LIFTS` over the first's, each keeping an area of 1, so each plane moves the
/// other's top as much.
const SIDE_A = [2]Vec3{ .{ 0, 0, 0 }, .{ 1, 1, 1 } };
const SIDE_B = [2]Vec3{ .{ 1, 0, 0 }, .{ 2, 1, 1 } };
const SIDE_TOP_LIFTS = [_]f64{ 5e-6, 1e-5, 1.5e-5 };
/// The boxes of the tests of a group's plane mirrored: overlapping, their tops one group,
/// the second's `SIDE_TOP_LIFTS` over the first's, so the inner plane (the one the group's
/// points lie farther outside of) decides; and the planes they are mirrored in.
const OVER_A = [2]Vec3{ .{ 0, 0, 0 }, .{ 2, 2, 2 } };
const OVER_B = [2]Vec3{ .{ 1, 0, 0 }, .{ 3, 2, 2 } };
const MIRROR_NORMALS = [_]Vec3{ vec.X3, vec.Y3, vec.Z3 };

/// The solids of the tests of a chain of edges on two lines within the tolerance of each
/// other (the nightly of 2026-11-16, run 43773180777): a box united with a turned hull,
/// the hull's face crossing the box's top, and a plate (zone 1e-4) whose bottom lies
/// `CHAIN_PLATE_DROPS` under that top, so the hull's face crosses the two planes along two
/// lines that far apart and the result's edge along it is a chain on both.
const CHAIN_BOX = [2]Vec3{ .{ 2, 3, 2 }, .{ 4, 4, 3 } };
const CHAIN_BOX_NUDGE: Vec3 = .{ 5e-6, 2e-5, -2e-5 };
const CHAIN_HULL = [_]Vec3{ .{ 4, 3, 2 }, .{ 4, 1, 3 }, .{ 0, 2, 2 }, .{ 0, 0, 2 }, .{ 4, 1, 1 }, .{ 1, 2, 3 }, .{ 1, 3, 0 }, .{ 4, 4, 0 } };
const CHAIN_HULL_NUDGE: Vec3 = .{ 0, 1.999999989037341e-5, -1.999999989037341e-5 };
const CHAIN_PLATE = [2]Vec3{ .{ -48, -48, 3 }, .{ 52, 102, 4 } };
const CHAIN_PLATE_NUDGE: Vec3 = .{ 2e-2, 2e-4, 0 };
const CHAIN_PLATE_DROPS = [_]f64{ 5e-5, 3e-5, 1e-5, -1e-5 };

/// The solids of the tests of edges crossing a face within the tolerance of one another
/// (the audit of the ties, finding 6): a tetrahedron whose apex lies `APEX_LIFTS` over a
/// box's top, its three edges from the apex crossing the top steeply at slightly
/// different angles, `APEX_SPREADS` across at its base, so their crossings lie within
/// the tolerance of one another; drawn turned `quarter` quarter turns about z through the
/// top's middle and mirrored through the box's middle (`apexPlace`, the hull numbered
/// anew).
const APEX = [_]Vec3{ .{ 2.1, 2.05, 1 }, .{ 2.1, 2.05, -1 }, .{ 2.1, 2.05, -1 }, .{ 2.1, 2.05, -1 } };
/// The base corners' directions from under the apex, of different lengths: the edges
/// cross the top at different angles.
const APEX_SPREAD = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ -0.5, 0.8, 0 }, .{ -0.45, -0.9, 0 } };
const APEX_LIFTS = [_]f64{ 3e-5, 2.5e-5, 5e-5 };
const APEX_SPREADS = [_]f64{ 0.3, 0.5 };
const APEX_BOX = [2]Vec3{ .{ 0, 0, 0 }, .{ 4, 4, 1 } };
/// The box's middle, and the mirrors through it the tetrahedron is drawn under: none, in x
/// and in z (top for bottom). A mirror in y is one in x after a half turn, among the
/// quarter turns already.
const APEX_MIDDLE: Vec3 = .{ 2, 2, 0.5 };
const APEX_MIRRORS = [_]?Vec3{ null, vec.X3, vec.Z3 };

/// How far the box's edge of the knife's side family lies past the side edge, each a
/// hair: past D27's band at the operands' size in place (5.7e-14 at 4) and within it 3e5
/// out (4e-9), or within the largest band (1.4e-7 at a zone of 1e-5) everywhere.
const KNIFE_SIDE_HAIRS = [_]f64{ -1e-12, 1e-12, -1e-11, -1e-10, 1e-10, -1e-8 };

/// X's heights over the box's top in the du family's hinge cases a hair from zero: past
/// D27's band at the operands' size in place and within it 3e5 out, or within the largest
/// band everywhere.
const HINGE_HAIRS = [_]f64{ 1e-12, -1e-12, 1e-11, -1e-10, 1e-8 };

/// Two boxes touching along the line x = y = 1 (`FACING_A`, and a box from (1 + gap,
/// 1 + gap + extra) whose x side is the larger and y side the smaller), so the common
/// block along the line has a face of each operand either side, its x group takes the
/// second's plane and its y group the first's (each by what it moves), and the two edges'
/// lines lie gap and gap + extra off those planes: extras a hair from a tie, past D27's
/// band at the coordinates in place and within it 3e5 out.
const TIED_HAIR_GAP: f64 = 1e-5;
const TIED_HAIR_EXTRAS = [_]f64{ 1e-10, 0, -1e-10, 1e-12, -1e-11, 1e-9 };

/// A box's front across the front top edge of a box (0..4 by 0..4 by 0..2), its upright
/// edges through the top's plane `SLIVER_SIDE_ACROSS` from the edge, outside: the union's
/// top keeps a sliver face that wide between the edge and the front, its two short edges
/// each 2·zone and a hair (in the largest band past the minimum, or past it).
const SLIVER_SIDE_BOX = [2]Vec3{ .{ 0, 0, 0 }, .{ 4, 4, 2 } };
const SLIVER_SIDE_ACROSS = [_]f64{ 2e-5 + 1e-12, 2e-5 + 1e-10, 2e-5 + 1e-8, 2e-5 + 3e-7 };

/// The second top's lifts over the first's, a hair: past D27's band at the coordinates in
/// place and within it 3e5 out, either side of `SAME_POINT`.
const SIDE_TOP_HAIRS = [_]f64{ 1e-12, 1e-10, 3e-9, 5e-9, -3e-9 };

/// The frustums of the tests of a group's planes crossing at its points' centroid: a base
/// [-1, 1]² at z = 0 and a top rhombus at z ≈ 1 from (-len/2, -len/2) to (len/2, len/2)
/// along x = y, its side corners `half` across it, tilted `tilt` per unit across about
/// that line (`tiltedFrustum`); the second the first with x and y swapped, a mirror
/// rounding nothing. Their tops are one group by their merged corners (`2·half·tilt`
/// apart), 0.021 to 0.028 rad apart, crossing along x = y.
const CROSSING_HALVES = [_]f64{ 3e-4, 4e-4 };
const CROSSING_TILTS = [_]f64{ 0.015, 0.02 };
const CROSSING_LENGTHS = [_]f64{ 2e-3, 1e-2 };
/// How near the normal of the plane between the two tops is to z: they are mirror images
/// in x = y, so their middle plane is level.
const LEVEL: f64 = 1e-9;

/// The seeds the tests of a refusal's code renumber each operand by
/// (`test_renumber.renumbered`): its entities and lists stored in another order, the same
/// solid.
const RENUMBER_SEEDS = [_]u64{ 1, 2, 3, 6 };
/// The frames those tests run in: in place and mirrored in x (`test_moves.MIRRORS`), a
/// mirror reversing every loop the operands store.
const RENUMBER_FRAMES = test_moves.MIRRORS[0..2];
/// The plates nudged against each other (the edge matrix's family "plates nudged"): a
/// plate `PLATE_SIZE` at the zone and one at `PLATE_ZONES` times it, nudged by walls in
/// intersection tolerances along x and y, its top lids over the first's: the find's walls
/// (0.5 and 1.25, 1 and 0.5) and their neighbours, the lids either side of the reach.
const PLATE_SIZE: Vec3 = .{ 100, 150, 2 };
const PLATE_ZONES = [_]f64{ 1, 10 };
const PLATE_WALLS = [_][2]f64{ .{ 0.5, 1.25 }, .{ 1, 0.5 }, .{ 1.25, 0.5 } };
const PLATE_LIDS = [_]f64{ -1.1, 0.9, 1.1 };
/// The finer box's bottom over the gapped top in intersection tolerances (the edge
/// matrix's "face along a gapped solid", its find at -1.1 tolerances, 1e-6 rad, gaps 0.9
/// zones), the turns about x and the gaps in zones.
const GAPPED_DEPTHS = [_]f64{ -1.25, -1.1, -0.9 };
const GAPPED_TURNS = [_]f64{ 0, 1e-6, 4e-5 };
const GAPPED_MISSES = [_]f64{ 0.5, 0.9 };
/// The slabs whose edge lies off their top's plane, in intersection tolerances (the edge
/// matrix's "box at an edge off its top's plane", its find at -0.9), and the box beside
/// the slab: its corner past the edge's end and over it, in intersection tolerances.
const SLAB_LIPS = [_]f64{ -0.9, -0.5 };
const SLAB_PAST_END = [_]f64{ 0, 0.5 };
const SLAB_OVER_EDGE = [_]f64{ 0.85, 1.1, 1.25 };
/// The tied run's step (the edge matrix's "run on two tied lines"): the run 4.2 tolerances
/// long, its lines the tolerance or the tolerance less a band apart, each of four ways
/// across, the tie exact or a band off it.
const TIED_STEP_LENGTH: f64 = 4.2;
const TIED_STEP_APART = [_]f64{ 1, 1 - 1e-7 };
const TIED_STEP_WAYS = [_][2]f64{ .{ 1, 1 }, .{ -1, -1 }, .{ 1, -1 }, .{ -1, 1 } };
const TIED_STEP_NUDGES = [_]f64{ 0, 1 };
/// The off-plane family's heights the mirror-image crossings are drawn at (the edge
/// matrix's "face on a plane off its corners": the corner's two edges crossing the face's
/// edge as near and as steep), its finds' and either side, and the corner's places from
/// the plane: past it, at its reach, within it, past the outline.
const MIRROR_CROSSING_HEIGHTS = [_][2]f64{ .{ 0, 0 }, .{ 0, 0.01 }, .{ 0.9, 0 }, .{ -0.9, 0 } };
const MIRROR_CROSSING_ATS = [_]usize{ 0, 1, 2, 7 };
/// Two vertices of one operand near a box's bottom front edge (`pave.Filler.vertexEdge`):
/// one off the edge's middle by these many intersection tolerances (its reach to rounding,
/// and either side of it), another in the edge's start strip, these many tolerances along
/// the edge and off it (unmerged with the corner, 1.17 tolerances from it at 0.9 and 0.75).
const STRIP_PAIR_OFF = [_]f64{ 0.9, 1, 1.1 };
const STRIP_PAIR_ENDS = [_][2]f64{ .{ 0.9, 0.75 }, .{ 0.6, 0.9 } };
/// Two vertices of one operand over a frustum's top (`pave.Filler.featureSize`): one over
/// the top near its front edge, its foot clearly within reach of the boundary, at these
/// heights in intersection tolerances, and another the tolerance in from its side edge at
/// these heights (0.75: its foot the reach from the boundary to rounding).
const OVER_TOP_NEAR = [_]f64{ 0.5, 0.9 };
const OVER_TOP_SIDE = [_]f64{ 0.5, 0.75, 0.95 };
/// One operand's two box tops a hair apart (`pipeline.Provenance.middleOf`): the second
/// box's top lifted by these, one plane to rounding at the largest band (3e-9) and below.
const OWN_TOP_HAIRS = [_]f64{ 1e-12, 1e-10, 3e-9, -3e-9 };
/// A box's top front edge whose ends carry half a zone (`incidence.edgeGap`), and a
/// tetrahedron's apex in front of the box's front, `h` intersection tolerances off it and
/// `d` under the edge: refused where the apex is inside the front by its own distance from
/// the edge and its foot lies within the tolerance and the edge's gap of the edge (1.25
/// tolerances; `planar_faces.footVerdict`), made on the edge or clear of it.
const FOOT_UNDER_GAPPED = [_]struct { d: f64, h: f64, refused: bool }{
    .{ .d = 0.9, .h = 0.5, .refused = false }, .{ .d = 0.9, .h = 0.9, .refused = true },
    .{ .d = 1.1, .h = 0.5, .refused = false }, .{ .d = 1.1, .h = 0.9, .refused = true },
    .{ .d = 1.2, .h = 0.5, .refused = true },  .{ .d = 1.2, .h = 0.9, .refused = true },
    .{ .d = 1.3, .h = 0.5, .refused = false }, .{ .d = 1.3, .h = 0.9, .refused = false },
    .{ .d = 1.4, .h = 0.5, .refused = false },
};

const Outcome = struct {
    code: ?diagnostics.Code = null,
    counts: ?@TypeOf(@as(Body, undefined).counts()) = null,
    kinds: [2]usize = .{ 0, 0 },
    points: []Vec3 = &.{},
    /// How many of `points` are vertices, the rest edges' middles and faces' planes.
    vertices: usize = 0,

    fn of(a: *const Body, b: *const Body, op: pipeline.Op, back: ?mat.Affine) !Outcome {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var made = pipeline.boolean(talloc.allocator(), a, b, op, .{}, &diag, null) catch |err| {
            // A refusal by design is an outcome; the general path failing (`NotValid`,
            // `IntersectionFailed`) is a find
            if (err == error.OutOfMemory or err == error.NotValid or err == error.IntersectionFailed) {
                if (err != error.OutOfMemory) std.debug.print("{s}: {f}\n", .{ @errorName(err), diag.first().? });
                return err;
            }
            return .{ .code = diag.first().?.code };
        };
        defer made.deinit();
        var report = try check.run(talloc.allocator(), &made, .global);
        defer report.deinit(talloc.allocator());
        if (report.first()) |f| {
            std.debug.print("the checker: {f}\n", .{f});
            return error.ResultNotValid;
        }
        var points: std.ArrayList(Vec3) = .empty;
        errdefer points.deinit(talloc.allocator());
        for (made.vertices.items, 0..) |v, i| if (!v.tombstone) try points.append(talloc.allocator(), made.point(.of(i)));
        const vertices = points.items.len;
        for (made.edges.items) |e| if (!e.flags.tombstone) try points.append(talloc.allocator(), made.geometry.curve(e.curve).eval((e.t0 + e.t1) / 2));
        for (made.faces.items, 0..) |face, i| {
            if (face.flags.tombstone or face.surface.kind != .plane) continue;
            const plane = made.geometry.planes.items[face.surface.index];
            var sum = vec.ZERO3;
            var n: f64 = 0;
            var loops = traverse.Loops.init(&made, types.FaceIndex.of(i));
            while (try loops.next()) |l| {
                var it = traverse.Coedges.init(&made, l);
                while (try it.next()) |c| {
                    sum = vec.add(sum, made.point(made.coedgeStart(c)));
                    n += 1;
                }
            }
            const centroid = vec.scale(sum, 1 / n);
            try points.append(talloc.allocator(), vec.sub(centroid, vec.scale(plane.frame.z, plane.height(centroid))));
        }
        if (back) |m| for (points.items) |*p| {
            p.* = m.point(p.*);
        };
        return .{ .counts = made.counts(), .kinds = helpers.shellKinds(&made), .points = try points.toOwnedSlice(talloc.allocator()), .vertices = vertices };
    }

    fn deinit(self: Outcome) void {
        talloc.allocator().free(self.points);
    }

    /// Whether `other` is this outcome: one refusal, or one solid's counts and shells, each
    /// point of either within `SAME_POINT` of one of the other's.
    fn alike(self: Outcome, other: Outcome) bool {
        return self.alikeInKind(other) and covers(self.points, other.points) and covers(other.points, self.points);
    }

    /// Whether `other` is this outcome but for where its points lie.
    fn alikeInKind(self: Outcome, other: Outcome) bool {
        return self.code == other.code and std.meta.eql(self.counts, other.counts) and std.meta.eql(self.kinds, other.kinds);
    }

    fn covers(these: []const Vec3, those: []const Vec3) bool {
        for (these) |p| {
            for (those) |q| {
                if (vec.distance(p, q) <= SAME_POINT) break;
            } else return false;
        }
        return true;
    }

    pub fn format(self: Outcome, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.code) |c| return w.print("refused {s}", .{@tagName(c)});
        try w.print("made {any}, shells {any}", .{ self.counts, self.kinds });
    }
};

/// The points of `a` farther than `SAME_POINT` from every point of `b`.
fn printUnmatched(label: []const u8, a: Outcome, b: Outcome) void {
    for (a.points, 0..) |p, i| {
        for (b.points) |q| {
            if (vec.distance(p, q) <= SAME_POINT) break;
        } else std.debug.print("    {s} {s} {any}\n", .{ label, if (i < a.vertices) "vertex" else "edge's middle or face's plane", p });
    }
}

/// `move`'s affine map.
fn affineOf(move: @TypeOf(MOVES[0])) mat.Affine {
    return mat.Affine.translate(move.shift).compose(&mat.Affine.rotate(vec.normalized(move.axis).?, move.angle));
}

/// `body` moved as `move` has it.
fn moved(body: *const Body, move: @TypeOf(MOVES[0])) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return transform.transform(talloc.allocator(), body, &affineOf(move), .{}, &diag);
}

/// Each operation of `a` and `b`, and of `b` and `a`, moved whole by every one of `MOVES`,
/// as it is in place: made alike, point for point, or refused with one code; the union and
/// the intersection alike in kind either way round too (made with the same counts or
/// refused alike). Every case that differs is printed before the test fails.
fn expectAlikeSwappedAndMoved(a: *const Body, b: *const Body) !void {
    return expectAlikeSwappedAndMovedBy(a, b, &MOVES);
}

/// `expectAlikeSwappedAndMoved` under `moves`, the first in place.
fn expectAlikeSwappedAndMovedBy(a: *const Body, b: *const Body, moves: []const @TypeOf(MOVES[0])) !void {
    var differing: usize = 0;
    for (OPS) |op| {
        const want = [2]Outcome{ try Outcome.of(a, b, op, null), try Outcome.of(b, a, op, null) };
        defer for (want) |w| w.deinit();
        // Either way round alike in kind; the merged vertices' points are the first
        // operand's (`pave`'s vertex–vertex, its welds), within the tolerance of the other's
        if (op != .difference and !want[0].alikeInKind(want[1])) {
            std.debug.print("{s} in place: {f} one way round, {f} the other\n", .{ @tagName(op), want[0], want[1] });
            differing += 1;
        }
        for (moves[1..], 1..) |move, k| {
            var ma = try moved(a, move);
            defer ma.deinit();
            var mb = try moved(b, move);
            defer mb.deinit();
            const back = affineOf(move).inverse().?;
            for ([2]bool{ false, true }) |swapped| {
                const got = if (swapped) try Outcome.of(&mb, &ma, op, back) else try Outcome.of(&ma, &mb, op, back);
                defer got.deinit();
                const w = want[@intFromBool(swapped)];
                if (w.alike(got)) continue;
                std.debug.print("{s}, move {d}, swapped {}: want {f}, got {f}\n", .{ @tagName(op), k, swapped, w, got });
                printUnmatched("in place only:", w, got);
                printUnmatched("moved only:", got, w);
                differing += 1;
            }
        }
    }
    try testing.expectEqual(0, differing);
}

test "ties: two merged vertices at one position along two faces' line, apart across it, pair alike swapped and moved whole" {
    talloc.begin();
    defer talloc.end();
    // The locus fuzzer's be (2026-11-19), reduced to a box: the merged vertices on the
    // hull's side and the box's bottom, sorted along the faces' line, had two at the box's
    // side at one position, 3.2e-5 apart across the line. be's fix ordered them by their
    // coordinates, which a turn changes: moved whole the two are one position to rounding
    // only, and the line's direction, its largest component made positive, can turn over
    var hull = try degeneracy.fuzzHullPlaced(&BE_HULL, vec.Z3, 0, null, vec.ZERO3, BE_HULL_NUDGE);
    defer hull.deinit();
    var wall = try helpers.box(BE_BOX[0], BE_BOX[1]);
    defer wall.deinit();
    try expectAlikeSwappedAndMoved(&hull, &wall);
}

test "ties: the family about be, the box's side and bottom edge moved by up to a zone, alike swapped and moved whole" {
    talloc.begin();
    defer talloc.end();
    var hull = try degeneracy.fuzzHullPlaced(&BE_HULL, vec.Z3, 0, null, vec.ZERO3, BE_HULL_NUDGE);
    defer hull.deinit();
    for (BE_SHIFTS) |dx| for (BE_SHIFTS) |dy| {
        errdefer std.debug.print("the box's side moved {e}, its bottom edge {e}\n", .{ dx, dy });
        var wall = try helpers.box(vec.add(BE_BOX[0], .{ 0, dy, 0 }), vec.add(BE_BOX[1], .{ dx, 0, 0 }));
        defer wall.deinit();
        try expectAlikeSwappedAndMoved(&hull, &wall);
    };
}

test "ties: two boxes side by side, their tops a hair apart and moving each other alike, take one top swapped and moved whole" {
    talloc.begin();
    defer talloc.end();
    for (SIDE_TOP_LIFTS) |lift| {
        errdefer std.debug.print("the second top {e} over the first\n", .{lift});
        var a = try helpers.box(SIDE_A[0], SIDE_A[1]);
        defer a.deinit();
        var b = try helpers.box(SIDE_B[0], vec.add(SIDE_B[1], .{ 0, 0, lift }));
        defer b.deinit();
        try expectAlikeSwappedAndMoved(&a, &b);
    }
}

test "ties: two overlapping boxes, their tops a hair apart, take the same top mirrored as in place" {
    talloc.begin();
    defer talloc.end();
    // The solids oracle's mirrored replay (2026-11-26, on the replay of a find of the
    // 2026-11-13 list): a wall's top and a hull's 1.5e-5 apart were one group, and the tie
    // rule takes the inner plane by the faces' outward normals, which took a plane's
    // frame's z turned by the face's sense; a mirror leaves the frames left-handed and
    // flips the senses, so each top's outward normal pointed down and the outer plane was
    // taken, the edge along the group the other operand's line, and the intersection was
    // made mirrored and refused in place (`sliver_face`). The outward normal is the
    // surface's (`in_face.outwardNormal`), turned by the sense. The union joins the front
    // and back top edges, each a run of both boxes' lines, on the line nearest the faces
    // (`simplify.hold`, 67d08801; the least record, which the mirror's reversed loops
    // numbered the other way, kept the union out of this test until the audit of order and
    // frame, 2026-11-27)
    for (SIDE_TOP_LIFTS) |lift| {
        errdefer std.debug.print("the second top {e} over the first\n", .{lift});
        var a = try helpers.box(OVER_A[0], OVER_A[1]);
        defer a.deinit();
        var b = try helpers.box(OVER_B[0], vec.add(OVER_B[1], .{ 0, 0, lift }));
        defer b.deinit();
        try expectEveryOpAlikeMirrored(&a, &b);
        try expectEveryOpAlikeMirrored(&b, &a);
    }
}

/// The intersection and the difference of `a` and `b` mirrored in each of
/// `MIRROR_NORMALS` as they are in place: made alike, point for point, mirrored back, or
/// refused with one code. A mirror rounds nothing. Every case that differs is printed
/// before the test fails.
fn expectAlikeMirrored(a: *const Body, b: *const Body) !void {
    var differing: usize = 0;
    for ([_]pipeline.Op{ .intersection, .difference }) |op| {
        const want = try Outcome.of(a, b, op, null);
        defer want.deinit();
        for (MIRROR_NORMALS) |normal| {
            var ma = try helpers.mirrored(a, normal);
            defer ma.deinit();
            var mb = try helpers.mirrored(b, normal);
            defer mb.deinit();
            const got = try Outcome.of(&ma, &mb, op, mat.Affine.mirror(normal));
            defer got.deinit();
            if (want.alike(got)) continue;
            std.debug.print("{s}, mirrored in {any}: want {f}, got {f}\n", .{ @tagName(op), normal, want, got });
            printUnmatched("in place only:", want, got);
            printUnmatched("mirrored only:", got, want);
            differing += 1;
        }
    }
    try testing.expectEqual(0, differing);
}

/// The box united with the hull (`CHAIN_*`).
fn chainJoined() !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const t = Tolerance.fromZone(1e-5);
    var b0 = try helpers.boxAt(t, CHAIN_BOX[0], CHAIN_BOX[1]);
    defer b0.deinit();
    var b = try helpers.moved(&b0, CHAIN_BOX_NUDGE);
    defer b.deinit();
    var h0 = try hull_mod.hull(talloc.allocator(), t, &CHAIN_HULL, &diag);
    defer h0.deinit();
    var place = mat.Affine.rotateAbout(@splat(2), vec.normalized(.{ 1, 2, 3 }).?, std.math.pi);
    place = mat.Affine.scaleBy(.{ 2, 2, 1 }).compose(&place);
    place = mat.Affine.translate(CHAIN_HULL_NUDGE).compose(&place);
    var h = try transform.transform(talloc.allocator(), &h0, &place, .{}, &diag);
    defer h.deinit();
    return helpers.sound(&b, &h, .@"union");
}

test "ties: a chain of edges on two lines within the tolerance of each other is joined alike, swapped and moved whole" {
    talloc.begin();
    defer talloc.end();
    var joined = try chainJoined();
    defer joined.deinit();
    for (CHAIN_PLATE_DROPS) |drop| {
        errdefer std.debug.print("the plate's bottom {e} under the box's top\n", .{drop});
        var p0 = try helpers.boxAt(Tolerance.fromZone(1e-4), CHAIN_PLATE[0], CHAIN_PLATE[1]);
        defer p0.deinit();
        var plate = try helpers.moved(&p0, vec.add(CHAIN_PLATE_NUDGE, .{ 0, 0, -drop }));
        defer plate.deinit();
        try expectAlikeSwappedAndMoved(&joined, &plate);
    }
}

/// The hull and the plate of cx's tests: the plate turned `turn`, the hull lifted `lift`,
/// both mirrored in the plane x = 0 when `mirrored`.
fn cxSolids(turn: f64, lift: f64, mirrored: bool) ![2]Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var drawn_hull = try degeneracy.fuzzHullPlaced(&CX_HULL, vec.Z3, 0, null, CX_HULL_MOVE, vec.add(CX_HULL_NUDGE, .{ 0, 0, lift }));
    defer drawn_hull.deinit();
    var drawn_plate = try helpers.box(vec.sub(CX_PLATE[0], .{ 0, 0, CX_PLATE_HALF }), vec.add(CX_PLATE[1], .{ 0, 0, CX_PLATE_HALF }));
    defer drawn_plate.deinit();
    const mirror = if (mirrored) mat.Affine.mirror(vec.X3) else mat.Affine.translate(vec.ZERO3);
    const place = mirror.compose(&mat.Affine.translate(CX_PLATE_MOVE).compose(&mat.Affine.rotateAbout(CX_PLATE_MIDDLE, vec.normalized(CX_PLATE_AXIS).?, turn)));
    var hull = try transform.transform(talloc.allocator(), &drawn_hull, &mirror, .{}, &diag);
    errdefer hull.deinit();
    const plate = try transform.transform(talloc.allocator(), &drawn_plate, &place, .{}, &diag);
    return .{ hull, plate };
}

test "ties: a corner and a merged vertex nearly at one position along two faces' line, apart across it, alike swapped and moved far" {
    talloc.begin();
    defer talloc.end();
    // The ReleaseSafe session's cx (2026-11-22): sorted along the hull's face and the
    // plate's line, the hull's corner and the vertex where the hull's edge crosses the
    // plate's edge lay 7e-10 apart along it and 2.7e-5 across. Tied to rounding, the two
    // were two places in place (D27's band 1e-13 there) and one moved to 3e5 (4e-9), so
    // the gaps differed and the union had a sliver in place only, 27 vertices against 26.
    // Their separation lies across the line within the angle: one place, wherever they are
    var solids = try cxSolids(CX_PLATE_TURNS[1], CX_HULL_LIFTS[0], false);
    defer for (&solids) |*body| body.deinit();
    try expectAlikeSwappedAndMovedBy(&solids[0], &solids[1], &FAR_MOVES);
}

test "ties: the family about cx, the plate turned, the hull lifted, mirrored, alike swapped and moved far" {
    talloc.begin();
    defer talloc.end();
    for (CX_PLATE_TURNS) |turn| for (CX_HULL_LIFTS) |lift| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("the plate turned {e}, the hull lifted {e}, mirrored {}\n", .{ turn, lift, mirrored });
        var solids = try cxSolids(turn, lift, mirrored);
        defer for (&solids) |*body| body.deinit();
        try expectAlikeSwappedAndMovedBy(&solids[0], &solids[1], &FAR_MOVES);
    };
}

test "ties: a box's top along a flat tetrahedron's knife edge, the footprints only touching, is made alike swapped, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    // The audit of fixed numbers (2026-11-22): a face within the tolerance of two faces
    // facing apart was refused over "a region of positive area", a clipped polygon's area
    // against 0. The box's top and the tetrahedron's two faces meet along the knife edge
    // alone: no area in place, and a sliver of the coordinates' rounding moved to 3e5,
    // refused `below_feature_size` in two of the far moves. The rule is gone since find
    // qy, the footprints only touching made in every frame
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KNIFE_DROPS) |drop| for (KNIFE_OVERS) |over| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("the box's top {e} under the bottom's plane, {e} past the knife edge, mirrored {}\n", .{ drop, over.by, mirrored });
        var drawn_tetrahedron = try hull_mod.hull(talloc.allocator(), Tolerance.fromZone(1e-5), &KNIFE_TETRAHEDRON, &diag);
        defer drawn_tetrahedron.deinit();
        var drawn_box = try helpers.box(vec.sub(KNIFE_BOX[0], .{ 0, 0, drop }), vec.add(KNIFE_BOX[1], .{ 0, over.by, -drop }));
        defer drawn_box.deinit();
        const place = if (mirrored) mat.Affine.mirror(vec.X3) else mat.Affine.translate(vec.ZERO3);
        var tetrahedron = try transform.transform(talloc.allocator(), &drawn_tetrahedron, &place, .{}, &diag);
        defer tetrahedron.deinit();
        var box = try transform.transform(talloc.allocator(), &drawn_box, &place, .{}, &diag);
        defer box.deinit();
        const joined = try Outcome.of(&tetrahedron, &box, .@"union", null);
        defer joined.deinit();
        try testing.expectEqual(@as(?diagnostics.Code, if (over.refused) .below_feature_size else null), joined.code);
        try expectAlikeSwappedAndMovedBy(&tetrahedron, &box, &FAR_MOVES);
    };
}

test "ties: a box's edge along the side edge of a flat tetrahedron's bottom, within reach of its two faces, is made alike swapped, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    // The audit of fixed numbers (2026-11-22): an edge within reach of two faces facing
    // apart, away from where they meet, was refused (`below_feature_size`), its stretch cut
    // to both faces by the exact sign of a foot's side of a triangle's side: along the
    // bottom's side edge it read 0 at both ends in place, kept, and a rounding of either
    // sign moved whole, refused in place and made in half the far moves. The edge near two
    // faces is no fault of its own (find sd): the pieces it leaves are placed at their
    // corners, made sound in every frame
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KNIFE_SIDES) |side| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("the box's edge {e} past the side edge, its top {e} under the bottom's plane, mirrored {}\n", .{ side.by, side.drop, mirrored });
        var drawn_tetrahedron = try hull_mod.hull(talloc.allocator(), Tolerance.fromZone(1e-5), &KNIFE_SIDE_TETRAHEDRON, &diag);
        defer drawn_tetrahedron.deinit();
        var drawn_box = try helpers.box(vec.sub(KNIFE_SIDE_BOX[0], .{ 0, 0, side.drop }), vec.add(KNIFE_SIDE_BOX[1], .{ side.by, 0, -side.drop }));
        defer drawn_box.deinit();
        const place = if (mirrored) mat.Affine.mirror(vec.X3) else mat.Affine.translate(vec.ZERO3);
        var tetrahedron = try transform.transform(talloc.allocator(), &drawn_tetrahedron, &place, .{}, &diag);
        defer tetrahedron.deinit();
        var box = try transform.transform(talloc.allocator(), &drawn_box, &place, .{}, &diag);
        defer box.deinit();
        const joined = try Outcome.of(&tetrahedron, &box, .@"union", null);
        defer joined.deinit();
        try testing.expectEqual(@as(?diagnostics.Code, null), joined.code);
        try expectAlikeSwappedAndMovedBy(&tetrahedron, &box, &FAR_MOVES);
    };
}

/// That tetrahedron lifted `lift` and spread `spread`, placed by `place`.
fn apexTetrahedron(lift: f64, spread: f64, place: *const mat.Affine) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var points: [APEX.len]Vec3 = undefined;
    for (APEX, APEX_SPREAD, &points, 0..) |p, d, *q, i| q.* = place.point(vec.add(vec.addScaled(p, d, spread), .{ 0, 0, if (i == 0) lift else 0 }));
    return hull_mod.hull(talloc.allocator(), Tolerance.fromZone(1e-5), &points, &diag);
}

/// `quarter` quarter turns about z through the box's top's middle, then mirrored by
/// `mirror` (`APEX_MIRRORS`) through the box's middle, or not: the box onto itself.
fn apexPlace(quarter: usize, mirror: ?Vec3) mat.Affine {
    const turn = mat.Affine.rotateAbout(.{ 2, 2, 0 }, vec.Z3, @as(f64, @floatFromInt(quarter)) * std.math.pi / 2.0);
    const n = mirror orelse return turn;
    return mat.Affine.translate(vec.scale(n, 2 * vec.dot(n, APEX_MIDDLE))).compose(&mat.Affine.mirror(n).compose(&turn));
}

test "ties: a tetrahedron's edges crossing a box's top within the tolerance of one another merge at the steepest's crossing, alike turned, mirrored and swapped" {
    talloc.begin();
    defer talloc.end();
    // The audit of the ties (finding 6): edge–face took the crossings in the operands'
    // order and the edges' numbering, and the first became the merged vertex the others
    // within the tolerance shared. The apex 3e-5 over the top, its three edges crossing
    // it 1.3e-5 apart: the intersection's apex was made at whichever came first, a hull
    // drawn turned a quarter or mirrored numbering its edges otherwise. Steepest first,
    // the least uncertain crossing, as edge–edge takes its pairs nearest first
    var box = try helpers.box(APEX_BOX[0], APEX_BOX[1]);
    defer box.deinit();
    for (APEX_LIFTS) |lift| for (APEX_SPREADS) |spread| for (OPS) |op| for ([2]bool{ false, true }) |swapped| {
        var want: ?Outcome = null;
        defer if (want) |w| w.deinit();
        for (0..4) |quarter| for (APEX_MIRRORS) |mirror| {
            errdefer std.debug.print("lifted {e}, spread {d}, {t}, swapped {}, {d} quarter turns, mirrored {any}\n", .{ lift, spread, op, swapped, quarter, mirror });
            const place = apexPlace(quarter, mirror);
            var tetrahedron = try apexTetrahedron(lift, spread, &place);
            defer tetrahedron.deinit();
            const got = if (swapped) try Outcome.of(&box, &tetrahedron, op, place.inverse().?) else try Outcome.of(&tetrahedron, &box, op, place.inverse().?);
            if (want) |w| {
                defer got.deinit();
                if (!w.alike(got)) {
                    std.debug.print("want {f}, got {f}\n", .{ w, got });
                    printUnmatched("unturned only:", w, got);
                    printUnmatched("turned only:", got, w);
                    return error.TestUnexpectedResult;
                }
            } else want = got;
        };
    };
}

test "ties: the tetrahedron whose edges cross a box's top within the tolerance of one another, alike swapped and moved far" {
    talloc.begin();
    defer talloc.end();
    var box = try helpers.box(APEX_BOX[0], APEX_BOX[1]);
    defer box.deinit();
    for (APEX_MIRRORS) |mirror| {
        errdefer std.debug.print("mirrored {any}\n", .{mirror});
        var tetrahedron = try apexTetrahedron(APEX_LIFTS[0], APEX_SPREADS[0], &apexPlace(0, mirror));
        defer tetrahedron.deinit();
        try expectAlikeSwappedAndMovedBy(&tetrahedron, &box, &FAR_MOVES);
    }
}

/// The regular tetrahedron lifted `lift` and spread `spread`, placed by `place`.
fn regularApexTetrahedron(lift: f64, spread: f64, place: *const mat.Affine) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const apex = APEX[0];
    const h = spread * @sqrt(3.0) / 2.0;
    const drawn = [_]Vec3{
        vec.add(apex, .{ 0, 0, lift }),
        vec.add(apex, .{ spread, 0, -REGULAR_APEX_DEPTH }),
        vec.add(apex, .{ -spread / 2.0, h, -REGULAR_APEX_DEPTH }),
        vec.add(apex, .{ -spread / 2.0, -h, -REGULAR_APEX_DEPTH }),
    };
    var points: [drawn.len]Vec3 = undefined;
    for (drawn, &points) |p, *q| q.* = place.point(p);
    return hull_mod.hull(talloc.allocator(), Tolerance.fromZone(1e-5), &points, &diag);
}

test "ties: a regular tetrahedron's three edges crossing a box's top as steep but for rounding, within the tolerance of one another, merge alike turned, mirrored and swapped (the audit of 2026-12-06, A4)" {
    talloc.begin();
    defer talloc.end();
    // Steepest first, crossings as steep in exact arithmetic were ordered by the last bits
    // of their rounding, then by the operands' order and the edges' numbering, and the
    // first one's point was the merged vertex: the intersection's apex 1.08e-5 apart
    // mirrored alone, and in 48 cases of the turns. As steep to rounding they merge as a
    // set, at the centre of their box
    var box = try helpers.box(APEX_BOX[0], APEX_BOX[1]);
    defer box.deinit();
    var differing: usize = 0;
    for (REGULAR_APEX_LIFTS) |lift| for (REGULAR_APEX_SPREADS) |spread| for (OPS) |op| for ([2]bool{ false, true }) |swapped| {
        var want: ?Outcome = null;
        defer if (want) |w| w.deinit();
        for (0..4) |quarter| for (APEX_MIRRORS) |mirror| {
            const place = apexPlace(quarter, mirror);
            var tetrahedron = try regularApexTetrahedron(lift, spread, &place);
            defer tetrahedron.deinit();
            const got = if (swapped) try Outcome.of(&box, &tetrahedron, op, place.inverse().?) else try Outcome.of(&tetrahedron, &box, op, place.inverse().?);
            if (want) |w| {
                defer got.deinit();
                if (!w.alike(got)) {
                    std.debug.print("lifted {e}, spread {d}, {t}, swapped {}, {d} quarter turns, mirrored {any}: want {f}, got {f}\n", .{ lift, spread, op, swapped, quarter, mirror, w, got });
                    printUnmatched("unturned only:", w, got);
                    printUnmatched("turned only:", got, w);
                    differing += 1;
                }
            } else want = got;
        };
    };
    try testing.expectEqual(0, differing);
}

test "ties: the regular tetrahedron whose edges cross a box's top as steep but for rounding, alike swapped, moved far and mirrored in x, y and z" {
    talloc.begin();
    defer talloc.end();
    var box = try helpers.box(APEX_BOX[0], APEX_BOX[1]);
    defer box.deinit();
    for (REGULAR_APEX_LIFTS) |lift| for (REGULAR_APEX_SPREADS) |spread| {
        errdefer std.debug.print("lifted {e}, spread {d}\n", .{ lift, spread });
        var tetrahedron = try regularApexTetrahedron(lift, spread, &mat.Affine.identity);
        defer tetrahedron.deinit();
        try expectAlikeSwappedAndMovedBy(&tetrahedron, &box, &FAR_MOVES);
        try expectAlikeMirrored(&tetrahedron, &box);
    };
}

test "ties: a pocket's wall over a vertex a zone under the face it is cut from is placed alike mirrored (find dp)" {
    talloc.begin();
    defer talloc.end();
    // Find dp: the union's top has a vertex a zone under its plane, and the third plate's
    // wall rises from there to 2e-4 over it. The overlap rules placed the wall's upper end
    // against the top (`in_face.placeWithin`): 3e-4 from the vertex in space, beyond the
    // reach, so by the parity of the loops, exactly at the vertex's image, where its rules
    // at a vertex read the loop's direction and the plane's axes: inside in place, and the
    // wall's edge a chord of the top, the difference refused (`pinched`); outside
    // mirrored, made. A point exactly on a straight edge's image is outside, by an exact
    // test before the parity (`ray_crossing.onSegment`). The third plate dropped by a zone
    // either side of the find too
    const t = Tolerance.fromZone(DP_ZONE);
    var first = try helpers.fuzzPlaced(t, DP_FIRST.size, DP_FIRST.lo, vec.Z3, DP_FIRST.turn, DP_FIRST.move, DP_FIRST.nudge);
    defer first.deinit();
    var second = try helpers.fuzzPlaced(t, DP_SECOND.size, DP_SECOND.lo, vec.Z3, DP_SECOND.turn, DP_SECOND.move, DP_SECOND.nudge);
    defer second.deinit();
    var joined = try helpers.sound(&first, &second, .@"union");
    defer joined.deinit();
    for (DP_DROPS) |drop| {
        errdefer std.debug.print("the third plate dropped {e}\n", .{drop});
        var third = try helpers.fuzzPlaced(t, DP_THIRD.size, DP_THIRD.lo, vec.Z3, DP_THIRD.turn, DP_THIRD.move, vec.add(DP_THIRD.nudge, .{ 0, 0, -drop }));
        defer third.deinit();
        try expectAlikeMirrored(&joined, &third);
    }
}

test "ties: a hull's base 0.0085 rad off a box's top, hinged on its edge and crossing the top along it, is refused below the feature size (find du)" {
    // Find du (the solids sessions on 9015ab26, locus_solids): the hull's base is parallel
    // to the box's top within the angular tolerance; the two share the base's corner, 5.6e-5
    // over the top, and the crossing of the base's edge from it with the top's edge, 1e-5
    // under it. The paves hinged the two along that edge, which the top kept as a slit with
    // the base and a side of the hull on it, and the result's faces about it were ordered
    // by a turn of 4e-5 rad that put the base under the top: four coedges, the union
    // NotValid. The planes cross along the hinge, refused (`pave.hingedWithin`,
    // `planar_faces.refuseCrossingParallel`)
    var box = try helpers.fuzzPlaced(Tolerance.fromZone(1e-4), DU_BOX.size, DU_BOX.lo, vec.Z3, 0, DU_BOX.move, DU_BOX.nudge);
    defer box.deinit();
    var hull = try degeneracy.fuzzHullPlaced(&DU_HULL, .{ 1, 2, 3 }, DU_HULL_TURN, null, vec.ZERO3, DU_HULL_NUDGE);
    defer hull.deinit();
    for (OPS) |op| for ([2]bool{ false, true }) |swapped| {
        errdefer std.debug.print("{t}, swapped {}\n", .{ op, swapped });
        const got = if (swapped) try Outcome.of(&hull, &box, op, null) else try Outcome.of(&box, &hull, op, null);
        defer got.deinit();
        try testing.expectEqual(@as(?diagnostics.Code, .below_feature_size), got.code);
    };
}

/// The family about du's slab (`HINGE_*`), its bottom's slopes along the hinge and along
/// the other edge from X as `case` has them.
fn hingeSlab(case: @TypeOf(HINGE_CASES[0])) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const r = HINGE_SIDE / @sqrt(2.0);
    // X, then along the hinge (+x, −y), the far corner, along the other edge (−x, −y)
    const corners = [_][2]f64{ .{ 0, 0 }, .{ r, -r }, .{ 0, -2 * r }, .{ -r, -r } };
    const slopes = [_]f64{ 0, case.along * HINGE_SIDE, (case.along + case.other) * HINGE_SIDE, case.other * HINGE_SIDE };
    var points: [2 * corners.len]Vec3 = undefined;
    for (corners, slopes, 0..) |c, rise, i| {
        const z = HINGE_CORNER[2] + case.lift + rise;
        points[i] = .{ HINGE_CORNER[0] + c[0], HINGE_CORNER[1] + c[1], z };
        points[corners.len + i] = .{ HINGE_CORNER[0] + c[0], HINGE_CORNER[1] + c[1], z + HINGE_THICKNESS };
    }
    return hull_mod.hull(talloc.allocator(), Tolerance.fromZone(1e-5), &points, &diag);
}

test "ties: the family about du, a slab's bottom hinged on a box's top within the angular tolerance and crossing it along the hinge refused, one side of it made, alike swapped, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    // The slab's corner X over the top and the hinge's crossing of the top's edge under it,
    // or the other way round: the planes cross along the hinge, refused. Both over (a
    // smaller slope along the hinge, or none), the hinge holds: the slab touches the top
    // along it, made; and past the angular tolerance, where the planes meet along their
    // own line, made
    var box = try helpers.boxAt(Tolerance.fromZone(1e-5), HINGE_BOX[0], HINGE_BOX[1]);
    defer box.deinit();
    for (HINGE_CASES) |case| {
        errdefer std.debug.print("X lifted {e}, slopes {e} along the hinge and {e} along the other edge\n", .{ case.lift, case.along, case.other });
        var slab = try hingeSlab(case);
        defer slab.deinit();
        for (OPS) |op| {
            errdefer std.debug.print("{t}\n", .{op});
            const got = try Outcome.of(&slab, &box, op, null);
            defer got.deinit();
            try testing.expectEqual(@as(?diagnostics.Code, if (case.refused) .below_feature_size else null), got.code);
        }
        try expectAlikeSwappedAndMovedBy(&slab, &box, if (case.other == HINGE_PAST_ANGLE) &MOVES else &FAR_MOVES);
        try expectAlikeMirrored(&slab, &box);
    }
}

/// The wall united with the hull of find dv (`DV_*`).
fn dvJoined() !Body {
    const t = Tolerance.fromZone(1e-5);
    var wall = try degeneracy.fuzzWallPlaced(t, DV_WALL_AT, DV_WALL[0], DV_WALL[1], DV_WALL_XSECTS, DV_MOVE, DV_WALL_NUDGE);
    defer wall.deinit();
    var hull = try degeneracy.fuzzHullPlaced(&DV_HULL, vec.Z3, 0, null, DV_MOVE, DV_HULL_NUDGE);
    defer hull.deinit();
    return helpers.sound(&wall, &hull, .@"union");
}

/// The box of find dv, shifted by `shift` from where the fuzzer drew it.
fn dvBox(shift: Vec3) !Body {
    return helpers.fuzzPlaced(Tolerance.fromZone(1e-5), vec.sub(DV_BOX[1], DV_BOX[0]), DV_BOX[0], vec.Z3, 0, DV_BOX_MOVE, vec.add(DV_BOX_NUDGE, shift));
}

test "ties: a box's corner and two merged vertices at one place along a hull's face's line with the box's bottom are joined alike mirrored (find dv)" {
    talloc.begin();
    defer talloc.end();
    // Find dv: the hull's face and the box's bottom share the box's corner and two of the
    // wall's merged vertices at one place along their line, 5.5e-5 apart across it. Ordered
    // across by the faces' normals, the corner was joined to the farther of the two in
    // place, the three a sliver triangle and the intersection refused (`sliver_face`), and
    // to the nearer mirrored, made. A place is not ordered (`planar_faces.Along.places`):
    // every pair of the three is a piece the faces may share, the sliver theirs whichever
    // way the solids lie
    var joined = try dvJoined();
    defer joined.deinit();
    var box = try dvBox(vec.ZERO3);
    defer box.deinit();
    const got = try Outcome.of(&joined, &box, .intersection, null);
    defer got.deinit();
    try testing.expectEqual(@as(?diagnostics.Code, .sliver_face), got.code);
    try expectAlikeMirrored(&joined, &box);
    try expectAlikeSwappedAndMovedBy(&joined, &box, &FAR_MOVES);
}

test "ties: the family about dv, the box's corner moved across and along the faces' line, alike swapped, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    var joined = try dvJoined();
    defer joined.deinit();
    for (DV_BOX_SHIFTS) |dx| for (DV_BOX_SHIFTS) |dy| {
        errdefer std.debug.print("the box shifted ({e}, {e})\n", .{ dx, dy });
        var box = try dvBox(.{ dx, dy, 0 });
        defer box.deinit();
        try expectAlikeMirrored(&joined, &box);
        try expectAlikeSwappedAndMovedBy(&joined, &box, &FAR_MOVES);
    };
}

test "ties: a box's bottom over a hull's top within the tolerance at their edge, turned along it a hair, is ordered about the edge as its corners lie, the bottom over the top (find ef)" {
    talloc.begin();
    defer talloc.end();
    // Find ef: the box's bottom edge is a chord of the hull's top between two merged
    // vertices, the bottom 1.9e-5 to 2.1e-5 over the top (an intersection tolerance of
    // 2e-5), turned 1e-6 along the edge and not about it. Both read outside the other by
    // their corners, and the union kept the hull's top either side of the edge, the box's
    // bottom and its side: the four faces about the edge ordered by the bottom's turn from
    // the top, 1.8e-17, which put it under the top, the box's wedge taking in the hull's
    // face: four coedges, the union NotValid. Ordered as the corners lie
    // (`pipeline.pairByWedges`), the union is two solids touching along the edge
    const t = Tolerance.fromZone(1e-5);
    var box = try helpers.fuzzPlaced(t, EF_BOX.size, EF_BOX.lo, vec.Y3, EF_BOX.turn, vec.ZERO3, EF_BOX.nudge);
    defer box.deinit();
    var hull = try degeneracy.fuzzHullPlaced(&EF_HULL, vec.Z3, 0, null, EF_HULL_MOVE, vec.ZERO3);
    defer hull.deinit();
    for ([2]bool{ false, true }) |swapped| {
        errdefer std.debug.print("swapped {}\n", .{swapped});
        const got = if (swapped) try Outcome.of(&box, &hull, .@"union", null) else try Outcome.of(&hull, &box, .@"union", null);
        defer got.deinit();
        try testing.expectEqual(@as(?diagnostics.Code, null), got.code);
        try testing.expectEqual([2]usize{ 2, 0 }, got.kinds);
    }
    try expectAlikeSwappedAndMovedBy(&hull, &box, &MOVES);
    try expectAlikeMirrored(&hull, &box);
}

/// The box of the family about ef: turned `across` about x and `EF_ALONG` about y through
/// `EF_PIVOT`, then lifted `lift` and moved by the find's nudge across.
fn efBox(across: f64, lift: f64) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var unit = try helpers.boxAt(Tolerance.fromZone(1e-5), EF_BOX.lo, vec.add(EF_BOX.lo, EF_BOX.size));
    defer unit.deinit();
    const turn: Vec3 = .{ across, EF_ALONG, 0 };
    var place = mat.Affine.rotateAbout(EF_PIVOT, vec.normalized(turn).?, vec.length(turn));
    place = mat.Affine.translate(.{ EF_BOX.nudge[0], EF_BOX.nudge[1], lift }).compose(&place);
    return transform.transform(talloc.allocator(), &unit, &place, .{}, &diag);
}

test "ties: the family about ef, the box's bottom turned along and across its edge on the hull's top and lifted, made sound alike swapped, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    // Along the edge the bottom leaves the tolerance of the top at one end of the
    // overlap; across it the bottom turns by none, a hair either way (each read against
    // its corners, over the top), or a ten-thousandth (its far corners under the top
    // where it dips, the faces crossing, read by the turn). Before the fix the turns
    // against the corners were four coedges in the union
    var hull = try degeneracy.fuzzHullPlaced(&EF_HULL, vec.Z3, 0, null, EF_HULL_MOVE, vec.ZERO3);
    defer hull.deinit();
    for (EF_ACROSS) |across| for (EF_LIFTS) |lift| {
        errdefer std.debug.print("turned {e} across the edge, lifted {e}\n", .{ across, lift });
        var box = try efBox(across, lift);
        defer box.deinit();
        for (OPS) |op| {
            errdefer std.debug.print("{t}\n", .{op});
            const got = try Outcome.of(&hull, &box, op, null);
            defer got.deinit();
            if (got.code) |code| try testing.expect(code != .edge_coedge_count);
        }
        try expectAlikeSwappedAndMovedBy(&hull, &box, &FAR_MOVES);
        try expectAlikeMirrored(&hull, &box);
    };
}

/// The hull of find eg united with its first box.
fn egJoined() !Body {
    const t = Tolerance.fromZone(1e-5);
    var hull = try degeneracy.fuzzHullPlaced(&EG_HULL, .{ 1, 2, 3 }, EG_HULL_TURN, null, EG_HULL_MOVE, EG_HULL_NUDGE);
    defer hull.deinit();
    var box = try helpers.fuzzPlaced(t, EG_BOX.size, EG_BOX.lo, vec.Z3, 0, vec.ZERO3, EG_BOX.nudge);
    defer box.deinit();
    return helpers.sound(&hull, &box, .@"union");
}

test "ties: a hull's face at the angular tolerance to a box's top, turned from it about their edge against where its corners lie, is ordered about the edge as they lie (find eg)" {
    talloc.begin();
    defer talloc.end();
    // Find eg: in the union of the hull and the first box, cut by the second, a face of
    // the hull and the box's top share an edge, parallel within the angular tolerance,
    // each face's corners all on one side of the other's plane, and their turn about the
    // edge, 3.7e-3, the other way. The classification read them by their corners, the
    // order about the edge by the turn: four coedges, NotValid. Ordered as the corners
    // lie (`pipeline.pairByWedges`), made
    var joined = try egJoined();
    defer joined.deinit();
    var cut = try helpers.fuzzPlaced(Tolerance.fromZone(1e-5), EG_CUT.size, EG_CUT.lo, vec.Z3, 0, EG_CUT.move, EG_CUT.nudge);
    defer cut.deinit();
    for (OPS) |op| {
        errdefer std.debug.print("{t}\n", .{op});
        const got = try Outcome.of(&joined, &cut, op, null);
        defer got.deinit();
        try testing.expectEqual(@as(?diagnostics.Code, null), got.code);
    }
    // Out to 2e3: the hull's faces at the angular tolerance to the boxes' cross them where
    // the coordinates' rounding over that slope moves the crossings past `SAME_POINT`
    // farther out (2e-9 at 3e5)
    try expectAlikeSwappedAndMovedBy(&joined, &cut, &MOVES);
    try expectAlikeMirrored(&joined, &cut);
}

/// Each operation of `a` and `b` mirrored in each of `MIRROR_NORMALS` as it is in place:
/// made alike, point for point, mirrored back, or refused with one code (`expectAlikeMirrored`
/// with the union too). Every case that differs is printed before the test fails.
fn expectEveryOpAlikeMirrored(a: *const Body, b: *const Body) !void {
    var differing: usize = 0;
    for (OPS) |op| {
        const want = try Outcome.of(a, b, op, null);
        defer want.deinit();
        for (MIRROR_NORMALS) |normal| {
            var ma = try helpers.mirrored(a, normal);
            defer ma.deinit();
            var mb = try helpers.mirrored(b, normal);
            defer mb.deinit();
            const got = try Outcome.of(&ma, &mb, op, mat.Affine.mirror(normal));
            defer got.deinit();
            if (want.alike(got)) continue;
            std.debug.print("{s}, mirrored in {any}: want {f}, got {f}\n", .{ @tagName(op), normal, want, got });
            differing += 1;
        }
    }
    try testing.expectEqual(0, differing);
}

/// A box whose face lies on y = 1 + `off`, turned by `PROBE_CUTTER_TURN` about the line
/// x = y = 1 (the edge matrix's `turnedCutter`).
fn probeCutter(zone: f64, off: f64) !Body {
    var b = try helpers.boxAt(Tolerance.fromZone(zone), .{ -2, -0.5 + off, -0.5 }, .{ 4, 1 + off, 2.5 });
    defer b.deinit();
    return helpers.turned(&b, .{ 1, 1, 0 }, vec.Z3, PROBE_CUTTER_TURN);
}

test "ties: a shell's probe point at a face's reach to rounding says nothing, a wedge on a plate made alike mirrored and swapped" {
    talloc.begin();
    defer talloc.end();
    // The edge matrix run mirrored (the audit of order and frame, 2026-11-27): the union of
    // a plate and a wedge turned 1e-5 on its face was made in place and refused mirrored
    // (`at_tolerance`, "a point on a face's plane or not"): the result's overlap rules count
    // the wedge's shell at the centroid of a triangle of its first face, which the mirror's
    // triangulation put 2e-5 to rounding off the plate's face
    const x = Tolerance.fromZone(PROBE_ZONE).xsect;
    var plate = try helpers.boxAt(Tolerance.fromZone(PROBE_ZONE), PROBE_PLATE[0], PROBE_PLATE[1]);
    defer plate.deinit();
    for (PROBE_RIDGE_TURNS) |turn| for (PROBE_RIDGE_LIFTS) |lift| for ([_]bool{ false, true }) |drawn_mirrored| {
        errdefer std.debug.print("the wedge turned {e}, lifted {d} tolerances, drawn mirrored {}\n", .{ turn, lift, drawn_mirrored });
        var wedge = try degeneracy.ridgePrism(&degeneracy.RIDGE_WEDGE, turn, if (drawn_mirrored) vec.X3 else null, lift * x);
        defer wedge.deinit();
        try expectEveryOpAlikeMirrored(&plate, &wedge);
        try expectAlikeSwappedAndMovedBy(&plate, &wedge, &FAR_MOVES);
    };
}

test "ties: a shell's probe point at a face's boundary to rounding says nothing, two solids touching along a line cut alike swapped and mirrored" {
    talloc.begin();
    defer talloc.end();
    // The edge matrix run swapped (the audit of order and frame, 2026-11-27): two boxes
    // touching along a line, intersected with a box turned 3π/4 about it 1.5 tolerances
    // off, were refused one way round (`at_tolerance`, "a point on a face's boundary or
    // not") and made the other: the shell counted first, and its face's centroid, follow
    // the operands' order
    for (PROBE_CUTTER_ZONES) |zone| for (PROBE_CUTTER_OFFS) |off| {
        errdefer std.debug.print("zone {e}, the cutter {d} tolerances off\n", .{ zone, off });
        var pair = try touchingPair(PROBE_ZONE);
        defer pair.deinit();
        var cutter = try probeCutter(zone, off * Tolerance.merge(Tolerance.fromZone(PROBE_ZONE), Tolerance.fromZone(zone)).xsect);
        defer cutter.deinit();
        try expectAlikeSwappedAndMovedBy(&pair, &cutter, &FAR_MOVES);
        try expectEveryOpAlikeMirrored(&pair, &cutter);
    };
}

test "ties: two paves of one edge across it at one place along it come only from an operand below its minimum feature size, refused alike swapped, moved and mirrored" {
    talloc.begin();
    defer talloc.end();
    // The audit of the later phases (2026-11-27), audit-8-9 A2 and A3 and audit-3 item 5:
    // an edge's paves sorted by their place along its merged ends' chord, a block's side
    // read from its chord, a short block collapsed by `simplify` only after it was decided.
    // Two paves of the plate's edge more than the tolerance apart, both within reach of
    // the edge, are two features of the other operand within twice the reach of each other:
    // an edge's crossings with it weld into one, a crossing of an edge from a vertex there
    // is that vertex's, and any other pair is refused before the paves by the operands'
    // minimum feature size (`pipeline.featureSize`), whose limit grows with the features'
    // gaps as their reach does; only the edge's own gap, a chained operand's, reaches
    // farther than the other operand's precondition counts (the edge matrix's gapped
    // solid, clean moved, mirrored and swapped). Here the nearest such pair, a hull's
    // edge 2.3e-5 to 2.7e-5 long from the plate's top to its side across the edge: refused
    // `below_feature_size` whatever the order, move or mirror
    for (ACROSS_OFFSETS) |offset| for (ACROSS_SHIFTS) |shift| for (ACROSS_FAR) |far| {
        errdefer std.debug.print("offset {e}, shifted {e}, far corners {any}\n", .{ offset, shift, far });
        const corners = [_]Vec3{ .{ ACROSS_PLATE[1][0] - offset, 2, ACROSS_PLATE[1][2] }, .{ ACROSS_PLATE[1][0], 2 + shift, ACROSS_PLATE[1][2] - offset }, far[0], far[1] };
        var hull = try degeneracy.fuzzHullPlaced(&corners, vec.Z3, 0, null, vec.ZERO3, vec.ZERO3);
        defer hull.deinit();
        var plate = try helpers.box(ACROSS_PLATE[0], ACROSS_PLATE[1]);
        defer plate.deinit();
        for (OPS) |op| {
            const outcome = try Outcome.of(&plate, &hull, op, null);
            defer outcome.deinit();
            try testing.expectEqual(@as(?diagnostics.Code, .below_feature_size), outcome.code);
        }
        try expectAlikeSwappedAndMoved(&plate, &hull);
        try expectEveryOpAlikeMirrored(&plate, &hull);
    };
}

test "ties: two boxes touching along a line, their sides there facing apart and tied but by the operands' order, take the middle plane and the line between the block's two lines, alike swapped, mirrored and moved far" {
    // Two boxes touching along x = 1, y = 1, the sides x = 1 and x = 1 + gap one coplanar
    // group facing apart, as near every point of the group and moving it alike: the tie
    // rule's last step took the first operand's plane, and the common block along the
    // touching line, as near both, the first operand's line. A ∪ B and B ∪ A had the same
    // counts and their sides and edge copies the gap apart. The group takes the plane
    // between the two (`Provenance.middleOf`) and the block the line between its two lines
    // (`tiedLines`; Leo, 2026-12-02). The union and the intersection of each pair, either
    // way round, mirrored in each axis plane and moved whole by `FAR_MOVES`, point for point
    // as A ∪ B in place
    talloc.begin();
    defer talloc.end();
    var differing: usize = 0;
    var cases: usize = 0;
    for (FACING_GAPS) |gap| for (FACING_RAISES) |raise| {
        var a = try helpers.box(FACING_A[0], FACING_A[1]);
        defer a.deinit();
        var b = try helpers.box(vec.add(FACING_B[0], .{ gap, 0, 0 }), vec.add(FACING_B[1], .{ gap, 0, raise }));
        defer b.deinit();
        for ([_]pipeline.Op{ .@"union", .intersection }) |op| {
            const want = try Outcome.of(&a, &b, op, null);
            defer want.deinit();
            for (0..MIRROR_NORMALS.len + FAR_MOVES.len) |k| for ([_]bool{ false, true }) |swapped| {
                if (k == MIRROR_NORMALS.len and !swapped) continue;
                const place = if (k < MIRROR_NORMALS.len) mat.Affine.mirror(MIRROR_NORMALS[k]) else affineOf(FAR_MOVES[k - MIRROR_NORMALS.len]);
                var diag = Diagnostics.init(talloc.allocator());
                defer diag.deinit();
                var ma = try transform.transform(talloc.allocator(), &a, &place, .{}, &diag);
                defer ma.deinit();
                var mb = try transform.transform(talloc.allocator(), &b, &place, .{}, &diag);
                defer mb.deinit();
                const back = place.inverse().?;
                const got = if (swapped) try Outcome.of(&mb, &ma, op, back) else try Outcome.of(&ma, &mb, op, back);
                defer got.deinit();
                cases += 1;
                if (want.alike(got)) continue;
                std.debug.print("gap {e}, raised {d}, {s}, placement {d}, swapped {}: want {f}, got {f}\n", .{ gap, raise, @tagName(op), k, swapped, want, got });
                printUnmatched("in place only:", want, got);
                printUnmatched("moved only:", got, want);
                differing += 1;
            };
        }
    };
    errdefer std.debug.print("{d} of {d} cases differ\n", .{ differing, cases });
    try testing.expectEqual(0, differing);
}

/// The ends of the line record of `body`'s edge along x = 1, y = 1 from z = 0 to z = 2 (its
/// curve at its range's ends), moved back by `back`, the lower first.
fn touchingLine(body: *const Body, back: mat.Affine) ![2]Vec3 {
    for (body.edges.items) |e| {
        if (e.flags.tombstone) continue;
        const ends = [2]Vec3{ back.point(body.point(e.start)), back.point(body.point(e.end)) };
        const on = for (ends) |p| {
            if (@abs(p[0] - 1) > 1e-6 or @abs(p[1] - 1) > 1e-6) break false;
        } else true;
        if (!on or @abs(ends[0][2] - ends[1][2]) < 1) continue;
        const line = body.geometry.curve(e.curve).line;
        const a = back.point(line.eval(e.t0));
        const b = back.point(line.eval(e.t1));
        return if (a[2] < b[2]) .{ a, b } else .{ b, a };
    }
    return error.TestUnexpectedResult;
}

test "ties: two boxes touching along a line, their edges there one line only to the largest band, take the line between the two whichever is the first operand, mirrored and moved (find kf's review)" {
    // As find go's boxes, the sides facing apart a gap of `FACING_ONE_LINE_GAPS` (the
    // group's middle plane, each edge's line as high off it): the block's two lines, one
    // line to the largest band, were no tie at `tiedLines` and the block kept the first
    // operand's line, A's in A ∪ B and B's in B ∪ A, the gap apart. Two records as near are
    // a tie (`canonical.nearestLine`): the line between them, either way round, in every
    // frame of `test_moves` and mirrored in x, y and z
    talloc.begin();
    defer talloc.end();
    for (FACING_ONE_LINE_GAPS) |gap| {
        errdefer std.debug.print("gap {e}\n", .{gap});
        var a = try helpers.box(FACING_A[0], FACING_A[1]);
        defer a.deinit();
        var b = try helpers.box(vec.add(FACING_B[0], .{ gap, 0, 0 }), vec.add(FACING_B[1], .{ gap, 0, 0 }));
        defer b.deinit();
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var first = try pipeline.boolean(talloc.allocator(), &a, &b, .@"union", .{}, &diag, null);
        defer first.deinit();
        const want = try touchingLine(&first, mat.Affine.identity);
        for (test_moves.MOVES) |move| for (test_moves.MIRRORS) |mirror| for ([_]bool{ false, true }) |swapped| {
            errdefer std.debug.print("{s}, mirrored by {any}, swapped {}\n", .{ move.name, mirror, swapped });
            const place = move.affine.compose(&mirror);
            var ma = try transform.transform(talloc.allocator(), &a, &place, .{}, &diag);
            defer ma.deinit();
            var mb = try transform.transform(talloc.allocator(), &b, &place, .{}, &diag);
            defer mb.deinit();
            var got = if (swapped) try pipeline.boolean(talloc.allocator(), &mb, &ma, .@"union", .{}, &diag, null) else try pipeline.boolean(talloc.allocator(), &ma, &mb, .@"union", .{}, &diag, null);
            defer got.deinit();
            const line = try touchingLine(&got, place.inverse().?);
            errdefer std.debug.print("want {any}, got {any}\n", .{ want, line });
            for (want, line) |p, q| try testing.expect(vec.distance(p, q) <= FACING_LINE_ALIKE);
        };
    }
}

test "ties: two boxes touching along part of a line, their sides there facing apart, the block's ends a corner of each, take the line between the block's two lines, sound or refused alike swapped, mirrored and moved far" {
    // Find go (the locus session on 6e619eb1, run 23477): two boxes touching along a line,
    // their sides there one group facing apart 1e-5 apart, staggered along it so they
    // overlap by 4e-5, the common block's ends the second's bottom corner on the first's
    // edge and the first's top corner on the second's. The two edges' lines tie, and the
    // block took the line through its ends, 0.24 rad out of the middle plane: its four
    // faces read two across it and two in it, and the union's edge had four coedges
    // (`NotValid`). The block takes the line between its two lines
    // (`Provenance.betweenLine`), in the middle plane. Each pair of `STAGGER_GAPS` along x
    // or y and `STAGGER_OVERLAPS`, every operation either way round, in place, mirrored in
    // each axis plane and moved whole by `FAR_MOVES`: sound or refused by design, and point
    // for point as in place; the union and the intersection alike in kind either way round
    talloc.begin();
    defer talloc.end();
    var differing: usize = 0;
    var cases: usize = 0;
    for (STAGGER_GAPS) |gap| for (STAGGER_OVERLAPS) |overlap| for ([_]Vec3{ vec.X3, vec.Y3 }) |across| {
        var a = try helpers.box(FACING_A[0], FACING_A[1]);
        defer a.deinit();
        const shift = vec.add(vec.scale(across, gap), .{ 0, 0, FACING_A[1][2] - overlap });
        var b = try helpers.box(vec.add(FACING_B[0], shift), vec.add(FACING_B[1], shift));
        defer b.deinit();
        for (OPS) |op| {
            const want = [2]Outcome{ try Outcome.of(&a, &b, op, null), try Outcome.of(&b, &a, op, null) };
            defer for (want) |w| w.deinit();
            if (op != .difference and !want[0].alikeInKind(want[1])) {
                std.debug.print("gap {e} along {any}, overlap {e}, {s} in place: {f} one way round, {f} the other\n", .{ gap, across, overlap, @tagName(op), want[0], want[1] });
                differing += 1;
            }
            for (0..MIRROR_NORMALS.len + FAR_MOVES.len - 1) |k| for ([_]bool{ false, true }) |swapped| {
                const place = if (k < MIRROR_NORMALS.len) mat.Affine.mirror(MIRROR_NORMALS[k]) else affineOf(FAR_MOVES[k - MIRROR_NORMALS.len + 1]);
                var diag = Diagnostics.init(talloc.allocator());
                defer diag.deinit();
                var ma = try transform.transform(talloc.allocator(), &a, &place, .{}, &diag);
                defer ma.deinit();
                var mb = try transform.transform(talloc.allocator(), &b, &place, .{}, &diag);
                defer mb.deinit();
                const back = place.inverse().?;
                const got = if (swapped) try Outcome.of(&mb, &ma, op, back) else try Outcome.of(&ma, &mb, op, back);
                defer got.deinit();
                cases += 1;
                const w = want[@intFromBool(swapped)];
                if (w.alike(got)) continue;
                std.debug.print("gap {e} along {any}, overlap {e}, {s}, placement {d}, swapped {}: want {f}, got {f}\n", .{ gap, across, overlap, @tagName(op), k, swapped, w, got });
                printUnmatched("in place only:", w, got);
                printUnmatched("moved only:", got, w);
                differing += 1;
            };
        }
    };
    errdefer std.debug.print("{d} of {d} cases differ\n", .{ differing, cases });
    try testing.expectEqual(0, differing);
}

test "ties: find go's union taken as an operand, an edge's line ending off its vertex within the tolerance, is decided by its minimum feature size alike swapped, mirrored and moved far (find kz)" {
    // Find kz (2026-12-22): the union of find go's boxes, the second 5e-6 along x and
    // overlapping the first by 4e-5, has an edge on the first box's line whose end lies
    // 5e-6 from its vertex, the second's bottom corner, both gaps 0 (within the
    // intersection tolerance, the checker's `vertex_off_curve`). The first box's top
    // corner is twice the tolerance from that line to rounding: in place the union as an
    // operand was refused `at_tolerance`, and moved by `FAR_MOVES[3]` the pair, 3.9e-14
    // inside its limit, was missed by `overlap.nearest`, whose box for a straight edge held
    // its vertices and not its curve, which it measured, so it was taken. The pair is read
    // as the paves read a point on an edge since, by the segment or the line between its
    // vertices' feet, either holding (Leo, 2026-12-22), the tree holding both. Each of
    // `STAGGER_GAPS` along x or y and `KZ_OVERLAPS`, the union made either way round in
    // place, mirrored in each axis plane and moved whole by `FAR_MOVES`, then joined with
    // `KZ_FAR_BOX` either way round: refused with one code everywhere, or made everywhere
    talloc.begin();
    defer talloc.end();
    var differing: usize = 0;
    var cases: usize = 0;
    var refused: usize = 0;
    for (STAGGER_GAPS) |gap| for (KZ_OVERLAPS) |overlap| for ([_]Vec3{ vec.X3, vec.Y3 }) |across| {
        var a = try helpers.box(FACING_A[0], FACING_A[1]);
        defer a.deinit();
        const shift = vec.add(vec.scale(across, gap), .{ 0, 0, FACING_A[1][2] - overlap });
        var b = try helpers.box(vec.add(FACING_B[0], shift), vec.add(FACING_B[1], shift));
        defer b.deinit();
        var far = try helpers.box(KZ_FAR_BOX[0], KZ_FAR_BOX[1]);
        defer far.deinit();
        var want: ?End = null;
        defer if (want) |*w| w.deinit();
        for (0..MIRROR_NORMALS.len + FAR_MOVES.len) |k| for ([_]bool{ false, true }) |swapped| {
            const place = if (k == 0) mat.Affine.identity else if (k <= MIRROR_NORMALS.len) mat.Affine.mirror(MIRROR_NORMALS[k - 1]) else affineOf(FAR_MOVES[k - MIRROR_NORMALS.len]);
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var ma = try transform.transform(talloc.allocator(), &a, &place, .{}, &diag);
            defer ma.deinit();
            var mb = try transform.transform(talloc.allocator(), &b, &place, .{}, &diag);
            defer mb.deinit();
            var mf = try transform.transform(talloc.allocator(), &far, &place, .{}, &diag);
            defer mf.deinit();
            var joined = if (swapped) try endOf(&mb, &ma, .@"union") else try endOf(&ma, &mb, .@"union");
            defer joined.deinit();
            // The union itself is made in every case of the family, in every frame and order
            const u = if (joined.made) |*m| m else {
                std.debug.print("gap {e} along {any}, overlap {e}, placement {d}, swapped {}: the union refused {f}\n", .{ gap, across, overlap, k, swapped, joined });
                return error.TestUnionRefused;
            };
            for ([_]bool{ false, true }) |second| {
                var got = if (second) try endOf(&mf, u, .@"union") else try endOf(u, &mf, .@"union");
                cases += 1;
                if (want) |w| {
                    defer got.deinit();
                    if (w.code == got.code) continue;
                    std.debug.print("gap {e} along {any}, overlap {e}, placement {d}, swapped {}, the union second {}: want {f}, got {f}\n", .{ gap, across, overlap, k, swapped, second, w, got });
                    differing += 1;
                } else {
                    if (got.code != null) refused += 1;
                    want = got;
                }
            }
        };
    };
    errdefer std.debug.print("{d} of {d} cases differ\n", .{ differing, cases });
    try testing.expectEqual(0, differing);
    // The family reaches both sides of the limit
    try testing.expect(refused > 0 and refused < STAGGER_GAPS.len * KZ_OVERLAPS.len * 2);
}

test "ties: a box's edge a hair off the side edge of a flat tetrahedron's bottom is on the side wherever it lies, made alike swapped, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    // The audit of 2026-12-06, A2: the edge 1e-12 outside the side was outside it in place
    // (made) and on it moved 1e3 out (refused by the rule on an edge within reach of two
    // faces facing apart, deleted since find sd). Made everywhere, as the edge exactly
    // along the side
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KNIFE_SIDE_HAIRS) |by| {
        errdefer std.debug.print("the box's edge {e} past the side edge\n", .{by});
        var tetrahedron = try hull_mod.hull(talloc.allocator(), Tolerance.fromZone(1e-5), &KNIFE_SIDE_TETRAHEDRON, &diag);
        defer tetrahedron.deinit();
        var box = try helpers.box(KNIFE_SIDE_BOX[0], vec.add(KNIFE_SIDE_BOX[1], .{ by, 0, 0 }));
        defer box.deinit();
        const joined = try Outcome.of(&tetrahedron, &box, .@"union", null);
        defer joined.deinit();
        try testing.expectEqual(@as(?diagnostics.Code, null), joined.code);
        try expectAlikeSwappedAndMovedBy(&tetrahedron, &box, &FAR_MOVES);
        try expectAlikeMirrored(&tetrahedron, &box);
    }
}

test "ties: du's slab with its corner X a hair over or under the box's top hinges wherever it lies, made alike swapped, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    // The audit of 2026-12-06, A3: the planes cross along the hinge where their heights'
    // difference changes sign past rounding at two vertices, a sign that refuses nothing,
    // taken past D27's band at the operands' size: X 1e-12 over the top with the hinge's
    // crossing under it crossed in place (refused) and hinged 3e5 out (made). Past the
    // largest band, X's height is no sign anywhere and the slab hinges at X, the union made
    var box = try helpers.boxAt(Tolerance.fromZone(1e-5), HINGE_BOX[0], HINGE_BOX[1]);
    defer box.deinit();
    for (HINGE_HAIRS) |lift| {
        const case: @TypeOf(HINGE_CASES[0]) = .{ .lift = lift, .along = if (lift > 0) -1.5e-3 else 1.5e-3, .other = if (lift > 0) 3.1e-3 else -3.1e-3, .refused = false };
        errdefer std.debug.print("X lifted {e}, slopes {e} along the hinge and {e} along the other edge\n", .{ case.lift, case.along, case.other });
        var slab = try hingeSlab(case);
        defer slab.deinit();
        for (OPS) |op| {
            errdefer std.debug.print("{t}\n", .{op});
            const got = try Outcome.of(&slab, &box, op, null);
            defer got.deinit();
            // Hinged, not crossing: the union made; under the top, the hair the slab dips
            // into the box a sliver of the intersection and the difference
            if (op == .@"union") try testing.expectEqual(@as(?diagnostics.Code, null), got.code);
            try testing.expect(got.code != .below_feature_size);
        }
        try expectAlikeSwappedAndMovedBy(&slab, &box, &FAR_MOVES);
        try expectAlikeMirrored(&slab, &box);
    }
}

test "ties: a tied common block whose two lines lie a hair apart in height over its faces' planes takes one line wherever the model lies, alike swapped, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    // The audit of 2026-12-06, B1: a tied block takes the nearer operand's line, or as
    // near to rounding the line between the two (`pipeline.Provenance.tiedLines`), a
    // choice that refuses nothing, taken to this placement's rounding: lines 1e-10 apart
    // in height took the first box's line in place and the line between, 7e-6 off it,
    // 3e5 out. To the largest band, alike wherever the model lies
    for (TIED_HAIR_EXTRAS) |extra| {
        errdefer std.debug.print("extra {e}\n", .{extra});
        var a = try helpers.box(FACING_A[0], FACING_A[1]);
        defer a.deinit();
        var b = try helpers.box(.{ 1 + TIED_HAIR_GAP, 1 + TIED_HAIR_GAP + extra, 0 }, .{ 1.5, 3, 2 });
        defer b.deinit();
        try expectAlikeSwappedAndMovedBy(&a, &b, &FAR_MOVES);
        try expectAlikeMirrored(&a, &b);
    }
}

test "ties: a sliver face whose two short edges are each a hair past the minimum keeps or loses both alike, swapped and mirrored, and moved far clear of the band" {
    talloc.begin();
    defer talloc.end();
    // The edge matrix's gapped-edge family after F1 of the audit of 2026-12-06: both short
    // edges within the largest band past the minimum, the first one the edges' order took
    // collapsed and left the second's loop at three edges, so the corner kept was at one
    // end in place and at the other mirrored. Whether one may go is decided against every
    // short edge of the pass (`simplify.collapsible`)
    var a = try helpers.box(SLIVER_SIDE_BOX[0], SLIVER_SIDE_BOX[1]);
    defer a.deinit();
    for (SLIVER_SIDE_ACROSS) |across| {
        errdefer std.debug.print("the front {e} outside the edge\n", .{across});
        var b = try helpers.box(.{ 1, -across, 1 }, .{ 3, 2 - across, 3 });
        defer b.deinit();
        try expectAlikeMirrored(&a, &b);
        try expectEveryOpAlikeMirrored(&a, &b);
        try expectEveryOpAlikeMirrored(&b, &a);
        // Moved whole where the front's distance from the edge is clear of D27's band there
        // (the paves refuse it `at_tolerance` within it, 3e5 out and turned)
        if (across - 2e-5 > 4e-9) try expectAlikeSwappedAndMovedBy(&a, &b, &FAR_MOVES);
    }
}

test "ties: two boxes side by side, their tops a hair apart, take one top wherever they lie, alike swapped, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    // The audit of 2026-12-06, C5: the tie rule's inner plane, and whether a group's
    // planes are one plane (else the middle between them), choices that refuse nothing,
    // were judged to this placement's rounding: tops 3e-9 apart took the inner top in
    // place and the operands' order's 3e5 out, then, the inner step moved, the middle
    // plane in place and the first operand's 3e5 out. To the largest band, alike
    for (SIDE_TOP_HAIRS) |lift| {
        errdefer std.debug.print("the second top {e} over the first\n", .{lift});
        var a = try helpers.box(SIDE_A[0], SIDE_A[1]);
        defer a.deinit();
        var b = try helpers.box(SIDE_B[0], vec.add(SIDE_B[1], .{ 0, 0, lift }));
        defer b.deinit();
        try expectAlikeSwappedAndMovedBy(&a, &b, &FAR_MOVES);
        try expectAlikeMirrored(&a, &b);
    }
}

test "ties: two boxes side by side, their tops apart within the tolerance and moving each other alike, take the inner top, not the plane between, wherever they lie and either way round" {
    talloc.begin();
    defer talloc.end();
    // The mutation sweep of 2026-12-07: with no way the planes face (`TieFace.wayOf`
    // made null), the group's two tops were told apart by the operands' order alone and
    // took the plane between them; every test passed, the tops' choices compared only
    // alike across frames. Facing one way, the inner plane decides (D28's tie rule), the
    // lower top here, which the group's points' centroid lies outside of: the union's top
    // on it in every placement, either way round
    for (SIDE_TOP_LIFTS) |magnitude| for ([_]f64{ magnitude, -magnitude }) |lift| {
        var a = try helpers.box(SIDE_A[0], SIDE_A[1]);
        defer a.deinit();
        var b = try helpers.box(SIDE_B[0], vec.add(SIDE_B[1], .{ 0, 0, lift }));
        defer b.deinit();
        const inner = SIDE_A[1][2] + @min(lift, 0);
        for (test_moves.MOVES) |move| for ([_]bool{ false, true }) |swapped| {
            errdefer std.debug.print("the second top {e} over the first, {s}, swapped {}\n", .{ lift, move.name, swapped });
            const back = move.affine.inverse().?;
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var ma = try transform.transform(talloc.allocator(), &a, &move.affine, .{}, &diag);
            defer ma.deinit();
            var mb = try transform.transform(talloc.allocator(), &b, &move.affine, .{}, &diag);
            defer mb.deinit();
            var made = try (if (swapped) pipeline.boolean(talloc.allocator(), &mb, &ma, .@"union", .{}, &diag, null) else pipeline.boolean(talloc.allocator(), &ma, &mb, .@"union", .{}, &diag, null));
            defer made.deinit();
            var tops: usize = 0;
            for (made.faces.items, 0..) |face, i| {
                if (face.flags.tombstone) continue;
                const normal = back.vector(made.geometry.planes.items[face.surface.index].frame.z);
                if (@abs(normal[2]) < 0.5) continue;
                var loops = traverse.Loops.init(&made, types.FaceIndex.of(i));
                var it = traverse.Coedges.init(&made, (try loops.next()).?);
                const first = back.point(made.point(made.coedgeStart((try it.next()).?)));
                if (first[2] < 0.5) continue;
                tops += 1;
                try testing.expectApproxEqAbs(inner, back.point(made.geometry.planes.items[face.surface.index].frame.origin)[2], SAME_POINT);
            }
            try testing.expect(tops > 0);
        };
    };
}

/// The hull of a frustum on the base [-1, 1]² at z = 0 whose top is the rhombus of
/// `CROSSING_HALVES`' tests, tilted `tilt` per unit across x = y, with x and y swapped
/// where `swapped`.
fn tiltedFrustum(half: f64, tilt: f64, len: f64, swapped: bool) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const m = len / 2;
    const corners = [_]Vec3{ .{ -m, -m, 1 }, .{ m, m, 1 }, .{ half, -half, 1 + tilt * half }, .{ -half, half, 1 - tilt * half }, .{ -1, -1, 0 }, .{ 1, 1, 0 }, .{ 1, -1, 0 }, .{ -1, 1, 0 } };
    var points: [corners.len]Vec3 = undefined;
    for (corners, &points) |c, *q| q.* = if (swapped) .{ c[1], c[0], c[2] } else c;
    return hull_mod.hull(talloc.allocator(), Tolerance.fromZone(1e-5), &points, &diag);
}

test "ties: two frustums' tops tilted either way about the line through their middle, one group crossing at its centroid, take the plane between them, alike swapped, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    // The remaining-audits probe of 2026-12-07 (the exact tie the id fix left): the two
    // tops, mirror images in x = y, are as far from the group's points' centroid, on the
    // line where they cross, as each other. The middle plane was read between the two
    // farthest apart there, and at that exact tie the first was both: one plane, no
    // middle, the first operand's top taken A ∪ B and the second's B ∪ A. Moved whole the
    // tie rounds apart and the middle was taken. Every placement and either way round,
    // the union's and the intersection's top lie on the level plane between the two
    var differing: usize = 0;
    var cases: usize = 0;
    for (CROSSING_HALVES) |half| for (CROSSING_TILTS) |tilt| for (CROSSING_LENGTHS) |len| {
        var a = try tiltedFrustum(half, tilt, len, false);
        defer a.deinit();
        var b = try tiltedFrustum(half, tilt, len, true);
        defer b.deinit();
        for ([_]pipeline.Op{ .@"union", .intersection }) |op| {
            for (0..1 + MIRROR_NORMALS.len + FAR_MOVES.len) |k| for ([_]bool{ false, true }) |swapped| {
                const place = if (k == 0) mat.Affine.identity else if (k <= MIRROR_NORMALS.len) mat.Affine.mirror(MIRROR_NORMALS[k - 1]) else affineOf(FAR_MOVES[k - 1 - MIRROR_NORMALS.len]);
                const back = place.inverse().?;
                var diag = Diagnostics.init(talloc.allocator());
                defer diag.deinit();
                var ma = try transform.transform(talloc.allocator(), &a, &place, .{}, &diag);
                defer ma.deinit();
                var mb = try transform.transform(talloc.allocator(), &b, &place, .{}, &diag);
                defer mb.deinit();
                var made = try (if (swapped) pipeline.boolean(talloc.allocator(), &mb, &ma, op, .{}, &diag, null) else pipeline.boolean(talloc.allocator(), &ma, &mb, op, .{}, &diag, null));
                defer made.deinit();
                cases += 1;
                // The top: the face whose corners lie at z ≈ 1, moved back
                for (made.faces.items, 0..) |face, i| {
                    if (face.flags.tombstone) continue;
                    var loops = traverse.Loops.init(&made, types.FaceIndex.of(i));
                    const l = (try loops.next()).?;
                    var it = traverse.Coedges.init(&made, l);
                    const top = while (try it.next()) |c| {
                        if (back.point(made.point(made.coedgeStart(c)))[2] < 0.5) break false;
                    } else true;
                    if (!top) continue;
                    const normal = vec.normalized(back.vector(made.geometry.planes.items[face.surface.index].frame.z)).?;
                    if (@abs(normal[0]) <= LEVEL and @abs(normal[1]) <= LEVEL) continue;
                    std.debug.print("half {e}, tilt {d}, len {e}, {s}, placement {d}, swapped {}: the top's normal {any}\n", .{ half, tilt, len, @tagName(op), k, swapped, normal });
                    differing += 1;
                }
            };
        }
    };
    errdefer std.debug.print("{d} of {d} cases differ\n", .{ differing, cases });
    try testing.expectEqual(0, differing);
}

/// The union, intersection and difference of `a` and `b`, either way round, in each of
/// `RENUMBER_FRAMES`, and of their copies renumbered by each of `RENUMBER_SEEDS`: refused
/// with one code in every order, or made in every order, the results alike up to
/// renumbering (`oracle.expectRenumberedAlike`: counts, shells, every vertex within 1e-9
/// of one of the other's, area and volume to rounding). The operations stop at the first
/// refused, as the edge matrix's do. The count of refusals seen, for the family's own
/// check that it reaches them.
fn expectCodeWhateverOrder(a: *const Body, b: *const Body) !usize {
    var refused: usize = 0;
    for (RENUMBER_FRAMES, 0..) |frame, f| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var fa = try transform.transform(talloc.allocator(), a, &frame, .{}, &diag);
        defer fa.deinit();
        var fb = try transform.transform(talloc.allocator(), b, &frame, .{}, &diag);
        defer fb.deinit();
        for ([2]bool{ false, true }) |swapped| {
            const x = if (swapped) &fb else &fa;
            const y = if (swapped) &fa else &fb;
            for (OPS) |op| {
                var stored = try endOf(x, y, op);
                defer stored.deinit();
                for (RENUMBER_SEEDS) |seed| {
                    var rx = try test_renumber.renumberedChecked(x, seed, .geometric);
                    defer rx.deinit();
                    var ry = try test_renumber.renumberedChecked(y, seed +% 1, .geometric);
                    defer ry.deinit();
                    var got = try endOf(&rx, &ry, op);
                    defer got.deinit();
                    errdefer std.debug.print("the {t}{s}{s}: as stored {f}, renumbered by seed {d} {f}\n", .{ op, if (swapped) ", swapped" else "", if (f == 0) "" else ", mirrored", stored, seed, got });
                    if (stored.code != got.code) return error.TestCodeByOrder;
                    if (stored.made) |*made| try oracle.expectRenumberedAlike(made, &got.made.?, &diag);
                }
                if (stored.code != null) {
                    refused += 1;
                    break;
                }
            }
        }
    }
    return refused;
}

/// How an operation ended: made (the result), or refused with a code.
const End = struct {
    made: ?Body = null,
    code: ?diagnostics.Code = null,

    fn deinit(self: *End) void {
        if (self.made) |*m| m.deinit();
    }

    pub fn format(self: End, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.code) |c| return w.print("refused {t}", .{c});
        try w.writeAll("made");
    }
};

/// `op` of `a` and `b`, made or refused.
fn endOf(a: *const Body, b: *const Body, op: pipeline.Op) !End {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const made = pipeline.boolean(talloc.allocator(), a, b, op, .{}, &diag, null) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return .{ .code = diag.first().?.code },
    };
    return .{ .made = made };
}

test "ties: plates nudged against each other, a corner's upright edge crossing the other's bottom and top edges as near and as steep, refused with one code whatever order the operands are stored in" {
    // The bottom crossing's vertex lies the reach from the back edge to rounding
    // (`at_tolerance`), the top one in the upright edge's end strip (`edge_too_short`) or
    // merged with a vertex beyond its reach (`below_feature_size`): taken in their order,
    // the first named the refusal (`pave.Filler.crossTied`, the edge matrix's
    // renumbered-operand move, 2026-12-13)
    talloc.begin();
    defer talloc.end();
    var refused: usize = 0;
    for (PLATE_ZONES) |ratio| for (PLATE_WALLS) |walls| for (PLATE_LIDS) |lid| {
        errdefer std.debug.print("zone ×{d}, walls {d} and {d} tolerances, lid {d}\n", .{ ratio, walls[0], walls[1], lid });
        const x = Tolerance.fromZone(1e-5 * ratio).xsect;
        var a = try helpers.boxAt(Tolerance.fromZone(1e-5), .{ 0, 0, 0 }, PLATE_SIZE);
        defer a.deinit();
        var b = try helpers.boxAt(Tolerance.fromZone(1e-5 * ratio), .{ walls[0] * x, -walls[1] * x, -1 }, vec.add(PLATE_SIZE, .{ 1, -walls[1] * x, lid * x }));
        defer b.deinit();
        refused += try expectCodeWhateverOrder(&a, &b);
    };
    try testing.expect(refused > 0);
}

test "ties: a box's bottom along a top whose front corners carry gaps, refused with one code whatever order the operands are stored in" {
    // Face–face's pairs: one at the top's plane to rounding (`at_tolerance`), another
    // with the box's edge on the top by its ends' reach and off it by its line
    // (`below_feature_size`); the first pair asked named the refusal
    // (`pave.Filler.faceFace`, the edge matrix's renumbered-operand move, 2026-12-13)
    talloc.begin();
    defer talloc.end();
    var refused: usize = 0;
    for (GAPPED_MISSES) |miss| for (GAPPED_DEPTHS) |d| for (GAPPED_TURNS) |turn| {
        errdefer std.debug.print("gaps {d} of the zone, {d} tolerances, {e} rad\n", .{ miss, d, turn });
        const h = 1 + d * Tolerance.fromZone(1e-5).xsect;
        var a = try matrix.gapped(1e-5, miss);
        defer a.deinit();
        var b = try matrix.tiltedBox(1e-5, .{ 0.5, -0.5, h }, .{ 1.5, 1, h + 1 }, .{ 1, 0, h }, vec.X3, turn);
        defer b.deinit();
        refused += try expectCodeWhateverOrder(&a, &b);
    };
    try testing.expect(refused > 0);
}

test "ties: a box beside a slab whose edge lies off its top's plane, its corner past the edge's end and over it, refused with one code whatever order the operands are stored in" {
    // The rules on the union: one pair of its faces with a vertex inside a face within
    // reach of the face's boundary (`below_feature_size`), another with two curves of a
    // face the zone apart to rounding (`at_tolerance`); the first pair asked named the
    // refusal (`overlap.facePairs`, the edge matrix's renumbered-operand move, 2026-12-13)
    talloc.begin();
    defer talloc.end();
    const x = Tolerance.fromZone(1e-4).xsect;
    var refused: usize = 0;
    for (SLAB_LIPS) |lip| for ([2]bool{ false, true }) |mirrored| for (SLAB_PAST_END) |o| for (SLAB_OVER_EDGE) |over| {
        errdefer std.debug.print("edge {d} tolerances over{s}, the corner {d} past the end and {d} over it\n", .{ lip, if (mirrored) ", mirrored" else "", o, over });
        var a = try degeneracy.lippedSlabTurned(lip * x, 0, mirrored);
        defer a.deinit();
        var b = try degeneracy.lipOperand(.{ .by_end = .{ .{ -1, -1, degeneracy.LIP_Z + over * x }, .{ o * x, o * x, 3 } } }, lip * x, mirrored);
        defer b.deinit();
        refused += try expectCodeWhateverOrder(&a, &b);
    };
    try testing.expect(refused > 0);
}

test "ties: a box in a step's corner, the run of the step's edge and the box's a few tolerances long on lines the tolerance apart, refused with one code whatever order the operands are stored in" {
    // Edge–edge's pairs as near and as steep: one crossing in an edge's end strip
    // (`edge_too_short`), the other merged with a vertex beyond its reach
    // (`below_feature_size`); taken in their order, the first named the refusal
    // (`pave.Filler.crossTied`, the edge matrix's renumbered-operand move, 2026-12-13)
    talloc.begin();
    defer talloc.end();
    const x = Tolerance.fromZone(1e-5).xsect;
    const l = TIED_STEP_LENGTH * x;
    var refused: usize = 0;
    for (TIED_STEP_APART) |apart| for (TIED_STEP_WAYS) |way| for (TIED_STEP_NUDGES) |nudge| {
        errdefer std.debug.print("the lines {d} tolerances apart, way {any}, nudged {d} bands\n", .{ apart, way, nudge });
        const d = apart * x / std.math.sqrt2;
        const offset: [2]f64 = .{ way[0] * d, way[1] * d + nudge * matrix.TIED_RUN_BAND };
        var a = try matrix.tiedRunOperand(.step, true, l, offset);
        defer a.deinit();
        var b = try matrix.tiedRunOperand(.step, false, l, offset);
        defer b.deinit();
        refused += try expectCodeWhateverOrder(&a, &b);
    };
    try testing.expect(refused > 0);
}

test "ties: a tetrahedron's corner on a chain's face off its corners' plane, its two edges crossing the face's edge as mirror images, decided as a set whatever order the operands are stored in" {
    // Edge–edge's pairs as near and as steep to rounding: taken in their order, the first
    // pair's crossing was the merged vertex and the union's vertex lay 2.4e-5 apart across
    // the tied plane as stored and renumbered; at their ball, 3e-5 from an edge they pass
    // within 2e-5 of, refused `below_feature_size` in every order (`pave.Filler.crossTied`,
    // the edge matrix's renumbered-operand move, 2026-12-13; Leo, 2026-12-14)
    talloc.begin();
    defer talloc.end();
    var refused: usize = 0;
    for (0..matrix.OFF_PLANE_STEPS.len) |step| for (MIRROR_CROSSING_HEIGHTS) |height| for (MIRROR_CROSSING_ATS) |at| {
        errdefer std.debug.print("step {d}, height {any}, at {d}\n", .{ step, height, at });
        var operands = try matrix.offPlaneCorner(step, height, at) orelse continue;
        defer for (&operands) |*o| o.deinit();
        refused += try expectCodeWhateverOrder(&operands[0], &operands[1]);
    };
    try testing.expect(refused > 0);
}

/// A tetrahedron whose apex points along -y (`helpers.tetrahedron`), at `apex`.
fn tetraFront(apex: Vec3) !Body {
    return helpers.tetrahedron(apex, vec.add(apex, .{ -0.3, -1, -0.3 }), vec.add(apex, .{ 0.4, -1, -0.2 }), vec.add(apex, .{ 0, -1.2, 0.4 }));
}

/// A tetrahedron whose apex points down (`helpers.tetrahedron`), at `apex`.
fn tetraDown(apex: Vec3) !Body {
    return helpers.tetrahedron(apex, vec.add(apex, .{ -0.3, -0.3, 1 }), vec.add(apex, .{ 0.4, -0.2, 1 }), vec.add(apex, .{ 0, 0.4, 1.2 }));
}

test "ties: two tetrahedra's apexes near a box's edge, one at the edge's reach and one in its end strip, refused with one code whatever order the operands are stored in" {
    // Vertex–edge's merged vertices, each against its near edges: one the edge's reach
    // from its middle to rounding (`at_tolerance`), the other in the edge's start strip
    // (`edge_too_short`); taken in the merged vertices' order (the second operand's
    // storage order), the first named the refusal (`pave.Filler.vertexEdge`, the audit of
    // 2026-12-14, P1)
    talloc.begin();
    defer talloc.end();
    const x = Tolerance.fromZone(1e-5).xsect;
    var refused: usize = 0;
    for (STRIP_PAIR_OFF) |off| for (STRIP_PAIR_ENDS) |ends| {
        errdefer std.debug.print("the middle's apex {d} tolerances off, the strip's {d} along and {d} off\n", .{ off, ends[0], ends[1] });
        var a = try helpers.boxAt(Tolerance.fromZone(1e-5), .{ 0, 0, 0 }, .{ 4, 4, 4 });
        defer a.deinit();
        const d = off * x / std.math.sqrt2;
        var t1 = try tetraFront(.{ 2, -d, -d });
        defer t1.deinit();
        const e = ends[1] * x / std.math.sqrt2;
        var t2 = try tetraFront(.{ ends[0] * x, -e, -e });
        defer t2.deinit();
        var b = try helpers.sound(&t1, &t2, .@"union");
        defer b.deinit();
        refused += try expectCodeWhateverOrder(&a, &b);
    };
    try testing.expect(refused > 0);
}

test "ties: two tetrahedra's apexes over a frustum's top near its boundary, one clearly and one at the reach to rounding, refused with one code whatever order the operands are stored in" {
    // The minimum feature size at merged vertices: one inside the top but within reach of
    // its boundary by its foot (`below_feature_size`), the other at that reach to rounding
    // (`at_tolerance`); taken in the merged vertices' order, the first named the refusal
    // (`pave.Filler.featureSize`, the audit of 2026-12-14, P2)
    talloc.begin();
    defer talloc.end();
    const x = Tolerance.fromZone(1e-5).xsect;
    // Wider at the bottom: its sides lean out, so a point over the top near an edge is
    // clearly off the side's plane while its foot is near the top's boundary
    const pts = [_]Vec3{ .{ 0, 0, 4 }, .{ 4, 0, 4 }, .{ 4, 4, 4 }, .{ 0, 4, 4 }, .{ -0.5, -0.5, 0 }, .{ 4.5, -0.5, 0 }, .{ 4.5, 4.5, 0 }, .{ -0.5, 4.5, 0 } };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var a = try hull_mod.hull(talloc.allocator(), Tolerance.fromZone(1e-5), &pts, &diag);
    defer a.deinit();
    var refused: usize = 0;
    for (OVER_TOP_NEAR) |near| for (OVER_TOP_SIDE) |side| {
        errdefer std.debug.print("the front apex {d} tolerances over, the side's {d}\n", .{ near, side });
        var t1 = try tetraDown(.{ 2, 0.5 * x, 4 + near * x });
        defer t1.deinit();
        var t2 = try tetraDown(.{ 4 - x, 2, 4 + side * x });
        defer t2.deinit();
        var b = try helpers.sound(&t1, &t2, .@"union");
        defer b.deinit();
        refused += try expectCodeWhateverOrder(&a, &b);
    };
    try testing.expect(refused > 0);
}

test "ties: one operand's two box tops a hair apart under a third box's top over both take one plane whatever order the operand stores them in, alike swapped, mirrored and moved far" {
    // Of a coplanar group's planes one plane to rounding, the first's was taken: the first
    // operand's, then the lower face index, so an earlier union's two tops, 1e-12 to 3e-9
    // apart, gave the group the top its numbering put first, and the union's volume was
    // 2.125 as stored and 2.12500000675 with the operand renumbered (the audit of
    // 2026-12-14, S4). The first operand's faces on two planes take the middle of them
    talloc.begin();
    defer talloc.end();
    var refused: usize = 0;
    for (OWN_TOP_HAIRS) |lift| for ([_]bool{ false, true }) |first_lifted| {
        errdefer std.debug.print("the {s} box's top lifted {e}\n", .{ if (first_lifted) "first" else "second", lift });
        var a1 = try helpers.box(.{ 0, 0, 0 }, .{ 1, 1, 1 + if (first_lifted) lift else 0 });
        defer a1.deinit();
        var a2 = try helpers.box(.{ 1.5, 0, 0 }, .{ 2.5, 1, 1 + if (first_lifted) 0 else lift });
        defer a2.deinit();
        var a = try helpers.sound(&a1, &a2, .@"union");
        defer a.deinit();
        var b = try helpers.box(.{ 0.5, 0.25, 0.5 }, .{ 2, 0.75, 1 });
        defer b.deinit();
        refused += try expectCodeWhateverOrder(&a, &b);
        try expectAlikeSwappedAndMovedBy(&a, &b, &FAR_MOVES);
    };
    try testing.expectEqual(0, refused);
}

test "ties: a vertex inside a box's front, its foot under the front's top edge whose ends carry gaps, refused within the edge's reach as the paves read the edge, alike in every order" {
    // The feature size at a merged vertex inside a face read its foot against the face's
    // boundary by the edges' curves alone (`planar_faces.footDistance`), with no edge gap:
    // a foot 1.1 or 1.2 tolerances under an edge whose ends carry half a zone, on the edge
    // as the paves and the face's boundary read it (`in_face.boundaryVerdict`, the
    // segment with the edge's gap), was clear of it, and the union made (the audit of
    // 2026-12-14, O3-a's question for the foot)
    talloc.begin();
    defer talloc.end();
    const t = Tolerance.fromZone(1e-5);
    const x = t.xsect;
    for (FOOT_UNDER_GAPPED) |case| {
        errdefer std.debug.print("the apex {d} tolerances off the front, {d} under the edge\n", .{ case.h, case.d });
        var a = try helpers.boxAt(t, vec.ZERO3, .{ 4, 4, 2 });
        defer a.deinit();
        for (a.vertices.items) |*v| {
            const p = a.geometry.points.items[@backingInt(v.point)];
            if (p[1] != 0 or p[2] != 2) continue;
            v.gap = 0.5 * t.zone;
        }
        var b = try tetraFront(.{ 2, -case.h * x, 2 - case.d * x });
        defer b.deinit();
        var joined = try endOf(&a, &b, .@"union");
        defer joined.deinit();
        try testing.expectEqual(@as(?diagnostics.Code, if (case.refused) .below_feature_size else null), joined.code);
        _ = try expectCodeWhateverOrder(&a, &b);
    }
}

test "ties: needles' booleans are the same at every scale, crossings as steep told by their edges' lengths (find pu)" {
    // Crossings are taken steepest first, those as steep to rounding as a set: their sines
    // were tied within the band of a length, 1.4e-7 apart at a zone of 1e-5 and 1.4e-2 at a
    // zone of 1, so the needle's cut refused `below_feature_size` was made 1024 times as
    // large (`canonical.sinesTie`)
    talloc.begin();
    defer talloc.end();
    for (NEEDLES_THROUGH, 0..) |case, i| for (OPS) |op| {
        var own = try scaledNeedle(case.zone, case.needle, case.slab, op, 1);
        defer own.deinit();
        for (EXACT_SCALES) |k| {
            errdefer std.debug.print("needle {d}, {s}, {d} times as large\n", .{ i, @tagName(op), k });
            var other = try scaledNeedle(case.zone, case.needle, case.slab, op, k);
            defer other.deinit();
            try testing.expectEqual(own.code, other.code);
            const made = own.made orelse continue;
            const points = other.made.?.geometry.points.items;
            try testing.expectEqual(made.geometry.points.items.len, points.len);
            for (made.geometry.points.items, points) |p, q| try testing.expectEqual(vec.scale(p, k), q);
        }
    };
}

/// `needle` and `slab`, their points and the tolerance `k` times as large, put through `op`.
fn scaledNeedle(zone: f64, needle: []const Vec3, slab: []const Vec3, op: pipeline.Op, k: f64) !End {
    var hulls: [2]Body = undefined;
    var made: usize = 0;
    defer for (hulls[0..made]) |*h| h.deinit();
    for ([2][]const Vec3{ needle, slab }) |points| {
        const scaled = try talloc.allocator().dupe(Vec3, points);
        defer talloc.allocator().free(scaled);
        for (scaled) |*p| p.* = vec.scale(p.*, k);
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        hulls[made] = try hull_mod.hull(talloc.allocator(), Tolerance.fromZone(zone).scaled(k), scaled, &diag);
        made += 1;
    }
    return endOf(&hulls[0], &hulls[1], op);
}
