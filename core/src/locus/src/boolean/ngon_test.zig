//! Fine n-gon prisms (the vcad research's booleans item 6, a check for closing M4): regular
//! n-gons whose turn from one side to the next, 2π/n, straddles the angular tolerance
//! (`1 − cos` of it at 1e-4: n = 444 turns past it, 445 within it), their sides short
//! against the zone's reach (a corner R·(1 − cos 2π/n) off the line of its neighbours, a
//! zone at R = 0.1), extruded, with boxes flush with their caps joined to them or cut from
//! them across several sides, and chained. Such bodies come from polygon sketches (as
//! here) and faceted imports; their short sides meet the boxes' faces at angles near the
//! tolerance, where directions are read from short chords against a fixed band (simplify's
//! and the interner's `sameLine`, `pipeline.pairTouching`, classify's `SIDE_ROUNDING`).
//!
//! Each case is a chain of four steps. Every step runs the solids oracles in place
//! (`oracle.expectStep` either way round: the identities, membership, the operands
//! swapped), its intersection's volume checked against the polygon clipped to the box, and
//! the chain runs again under `test_moves`' moves (turned, mirrored in x, y and z, far
//! out), whole (`oracle.expectMovedWhole`) and mirrored (`oracle.expectMirrored`), every
//! operation of every step either way round made or refused alike (`expectMovedAlike`'s
//! rule: a mirror rounds nothing; a turn or a move far out may refuse at the band).
//!
//! The fast tier runs three cases either side of the crossover; `-Dedge-matrix=true` runs
//! the sweep over `SWEEP_SIDES` × `SWEEP_RADII` and both chains (`CASES`).

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const check = @import("../topology/check.zig");
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const transform = @import("../construct/transform.zig");
const Affine = @import("../math/mat.zig").Affine;
const pipeline = @import("pipeline.zig");
const helpers = @import("pipeline_test.zig");
const oracle = @import("oracle_test.zig");
const test_moves = @import("../test_moves.zig");
const Vec2 = [2]f64;
const Op = pipeline.Op;
const Diagnostics = diagnostics.Diagnostics;

/// The sweep, not the fast tier's three cases (`-Dedge-matrix=true`, the nightly's).
const FULL: bool = @import("test_paths").edge_matrix_full;
const tol = Tolerance.fromZone(1e-5);
/// The last n whose sides turn past the angular tolerance; n + 1 turn within it.
const CROSSOVER_SIDES: u32 = 444;
/// The prisms' and the boxes' height: every box flush with both caps.
const HEIGHT: f64 = 1;
/// How far a tooth or a block stands out from the rim.
const TOOTH_LENGTH: f64 = 0.5;
/// How many sides either side of a tooth's middle its inner face crosses the rim at, nearly
/// along them: it lies (k·s)²/2R inside the side it faces.
const CROSSED_SIDES: f64 = 2.5;
/// A tooth's and a flat block's half width, in sides.
const TOOTH_HALF_WIDTH: f64 = 4;
const FLAT_HALF_WIDTH: f64 = 2.5;
/// How far from the origin a case's solids reach, at most, before a move.
const REACH: f64 = 7;
/// The steps of a chain.
const STEPS = 4;
/// The sweep's sides (straddling the crossover, and the vcad note's 400–500) and
/// circumradii (a corner a zone, an intersection tolerance, 5 and 25 of them off its
/// neighbours' line at the crossover).
const SWEEP_SIDES = [_]u32{ 400, 443, 444, 445, 446, 500 };
const SWEEP_RADII = [_]f64{ 0.1, 0.2, 1, 5 };

const Kind = enum { teeth, flats };

/// A regular n-gon of circumradius `r` on z = 0, side 0 square to +x.
const Shape = struct {
    n: u32,
    r: f64,

    /// The length of a side.
    fn side(self: Shape) f64 {
        return 2 * self.r * @sin(std.math.pi / @as(f64, @floatFromInt(self.n)));
    }

    /// The distance from the middle to side 0: its corners' x.
    fn apothem(self: Shape) f64 {
        return corner(self.n, self.r, self.n / 2)[0];
    }
};

/// Corner `j` of the regular `n`-gon of circumradius `r`, counter-clockwise, side 0 square
/// to +x: at m·π/n for odd m in (−n, n], so each corner's mirror in y is one exactly.
fn corner(n: u32, r: f64, j: u32) Vec2 {
    const m: f64 = @floatFromInt(@as(i64, 2 * j) - @as(i64, n) + 1 + @as(i64, n % 2));
    const angle = m * (std.math.pi / @as(f64, @floatFromInt(n)));
    return .{ r * @cos(angle), r * @sin(angle) };
}

