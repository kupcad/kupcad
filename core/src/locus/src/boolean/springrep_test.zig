//! springrep's planar near-tolerance cases as corpus tests (the kernels research of
//! 2026-12-13, item 5): its boolean tests of boxes a hair from each other, ported as data.
//! Each case is springrep's configuration, rescaled to Locus's zone; the expected outcome is
//! Locus's own: made within a bound worked out here (springrep's closed form, or its gap ×
//! area bound where Locus takes faces within the intersection tolerance for one plane), or
//! refused for the code its rules give (D27 `at_tolerance`, `below_feature_size`,
//! `pinched`: Leo decided not to build touching results). Every case runs in place and
//! under `test_moves`' moves (turned, mirrored in x, y and z, far out), every operation
//! either way round, each made result sound (`oracle.expectSolid`, or
//! `oracle.expectMovedSolid` moved) and within its bound, each outcome its base move's
//! (`expectMovedAlike`'s rule: the counts alike, or a turn refused at the band).
//!
//! Ported from springrep (MIT OR Apache-2.0), Copyright (c) 2026 Springcraft, Inc.:
//! `tests/booleans.rs` (`equal_boxes_a_millionth_apart_unite_as_one`,
//! `flush_faces_crossing_at_a_hair_meet_along_their_line`,
//! `a_plane_a_millionth_off_a_cube_top_cuts_a_wedge`,
//! `faces_just_past_the_tolerance_from_coplanar_unite`), `src/boolean/tests.rs`
//! (`a_key_in_a_pocket_of_its_own_size_a_hair_off_meets_the_wall_in_slivers`,
//! `a_key_moved_by_exactly_the_tolerance_in_its_pocket_only_touches_it`,
//! `faces_overlapping_by_less_than_twice_the_tolerance_leave_the_sliver_between`,
//! `a_union_leaves_no_vertex_where_only_one_line_runs_through`,
//! `a_union_keeps_a_vertex_where_a_third_edge_meets_it`) and `tests/touching.rs`
//! (`blocks_touching_along_an_edge_unite_round_it`, `blocks_touching_at_a_corner_unite_there`,
//! `filling_the_corner_between_touching_blocks_makes_one_manifold_piece`,
//! `cutting_the_contact_away_parts_the_pieces`,
//! `cutting_across_the_contact_keeps_it_where_it_is_left`). Their coordinates are restated
//! as Zig; the curved cases (`a_copy_moved_obliquely_by_a_hair_combines_with_its_original`,
//! the bore and ball contacts) wait for M5.
//!
//! The rescale: springrep has one tolerance, `LINEAR` = 1e-7, both the distance at which
//! points are one and at which things meet; Locus's zone (1e-5 here) is the first. Every
//! hair (a distance, or a turn times the lengths it swings) is multiplied by `SCALE`, the
//! zone over `LINEAR`, so it is the same multiple of the zone it was of `LINEAR`; the models'
//! sizes are kept. Locus meets at `xsect`, twice the zone, so where springrep's hair was
//! under its tolerance, Locus's is under half its intersection tolerance.
//!
//! Locus policy, not bugs: where Locus refuses what springrep builds, the refusal is the
//! rule under test, pinned on purpose. Do not change the kernel, or these tests, toward
//! springrep's result; a change to the rule is Leo's decision first. The first two are
//! marked "Locus policy" where they are pinned:
//! - Feature-size floor: equal boxes a hair apart are refused `below_feature_size`
//!   (springrep unites them within gap × area).
//! - D27 band far from the origin: the key 2.5 zones off its wall is refused
//!   `at_tolerance` far out, though made in place (see `far_at_band`).
//! - Touching results: `pinched` refusals stand (Leo 2026-12-13: keep refusing pinched).

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Affine = @import("../math/mat.zig").Affine;
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const transform = @import("../construct/transform.zig");
const hull_mod = @import("../construct/hull.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const test_helpers = @import("../test_helpers.zig");
const test_moves = @import("../test_moves.zig");
const pipeline = @import("pipeline.zig");
const helpers = @import("pipeline_test.zig");
const oracle = @import("oracle_test.zig");
const step_corpus = @import("step_corpus.zig");
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Code = diagnostics.Code;
const Op = pipeline.Op;

/// The cases' zone, `fromSize`'s for models of 1 to 100 mm.
const ZONE = 1e-5;
const tol = Tolerance.fromZone(ZONE);
/// springrep's one tolerance (`src/tol.rs` `LINEAR`), and the factor that takes its hairs to
/// the same multiple of Locus's zone.
const SPRINGREP_LINEAR = 1e-7;
const SCALE = ZONE / SPRINGREP_LINEAR;
/// A closed-form measure's rounding in place: sums of products of the boxes' coordinates.
const CLOSE = 1e-9;
/// How far a case's models reach from the origin before a move, at most (the wedge's
/// cutter, 20 · √3 with its turn).
const REACH = 40;

/// Equal boxes turned `EQUAL_TURN` about `EQUAL_AXIS` through `EQUAL_CENTRE` and moved by
/// `EQUAL_SHIFT` (springrep's 1e-6 rad and (1e-6, -7e-7, 5e-7), rescaled).
const EQUAL_SIZE: Vec3 = .{ 2, 3, 5 };
const EQUAL_CENTRE: Vec3 = .{ 1, 1.5, 2.5 };
const EQUAL_AXIS: Vec3 = .{ 0.6, 0.48, 0.64 };
const EQUAL_TURN: f64 = 1e-6 * SCALE;
const EQUAL_SHIFT: Vec3 = .{ 1e-6 * SCALE, -7e-7 * SCALE, 5e-7 * SCALE };

/// The cube and the box flush with its face x = 4, turned about `FLUSH_AXIS` through
/// `FLUSH_PIVOT` (a line in that face) and moved along x: springrep's (turn, shift) pairs,
/// rescaled.
const FLUSH_CUBE = [2]Vec3{ .{ 0, 0, 0 }, .{ 4, 4, 4 } };
const FLUSH_BOX = [2]Vec3{ .{ 2, 1, 1 }, .{ 4, 3, 3 } };
const FLUSH_PIVOT: Vec3 = .{ 4, 2.2, 1.9 };
const FLUSH_AXIS: Vec3 = .{ 0, 0.6, 0.8 };
const FLUSH_CASES = [_]struct { turn: f64, shift: f64 }{
    .{ .turn = 1.56e-5 * SCALE, .shift = 0 },
    .{ .turn = 1.56e-5 * SCALE, .shift = -1e-5 * SCALE },
    .{ .turn = 2.4e-5 * SCALE, .shift = 0 },
};

/// The cube under the plane z = `WEDGE_SLOPE`·y and the block over it (springrep's 1e-6,
/// rescaled): the block 40 × 40 × 20 from the plane up, the common part a wedge under the
/// top's half y < 0.
const WEDGE_CUBE = [2]Vec3{ .{ -5, -5, -10 }, .{ 5, 5, 0 } };
const WEDGE_BLOCK = [2]Vec3{ .{ -20, -20, 0 }, .{ 20, 20, 20 } };
const WEDGE_SLOPE: f64 = 1e-6 * SCALE;

/// The key and its pocket: a 4 × 4 square turned `KEY_TURN` about z, the pocket cut from
/// `KEY_BLOCK` from `POCKET_FROM` to `POCKET_TO`, the key from `KEY_FROM` to `KEY_TO`, so it
/// meets the pocket's walls over `KEY_HEIGHT` (less its chamfer). Each key tilted about x
/// and moved across one side: springrep's (tilt, shift, chamfer), rescaled, and the shifts
/// of exactly the zone (springrep's "exactly the tolerance") and of the intersection
/// tolerance (D27's band).
const KEY_TURN: f64 = std.math.degreesToRadians(30.0);
const KEY_HALF: f64 = 2;
const KEY_BLOCK = [2]Vec3{ .{ -6, -6, 0 }, .{ 6, 6, 6 } };
const POCKET_FROM: f64 = -1;
const POCKET_TO: f64 = 3.2;
const KEY_FROM: f64 = -3;
const KEY_TO: f64 = 3;
const KEY_HEIGHT: f64 = 3;
const KEY_CHAMFER: f64 = 0.5;

/// The cube and the block starting `o` inside its face x = 4 (springrep's 1.2e-7 to 3e-7,
/// rescaled): their faces y = 0 and y = 4 shared, z from under the cube's floor to 3.
const OVERLAP_CUBE = [2]Vec3{ .{ 0, 0, 0 }, .{ 4, 4, 4 } };
const OVERLAP_FAR: Vec3 = .{ 8, 4, 3 };
const OVERLAP_FLOOR: f64 = -1;

/// Blocks side by side, the second `COPLANAR_LIFT` higher (springrep's 1.5e-7, rescaled).
const COPLANAR_FIRST = [2]Vec3{ .{ 0, 0, 0 }, .{ 20, 20, 10 } };
const COPLANAR_SECOND = [2]Vec3{ .{ 20, 0, 0 }, .{ 40, 20, 10 } };
const COPLANAR_LIFT: f64 = 1.5e-7 * SCALE;

/// The 10 mm cubes touching along their edge x = y = 10 (and at their corner), and the
/// blocks that fill round the edge, cut it away and cut across it.
const TOUCH_FIRST = [2]Vec3{ .{ 0, 0, 0 }, .{ 10, 10, 10 } };
const TOUCH_EDGE = [2]Vec3{ .{ 10, 10, 0 }, .{ 20, 20, 10 } };
const TOUCH_CORNER = [2]Vec3{ .{ 10, 10, 10 }, .{ 20, 20, 20 } };
const TOUCH_FILL = [2]Vec3{ .{ 5, 5, 0 }, .{ 15, 15, 10 } };
const TOUCH_BAR = [2]Vec3{ .{ 8, 8, -1 }, .{ 12, 12, 11 } };
const TOUCH_TOP = [2]Vec3{ .{ -1, -1, 5 }, .{ 21, 21, 11 } };

/// What one operation must give: made, its solids and its volume within `[lo, hi]` (and,
/// where stated, its counts), or refused for `code`.
const Want = union(enum) {
    made: struct { solids: usize, lo: f64, hi: f64, counts: ?[3]usize = null },
    refused: Code,

    fn exactly(solids: usize, v: f64) Want {
        return within(solids, v, CLOSE);
    }

    fn within(solids: usize, v: f64, slack: f64) Want {
        return .{ .made = .{ .solids = solids, .lo = v - slack, .hi = v + slack } };
    }

    fn between(solids: usize, lo: f64, hi: f64) Want {
        return .{ .made = .{ .solids = solids, .lo = lo - CLOSE, .hi = hi + CLOSE } };
    }

    const EMPTY: Want = exactly(0, 0);
};

/// What a case's operations must give: the union and the intersection either way round, the
/// difference each way.
const Wants = struct {
    @"union": Want,
    intersection: Want,
    difference: Want,
    swapped_difference: Want,

    fn alike(want: Want) Wants {
        return .{ .@"union" = want, .intersection = want, .difference = want, .swapped_difference = want };
    }

    fn of(self: Wants, op: Op, swapped: bool) Want {
        return switch (op) {
            .@"union" => self.@"union",
            .intersection => self.intersection,
            .difference => if (swapped) self.swapped_difference else self.difference,
        };
    }
};

/// A boolean's outcome: made (its solids, counts, volume and area, and the report's shift),
/// or refused for a code.
const Made = struct { solids: usize, counts: Body.Counts, volume: f64, area: f64, shift: f64 };
const Outcome = union(enum) { made: Made, refused: Code };

fn solidsOf(body: *const Body) usize {
    var n: usize = 0;
    for (body.shells.items) |s| n += @intFromBool(!s.tombstone and s.kind == .outer);
    return n;
}

/// `a op b`: refused by design (`oracle.clean`), or made, its report fitting it and the
/// result sound; in place, audited as STEP and written to the STEP corpus too.
fn outcomeOf(a: *const Body, b: *const Body, op: Op, in_place: bool) !Outcome {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var report = pipeline.Report.init(talloc.allocator());
    defer report.deinit();
    var result = pipeline.boolean(talloc.allocator(), a, b, op, .{}, &diag, &report) catch |err| {
        try oracle.clean(err);
        return .{ .refused = diag.first().?.code };
    };
    defer result.deinit();
    try helpers.expectReportFits(&report, a, b, &result, op);
    if (in_place) {
        try oracle.expectSolid(&result, &diag);
        var what_buf: [64]u8 = undefined;
        try step_corpus.add(&result, std.fmt.bufPrint(&what_buf, "springrep corpus {t}", .{op}) catch "springrep corpus", report.max_gap, report.shift);
    } else try oracle.expectMovedSolid(&result, &diag);
    return .{ .made = .{
        .solids = solidsOf(&result),
        .counts = result.counts(),
        .volume = try oracle.solidVolume(&result, &diag),
        .area = try test_helpers.areaOf(&result),
        .shift = report.shift,
    } };
}

/// The outcome checked against `want`: refused for its code, or made with its solids (and
/// counts) and a volume within its bounds and the measure's rounding at `reach` from the
/// origin.
fn expectWant(want: Want, outcome: Outcome, reach: f64) !void {
    switch (want) {
        .refused => |code| {
            try testing.expect(outcome == .refused);
            try testing.expectEqual(code, outcome.refused);
        },
        .made => |w| {
            try testing.expect(outcome == .made);
            const got = outcome.made;
            try testing.expectEqual(w.solids, got.solids);
            if (w.counts) |c| try testing.expectEqual(c, [3]usize{ got.counts.vertices, got.counts.edges, got.counts.faces });
            const rounding = oracle.MOVE_ROUNDING_ULPS * std.math.floatEps(f64) * reach * got.area;
            try testing.expect(got.volume >= w.lo - rounding and got.volume <= w.hi + rounding);
        },
    }
}

/// The case `a`, `b` in place and under each of `test_moves`' moves, every operation either
/// way round: each outcome `wants`' (in place and under the moves that keep it there) or
/// `far`'s (far out, where it is given), and each its base move's: alike counts mirrored, a
/// turn the same or refused at the band (D27). Where `identities` holds, the volume
/// identities in place, to `slack` and the reports' shifts.
fn expectCase(a: *const Body, b: *const Body, wants: Wants, far: ?Wants, identities: ?f64) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const ops = oracle.OPS;
    var outcomes: [test_moves.MOVES.len][ops.len][2]Outcome = undefined;
    for (test_moves.MOVES, 0..) |move, m| {
        var ma = try transform.transform(talloc.allocator(), a, &move.affine, .{}, &diag);
        defer ma.deinit();
        var mb = try transform.transform(talloc.allocator(), b, &move.affine, .{}, &diag);
        defer mb.deinit();
        const reach = REACH + if (move.base == test_moves.FAR_BASE) vec.length(test_moves.FAR) else 0;
        const case_wants = if (move.base == test_moves.FAR_BASE) far orelse wants else wants;
        for (ops, 0..) |op, k| for (0..2) |order| {
            const swapped = order == 1;
            const outcome = if (swapped) try outcomeOf(&mb, &ma, op, m == 0) else try outcomeOf(&ma, &mb, op, m == 0);
            outcomes[m][k][order] = outcome;
            errdefer std.debug.print("move {d} ({s}), the {t}{s}: {any}\n", .{ m, move.name, op, if (swapped) " the other way round" else "", outcome });
            try expectWant(case_wants.of(op, swapped), outcome, reach);
            if (m == 0) continue;
            const base = outcomes[move.base][k][order];
            if (move.turned and outcome == .refused and outcome.refused == .at_tolerance) continue;
            try testing.expectEqual(std.meta.activeTag(base), std.meta.activeTag(outcome));
            if (outcome == .made) try testing.expectEqual(base.made.counts, outcome.made.counts);
        };
    }
    const slack = identities orelse return;
    const va = try oracle.solidVolume(a, &diag);
    const vb = try oracle.solidVolume(b, &diag);
    const u = outcomes[0][0][0].made;
    const i = outcomes[0][1][0].made;
    const d = outcomes[0][2][0].made;
    const ds = outcomes[0][2][1].made;
    try testing.expectApproxEqAbs(va + vb, u.volume + i.volume, slack + u.shift + i.shift);
    try testing.expectApproxEqAbs(va - i.volume, d.volume, slack + i.shift + d.shift);
    try testing.expectApproxEqAbs(vb - i.volume, ds.volume, slack + i.shift + ds.shift);
}

