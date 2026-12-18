//! Tests for the open items of the read-only inventory of 2026-12-16 (readers of merged
//! geometry and `canonical.largestBand` uses, backups/locus-plan/audits/
//! inventory-2026-12-16-merged-readers.md). Each states its input, the frames and orders
//! it is asked in, and what it comes to. Items 2 and 4b reproduced as over-refusals;
//! item 2 was fixed at its owner (`pipeline.Provenance.brought` reads a foot as the paves
//! do, `in_face.placeWithin`), and item 4b's refusal was found to be the placement's
//! (D27) on a choice the tie rule (D28) makes, kept and pinned. Items 1, 3 and 4a did
//! not reproduce and are kept as coverage.

const std = @import("std");
const testing = std.testing;
const talloc = @import("test_alloc.zig");
const vec = @import("math/vec.zig");
const tolerance = @import("tolerance.zig");
const canonical = @import("geometry/canonical.zig");
const intern_set = @import("spatial/intern_set.zig");
const curves = @import("geometry/curves.zig");
const Vec3 = vec.Vec3;
const mat = @import("math/mat.zig");
const test_moves = @import("test_moves.zig");

const tol = tolerance.Tolerance.fromZone(1e-5);

// --- Item 4b: intern_set.zig `decideGroup`, a refusal beside a tie to `largestBand` ---

/// Item 4b's frames besides `test_moves.MOVES`: turned 0.3 rad about z (rounding every
/// coordinate), in place and far out.
const LINE_TURN: f64 = 0.3;
/// How far the clearly holding member's line lies inside the zone (its stray `zone − δ`),
/// against the other member's at the zone: from well under `largestBand` (1.42e-7 at a
/// zone of 1e-5 and the tests' scale guard) to past it, clear of it by more than the
/// far frames' rounding (4e-9 at 3e5).
const LINE_DELTAS = [_]f64{ 1e-9, 1e-8, 3e-8, 1e-7, 1.3e-7, 1.6e-7, 2e-7, 3e-7 };
/// How far the other member's stray lies from the zone either side of it, clearly in
/// every frame: inside (it holds the group) or outside (it does not).
const LINE_ASIDE: f64 = 2e-8;

/// The frames item 4b is asked in: `test_moves.MOVES` and the 0.3 rad turn in place and
/// far out.
const LINE_FRAMES = test_moves.MOVES.len + 2;

/// Whether item 4b's `frame` is far out.
fn lineFar(frame: usize) bool {
    return if (frame < test_moves.MOVES.len) test_moves.MOVES[frame].base != 0 else frame == test_moves.MOVES.len + 1;
}

fn linePoint(p: Vec3, frame: usize) Vec3 {
    if (frame < test_moves.MOVES.len) return test_moves.MOVES[frame].affine.point(p);
    const q: Vec3 = .{ @cos(LINE_TURN) * p[0] - @sin(LINE_TURN) * p[1], @sin(LINE_TURN) * p[0] + @cos(LINE_TURN) * p[1], p[2] };
    return if (frame == test_moves.MOVES.len) q else vec.add(q, test_moves.FAR);
}

/// Two pieces: A along y = 0 from x = 0 to 1, B from (2, (zone + δ + 2e)/3) to
/// (3, zone + e). A's own line holds B's far end `e` off the zone (at the tolerance to
/// rounding, D27, for e = 0); B's own line holds A's ends within `zone − δ` (A's start,
/// 3·y(2) − 2·y(3) below it), whatever `e`. B's record holds A clearly, so the two are
/// linked and B's line holds the group nearest.
fn tiePieces(delta: f64, e: f64, frame: usize) [2]intern_set.Piece {
    const z = tol.zone;
    const base = [2]intern_set.Piece{
        .{ .{ 0, 0, 0 }, .{ 1, 0, 0 } },
        .{ .{ 2, (z + delta + 2 * e) / 3, 0 }, .{ 3, z + e, 0 } },
    };
    var out: [2]intern_set.Piece = undefined;
    for (&out, base) |*o, b| for (o, b) |*end, q| {
        end.* = linePoint(q, frame);
    };
    return out;
}

/// What the interner made of item 4b's pieces: refused (`error.AtTolerance`), each piece
/// its own line, or one line for both, its direction moved back in place (the way of
/// increasing x).
const Tie = union(enum) {
    refused,
    separate,
    one: Vec3,

    /// Whether `x` and `y` are one outcome, one line's directions within `close`.
    fn alike(x: Tie, y: Tie, close: f64) bool {
        return switch (x) {
            .refused => y == .refused,
            .separate => y == .separate,
            .one => |d| y == .one and vec.distance(d, y.one) <= close,
        };
    }
};

/// How close two directions of one decided line are in two frames, or a slope to its
/// value: the far frames' rounding of a unit direction, many times over (the tie's line
/// and the nearest's differ by about the zone over the group's length, 3e-6).
const LINE_DIRECTION_CLOSE: f64 = 1e-9;

/// Item 4b's pieces in `frame` decided, the same in either order and each piece either
/// way.
fn tieOutcome(pieces: [2]intern_set.Piece, frame: usize) !Tie {
    var first: ?Tie = null;
    for ([_][2]usize{ .{ 0, 1 }, .{ 1, 0 } }) |order| for ([_]bool{ false, true }) |backwards| {
        var given: [2]intern_set.Piece = undefined;
        for (order, &given) |k, *g| g.* = if (backwards) .{ pieces[k][1], pieces[k][0] } else pieces[k];
        var lines: intern_set.Decided(curves.Line) = .{};
        defer lines.deinit(talloc.allocator());
        const got: Tie = if (intern_set.lines(talloc.allocator(), tol, &given, &lines)) blk: {
            if (lines.of.items[0] != lines.of.items[1]) break :blk .separate;
            const r = lines.records.items[lines.of.items[0]].d;
            const d: Vec3 = if (frame < test_moves.MOVES.len) mat.apply3(&mat.inverse3(&test_moves.MOVES[frame].affine.linear).?, r) else .{ @cos(LINE_TURN) * r[0] + @sin(LINE_TURN) * r[1], -@sin(LINE_TURN) * r[0] + @cos(LINE_TURN) * r[1], r[2] };
            break :blk .{ .one = if (d[0] < 0) vec.scale(d, -1) else d };
        } else |err| switch (err) {
            error.AtTolerance => .refused,
            else => return err,
        };
        if (first) |f| try testing.expect(f.alike(got, LINE_DIRECTION_CLOSE)) else first = got;
    };
    return first.?;
}