fn corners(shape: Shape) ![]Vec2 {
    const points = try talloc.allocator().alloc(Vec2, shape.n);
    for (points, 0..) |*p, j| p.* = corner(shape.n, shape.r, @intCast(j));
    return points;
}

/// The prism: the polygon sketched and extruded `HEIGHT`.
fn prism(shape: Shape, diag: *Diagnostics) !Body {
    const points = try corners(shape);
    defer talloc.allocator().free(points);
    var sheet = try primitives.polygon(talloc.allocator(), tol, points, diag);
    defer sheet.deinit();
    return sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, HEIGHT }, .{}, diag);
}

/// The area of a polygon, counter-clockwise positive.
fn polygonArea(points: []const Vec2) f64 {
    var sum: f64 = 0;
    for (points, 0..) |p, i| {
        const q = points[(i + 1) % points.len];
        sum += p[0] * q[1] - q[0] * p[1];
    }
    return sum / 2;
}

const Rect = struct { lo: Vec2, hi: Vec2 };

/// The area of the convex polygon `points` within `rect` (Sutherland–Hodgman).
fn clippedArea(points: []const Vec2, rect: Rect) !f64 {
    const a = talloc.allocator();
    var current: std.ArrayList(Vec2) = .empty;
    defer current.deinit(a);
    try current.appendSlice(a, points);
    var next: std.ArrayList(Vec2) = .empty;
    defer next.deinit(a);
    // Each side of the rectangle: the axis, the bound, and whether below it is inside
    const sides = [4]struct { axis: usize, bound: f64, below: bool }{
        .{ .axis = 0, .bound = rect.lo[0], .below = false }, .{ .axis = 0, .bound = rect.hi[0], .below = true },
        .{ .axis = 1, .bound = rect.lo[1], .below = false }, .{ .axis = 1, .bound = rect.hi[1], .below = true },
    };
    for (sides) |s| {
        next.clearRetainingCapacity();
        for (current.items, 0..) |p, i| {
            const q = current.items[(i + 1) % current.items.len];
            const p_in = if (s.below) p[s.axis] <= s.bound else p[s.axis] >= s.bound;
            const q_in = if (s.below) q[s.axis] <= s.bound else q[s.axis] >= s.bound;
            if (p_in) try next.append(a, p);
            if (p_in != q_in) {
                const t = (s.bound - p[s.axis]) / (q[s.axis] - p[s.axis]);
                try next.append(a, .{ p[0] + t * (q[0] - p[0]), p[1] + t * (q[1] - p[1]) });
            }
        }
        std.mem.swap(std.ArrayList(Vec2), &current, &next);
        if (current.items.len == 0) return 0;
    }
    return polygonArea(current.items);
}

/// A box over `rect`, flush with the prism's caps.
fn flushBox(rect: Rect) !Body {
    return helpers.box(.{ rect.lo[0], rect.lo[1], 0 }, .{ rect.hi[0], rect.hi[1], HEIGHT });
}

/// `rect` turned a quarter about z `quarters` times, exactly.
fn quarter(rect: Rect, quarters: u2) Rect {
    var r = rect;
    for (0..quarters) |_| r = .{ .lo = .{ -r.hi[1], r.lo[0] }, .hi = .{ -r.lo[1], r.hi[0] } };
    return r;
}

const Step = struct { rect: Rect, op: Op };