fn box(corners: [2]Vec3) !Body {
    return helpers.box(corners[0], corners[1]);
}

fn placed(body: *const Body, affine: Affine) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return transform.transform(talloc.allocator(), body, &affine, .{}, &diag);
}

/// springrep's `square_key`: the 4 × 4 square prism from `z0` to `z1` turned `KEY_TURN`
/// about z, its top's edges chamfered by `chamfer` where that is positive (a hull: the
/// square at the bottom, at `z1 − chamfer` and inset by it at `z1`).
fn squareKey(z0: f64, z1: f64, chamfer: f64) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const corners = [4][2]f64{ .{ -KEY_HALF, -KEY_HALF }, .{ KEY_HALF, -KEY_HALF }, .{ KEY_HALF, KEY_HALF }, .{ -KEY_HALF, KEY_HALF } };
    var points: [3 * corners.len]Vec3 = undefined;
    var n: usize = 0;
    for (corners) |c| {
        points[n] = .{ c[0], c[1], z0 };
        points[n + 1] = .{ c[0], c[1], z1 - chamfer };
        n += 2;
        if (chamfer > 0) {
            points[n] = .{ c[0] - std.math.sign(c[0]) * chamfer, c[1] - std.math.sign(c[1]) * chamfer, z1 };
            n += 1;
        }
    }
    var key = try hull_mod.hull(talloc.allocator(), tol, points[0..n], &diag);
    defer key.deinit();
    return placed(&key, Affine.rotate(vec.Z3, KEY_TURN));
}