/// That `tie` is one line, its slope in place `slope`.
fn expectSlope(tie: Tie, slope: f64) !void {
    try testing.expect(tie == .one);
    try testing.expectApproxEqAbs(slope, tie.one[1] / tie.one[0], LINE_DIRECTION_CLOSE);
}

test "Item 4b (intern_set.zig decideGroup): a member's line at the zone to rounding, its stray as near as another's to largestBand, is refused, because which line the group takes hangs on it; clearly inside the zone the tie's line is made, outside it the nearest's" {
    // A member's record holding the group at the zone to rounding (D27's band at the
    // placement, 4e-14 in place) is refused where it may lie as near as the nearest
    // member's: within `largestBand` of it the tie rule (`canonical.nearestLine`, D28)
    // would take the two as a tie and the group the tie's line through its ends, apart
    // the nearest's own line. The refusal is the placement's (the member's comparison at
    // the zone); largestBand only says the choice depends on it. Asked: δ over 1e-9 to
    // 3e-7, the member e = 0 at the zone, −2e-8 inside it and +2e-8 outside it, in every
    // move (turned, mirrored, far out), turned 0.3 rad in place and far out, both orders
    // and each piece either way. Far out (3e5) the placement's band is 4.3e-9, so there
    // δ = 1e-9 holds the nearest member at the zone to rounding too, and is refused.
    talloc.begin();
    defer talloc.end();
    const band = canonical.largestBand(tol);
    const far_band = canonical.roundingAt(canonical.magnitude(&.{vec.add(test_moves.FAR, .{ 3, 0, 0 })}));
    for (LINE_DELTAS) |delta| {
        var at: [3]Tie = undefined;
        for ([_]f64{ 0, -LINE_ASIDE, LINE_ASIDE }, &at) |e, *got| {
            got.* = try tieOutcome(tiePieces(delta, e, 0), 0);
            for (1..LINE_FRAMES) |frame| {
                errdefer std.debug.print("δ {e}, e {e}, frame {d}: in place {any}, moved {any}\n", .{ delta, e, frame, got.*, tieOutcome(tiePieces(delta, e, frame), frame) });
                const moved_tie = try tieOutcome(tiePieces(delta, e, frame), frame);
                // Far out, a stray within the far placement's band of the zone is at the
                // tolerance there (D27): refused far out, made in place
                if (moved_tie == .refused and delta <= far_band and lineFar(frame)) continue;
                try testing.expect(got.alike(moved_tie, LINE_DIRECTION_CLOSE));
            }
        }
        errdefer std.debug.print("δ {e} (largestBand {e}): {any}\n", .{ delta, band, at });
        // The member at the zone (e = 0): refused within the band, else the nearest's
        // line. Inside it (−2e-8): its stray and the nearest's a tie within the band, the
        // tie's line through the group's ends, else the nearest's. Outside it: the
        // nearest's, the only member holding the group.
        const z = tol.zone;
        if (delta <= band) try testing.expect(at[0] == .refused) else try expectSlope(at[0], (2 * z - delta) / 3);
        if (@abs(delta - LINE_ASIDE) <= band) try expectSlope(at[1], (z - LINE_ASIDE) / 3) else try expectSlope(at[1], (2 * z - LINE_ASIDE - delta) / 3);
        try expectSlope(at[2], (2 * z + LINE_ASIDE - delta) / 3);
    }
}

// --- The solids probes' harness ---