/// The chain of `kind` on `shape`: the boxes and the operation each step keeps.
fn chainOf(kind: Kind, shape: Shape) [STEPS]Step {
    const a = shape.apothem();
    const s = shape.side();
    const d = (CROSSED_SIDES * s) * (CROSSED_SIDES * s) / (2 * shape.r);
    const far = shape.r + TOOTH_LENGTH + 1;
    return switch (kind) {
        // Teeth whose inner faces cross the rim `CROSSED_SIDES` sides either side of their
        // middle, nearly along the sides there: two joined a quarter apart, one cut away
        // opposite the first, then the solid cut to the half-plane over a chord
        .teeth => blk: {
            const w = TOOTH_HALF_WIDTH * s;
            const tooth: Rect = .{ .lo = .{ a - d, -w }, .hi = .{ a + TOOTH_LENGTH, w } };
            break :blk .{
                .{ .rect = tooth, .op = .@"union" },
                .{ .rect = quarter(tooth, 1), .op = .@"union" },
                .{ .rect = quarter(tooth, 2), .op = .difference },
                .{ .rect = .{ .lo = .{ -far, -a + d }, .hi = .{ far, far } }, .op = .intersection },
            };
        },
        // A block on side 0, its face in the side's plane and over the sides either side,
        // which turn away from it by 2π/n and more; a second block on the same plane over
        // the first and past it; a flat cut across the sides opposite; a clip across them
        .flats => blk: {
            const w = FLAT_HALF_WIDTH * s;
            break :blk .{
                .{ .rect = .{ .lo = .{ a, -w }, .hi = .{ a + TOOTH_LENGTH, w } }, .op = .@"union" },
                .{ .rect = .{ .lo = .{ a, 0 }, .hi = .{ a + TOOTH_LENGTH / 2, 3 * w } }, .op = .@"union" },
                .{ .rect = .{ .lo = .{ -far, -w }, .hi = .{ -a + d, w } }, .op = .difference },
                .{ .rect = .{ .lo = .{ -far, -far }, .hi = .{ far, a - d } }, .op = .intersection },
            };
        },
    };
}

const Outcome = union(enum) {
    made: Body.Counts,
    refused: diagnostics.Code,

    pub fn format(self: Outcome, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (self) {
            .made => |c| try w.print("made {d} faces", .{c.faces}),
            .refused => |c| try w.print("refused {t}", .{c}),
        }
    }
};

/// Every operation of a step (`oracle.OPS`' order), forward and the other way round.
const StepOutcomes = [oracle.OPS.len][2]Outcome;
/// A chain's steps' outcomes, null past the step its kept operation refused.
const ChainOutcomes = [STEPS]?StepOutcomes;

const Case = struct {
    kind: Kind,
    shape: Shape,

    pub fn format(self: Case, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{t} on the {d}-gon of radius {d}", .{ self.kind, self.shape.n, self.shape.r });
    }
};

/// The failures of a family, printed as found and counted, so one run shows them all.
const Failures = struct {
    count: usize = 0,

    fn add(self: *Failures, case: Case, comptime fmt: []const u8, args: anytype) void {
        self.count += 1;
        std.debug.print("{f}: " ++ fmt ++ "\n", .{case} ++ args);
    }
};

/// `a` op `b`, made sound by the checker or refused cleanly; the result kept in `keep`.
fn outcomeOf(a: *const Body, b: *const Body, op: Op, keep: ?*?Body) !Outcome {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var result = pipeline.boolean(talloc.allocator(), a, b, op, .{}, &diag, null) catch |err| {
        try oracle.clean(err);
        return .{ .refused = diag.first().?.code };
    };
    errdefer result.deinit();
    var report = try check.run(talloc.allocator(), &result, .global);
    defer report.deinit(talloc.allocator());
    if (report.first()) |f| {
        std.debug.print("the checker: {f}\n", .{f});
        return error.ResultNotValid;
    }
    const counts = result.counts();
    if (keep) |k| k.* = result else result.deinit();
    return .{ .made = counts };
}

/// The chain moved by `move`: every operation of each step either way round, the kept
/// operation's result going on.
fn movedChain(first: *const Body, others: []const Body, ops: []const Op, move: *const Affine) !ChainOutcomes {
    var out: ChainOutcomes = @splat(null);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var current = try transform.transform(talloc.allocator(), first, move, .{}, &diag);
    defer current.deinit();
    for (others, ops, 0..) |*unmoved, kept, k| {
        var other = try transform.transform(talloc.allocator(), unmoved, move, .{}, &diag);
        defer other.deinit();
        var step: StepOutcomes = undefined;
        var next: ?Body = null;
        defer if (next) |*b| b.deinit();
        for (oracle.OPS, &step) |op, *both| {
            both[0] = try outcomeOf(&current, &other, op, if (op == kept) &next else null);
            both[1] = try outcomeOf(&other, &current, op, null);
        }
        out[k] = step;
        if (next) |*made| std.mem.swap(Body, &current, made) else break;
    }
    return out;
}