test "corpus springrep: equal boxes, one turned a hair about an oblique axis and moved, are refused below the feature size wherever they lie and either way round" {
    talloc.begin();
    defer talloc.end();
    // Every face of one lies within g of the other's, g at most the turn times the farthest
    // corner's distance from the axis plus the shift (2.7e-4 to 4.3e-4, 14 to 22 intersection
    // tolerances), and crosses it at the turn: each face's corners within the tolerance on
    // one side of the crossing and past it on the other, which springrep united to the box
    // within g × area. In Locus no plane holds such a face's corners within the tolerance
    // while its crossing stays within twice it of them: refused below the feature size.
    // Locus policy, not a bug (feature-size floor): the refusal is the rule under test.
    // Do not make it toward springrep's union; a change to the floor is Leo's decision.
    var a = try box(.{ vec.ZERO3, EQUAL_SIZE });
    defer a.deinit();
    const place = Affine.translate(EQUAL_SHIFT).compose(&Affine.rotateAbout(EQUAL_CENTRE, vec.normalized(EQUAL_AXIS).?, EQUAL_TURN));
    var b = try placed(&a, place);
    defer b.deinit();
    try expectCase(&a, &b, Wants.alike(.{ .refused = .below_feature_size }), null, null);
}

test "corpus springrep: a box's face flush with a cube's, turned so they cross at a hair, meets it along their line, the identities to rounding, wherever it lies and either way round" {
    talloc.begin();
    defer talloc.end();
    // The box's face x = 4 turned about a line in it: the part of the box past the cube's
    // face is a wedge at most the turn times the farthest corner of that face from the line
    // times its area; the common part is the box less it, the union the cube and it, the
    // cube less the box the cube less the common part. The faces meet along their line, no
    // gap, every result exact: the three identities to rounding (springrep's 1e-11 at its
    // scale).
    var a = try box(FLUSH_CUBE);
    defer a.deinit();
    var b0 = try box(FLUSH_BOX);
    defer b0.deinit();
    const axis = vec.normalized(FLUSH_AXIS).?;
    // The farthest corner of the box's face x = 4 from the line it turns about
    var far: f64 = 0;
    for ([_][2]f64{ .{ FLUSH_BOX[0][1], FLUSH_BOX[0][2] }, .{ FLUSH_BOX[1][1], FLUSH_BOX[0][2] }, .{ FLUSH_BOX[0][1], FLUSH_BOX[1][2] }, .{ FLUSH_BOX[1][1], FLUSH_BOX[1][2] } }) |yz| {
        const r = vec.sub(.{ FLUSH_BOX[1][0], yz[0], yz[1] }, FLUSH_PIVOT);
        far = @max(far, vec.length(vec.sub(r, vec.scale(axis, vec.dot(r, axis)))));
    }
    const box_volume = (FLUSH_BOX[1][0] - FLUSH_BOX[0][0]) * (FLUSH_BOX[1][1] - FLUSH_BOX[0][1]) * (FLUSH_BOX[1][2] - FLUSH_BOX[0][2]);
    const face_area = (FLUSH_BOX[1][1] - FLUSH_BOX[0][1]) * (FLUSH_BOX[1][2] - FLUSH_BOX[0][2]);
    const cube_volume = 64;
    for (FLUSH_CASES) |c| {
        errdefer std.debug.print("turned {e}, moved {e}\n", .{ c.turn, c.shift });
        const place = Affine.translate(.{ c.shift, 0, 0 }).compose(&Affine.rotateAbout(FLUSH_PIVOT, axis, c.turn));
        var b = try placed(&b0, place);
        defer b.deinit();
        const wedge = c.turn * far * face_area;
        try expectCase(&a, &b, .{
            .@"union" = Want.between(1, cube_volume, cube_volume + wedge),
            .intersection = Want.between(1, box_volume - wedge, box_volume),
            .difference = Want.between(1, cube_volume - box_volume, cube_volume - box_volume + wedge),
            .swapped_difference = Want.between(1, 0, wedge),
        }, null, CLOSE);
    }
}