const diagnostics = @import("diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const Body = @import("topology/body.zig").Body;
const transform = @import("construct/transform.zig");
const Affine = mat.Affine;
const mass = @import("measure/mass.zig");
const pipeline = @import("boolean/pipeline.zig");
const oracle = @import("boolean/oracle_test.zig");
const test_renumber = @import("test_renumber.zig");
const fuzz = @import("fuzz_test.zig");
const solid_hull = @import("construct/hull.zig");

const MOVES = test_moves.MOVES;
/// The six operations asked: the union, the intersection and the difference, each either
/// way round.
const CASES = [6]struct { op: pipeline.Op, swapped: bool }{
    .{ .op = .@"union", .swapped = false },     .{ .op = .@"union", .swapped = true },
    .{ .op = .intersection, .swapped = false }, .{ .op = .intersection, .swapped = true },
    .{ .op = .difference, .swapped = false },   .{ .op = .difference, .swapped = true },
};
const RENUMBER_SEEDS = [_]u64{ 1, 2, 3 };

/// What a boolean came to: made (its counts and volume) and sound by the solids oracle
/// (`oracle.expectSolid`); made but failing it (`invalid`); refused by design; or failed
/// (`IntersectionFailed`, `NotValid`: never by design).
const Outcome = union(enum) {
    made: struct { counts: Body.Counts, volume: f64 },
    invalid: anyerror,
    refused: diagnostics.Code,
    failed: anyerror,

    fn alike(x: Outcome, y: Outcome, close: f64) bool {
        return switch (x) {
            .made => |m| y == .made and std.meta.eql(m.counts, y.made.counts) and @abs(m.volume - y.made.volume) <= close,
            .invalid => y == .invalid,
            .refused => |c| y == .refused and y.refused == c,
            .failed => |e| y == .failed and y.failed == e,
        };
    }

    pub fn format(self: Outcome, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (self) {
            .made => |m| try w.print("made(v{d} e{d} f{d} s{d}, vol {d:.9})", .{ m.counts.vertices, m.counts.edges, m.counts.faces, m.counts.shells, m.volume }),
            .invalid => |e| try w.print("INVALID({t})", .{e}),
            .refused => |c| try w.print("refused({t})", .{c}),
            .failed => |e| try w.print("FAILED({t})", .{e}),
        }
    }
};

/// Whether `outcomeOf` prints each refusal's finding (the scans').
var verbose = false;

fn outcomeOf(a: *const Body, b: *const Body, op: pipeline.Op) !Outcome {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var result = pipeline.boolean(talloc.allocator(), a, b, op, .{}, &diag, null) catch |err| switch (err) {
        error.OutOfMemory => return err,
        error.NotValid, error.IntersectionFailed => return .{ .failed = err },
        else => {
            if (verbose) std.debug.print("    refusal: {f}\n", .{diag});
            return .{ .refused = diag.first().?.code };
        },
    };
    defer result.deinit();
    oracle.expectSolid(&result, &diag) catch |err| return .{ .invalid = err };
    const m = mass.mass(&result, .{}, &diag) catch |err| return .{ .invalid = err };
    return .{ .made = .{ .counts = result.counts(), .volume = m.volume } };
}

/// The six operations of `a` and `b` (`CASES`).
fn outcomesOf(a: *const Body, b: *const Body) ![CASES.len]Outcome {
    var out: [CASES.len]Outcome = undefined;
    for (CASES, &out) |c, *o| o.* = if (c.swapped) try outcomeOf(b, a, c.op) else try outcomeOf(a, b, c.op);
    return out;
}

/// A probe's table: the six operations under every move (`test_moves.MOVES`), and in place
/// renumbered by each of `RENUMBER_SEEDS`.
const Table = struct {
    moved: [MOVES.len][CASES.len]Outcome,
    renumbered: [RENUMBER_SEEDS.len][CASES.len]Outcome,

    /// Whether any operation in any frame failed or was made invalid.
    fn unsound(t: *const Table) bool {
        for (t.moved) |row| for (row) |o| if (o == .failed or o == .invalid) return true;
        for (t.renumbered) |row| for (row) |o| if (o == .failed or o == .invalid) return true;
        return false;
    }

    /// Whether the union or the intersection differs either way round, in any frame.
    fn orderDependent(t: *const Table, close: f64) bool {
        for (t.moved) |row| {
            if (!row[0].alike(row[1], close) or !row[2].alike(row[3], close)) return true;
        }
        return false;
    }

    /// Whether a mirror (rounding nothing) or a renumbering differs from its base.
    fn mirrorDependent(t: *const Table, close: f64) bool {
        for (t.moved, 0..) |row, m| {
            if (!MOVES[m].mirrored or MOVES[m].turned) continue;
            for (row, t.moved[MOVES[m].base]) |o, base| if (!o.alike(base, close)) return true;
        }
        for (t.renumbered) |row| for (row, t.moved[0]) |o, base| if (!o.alike(base, close)) return true;
        return false;
    }

    /// Whether far out or turned differs from in place, made against refused or made
    /// otherwise (a refusal at the tolerance where in place made is D27's, flagged too).
    fn frameDependent(t: *const Table, close: f64) bool {
        for (t.moved[1..]) |row| for (row, t.moved[0]) |o, base| if (!o.alike(base, close)) return true;
        return false;
    }

    fn print(t: *const Table, label: []const u8) void {
        std.debug.print("{s}\n", .{label});
        for (t.moved, 0..) |row, m| std.debug.print("  {s}: U {f} | U' {f} | I {f} | I' {f} | D {f} | D' {f}\n", .{ MOVES[m].name, row[0], row[1], row[2], row[3], row[4], row[5] });
        for (t.renumbered, 0..) |row, s| std.debug.print("  renumbered {d}: U {f} | U' {f} | I {f} | I' {f} | D {f} | D' {f}\n", .{ RENUMBER_SEEDS[s], row[0], row[1], row[2], row[3], row[4], row[5] });
    }
};

/// The probe's table for the operands `build` makes in each move's frame.
fn tableOf(ctx: anytype, comptime build: fn (@TypeOf(ctx), *const Affine, *Diagnostics) anyerror![2]Body) !Table {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var t: Table = undefined;
    for (MOVES, 0..) |move, m| {
        var solids = try build(ctx, &move.affine, &diag);
        defer for (&solids) |*s| s.deinit();
        t.moved[m] = try outcomesOf(&solids[0], &solids[1]);
        if (m != 0) continue;
        for (RENUMBER_SEEDS, 0..) |seed, s| {
            var ra = try test_renumber.renumberedChecked(&solids[0], seed, .geometric);
            defer ra.deinit();
            var rb = try test_renumber.renumberedChecked(&solids[1], seed +% 1, .geometric);
            defer rb.deinit();
            t.renumbered[s] = try outcomesOf(&ra, &rb);
        }
    }
    return t;
}

fn boxAt(lo: Vec3, hi: Vec3, diag: *Diagnostics) !Body {
    return fuzz.boxFrom(lo, hi, tol, diag);
}

fn moved(body: *const Body, move: *const Affine, diag: *Diagnostics) !Body {
    return transform.transform(talloc.allocator(), body, move, .{}, diag);
}

// --- Item 2: `Provenance.brought` against the merged fragments ---

const pipeline_tests = @import("boolean/pipeline_test.zig");

/// Item 2's case: A, the box [0, 4]² × [0, 1], its top F; B, the union of a box whose top G
/// (z = 1 + d) lies beside F's corner (4, 4), its corner W at (4 + ε, 4 + ε) within the
/// tolerance of F's, and a block apart from it over x ≥ 4 + s, y in [3.5, 3.9], its bottom
/// at 1 + h. F and G are one coplanar group (their corners merged); G, the larger, gives its
/// plane, moving F up by d. The block's bottom edge x = 4 + s lies h over F's own plane
/// (beyond reach) and h − d over G's (within it), its foot s outside F's own edge x = 4,
/// inside the merged strip when s is under F's merged corner's offset there.
const Item2 = struct { eps: f64, d: f64, s: f64, h: f64, y0: f64 = 3.5 };

fn item2Operands(c: Item2, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var a = try boxAt(.{ 0, 0, 0 }, .{ 4, 4, 1 }, diag);
    defer a.deinit();
    var g = try boxAt(.{ 4 + c.eps, 4 + c.eps, 0.5 }, .{ 12, 12, 1 + c.d }, diag);
    defer g.deinit();
    var block = try boxAt(.{ 4 + c.s, c.y0, 1 + c.h }, .{ 5, c.y0 + 0.1, 2 }, diag);
    defer block.deinit();
    var b = try pipeline_tests.sound(&g, &block, .@"union");
    defer b.deinit();
    var ma = try moved(&a, move, diag);
    errdefer ma.deinit();
    return .{ ma, try moved(&b, move, diag) };
}

// --- Item 1: `pave.Filler.feetIn` / `flatTriangles` (pave.zig:2437, :4046) against `ringHolds` ---

const primitives = @import("construct/primitives.zig");
const sweep = @import("construct/sweep.zig");
const Vec2 = vec.Vec2;

/// Item 1's case: a plate `xsects` intersection tolerances thick (its top and bottom a pair
/// facing apart within reach, as `reachesBoth` asks) over the pentagon (0, 0), (4, 0),
/// (4, 4), E = (2, 4 + t), (0, 4): E lies t off the line of its neighbours, so the top's
/// triangle C E D is t thin. A box over [2, 3] × [4 + t − 2m, 5] standing on the plate's
/// top, its corner 2m from E across the line C D: E merges with it at about 4 + t − m,
/// across the line when m > t, and the own triangle C E D folds.
const Item1 = struct { t: f64, m: f64, xsects: f64 = 2.1, box_z: f64 = 0 };

fn item1Operands(c: Item1, move: *const Affine, diag: *Diagnostics) ![2]Body {
    const thick = c.xsects * tol.xsect;
    const outline = [_]Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 2, 4 + c.t }, .{ 0, 4 } };
    var sheet = try primitives.polygon(talloc.allocator(), tol, &outline, diag);
    defer sheet.deinit();
    var plate = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, thick }, .{}, diag);
    defer plate.deinit();
    var box = try boxAt(.{ 2, 4 + c.t - 2 * c.m, thick + c.box_z }, .{ 3, 5, 1 }, diag);
    defer box.deinit();
    var a = try moved(&plate, move, diag);
    errdefer a.deinit();
    return .{ a, try moved(&box, move, diag) };
}