/// A step in place through the solids oracles, either way round: each operation made
/// sound or refused cleanly; all three made, the identities, membership and the operands
/// swapped (`oracle.expectStep`); else the ones before the refusal alike swapped
/// (`oracle.expectSwappedUntilRefused`).
fn stepInPlace(a: *const Body, b: *const Body) !StepOutcomes {
    var outcomes: StepOutcomes = undefined;
    for (0..2) |swapped| {
        const x = if (swapped == 1) b else a;
        const y = if (swapped == 1) a else b;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var results: [3]Body = undefined;
        var shifts: [3]f64 = undefined;
        var gaps: [3]f64 = undefined;
        var made: usize = 0;
        defer for (results[0..made]) |*r| r.deinit();
        for (oracle.OPS, 0..) |op, i| {
            var report = pipeline.Report.init(talloc.allocator());
            defer report.deinit();
            results[made] = pipeline.boolean(talloc.allocator(), x, y, op, .{}, &diag, &report) catch |err| {
                try oracle.clean(err);
                outcomes[i][swapped] = .{ .refused = diag.first().?.code };
                for (oracle.OPS[i + 1 ..], i + 1..) |later, j| outcomes[j][swapped] = try outcomeOf(x, y, later, null);
                try oracle.expectSwappedUntilRefused(x, y, results[0..made], op, &diag);
                break;
            };
            made += 1;
            try oracle.expectSolid(&results[i], &diag);
            try helpers.expectReportFits(&report, x, y, &results[i], op);
            shifts[i] = report.shift;
            gaps[i] = report.max_gap;
            outcomes[i][swapped] = .{ .made = results[i].counts() };
        } else try oracle.expectStep(x, y, &results, shifts, gaps, &diag);
    }
    return outcomes;
}

/// The volumes of the prism and of the first step's operations against the polygon's area
/// and the polygon clipped to the box, times the height: to the slab of the box's
/// perimeter the intersection tolerance thick.
fn expectFirstVolumes(first: *const Body, shape: Shape, rect: Rect) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box = try flushBox(rect);
    defer box.deinit();
    const points = try corners(shape);
    defer talloc.allocator().free(points);
    const v_prism = polygonArea(points) * HEIGHT;
    const v_box = (rect.hi[0] - rect.lo[0]) * (rect.hi[1] - rect.lo[1]) * HEIGHT;
    const v_both = try clippedArea(points, rect) * HEIGHT;
    const close = oracle.IDENTITY_CLOSE * (v_prism + v_box) + tol.xsect * 2 * (rect.hi[0] - rect.lo[0] + rect.hi[1] - rect.lo[1]) * HEIGHT;
    const got_prism = try oracle.solidVolume(first, &diag);
    errdefer std.debug.print("the prism: volume {d}, want {d}\n", .{ got_prism, v_prism });
    try testing.expectApproxEqAbs(v_prism, got_prism, oracle.IDENTITY_CLOSE * v_prism);
    for (oracle.OPS, [3]f64{ v_prism + v_box - v_both, v_both, v_prism - v_both }) |op, want| {
        var result = pipeline.boolean(talloc.allocator(), first, &box, op, .{}, &diag, null) catch |err| {
            try oracle.clean(err);
            continue;
        };
        defer result.deinit();
        const got = try oracle.solidVolume(&result, &diag);
        errdefer std.debug.print("the first step's {t}: volume {d}, want {d}\n", .{ op, got, want });
        try testing.expectApproxEqAbs(want, got, close);
    }
}

/// Whether a moved step's outcome is its base's (in place, or far out): a mirror rounds
/// nothing, so exactly; a turn rounds every coordinate, so a distance at the band's edge
/// may round into it (D27) and refuse where the base was made (`fuzz_finds_test`'s
/// `expectMovedAlike`).
fn movedAlike(move: test_moves.Move, base: Outcome, moved: Outcome) bool {
    return std.meta.eql(base, moved) or (move.turned and moved == .refused);
}