test "corpus springrep: a plane a hair off a cube's top cuts a wedge of its closed form, wherever it lies and either way round" {
    talloc.begin();
    defer talloc.end();
    // The block over the plane z = s·y meets the cube's top along the x axis and lies 5·s
    // off it at y = ±5: the common part a wedge 10 long, 5 wide and 5·s thick, of volume
    // 125·s and area 50 (on the top) + 50·√(1 + s²) (on the plane) + 50·s (its end) + 2 ·
    // 12.5·s (its sides); nothing of it moved.
    var a = try box(WEDGE_CUBE);
    defer a.deinit();
    var b0 = try box(WEDGE_BLOCK);
    defer b0.deinit();
    var b = try placed(&b0, Affine.rotate(vec.X3, std.math.atan(WEDGE_SLOPE)));
    defer b.deinit();
    const s = WEDGE_SLOPE;
    const wedge = 125 * s;
    const cube = 1000;
    const block = 40 * 40 * 20;
    try expectCase(&a, &b, .{
        .@"union" = Want.exactly(1, cube + block - wedge),
        .intersection = Want.exactly(1, wedge),
        .difference = Want.exactly(1, cube - wedge),
        .swapped_difference = Want.exactly(1, block - wedge),
    }, null, CLOSE);
    var common = try helpers.sound(&a, &b, .intersection);
    defer common.deinit();
    try testing.expectApproxEqAbs(50 + 50 * @sqrt(1 + s * s) + 50 * s + 25 * s, try test_helpers.areaOf(&common), CLOSE);
}