// --- Item 3: the overlay's `areaTerm` (overlay.zig:2690) against order and nesting ---

const overlay_mod = @import("sketch/overlay.zig");
const test_helpers = @import("test_helpers.zig");
const InputEdge = overlay_mod.InputEdge;

/// The piece from `p` to `q` bowing `bulge` from its chord, to its left for a positive
/// bulge (into a counter-clockwise ring), to its right for a negative one; straight for 0.
fn bowed(p: Vec2, q: Vec2, bulge: f64) InputEdge {
    if (bulge == 0) return .{ .a = p, .b = q };
    const d = vec.sub2(q, p);
    const c = vec.length2(d);
    const left: Vec2 = .{ -d[1] / c, d[0] / c };
    const b = @abs(bulge);
    const r = (c * c / 4 + b * b) / (2 * b);
    const mid = vec.scale2(vec.add2(p, q), 0.5);
    const side: f64 = if (bulge > 0) -1 else 1;
    return .{ .a = p, .b = q, .arc = .{ .c = vec.addScaled2(mid, left, side * (r - b)), .r = r, .ccw = bulge < 0 } };
}

/// Item 3's cycle: the thin triangle A (0, 0), B (L, 0), C (L/2, h), counter-clockwise, its
/// sides bowing `bulges` (in zones; positive into the triangle) from their chords, every
/// piece within the zone of its chord. With h a few zones and the bulges near the zone the
/// chord triangle's area L·h/2 and the arcs' segments (2/3·L·bulge each) are alike, so the
/// cycle's area by its arcs (`areaTerm`) and by its chords may have opposite signs. With
/// `framed`, a second input's square about it, so the cycle nests in a face.
const Item3 = struct { length: f64, h_zones: f64, bulges: [3]f64, framed: bool };

const ITEM3_TURNS = [_]f64{ 0, std.math.pi / 12.0, 1 };
const ITEM3_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } };
const ITEM3_SEEDS = [_]u64{ 1, 2, 3 };

fn item3Edges(c: Item3, mirrored: bool, turn: f64, at: Vec2, ring: *[3]InputEdge, frame: *[4]InputEdge) [2][]const InputEdge {
    const z = tol.zone;
    const corners = [3]Vec2{ .{ 0, 0 }, .{ c.length, 0 }, .{ c.length / 2, c.h_zones * z } };
    const rot: Vec2 = .{ @cos(turn), @sin(turn) };
    const place = struct {
        fn point(p: Vec2, m: bool, r: Vec2, s: Vec2) Vec2 {
            return test_helpers.movedPoint(if (m) .{ -p[0], p[1] } else p, r, s);
        }
    };
    for (0..3) |i| {
        const e = bowed(corners[i], corners[(i + 1) % 3], c.bulges[i] * z);
        var placed: InputEdge = .{ .a = place.point(e.a, mirrored, rot, at), .b = place.point(e.b, mirrored, rot, at) };
        if (e.arc) |arc| placed.arc = .{ .c = place.point(arc.c, mirrored, rot, at), .r = arc.r, .ccw = arc.ccw != mirrored };
        // Mirrored, the ring runs clockwise: reversed to keep its region to the left
        ring[i] = placed;
    }
    if (mirrored) {
        const given = ring.*;
        for (0..3) |i| {
            const g = given[2 - i];
            ring[i] = .{ .a = g.b, .b = g.a };
            if (g.arc) |arc| ring[i].arc = .{ .c = arc.c, .r = arc.r, .ccw = !arc.ccw };
        }
    }
    const sq = [4]Vec2{ .{ -1, -1 }, .{ c.length + 1, -1 }, .{ c.length + 1, 1 }, .{ -1, 1 } };
    var fp: [4]Vec2 = undefined;
    for (sq, &fp) |p, *q| q.* = place.point(p, mirrored, rot, at);
    for (0..4) |i| frame[i] = if (mirrored) .{ .a = fp[(i + 1) % 4], .b = fp[i] } else .{ .a = fp[i], .b = fp[(i + 1) % 4] };
    return .{ ring, frame };
}