/// The case through every oracle, what it finds counted in `failures`: the prism and each
/// step's kept operation in place made or refused as `expected` has it, and the chain
/// alike under the moves.
fn runCase(expected: Expected, failures: *Failures) !void {
    const case = expected.case;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first = prism(case.shape, &diag) catch |err| {
        try oracle.clean(err);
        const code = diag.first().?.code;
        if (expected.prism != code) failures.add(case, "the prism refused {t}, expected {?t}", .{ code, expected.prism });
        return;
    };
    defer first.deinit();
    if (expected.prism) |code| failures.add(case, "the prism made, expected refused {t}", .{code});
    const chain = chainOf(case.kind, case.shape);
    expectFirstVolumes(&first, case.shape, chain[0].rect) catch |err| failures.add(case, "the first step's volumes: {t}", .{err});
    var others: [STEPS]Body = undefined;
    var built: usize = 0;
    defer for (others[0..built]) |*b| b.deinit();
    var ops: [STEPS]Op = undefined;
    for (chain, &others, &ops) |step, *other, *op| {
        other.* = try flushBox(step.rect);
        built += 1;
        op.* = step.op;
    }
    // In place, step by step through the solids oracles
    var base: ChainOutcomes = @splat(null);
    var made_steps: [STEPS]oracle.Step = undefined;
    var made: usize = 0;
    var current = try first.clone(talloc.allocator());
    defer current.deinit();
    for (&others, ops, 0..) |*other, op, k| {
        base[k] = stepInPlace(&current, other) catch |err| {
            failures.add(case, "step {d} in place: {t}", .{ k, err });
            return;
        };
        const kept = base[k].?[std.mem.indexOfScalar(Op, &oracle.OPS, op).?][0];
        const want: ?diagnostics.Code = if (expected.refused) |r| (if (r.step == k) r.code else null) else null;
        const got: ?diagnostics.Code = if (kept == .refused) kept.refused else null;
        if (want != got) failures.add(case, "step {d}'s {t} in place: {f}, expected {?t}", .{ k, op, kept, want });
        if (kept == .refused) break;
        var next = try helpers.sound(&current, other, op);
        std.mem.swap(Body, &current, &next);
        next.deinit();
        made_steps[made] = .{ .other = other.*, .op = op };
        made += 1;
    }
    oracle.expectMirrored(&first, made_steps[0..made], &current, REACH, &diag) catch |err| failures.add(case, "mirrored: {t}", .{err});
    // Under the moves, compared with in place or far out
    var far: ChainOutcomes = undefined;
    for (test_moves.MOVES[1..], 1..) |move, m| {
        const reach = vec.length(move.affine.point(vec.ZERO3)) + REACH;
        oracle.expectMovedWhole(&first, made_steps[0..made], &current, &move.affine, reach, &diag) catch |err| failures.add(case, "moved whole, {s}: {t}", .{ move.name, err });
        const got = movedChain(&first, &others, &ops, &move.affine) catch |err| {
            failures.add(case, "{s}: {t}", .{ move.name, err });
            continue;
        };
        if (m == test_moves.FAR_BASE) {
            far = got;
            continue;
        }
        const want = if (move.base == 0) base else far;
        for (want, got, 0..) |w_step, g_step, k| {
            const w = w_step orelse break;
            const g = g_step orelse {
                failures.add(case, "{s}: step {d} not reached", .{ move.name, k });
                break;
            };
            for (w, g, oracle.OPS) |w_op, g_op, op| for (w_op, g_op, 0..) |x, y, swapped| {
                if (!movedAlike(move, x, y)) failures.add(case, "{s}: step {d}'s {t}{s}: {f}, unmoved {f}", .{ move.name, k, op, if (swapped == 1) " the other way round" else "", y, x });
            };
        }
    }
}

test "n-gon prisms: the crossover, 2π/n against the angular tolerance" {
    for ([_]u32{ CROSSOVER_SIDES, CROSSOVER_SIDES + 1 }) |n| {
        const turn = 2 * std.math.pi / @as(f64, @floatFromInt(n));
        const same = tol.sameDirection(.{ 1, 0, 0 }, .{ @cos(turn), @sin(turn), 0 });
        try testing.expectEqual(n > CROSSOVER_SIDES, same);
    }
}

/// A case and what its chain does in place: the prism refused with `prism`'s code (the
/// sketch's, alike in every frame), or the step `refused` names refused with its code, the
/// steps before it made; neither, all four made.
const Expected = struct {
    case: Case,
    prism: ?diagnostics.Code = null,
    refused: ?struct { step: u32, code: diagnostics.Code } = null,
    /// In the fast tier.
    fast: bool = false,
};

fn teeth(n: u32, r: f64) Expected {
    return .{ .case = .{ .kind = .teeth, .shape = .{ .n = n, .r = r } } };
}

fn flats(n: u32, r: f64) Expected {
    return .{ .case = .{ .kind = .flats, .shape = .{ .n = n, .r = r } } };
}

/// `e` with its prism refused `code`.
fn prismRefused(e: Expected, code: diagnostics.Code) Expected {
    var out = e;
    out.prism = code;
    return out;
}