test "corpus springrep: a key in a pocket of its own size, tilted and moved a hair, meets its wall in a sliver, the sliver's volume or within the tolerance's slab of it, wherever it lies and either way round" {
    talloc.begin();
    defer talloc.end();
    // The key moved s across one side and tilted θ about x runs s − θ·cos 30°·z into the
    // wall over its height h, so the two share 4 · (h·s − h²·θ·cos 30° / 2) (springrep's
    // closed form, to first order in θ). Where the sliver is thinner than the intersection
    // tolerance, Locus takes the key's side and the wall for one plane: the common part
    // empty, the union and the differences whole, within the tolerance's slab over the
    // shared side (2e-5 × 4 × h) of springrep's volumes. At 2.5 tolerances the sliver is
    // made, its volume to rounding; at exactly the zone the key only touches the wall; at
    // exactly the intersection tolerance its side is at the band, refused (D27).
    const block_volume = 12 * 12 * 6;
    const pocket_volume = 4 * KEY_HALF * KEY_HALF * (POCKET_TO - KEY_BLOCK[0][2]);
    const wall_volume = block_volume - pocket_volume;
    var block = try box(KEY_BLOCK);
    defer block.deinit();
    var pocket = try squareKey(POCKET_FROM, POCKET_TO, 0);
    defer pocket.deinit();
    var wall = try helpers.sound(&block, &pocket, .difference);
    defer wall.deinit();
    const side: Vec3 = .{ -@sin(KEY_TURN), @cos(KEY_TURN), 0 };
    const slab = tol.xsect * 2 * KEY_HALF * KEY_HEIGHT;
    const Case = struct { tilt: f64, shift: f64, chamfer: f64 = 0, slack: f64 = slab, far_at_band: bool = false };
    const cases = [_]Case{
        .{ .tilt = 0, .shift = 1.6e-7 * SCALE },
        .{ .tilt = 1.6e-9 * SCALE, .shift = 1.6e-7 * SCALE },
        // Made: the sliver 2.5 tolerances thick at the key's bottom. Far out its edge at the
        // wall's top lies the tolerance from the wall to the rounding there: refused (D27)
        .{ .tilt = 1e-8 * SCALE, .shift = 5e-7 * SCALE, .slack = CLOSE, .far_at_band = true },
        .{ .tilt = 1.6e-9 * SCALE, .shift = 0 },
        .{ .tilt = 0, .shift = 1.6e-7 * SCALE, .chamfer = KEY_CHAMFER },
        .{ .tilt = 1.6e-9 * SCALE, .shift = 0, .chamfer = KEY_CHAMFER },
        // Moved by exactly the zone (springrep's "exactly the tolerance"): touching
        .{ .tilt = 0, .shift = ZONE },
    };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (cases) |c| {
        errdefer std.debug.print("the key tilted {e}, moved {e}, chamfered {d}\n", .{ c.tilt, c.shift, c.chamfer });
        var key0 = try squareKey(KEY_FROM, KEY_TO, c.chamfer);
        defer key0.deinit();
        const key_volume = try oracle.solidVolume(&key0, &diag);
        var key = try placed(&key0, Affine.translate(vec.scale(side, c.shift)).compose(&Affine.rotate(vec.X3, c.tilt)));
        defer key.deinit();
        const height = if (c.chamfer > 0) KEY_HEIGHT - c.chamfer else KEY_HEIGHT;
        const common = if (c.shift == 0) 0 else 2 * KEY_HALF * (height * c.shift - 0.5 * height * height * c.tilt * @cos(KEY_TURN));
        // Made empty where the sliver is within the tolerance; one solid where it is not
        const common_solids: usize = if (c.slack == CLOSE) 1 else 0;
        const wants: Wants = .{
            .@"union" = Want.within(1, wall_volume + key_volume - common, c.slack),
            .intersection = Want.within(common_solids, common, c.slack),
            .difference = Want.within(1, wall_volume - common, c.slack),
            .swapped_difference = Want.within(1, key_volume - common, c.slack),
        };
        // Locus policy, not a bug (D27 band far from the origin): far out the coordinates'
        // rounding widens the band, and the tilted sliver has a distance within it of the
        // intersection tolerance; refused `at_tolerance` there, made in place. test_moves
        // compares far-out moves only with each other. Do not make it toward springrep's.
        var far = wants;
        far.@"union" = .{ .refused = .at_tolerance };
        far.difference = .{ .refused = .at_tolerance };
        try expectCase(&wall, &key, wants, if (c.far_at_band) far else null, if (c.slack == CLOSE) CLOSE else null);
    }
    // Moved by exactly the intersection tolerance: at the band, refused alike everywhere
    var key0 = try squareKey(KEY_FROM, KEY_TO, 0);
    defer key0.deinit();
    var key = try placed(&key0, Affine.translate(vec.scale(side, tol.xsect)));
    defer key.deinit();
    try expectCase(&wall, &key, Wants.alike(.{ .refused = .at_tolerance }), null, null);
}