/// The overlay of item 3's case in one frame, through the overlay oracles; its counts, or
/// null where refused (by design: `oracle.clean`).
fn item3Counts(c: Item3, mirrored: bool, turn: f64, at: Vec2) !?[3]usize {
    var ring: [3]InputEdge = undefined;
    var frame: [4]InputEdge = undefined;
    const both = item3Edges(c, mirrored, turn, at, &ring, &frame);
    const inputs: []const []const InputEdge = if (c.framed) &both else both[0..1];
    var o = overlay_mod.Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    var own_area: [2]f64 = @splat(0);
    var perimeter: [2]f64 = @splat(0);
    for (inputs, 0..) |edges_k, k| {
        _ = try o.addInput();
        for (edges_k) |e| {
            try o.addEdge(e);
            own_area[k] += fuzz.greenTerm(e, edges_k[0].a) / 2;
            perimeter[k] += fuzz.edgeLength(e);
        }
    }
    o.run() catch |err| {
        try oracle.clean(err);
        for (ITEM3_SEEDS) |seed| try oracle.expectReorderedArrangement(tol, 0, inputs, null, err, seed);
        return null;
    };
    try fuzz.expectWeighed(&o, own_area[0..inputs.len], perimeter[0..inputs.len]);
    try fuzz.expectLabels(&o, inputs);
    for (ITEM3_SEEDS) |seed| try oracle.expectReorderedArrangement(tol, 0, inputs, &o, null, seed);
    return .{ o.points.items.len, o.edges.items.len, o.faces.items.len };
}

/// Item 3's case in every frame: the in-place counts (null: refused), failing where any
/// frame differs from in place or an oracle fails.
fn item3Outcome(c: Item3) !?[3]usize {
    const base = try item3Counts(c, false, 0, .{ 0, 0 });
    for ([_]bool{ false, true }) |mirrored| for (ITEM3_TURNS) |turn| for (ITEM3_SHIFTS) |at| {
        errdefer std.debug.print("item 3 {any}: mirrored {}, turned {d}, at {any}\n", .{ c, mirrored, turn, at });
        const got = try item3Counts(c, mirrored, turn, at);
        try testing.expectEqual(base == null, got == null);
        if (base) |b| try testing.expectEqual(b[1..].*, got.?[1..].*);
    };
    return base;
}

/// Item 2's family: the block's edge `s` from F's own edge, across the strip F's merged
/// fragment reaches past it (to 7.3e-7 at the block) and on to past the reach of F's
/// boundary, with how the union comes out: made with F's plane (F's top kept at z = 1:
/// pressed), refused at the reach to rounding (D27), or made with G's plane (F moved up by
/// d: the block beside the face). F's boundary is read as the paves read it, through its
/// edges' merged ends (`pave.Paves.boundaryOf`, the audit of 2026-12-18, A2): F's edge
/// x = 4 runs from (4, 0, 1) to the corner merged with W, (4 + ε/2, 4 + ε/2, 1 + d/2), and
/// carries that vertex's gap, 7.79e-6 (half the distance between F's corner and W), so its
/// reach of the block's corner (no gap) is the tolerance and that gap, 2.78e-5, from the
/// merged segment 7.1e-7 out and 3.6e-6 up at y = 1.9: `ITEM2_AT_REACH` from F's own edge,
/// found by bisection (the band in place 2.82900913384232e-5 to 2.829009168214824e-5, its
/// middle). Read by F's own edge, without the merged corner, the reach was 2e-5 exactly.
const ITEM2_BASE: Item2 = .{ .eps = 3e-6, .d = 1.5e-5, .s = 0, .h = 3.3e-5, .y0 = 1.9 };
const ITEM2_AT_REACH: f64 = 2.829009151e-5;
const ITEM2_FAMILY = [_]struct { s: f64, union_is: enum { pressed, at_tolerance, moved } }{
    .{ .s = -3e-7, .union_is = .pressed },
    .{ .s = 0, .union_is = .pressed },
    .{ .s = 1e-9, .union_is = .pressed },
    .{ .s = 1e-7, .union_is = .pressed },
    .{ .s = 1.3e-7, .union_is = .pressed },
    .{ .s = 1.5e-7, .union_is = .pressed },
    .{ .s = 3e-7, .union_is = .pressed },
    .{ .s = 6.5e-7, .union_is = .pressed },
    .{ .s = 7e-7, .union_is = .pressed },
    .{ .s = 7.5e-7, .union_is = .pressed },
    .{ .s = 1e-6, .union_is = .pressed },
    .{ .s = 3e-6, .union_is = .pressed },
    .{ .s = 1e-5, .union_is = .pressed },
    .{ .s = 1.9e-5, .union_is = .pressed },
    .{ .s = 2e-5, .union_is = .pressed },
    .{ .s = 2.1e-5, .union_is = .pressed },
    .{ .s = 2.5e-5, .union_is = .pressed },
    .{ .s = 2.8e-5, .union_is = .pressed },
    .{ .s = ITEM2_AT_REACH, .union_is = .at_tolerance },
    .{ .s = 2.9e-5, .union_is = .moved },
    .{ .s = 3e-5, .union_is = .moved },
    .{ .s = 1e-4, .union_is = .moved },
};
/// The union's volume less the block's, with F kept (16 + G's box lowered to z = 1, its
/// corner merged with F's: 16 + 64·0.5) and with F moved (both up by d: 16·(1 + d) +
/// 64·(0.5 + d)), to the oracle's closeness.
const ITEM2_PRESSED_VOLUME: f64 = 48;
const ITEM2_MOVED_VOLUME: f64 = 48 + 80 * ITEM2_BASE.d;
const ITEM2_VOLUME_CLOSE: f64 = 1e-6;