/// `e` with its chain's step `step` refused `code`.
fn refusedAt(e: Expected, step: u32, code: diagnostics.Code) Expected {
    var out = e;
    out.refused = .{ .step = step, .code = code };
    return out;
}

fn fast(e: Expected) Expected {
    var out = e;
    out.fast = true;
    return out;
}

/// Every case of the sweep (`SWEEP_SIDES` × `SWEEP_RADII`, both chains) and what it does
/// in place. A sketch of n > 444 sides at radius 0.1 has every corner within the zone of
/// its neighbours' line (0.1·(1 − cos 2π/n) < 1e-5) and its sides within the angle: its
/// sides merge into runs that tie either way, refused `at_tolerance` (find ik's rule) in
/// every frame. The second flat block, along side 0 past the first, has an edge within
/// reach of the first block's face and of the sides turning away from it, which face apart
/// across the crevice between them: within the angular tolerance at n > 444, refused, at
/// n ≤ 444 a wedge, made. At radius 0.1 a corner two sides along lies an intersection
/// tolerance from the first block's face, and on the 400- and 444-gons of radius 1 the flat
/// cut leaves two features as near: the next step refuses that operand.
const CASES = [_]Expected{
    teeth(400, 0.1),                                    teeth(400, 0.2),                                    teeth(400, 1),                                          teeth(400, 5),
    teeth(443, 0.1),                                    teeth(443, 0.2),                                    teeth(443, 1),                                          teeth(443, 5),
    teeth(444, 0.1),                                    teeth(444, 0.2),                                    teeth(444, 1),                                          teeth(444, 5),
    prismRefused(teeth(445, 0.1), .at_tolerance),       teeth(445, 0.2),                                    fast(teeth(445, 1)),                                    teeth(445, 5),
    prismRefused(teeth(446, 0.1), .at_tolerance),       teeth(446, 0.2),                                    teeth(446, 1),                                          teeth(446, 5),
    prismRefused(teeth(500, 0.1), .at_tolerance),       teeth(500, 0.2),                                    teeth(500, 1),                                          teeth(500, 5),
    refusedAt(flats(400, 0.1), 1, .below_feature_size), flats(400, 0.2),                                    refusedAt(flats(400, 1), 3, .below_feature_size),       flats(400, 5),
    refusedAt(flats(443, 0.1), 1, .below_feature_size), flats(443, 0.2),                                    flats(443, 1),                                          flats(443, 5),
    refusedAt(flats(444, 0.1), 1, .below_feature_size), fast(flats(444, 0.2)),                              refusedAt(flats(444, 1), 3, .below_feature_size),       flats(444, 5),
    prismRefused(flats(445, 0.1), .at_tolerance),       refusedAt(flats(445, 0.2), 1, .below_feature_size), fast(refusedAt(flats(445, 1), 1, .below_feature_size)), refusedAt(flats(445, 5), 1, .below_feature_size),
    prismRefused(flats(446, 0.1), .at_tolerance),       refusedAt(flats(446, 0.2), 1, .below_feature_size), refusedAt(flats(446, 1), 1, .below_feature_size),       refusedAt(flats(446, 5), 1, .below_feature_size),
    prismRefused(flats(500, 0.1), .at_tolerance),       refusedAt(flats(500, 0.2), 1, .below_feature_size), refusedAt(flats(500, 1), 1, .below_feature_size),       refusedAt(flats(500, 5), 1, .below_feature_size),
};

test "edge matrix, fine n-gon prisms: teeth and flat blocks flush with a 400- to 500-gon prism, chained, made or refused alike either way round, mirrored, turned and far out" {
    talloc.begin();
    defer talloc.end();
    var failures: Failures = .{};
    for (CASES) |expected| {
        if (FULL or expected.fast) try runCase(expected, &failures);
    }
    try testing.expectEqual(0, failures.count);
}

test "n-gon prisms: the sweep's cases are its sides by its radii, both chains" {
    try testing.expectEqual(2 * SWEEP_SIDES.len * SWEEP_RADII.len, CASES.len);
    for (CASES, 0..) |e, i| {
        try testing.expectEqual(@as(Kind, @fromBackingInt(@intCast(i / (SWEEP_SIDES.len * SWEEP_RADII.len)))), e.case.kind);
        try testing.expectEqual(SWEEP_SIDES[i / SWEEP_RADII.len % SWEEP_SIDES.len], e.case.shape.n);
        try testing.expectEqual(SWEEP_RADII[i % SWEEP_RADII.len], e.case.shape.r);
    }
}