test "corpus springrep: faces overlapping by under twice the zone leave no sliver, within the tolerance's slab of it, and past the tolerance leave it whole, wherever they lie and either way round" {
    talloc.begin();
    defer talloc.end();
    // The block starts o inside the cube's face x = 4: o × 4 × 3 in common, the cube's 64 and
    // the block's (4 + o) × 16 less it together, each less it alone (springrep's volumes).
    // Under the intersection tolerance the block's face and the cube's are one plane: no
    // sliver, the volumes within the slab of that plane over the faces it joins (2e-5 × 4 ×
    // 3). Past it (1.5 tolerances) the sliver is made, its volume to rounding.
    const overlaps = [_]f64{ 1.2e-7 * SCALE, 1.6e-7 * SCALE, 1.99e-7 * SCALE, 3e-7 * SCALE };
    var a = try box(OVERLAP_CUBE);
    defer a.deinit();
    const across = OVERLAP_FAR[1] * (OVERLAP_FAR[2] - OVERLAP_CUBE[0][2]);
    const slab = tol.xsect * across;
    for (overlaps) |o| {
        errdefer std.debug.print("overlapping {e}\n", .{o});
        var b = try box(.{ .{ OVERLAP_CUBE[1][0] - o, 0, OVERLAP_FLOOR }, OVERLAP_FAR });
        defer b.deinit();
        const merged = o < tol.xsect;
        const slack = if (merged) slab else CLOSE;
        const common = o * across;
        const block = (OVERLAP_FAR[0] - OVERLAP_CUBE[1][0] + o) * OVERLAP_FAR[1] * (OVERLAP_FAR[2] - OVERLAP_FLOOR);
        try expectCase(&a, &b, .{
            .@"union" = Want.within(1, 64 + block - common, slack),
            .intersection = Want.within(if (merged) 0 else 1, common, slack),
            .difference = Want.within(1, 64 - common, slack),
            .swapped_difference = Want.within(1, block - common, slack),
        }, null, if (merged) null else CLOSE);
    }
}