/// The block's volume in item 2's case `c`.
fn item2Block(c: Item2) f64 {
    return (1 - c.s) * 0.1 * (1 - c.h);
}

test "Item 2 (pipeline.Provenance.brought): a feature whose foot lies in the strip a coplanar face's merged fragment reaches past its own edge is pressed by the group's plane as the paves place it, alike in every frame and order" {
    // A ∪ B as `Item2` builds them, the block's edge s outside F's own edge x = 4, every
    // operation in every move (turned, mirrored, far out) either way round and
    // renumbered. Before the fix, `brought` read the block's corner against F's own
    // edges to rounding: for 1.5e-7 ≤ s ≤ 7e-7 (outside F's own edge, inside the strip
    // F's merged fragment reaches past it, its corner merged with G's 1.5e-6 out) it was
    // apart, G's plane was taken unchecked, F moved up under the corner, and the result's
    // overlap rules refused the union below_feature_size in every frame. Now the foot is
    // placed as the paves place a point in a face (`in_face.placeWithin`): on F's
    // boundary within the intersection tolerance, so G's plane presses F and F's plane is
    // kept, up to the tolerance; at it to rounding refused (D27); past it, G's.
    talloc.begin();
    defer talloc.end();
    for (ITEM2_FAMILY) |case| {
        var c = ITEM2_BASE;
        c.s = case.s;
        const t = try tableOf(c, item2Operands);
        errdefer t.print("item 2");
        errdefer std.debug.print("s {e}\n", .{case.s});
        try testing.expect(!t.unsound());
        try testing.expect(!t.orderDependent(ITEM2_VOLUME_CLOSE));
        try testing.expect(!t.mirrorDependent(ITEM2_VOLUME_CLOSE));
        try testing.expect(!t.frameDependent(ITEM2_VOLUME_CLOSE));
        const u = t.moved[0][0];
        switch (case.union_is) {
            // The operations keeping F and G both (the union either way, B − A)
            .at_tolerance => for ([_]usize{ 0, 1, 5 }) |i| try testing.expectEqual(Outcome{ .refused = .at_tolerance }, t.moved[0][i]),
            .pressed => try testing.expectApproxEqAbs(ITEM2_PRESSED_VOLUME + item2Block(c), u.made.volume, ITEM2_VOLUME_CLOSE),
            .moved => try testing.expectApproxEqAbs(ITEM2_MOVED_VOLUME + item2Block(c), u.made.volume, ITEM2_VOLUME_CLOSE),
        }
    }
}

/// A tetrahedron its apex `apex` pointing down, its top at z = 2 behind it in x (toward
/// F's middle) and spread in y: the apex the only feature near the planes of item 2's
/// group.
fn tipAt(apex: Vec3, diag: *Diagnostics) !Body {
    const x = apex[0];
    const y = apex[1];
    const points = [_]Vec3{ apex, .{ x - 0.5, y - 0.25, 2 }, .{ x - 0.5, y + 0.25, 2 }, .{ x, y, 2 } };
    return solid_hull.hull(talloc.allocator(), tol, &points, diag);
}

/// The volume of `tipAt`'s tetrahedron at height `h` over z = 1.
fn tipVolume(h: f64) f64 {
    // Base the top triangle (0.5 by 0.5, area 0.125) and the apex under its corner
    return 0.125 * (1 - h) / 3;
}

/// Item 2 inside: as `Item2`, the block a tip (`tipAt`) whose apex lies `s` inside F's own
/// edge x = 4, y 1.95, h over F.
fn item2InsideOperands(c: Item2, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var a = try boxAt(.{ 0, 0, 0 }, .{ 4, 4, 1 }, diag);
    defer a.deinit();
    var g = try boxAt(.{ 4 + c.eps, 4 + c.eps, 0.5 }, .{ 12, 12, 1 + c.d }, diag);
    defer g.deinit();
    var tip = try tipAt(.{ 4 - c.s, 1.95, 1 + c.h }, diag);
    defer tip.deinit();
    var b = try pipeline_tests.sound(&g, &tip, .@"union");
    defer b.deinit();
    var ma = try moved(&a, move, diag);
    errdefer ma.deinit();
    return .{ ma, try moved(&b, move, diag) };
}

/// Item 2 merged: as `Item2`, each operand with a tip (`tipAt`) beside F's edge, their
/// apexes `s` outside it, `y_apart` apart in y: one merged vertex, its gap half that,
/// reaching F's edge where neither apex alone does.
const Item2Merged = struct { base: Item2, y_apart: f64 };

fn item2MergedOperands(c: Item2Merged, move: *const Affine, diag: *Diagnostics) ![2]Body {
    const i = c.base;
    var box = try boxAt(.{ 0, 0, 0 }, .{ 4, 4, 1 }, diag);
    defer box.deinit();
    var tip_a = try tipAt(.{ 4 + i.s, 1.95 - c.y_apart / 2, 1 + i.h }, diag);
    defer tip_a.deinit();
    var a = try pipeline_tests.sound(&box, &tip_a, .@"union");
    defer a.deinit();
    var g = try boxAt(.{ 4 + i.eps, 4 + i.eps, 0.5 }, .{ 12, 12, 1 + i.d }, diag);
    defer g.deinit();
    var tip_b = try tipAt(.{ 4 + i.s, 1.95 + c.y_apart / 2, 1 + i.h }, diag);
    defer tip_b.deinit();
    var b = try pipeline_tests.sound(&g, &tip_b, .@"union");
    defer b.deinit();
    var ma = try moved(&a, move, diag);
    errdefer ma.deinit();
    return .{ ma, try moved(&b, move, diag) };
}