test "corpus springrep: blocks side by side, one lifted just past the zone, unite as one block within the tolerance's slab, wherever they lie and either way round" {
    talloc.begin();
    defer talloc.end();
    // The second block's top and bottom 1.5 zones (0.75 intersection tolerances) over the
    // first's: one plane each, the union a 40 × 20 × 10 box of 8000 within the slab of those
    // planes over the faces they join (2e-5 × 2 × 400); nothing in common, each the other
    // less nothing.
    var a = try box(COPLANAR_FIRST);
    defer a.deinit();
    const lift: Vec3 = .{ 0, 0, COPLANAR_LIFT };
    var b = try box(.{ vec.add(COPLANAR_SECOND[0], lift), vec.add(COPLANAR_SECOND[1], lift) });
    defer b.deinit();
    const top = (COPLANAR_SECOND[1][0] - COPLANAR_SECOND[0][0]) * (COPLANAR_SECOND[1][1] - COPLANAR_SECOND[0][1]);
    const slack = tol.xsect * 2 * top;
    const each = top * COPLANAR_SECOND[1][2];
    try expectCase(&a, &b, .{
        .@"union" = .{ .made = .{ .solids = 1, .lo = 2 * each - slack, .hi = 2 * each + slack, .counts = .{ 8, 12, 6 } } },
        .intersection = Want.EMPTY,
        .difference = Want.exactly(1, each),
        .swapped_difference = Want.exactly(1, each),
    }, null, null);
}

test "corpus springrep: a union leaves no vertex where only one line runs through and keeps one where a third edge meets it, wherever it lies and either way round" {
    talloc.begin();
    defer talloc.end();
    // Two unit cubes face to face are one 2 × 1 × 1 box, its long edges straight through
    // x = 1: a box's 8 vertices, 12 edges, 6 faces. A step (the second cube 2 high) is an
    // L-shaped prism: the short cube's top edge ends where the tall one's side rises, so its
    // ends stay; the L's six corners front and back, 18 edges, 8 faces.
    var a = try box(.{ vec.ZERO3, .{ 1, 1, 1 } });
    defer a.deinit();
    var level = try box(.{ .{ 1, 0, 0 }, .{ 2, 1, 1 } });
    defer level.deinit();
    try expectCase(&a, &level, .{
        .@"union" = .{ .made = .{ .solids = 1, .lo = 2 - CLOSE, .hi = 2 + CLOSE, .counts = .{ 8, 12, 6 } } },
        .intersection = Want.EMPTY,
        .difference = Want.exactly(1, 1),
        .swapped_difference = Want.exactly(1, 1),
    }, null, CLOSE);
    var step = try box(.{ .{ 1, 0, 0 }, .{ 2, 1, 2 } });
    defer step.deinit();
    try expectCase(&a, &step, .{
        .@"union" = .{ .made = .{ .solids = 1, .lo = 3 - CLOSE, .hi = 3 + CLOSE, .counts = .{ 12, 18, 8 } } },
        .intersection = Want.EMPTY,
        .difference = Want.exactly(1, 1),
        .swapped_difference = Want.exactly(1, 2),
    }, null, CLOSE);
}

test "corpus springrep: blocks touching along an edge or at a corner stay two solids; filled round the edge, cut away there or cut across it, made or refused pinched, wherever they lie and either way round" {
    talloc.begin();
    defer talloc.end();
    // springrep keeps touching results as one solid; Locus keeps two solids that touch as
    // two (the corpus's "an edge on an edge"), and refuses one solid touching itself
    // (`pinched`, Leo: no touching results). Touching along the edge x = y = 10 or at the
    // corner (10, 10, 10): two solids of 2000, nothing in common.
    var a = try box(TOUCH_FIRST);
    defer a.deinit();
    for ([_][2]Vec3{ TOUCH_EDGE, TOUCH_CORNER }) |corners| {
        var b = try box(corners);
        defer b.deinit();
        try expectCase(&a, &b, .{
            .@"union" = Want.exactly(2, 2000),
            .intersection = Want.EMPTY,
            .difference = Want.exactly(1, 1000),
            .swapped_difference = Want.exactly(1, 1000),
        }, null, CLOSE);
    }
    var b = try box(TOUCH_EDGE);
    defer b.deinit();
    var pair = try helpers.sound(&a, &b, .@"union");
    defer pair.deinit();
    // Filled round the edge by the block x, y 5..15: one solid of 2500 (two 5 × 5 × 10
    // quarters added), its plan a stepped outline; the block holds a quarter of each cube
    // (two solids of 250); the pair less it, two cubes less a quarter; it less the pair, its
    // other two quarters, touching along the edge: two solids
    var fill = try box(TOUCH_FILL);
    defer fill.deinit();
    try expectCase(&pair, &fill, .{
        .@"union" = Want.exactly(1, 2500),
        .intersection = Want.exactly(2, 500),
        .difference = Want.exactly(2, 1500),
        .swapped_difference = Want.exactly(2, 500),
    }, null, CLOSE);
    var filled = try helpers.sound(&pair, &fill, .@"union");
    defer filled.deinit();
    try testing.expectApproxEqAbs(2 * 250 + 10 * 80, try test_helpers.areaOf(&filled), CLOSE);
    // The square bar round the edge cuts the contact away: two cubes less a 2 × 2 corner,
    // apart (2 · 960); the bar less the pair is two quarters of the bar touching along the
    // edge as one solid: pinched
    var bar = try box(TOUCH_BAR);
    defer bar.deinit();
    try expectCase(&pair, &bar, .{
        .@"union" = Want.exactly(1, 2000 + 4 * 4 * 12 - 2 * 2 * 2 * 10),
        .intersection = Want.exactly(2, 2 * 2 * 2 * 10),
        .difference = Want.exactly(2, 2 * 960),
        .swapped_difference = .{ .refused = .pinched },
    }, null, null);
    // The block over z = 5 cuts across the contact: the halves below, touching along the
    // edge, two solids (1000); the halves above, likewise; the union one solid touching
    // itself along the edge's lower half, and the block less the pair holding the edge's
    // upper half the same way: pinched
    var top = try box(TOUCH_TOP);
    defer top.deinit();
    try expectCase(&pair, &top, .{
        .@"union" = .{ .refused = .pinched },
        .intersection = Want.exactly(2, 1000),
        .difference = Want.exactly(2, 1000),
        .swapped_difference = .{ .refused = .pinched },
    }, null, null);
}