/// Item 2 inside's family: the apex `s` inside F's own edge, from on it to past the
/// reach of F's boundary (2e-5), at the reach exactly too. Every one inside the loops, so
/// pressed: at the reach to rounding only a foot outside hangs on the rounding.
const ITEM2_INSIDE_S = [_]f64{ 0, 1e-7, 1e-5, 1.9e-5, 2e-5, 2.1e-5, 1e-4 };

test "Item 2 inside (pipeline.Provenance.brought): a feature whose foot lies inside a coplanar face, at the reach of its boundary to rounding or anywhere else, is pressed by the group's plane, alike in every frame and order" {
    // `item2InsideOperands`, every operation in every move either way round and
    // renumbered. With the foot read by `in_face.placeWithin` alone (33a3eb7b), the apex
    // at the reach exactly (s = 2e-5) read `at_tolerance` though inside the loops, and the
    // union and B − A were refused at_tolerance where before they were made; the side of
    // the band is now asked of the loops (`in_face.byLoops`), inside pressed.
    talloc.begin();
    defer talloc.end();
    for (ITEM2_INSIDE_S) |s_in| {
        var c = ITEM2_BASE;
        c.s = s_in;
        const t = try tableOf(c, item2InsideOperands);
        errdefer t.print("item 2 inside");
        errdefer std.debug.print("s {e} inside\n", .{s_in});
        try testing.expect(!t.unsound());
        try testing.expect(!t.orderDependent(ITEM2_VOLUME_CLOSE));
        try testing.expect(!t.mirrorDependent(ITEM2_VOLUME_CLOSE));
        try testing.expect(!t.frameDependent(ITEM2_VOLUME_CLOSE));
        try testing.expectApproxEqAbs(ITEM2_PRESSED_VOLUME + tipVolume(c.h), t.moved[0][0].made.volume, ITEM2_VOLUME_CLOSE);
    }
}

/// Item 2 merged's family: the apexes 2.5e-5 outside F's edge, beyond the reach of either
/// alone (2e-5, no gap), `y_apart` apart, with how B − A comes out: G's box lowered to
/// F's plane (pressed). F's edge x = 4 is read through its merged ends as the paves read it
/// (`pave.Paves.boundaryOf`, the audit of 2026-12-18, A2): its end merged with W carries a
/// gap of 7.79e-6, so the merged apexes (2.43e-5 from the merged segment) are on F's
/// boundary whatever their own gap, and G's plane, which would bring them within reach of
/// F, is never taken. Read by F's own edge, 6e-6 apart (gap 3e-6) was G's own plane
/// (moved) and 1e-5 apart (gap 5e-6) at the reach to rounding (refused).
///
/// 6e-6 apart (`pressed_beside`) G's side x = 4 + ε, in one group with A's side x = 4, takes
/// A's plane: by the same reading the apexes' foot on A's side (3.3e-5 over its top edge,
/// 2.9e-5 from the merged one) is on that side's boundary, within its reach (the tolerance,
/// the apexes' gap 3e-6 and the edge's 7.79e-6), and G's side's plane, 2.2e-5 from them,
/// would bring them within reach of A's side from 2.5e-5 off its own plane, past their
/// reach of it (2.3e-5): pressed, so the group keeps A's plane, G's side x = 4 + ε is
/// pressed onto x = 4 and G's box gains the strip ε wide along it (8·(8 − ε)·0.5, more than
/// (8 − ε)²·0.5). With wider gaps the apexes are within reach of A's side's own plane
/// already, and the group keeps G's side's.
///
/// No `y_apart` reaches G's plane for the top (moved) or the band between (at_tolerance):
/// the apexes lie 2.43e-5 from F's merged edge, within the tolerance and the edge's gap
/// (2.78e-5) whatever their own gap, which `y_apart` only grows; apart past the welding
/// distance they do not merge, and each alone (no gap) is still within that reach. The
/// band edge lies along the apexes' distance from the edge, which `Item 2`'s family pins
/// (`ITEM2_AT_REACH`).
const ITEM2_MERGED_S: f64 = 2.5e-5;
const ITEM2_MERGED_FAMILY = [_]struct { y_apart: f64, is: enum { pressed, pressed_beside } }{
    .{ .y_apart = 6e-6, .is = .pressed_beside },
    .{ .y_apart = 1e-5, .is = .pressed },
    .{ .y_apart = 1.6e-5, .is = .pressed },
    .{ .y_apart = 1.8e-5, .is = .pressed },
};
/// G's box's footprint, its corner merged with nothing in B − A.
const ITEM2_G_AREA: f64 = (8 - ITEM2_BASE.eps) * (8 - ITEM2_BASE.eps);
/// G's box's footprint with its side x = 4 + ε in A's side's plane x = 4 (`pressed_beside`).
const ITEM2_G_BESIDE_AREA: f64 = 8 * (8 - ITEM2_BASE.eps);

test "Item 2 merged (pipeline.Provenance.keepsApart): an operand's vertex is read as its merged vertex, point and gap, so two apexes merged near a coplanar face's edge press it as the paves place them, alike in every frame and order" {
    // `item2MergedOperands`, every operation in every move either way round and
    // renumbered. Read by its own point and gap (none), each apex lay outside F (2.5e-5
    // from its edge, past 2e-5) and G's plane was taken; their merged vertex, its gap
    // half their distance, the paves put on F's boundary where that reaches 2.5e-5.
    talloc.begin();
    defer talloc.end();
    for (ITEM2_MERGED_FAMILY) |case| {
        var c = ITEM2_BASE;
        c.s = ITEM2_MERGED_S;
        const t = try tableOf(Item2Merged{ .base = c, .y_apart = case.y_apart }, item2MergedOperands);
        errdefer t.print("item 2 merged");
        errdefer std.debug.print("y apart {e}\n", .{case.y_apart});
        try testing.expect(!t.unsound());
        try testing.expect(!t.orderDependent(ITEM2_VOLUME_CLOSE));
        try testing.expect(!t.mirrorDependent(ITEM2_VOLUME_CLOSE));
        try testing.expect(!t.frameDependent(ITEM2_VOLUME_CLOSE));
        const d = t.moved[0][5];
        switch (case.is) {
            .pressed => try testing.expectApproxEqAbs(ITEM2_G_AREA * 0.5, d.made.volume, ITEM2_VOLUME_CLOSE),
            .pressed_beside => try testing.expectApproxEqAbs(ITEM2_G_BESIDE_AREA * 0.5, d.made.volume, ITEM2_VOLUME_CLOSE),
        }
    }
}

test "Probe 1 (pave.zig:2437 feetIn, :4046 flatTriangles): a plate's top whose own triangle C E D is thin, E merged across the line C D by a box's corner, is made or refused alike in every frame and order, and the folded triangle reaches neither reader (NOT REPRODUCED: unreached)" {
    // `Item1`'s cases, every operation in every move either way round and renumbered.
    // Outcome found (Debug and ReleaseSafe): E merges with the box's corner across the line
    // C D (m > t) and the union is made sound with the box on the plate's top (box_z 0),
    // and refused below_feature_size with the box's bottom inside the plate (box_z −2.1e-5:
    // `pave.Filler.weld` pave.zig:1323, "an edge of the first operand and the vertex its crossing merged
    // with ... within the intersection tolerance", 2.2e-5 and 2.4e-5 against 2e-5), alike
    // everywhere. With `feetIn` and `flatTriangles` instrumented locally (own turn against
    // merged turn, reverted, never committed) the plate's top never reached either: neither
    // reads a face unless a knife pair (faces of one shell facing apart and meeting at an
    // edge, `knifeBlocks`) or a sandwich (`reachesBoth`) is asked of it. Over the solids
    // finds ("Fuzz solids"), the edge-case matrix, degeneracy, band, paves, symmetry and
    // chains tests the instrumentation saw no folded triangle at all.
    talloc.begin();
    defer talloc.end();
    const cases = [_]struct { c: Item1, made: bool }{
        .{ .c = .{ .t = 4e-6, .m = 6e-6 }, .made = true },
        .{ .c = .{ .t = 2e-6, .m = 8e-6 }, .made = true },
        .{ .c = .{ .t = 4e-6, .m = 2e-6 }, .made = true },
        .{ .c = .{ .t = 4e-6, .m = 6e-6, .box_z = -2.1e-5 }, .made = false },
        .{ .c = .{ .t = 6e-6, .m = 9e-6, .box_z = -2.1e-5 }, .made = false },
    };
    for (cases) |case| {
        const t = try tableOf(case.c, item1Operands);
        errdefer t.print("item 1");
        errdefer std.debug.print("{any}\n", .{case.c});
        try testing.expect(!t.unsound());
        try testing.expect(!t.orderDependent(1e-9));
        try testing.expect(!t.mirrorDependent(1e-9));
        try testing.expect(!t.frameDependent(1e-6));
        if (case.made) try testing.expect(t.moved[0][0] == .made) else try testing.expectEqual(Outcome{ .refused = .below_feature_size }, t.moved[0][0]);
    }
}

test "Probe 3 (overlay.zig:2690 areaTerm against order and nesting): thin curvilinear triangles whose arc area and chord area have opposite signs are planar maps labelled by their inputs in every frame and order (NOT REPRODUCED)" {
    // `Item3`'s grid: L 1e-3 to 1, the apex 1.2 to 5 zones up, the sides bowing 0 to 1 zone
    // (one outward), alone or inside a second input's square, mirrored, turned 0, π/12 and
    // 1 rad, in place and 3e5 out, reordered by three seeds, through `expectWeighed`
    // (planar map, windings × areas) and `expectLabels`. Outcome found: all 1600 cases made,
    // none refused or failed; 328 of them have the arc area and the chord area of opposite
    // sign (h/2 < 2/3 of the bulges). Those come out with no face for the triangle (the
    // cycle merged within the zone) or with the arcs' crossings of the sides split into
    // more pieces (1 to 3 faces): every walked cycle is simple once the crossings are in,
    // so `areaTerm`'s arc sign is the cycle's orientation, and nesting agrees.
    talloc.begin();
    defer talloc.end();
    var flipped: usize = 0;
    for ([_]f64{ 1e-3, 1e-2, 0.1, 1 }) |length| for ([_]f64{ 1.2, 1.5, 2, 3, 5 }) |h| for ([_]f64{ 0, 0.6, 0.9, 1 }) |b1| for ([_]f64{ -1, 0, 0.6, 0.9, 1 }) |b2| for ([_]f64{ 0, 0.9 }) |b0| for ([_]bool{ false, true }) |framed| {
        const c: Item3 = .{ .length = length, .h_zones = h, .bulges = .{ b0, b1, b2 }, .framed = framed };
        const got = try item3Outcome(c);
        try testing.expect(got != null);
        if (h / 2 < (2.0 / 3.0) * (b0 + 0.5 * (b1 + b2))) flipped += 1;
    };
    try testing.expectEqual(@as(usize, 328), flipped);
}

// --- Item 4a: pave.zig:1106 (`oneOf`), two merged vertices tied to `largestBand` ---
//
// NOT REPRODUCED, no probe input built. Instrumented locally (reverted, never committed),
// `oneOf` was entered 186 times over the solids finds and the edge-case matrix, always
// with two candidates, and every time the two were apart (3.1e-5 to 4.0e-5, past their
// joint reach): refused below_feature_size by the pair loop just before (pave.zig:1096),
// so the tie at :1106 was never reached. The edge matrix's symmetric cases came with the
// two margins equal to 3.5e-16, an exact tie that would refuse at :1106 if the candidates
// were one with each other; two merged vertices one with each other yet distinct need
// gaps the operands' feature size refuses first (pipeline.featureSize, pipeline.zig:475;
// as ebf96049's message found).
