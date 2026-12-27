//! Symmetry: the geometric primitives a decision rests on give the same answer however
//! their input is written (the audit; find im's pattern: `distance.segmentSegment`
//! measured from the first segment's start, so swapping its arguments or running a
//! segment the other way changed its result). Seeded random inputs, plain and
//! near-degenerate (near parallel, near touching, at a band, far out, tiny), each asked
//! again rewritten: arguments swapped where the function is symmetric, segments and edges
//! run the other way, a loop started elsewhere or run backwards, and the whole mirrored in
//! x, y and z and turned a quarter about z. A mirror and a quarter turn about z round
//! nothing (each coordinate is negated or two swap, and `vec.dot`'s sum `(x + y) + z`
//! commutes in its first two terms), so their answers, mapped back, are compared bit for
//! bit (`==`: 0 and −0 alike). A move far out and a quarter turn about x round the
//! coordinates and reorder the sums, so their answers are compared within D27's band at
//! the coordinates' size.
//!
//! Where a function is not symmetric by design (it returns a parameter along its first
//! argument, or one argument is the kept record and the other the asked one), the quantity
//! the decision reads is compared instead: a distance, a verdict, a point. A measure
//! takes its reference from the geometry, never from which end, corner or direction comes
//! first nor from an order of coordinates a mirror reverses (the symmetry report of
//! 2026-12-10, finds A, B, D and E: a segment from its end nearer the point, two segments
//! about their middles, a triangle with no first corner, a face's edge on the line drawn
//! through its middle), so these are compared bit for bit too. Where the answer is still
//! the same only to rounding (an overlay's crossing computed from a given edge's start),
//! it is compared within D27's band or left out, and the check says why next to it.

const std = @import("std");
const testing = std.testing;
const vec = @import("math/vec.zig");
const predicates = @import("math/predicates.zig");
const Tolerance = @import("tolerance.zig").Tolerance;
const canonical = @import("geometry/canonical.zig");
const incidence = @import("geometry/incidence.zig");
const curves = @import("geometry/curves.zig");
const surfaces = @import("geometry/surfaces.zig");
const distance = @import("query/distance.zig");
const overlay = @import("sketch/overlay.zig");
const talloc = @import("test_alloc.zig");
const Diagnostics = @import("diagnostics.zig").Diagnostics;
const SCALE_GUARD = @import("diagnostics.zig").SCALE_GUARD;
const Body = @import("topology/body.zig").Body;
const primitives = @import("construct/primitives.zig");
const sew = @import("construct/sew.zig");
const types = @import("topology/types.zig");
const in_face = @import("query/in_face.zig");
const geometry_types = @import("geometry/types.zig");
const Frame = geometry_types.Frame;
const weld_set = @import("spatial/weld_set.zig");
const intern_set = @import("spatial/intern_set.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

/// The seed of every family: the cases are the same on every run.
const SEED: u64 = 0x5e_77_e7_21;
/// Cases per shape and placement of each family.
const CASES: usize = 2000;
/// The first failures of a check printed with their input; the rest counted.
const PRINTED: usize = 4;
/// The tolerance of every family: a zone of 1e-5, the intersection tolerance 2e-5.
const tol = Tolerance.fromZone(1e-5);
/// Far out: 3e5 from the origin along each axis, past where a coordinate's rounding
/// (6e-11) reaches the band of a model in place (as test_moves.zig's).
const FAR: Vec3 = .{ 3e5, -3e5, 3e5 };
/// Tiny: the shapes scaled down to features of a micron.
const TINY: f64 = 1e-6;
/// The half width of the cube the random points are drawn in.
const SPREAD: f64 = 2;
/// The offsets of a near-parallel pair across the first segment: on its line, half the
/// zone, the zone, the intersection tolerance, a rounding, and anything to 1e-3 (the last
/// drawn).
const ACROSS = [_]f64{ 0, 0.5e-5, 1e-5, 2e-5, 1e-9 };
const ACROSS_MOST: f64 = 1e-3;
/// How far a near-parallel pair's second segment is tilted off parallel at its end.
const TILTS = [_]f64{ 0, 1e-15, 1e-12, 1e-9 };
/// Where along the first segment a near-touching second one starts (its ends, a hair in
/// from them, anywhere: the last drawn).
const ALONG = [_]f64{ 0, 1, 1e-9, 1 - 1e-9 };
/// The bands a case at a band lies off the limit by.
const BAND_STEPS = [_]f64{ -2, -1, -0.5, 0, 0.5, 1, 2 };
/// The moves that round nothing (`Exact`), the plane's alone (the mirrors in x and y and
/// the quarter turn), and those that round (`Rounding`).
const EXACT = [_]Exact{ .mirror_x, .mirror_y, .mirror_z, .quarter_z };
const EXACT_2D = [_]Exact{ .mirror_x, .mirror_y, .quarter_z };
const ROUNDING = [_]Rounding{ .far, .quarter_x };
/// The cases' shapes and placements (`Shape`, `Placement`, `OverlayShape`).
const SHAPES = std.enums.values(Shape);
const PLACEMENTS = std.enums.values(Placement);
const OVERLAY_SHAPES = std.enums.values(OverlayShape);
/// The orders of a triangle's corners: the three starts, each either way round.
const CORNER_ORDERS = [_][3]usize{ .{ 0, 1, 2 }, .{ 1, 2, 0 }, .{ 2, 0, 1 }, .{ 0, 2, 1 }, .{ 2, 1, 0 }, .{ 1, 0, 2 } };
/// The permutations of four points, with their parities (`permutations4`).
const PERMUTATIONS4 = permutations4();
/// The most corners an outline of the overlay family has, and the most vertices its
/// arrangement keeps for comparing.
const OUTLINE_MOST: usize = 4;
const ARRANGED_MOST: usize = 64;
/// Overlay cases per shape and placement: an overlay costs far more than a distance.
const OVERLAY_CASES: usize = 300;
/// The most corners of a face of the in-face family, and the cases per placement.
const FACE_CORNERS_MOST: usize = 6;
const FACE_CASES: usize = 600;
/// The points asked per face.
const FACE_POINTS: usize = 6;
/// The most points of a weld, the cases per placement, and the orders each is welded in.
const WELD_POINTS_MOST: usize = 12;
const WELD_CASES: usize = 2500;
const SHUFFLES: usize = 4;
/// The most items of a set the intern_set family decides, and its cases per placement.
const SET_ITEMS_MOST: usize = 8;
const SET_CASES: usize = 1500;

// ---------------------------------------------------------------------------------------
// The moves

/// A move that rounds nothing: its answers, mapped back, are compared bit for bit.
const Exact = enum {
    mirror_x,
    mirror_y,
    mirror_z,
    quarter_z,

    fn apply(m: Exact, p: Vec3) Vec3 {
        return switch (m) {
            .mirror_x => .{ -p[0], p[1], p[2] },
            .mirror_y => .{ p[0], -p[1], p[2] },
            .mirror_z => .{ p[0], p[1], -p[2] },
            .quarter_z => .{ -p[1], p[0], p[2] },
        };
    }

    fn back(m: Exact, p: Vec3) Vec3 {
        return switch (m) {
            .quarter_z => .{ p[1], -p[0], p[2] },
            else => m.apply(p),
        };
    }

    /// Whether the move turns a plane's orientation over (a mirror).
    fn mirrors(m: Exact) bool {
        return m != .quarter_z;
    }

    fn apply2(m: Exact, p: Vec2) Vec2 {
        const q = m.apply(.{ p[0], p[1], 0 });
        return .{ q[0], q[1] };
    }

    fn back2(m: Exact, p: Vec2) Vec2 {
        const q = m.back(.{ p[0], p[1], 0 });
        return .{ q[0], q[1] };
    }
};

/// A move that rounds: compared within D27's band at the moved coordinates' size.
const Rounding = enum {
    far,
    quarter_x,

    fn apply(m: Rounding, p: Vec3) Vec3 {
        return switch (m) {
            .far => vec.add(p, FAR),
            .quarter_x => .{ p[0], -p[2], p[1] },
        };
    }
};

// ---------------------------------------------------------------------------------------
// The cases

const Shape = enum { random, near_parallel, near_touching, at_band };
const Placement = enum { in_place, far, tiny };

const Gen = struct {
    r: std.Random,

    fn f(g: Gen, lo: f64, hi: f64) f64 {
        return lo + (hi - lo) * g.r.float(f64);
    }

    fn point(g: Gen) Vec3 {
        return .{ g.f(-SPREAD, SPREAD), g.f(-SPREAD, SPREAD), g.f(-SPREAD, SPREAD) };
    }

    fn unit(g: Gen) Vec3 {
        while (true) {
            const p: Vec3 = .{ g.f(-1, 1), g.f(-1, 1), g.f(-1, 1) };
            const l = vec.length(p);
            if (l > 0.1 and l <= 1) return vec.scale(p, 1 / l);
        }
    }

    /// A unit direction square to `d`.
    fn across(g: Gen, d: Vec3) Vec3 {
        while (true) if (vec.normalized(vec.cross(d, g.unit()))) |n| return n;
    }

    /// One of `values`, or past them one drawn from 0 to `most`.
    fn pick(g: Gen, values: []const f64, most: f64) f64 {
        const k = g.r.uintLessThan(usize, values.len + 1);
        return if (k < values.len) values[k] else g.f(0, most);
    }

    fn sign(g: Gen) f64 {
        return if (g.r.boolean()) 1 else -1;
    }
};

/// D27's band at the size of a placement's coordinates.
fn bandAt(placement: Placement) f64 {
    return canonical.roundingAt(switch (placement) {
        .in_place => SPREAD,
        .far => FAR[0],
        .tiny => SPREAD * TINY,
    });
}

/// `points` placed: as drawn, moved far out, or scaled down.
fn place(placement: Placement, points: []Vec3) void {
    for (points) |*p| p.* = switch (placement) {
        .in_place => p.*,
        .far => vec.add(p.*, FAR),
        .tiny => vec.scale(p.*, TINY),
    };
}

/// An offset at a band of the intersection tolerance (`BAND_STEPS`), or about it.
fn offsetNear(g: Gen, shape: Shape, placement: Placement) f64 {
    const limit = if (placement == .tiny) tol.xsect * TINY else tol.xsect;
    return switch (shape) {
        .at_band => limit + BAND_STEPS[g.r.uintLessThan(usize, BAND_STEPS.len)] * bandAt(placement),
        else => limit * g.f(0.5, 1.5),
    };
}

/// Two segments, `p1 q1` and `p2 q2`, of a shape.
fn segmentPair(g: Gen, shape: Shape, placement: Placement) [4]Vec3 {
    const p1 = g.point();
    const q1 = g.point();
    const d = vec.sub(q1, p1);
    var out: [4]Vec3 = switch (shape) {
        .random => .{ p1, q1, g.point(), g.point() },
        .near_parallel => blk: {
            const n = g.across(d);
            const h = g.pick(&ACROSS, ACROSS_MOST);
            const p2 = vec.addScaled(vec.addScaled(p1, d, g.f(-0.5, 1.5)), n, h);
            const q2 = vec.addScaled(vec.addScaled(vec.addScaled(p1, d, g.f(-0.5, 1.5)), n, h), g.unit(), TILTS[g.r.uintLessThan(usize, TILTS.len)]);
            break :blk .{ p1, q1, p2, q2 };
        },
        .near_touching, .at_band => blk: {
            const n = g.across(d);
            const foot = vec.lerp(p1, q1, g.pick(&ALONG, 1));
            // Off the first at about the tolerance (once placed, `at_band`'s offset is
            // rounded with the placement), the second running away from it or along it
            const p2 = vec.addScaled(foot, n, offsetNear(g, shape, .in_place));
            const way = if (g.r.boolean()) vec.add(n, vec.scale(g.unit(), 0.5)) else vec.addScaled(d, n, 1e-7);
            break :blk .{ p1, q1, p2, vec.addScaled(p2, way, g.f(0.2, 2)) };
        },
    };
    place(placement, &out);
    return out;
}

/// Two triangles of a shape: random; the second over the first's plane by about the
/// tolerance and tilted a hair; the second's corner about the tolerance off the first's
/// face, edge or corner.
fn trianglePair(g: Gen, shape: Shape, placement: Placement) [2][3]Vec3 {
    const a = [3]Vec3{ g.point(), g.point(), g.point() };
    var b: [3]Vec3 = .{ g.point(), g.point(), g.point() };
    const n = vec.normalized(vec.cross(vec.sub(a[1], a[0]), vec.sub(a[2], a[0]))) orelse vec.Z3;
    switch (shape) {
        .random => {},
        .near_parallel => {
            const h = g.pick(&ACROSS, ACROSS_MOST);
            for (&b, 0..) |*p, k| {
                const w = [2]f64{ g.f(-0.5, 1), g.f(-0.5, 1) };
                p.* = vec.add(vec.add(vec.scale(a[0], w[0]), vec.scale(a[1], w[1])), vec.scale(a[2], 1 - w[0] - w[1]));
                p.* = vec.addScaled(p.*, n, h);
                if (k == 2) p.* = vec.addScaled(p.*, g.unit(), TILTS[g.r.uintLessThan(usize, TILTS.len)]);
            }
        },
        .near_touching, .at_band => {
            // Over a point of the face, an edge or a corner
            const u = g.pick(&.{ 0, 1 }, 1);
            const v = g.pick(&.{ 0, 1 - u }, 1 - u);
            const on = vec.add(vec.add(vec.scale(a[0], 1 - u - v), vec.scale(a[1], u)), vec.scale(a[2], v));
            b[0] = vec.addScaled(on, n, offsetNear(g, shape, .in_place));
            b[1] = vec.addScaled(b[0], vec.add(n, vec.scale(g.unit(), 0.9)), g.f(0.2, 2));
            b[2] = vec.addScaled(b[0], vec.add(n, vec.scale(g.unit(), 0.9)), g.f(0.2, 2));
        },
    }
    var out = [6]Vec3{ a[0], a[1], a[2], b[0], b[1], b[2] };
    place(placement, &out);
    return .{ out[0..3].*, out[3..6].* };
}

// ---------------------------------------------------------------------------------------
// The checks

/// A check's count of cases and of failures, the first few printed with their input.
const Check = struct {
    name: []const u8,
    cases: usize = 0,
    failures: usize = 0,

    fn expect(c: *Check, ok: bool, comptime what: []const u8, args: anytype) void {
        c.cases += 1;
        if (ok) return;
        if (c.failures < PRINTED) std.debug.print("{s}: " ++ what ++ "\n", .{c.name} ++ args);
        c.failures += 1;
    }
};

/// Fails on any check that failed, naming each with its counts.
fn expectAll(checks: []const Check) !void {
    var failed = false;
    for (checks) |c| if (c.failures > 0) {
        std.debug.print("{s}: {d} of {d} cases differ\n", .{ c.name, c.failures, c.cases });
        failed = true;
    };
    if (failed) return error.TestExpectedEqual;
}

fn same(a: f64, b: f64) bool {
    return a == b or (std.math.isNan(a) and std.math.isNan(b));
}

/// Both runs refused for the same reason, or neither. Unwrapped, not `a == b`: Zig 0.17's
/// own x86_64 backend (Debug's default there) compiles `==` between two optional error
/// sets passed in as arguments to false even when both are null or the same error, which
/// failed the overlay's family on CI's Linux Debug job with every decision alike.
fn sameRefusal(a: ?anyerror, b: ?anyerror) bool {
    const x = a orelse return b == null;
    const y = b orelse return false;
    return x == y;
}

fn sameVec(a: Vec3, b: Vec3) bool {
    return same(a[0], b[0]) and same(a[1], b[1]) and same(a[2], b[2]);
}

fn sameVec2(a: Vec2, b: Vec2) bool {
    return same(a[0], b[0]) and same(a[1], b[1]);
}

fn sameNear(a: distance.Near, b: distance.Near) bool {
    return same(a.distance, b.distance) and sameVec(a.p, b.p) and sameVec(a.q, b.q);
}

fn sameComparison(a: canonical.Comparison, b: canonical.Comparison) bool {
    return same(a.measured, b.measured) and same(a.limit, b.limit) and same(a.band, b.band);
}

fn sameComparisons(a: []const canonical.Comparison, b: []const canonical.Comparison) bool {
    for (a, b) |x, y| if (!sameComparison(x, y)) return false;
    return true;
}

/// Within D27's band at the size of `points`' coordinates.
fn nearToRounding(a: f64, b: f64, points: []const Vec3) bool {
    return @abs(a - b) <= canonical.roundingAt(@max(canonical.magnitude(points), 1e-300));
}

fn moved(comptime n: usize, m: Exact, points: [n]Vec3) [n]Vec3 {
    var out: [n]Vec3 = undefined;
    for (&out, points) |*o, p| o.* = m.apply(p);
    return out;
}

fn movedRounding(comptime n: usize, m: Rounding, points: [n]Vec3) [n]Vec3 {
    var out: [n]Vec3 = undefined;
    for (&out, points) |*o, p| o.* = m.apply(p);
    return out;
}

// ---------------------------------------------------------------------------------------
// distance

test "symmetry: segment distances, either segment first, either way round, mirrored and turned" {
    var prng = std.Random.DefaultPrng.init(SEED);
    const g: Gen = .{ .r = prng.random() };
    var swap: Check = .{ .name = "segmentSegment: swapped" };
    var reverse: Check = .{ .name = "segmentSegment: a segment reversed" };
    var exact: Check = .{ .name = "segmentSegment: mirrored or turned about z, the distance" };
    var rounding: Check = .{ .name = "segmentSegment: far out or turned about x" };
    var perp_exact: Check = .{ .name = "commonPerpendicular: mirrored or turned about z" };
    for (SHAPES) |shape| for (PLACEMENTS) |placement| for (0..CASES) |_| {
        const s = segmentPair(g, shape, placement);
        const r = distance.segmentSegment(s[0], s[1], s[2], s[3]);
        const sw = distance.segmentSegment(s[2], s[3], s[0], s[1]);
        swap.expect(same(r.distance, sw.distance) and sameVec(r.p, sw.q) and sameVec(r.q, sw.p), "{any}: {any} against {any}", .{ s, r, sw });
        for ([_][4]Vec3{ .{ s[1], s[0], s[2], s[3] }, .{ s[0], s[1], s[3], s[2] }, .{ s[1], s[0], s[3], s[2] } }) |x| {
            const rx = distance.segmentSegment(x[0], x[1], x[2], x[3]);
            reverse.expect(sameNear(r, rx), "{any}: {any} against {any}", .{ x, r, rx });
        }
        // The distance bit for bit: every candidate is measured from references that move
        // with the geometry (the middles, an end's nearer end of the other), not from the
        // lesser ends, an order of coordinates a mirror or a turn reverses (find A); near
        // parallel too, where the perpendicular is solved by the cross product (a mirror
        // rounds it alike). Which of several pairs as near is named goes by that order
        for (EXACT) |m| {
            const x = moved(4, m, s);
            const rx = distance.segmentSegment(x[0], x[1], x[2], x[3]);
            exact.expect(same(r.distance, rx.distance), "{t} {any}: {any} against {any}", .{ m, s, r, rx });
        }
        for (ROUNDING) |m| {
            const x = movedRounding(4, m, s);
            const rx = distance.segmentSegment(x[0], x[1], x[2], x[3]);
            rounding.expect(nearToRounding(r.distance, rx.distance, &x), "{t} {t} {any}: {e} against {e}", .{ m, shape, s, r.distance, rx.distance });
        }
        // The common perpendicular's feet are on the first first, solved about the
        // segments' middles, and it is null where they fall outside either.
        // `segmentSegment` is its symmetric form (it asks the ends too); `triangleTriangle`
        // asks it in the triangles' order, compared below
        const c = distance.commonPerpendicular(s[0], s[1], s[2], s[3]);
        for (EXACT) |m| {
            const x = moved(4, m, s);
            const cx = distance.commonPerpendicular(x[0], x[1], x[2], x[3]);
            perp_exact.expect((c == null) == (cx == null) and (c == null or (same(c.?.distance, cx.?.distance) and sameVec(c.?.p, m.back(cx.?.p)))), "{t} {any}: {any} against {any}", .{ m, s, c, cx });
        }
    };
    try expectAll(&.{ swap, reverse, exact, rounding, perp_exact });
}

fn reordered(t: [3]Vec3, order: [3]usize) [3]Vec3 {
    return .{ t[order[0]], t[order[1]], t[order[2]] };
}

test "symmetry: triangle distances, the corners in any order, either triangle first, mirrored and turned" {
    var prng = std.Random.DefaultPrng.init(SEED +% 1);
    const g: Gen = .{ .r = prng.random() };
    var closest_order: Check = .{ .name = "closestOnTriangle: corners reordered, the distance" };
    var closest_exact: Check = .{ .name = "closestOnTriangle: mirrored or turned about z" };
    var closest_rounding: Check = .{ .name = "closestOnTriangle: far out or turned about x, the distance" };
    var tt_swap: Check = .{ .name = "triangleTriangle: swapped, the distance" };
    var tt_order: Check = .{ .name = "triangleTriangle: corners reordered, the distance" };
    var tt_exact: Check = .{ .name = "triangleTriangle: mirrored or turned about z" };
    var tt_rounding: Check = .{ .name = "triangleTriangle: far out or turned about x, the distance" };
    for (SHAPES) |shape| for (PLACEMENTS) |placement| for (0..CASES) |_| {
        const pair = trianglePair(g, shape, placement);
        const a = pair[0];
        const b = pair[1];
        // A point against the first: the second's first corner (near the face, an edge or
        // a corner where the shape puts it there)
        const p = b[0];
        const c = distance.closestOnTriangle(p, a);
        // The distance bit for bit: nothing is solved from a corner (find B: RTCD's
        // Voronoi regions about the first rounded otherwise from another). Which of two
        // sides as near names the point goes by the order given
        for (CORNER_ORDERS[1..]) |order| {
            const cx = distance.closestOnTriangle(p, reordered(a, order));
            closest_order.expect(same(vec.distance(p, c), vec.distance(p, cx)), "{any} {any} {any}: {any} against {any}", .{ p, a, order, c, cx });
        }
        for (EXACT) |m| {
            const cx = distance.closestOnTriangle(m.apply(p), moved(3, m, a));
            closest_exact.expect(sameVec(c, m.back(cx)), "{t} {any} {any}: {any} against {any}", .{ m, p, a, c, cx });
        }
        for (ROUNDING) |m| {
            const x = movedRounding(3, m, a);
            const px = m.apply(p);
            const cx = distance.closestOnTriangle(px, x);
            closest_rounding.expect(nearToRounding(vec.distance(p, c), vec.distance(px, cx), &(x ++ [1]Vec3{px})), "{t} {any} {any}", .{ m, p, a });
        }
        // The distance bit for bit by order, the least of candidates each symmetric
        // (`closestOnTriangle`'s, `commonPerpendicular`'s, the crossing's exact
        // orientations); its points are not unique where the triangles meet or lie
        // parallel, so not compared
        const r = distance.triangleTriangle(a, b);
        const sw = distance.triangleTriangle(b, a);
        tt_swap.expect(same(r.distance, sw.distance), "{any} {any}: {any} against {any}", .{ a, b, r, sw });
        for (CORNER_ORDERS[1..]) |order| {
            const rx = distance.triangleTriangle(reordered(a, order), reordered(b, CORNER_ORDERS[(order[0] + 2) % CORNER_ORDERS.len]));
            tt_order.expect(same(r.distance, rx.distance), "{any} {any} {any}: {any} against {any}", .{ a, b, order, r, rx });
        }
        for (EXACT) |m| {
            const rx = distance.triangleTriangle(moved(3, m, a), moved(3, m, b));
            tt_exact.expect(same(r.distance, rx.distance) and sameVec(r.p, m.back(rx.p)) and sameVec(r.q, m.back(rx.q)), "{t} {any} {any}: {any} against {any}", .{ m, a, b, r, rx });
        }
        for (ROUNDING) |m| {
            const xa = movedRounding(3, m, a);
            const xb = movedRounding(3, m, b);
            const rx = distance.triangleTriangle(xa, xb);
            tt_rounding.expect(nearToRounding(r.distance, rx.distance, &(xa ++ xb)), "{t} {any} {any}: {e} against {e}", .{ m, a, b, r.distance, rx.distance });
        }
    };
    try expectAll(&.{ closest_order, closest_exact, closest_rounding, tt_swap, tt_order, tt_exact, tt_rounding });
}

// ---------------------------------------------------------------------------------------
// incidence

test "symmetry: a point against a segment, the segment either way round, mirrored and turned" {
    var prng = std.Random.DefaultPrng.init(SEED +% 2);
    const g: Gen = .{ .r = prng.random() };
    var lesser_swap: Check = .{ .name = "lesserFirst: swapped" };
    var lesser_exact: Check = .{ .name = "lesserFirst: mirrored or turned about z, the two ends" };
    var dist_swap: Check = .{ .name = "segmentDistance: reversed" };
    var foot_swap: Check = .{ .name = "segmentFoot: reversed" };
    var dist_exact: Check = .{ .name = "segmentDistance: mirrored or turned about z" };
    var foot_exact: Check = .{ .name = "segmentFoot: mirrored or turned about z" };
    var dist_rounding: Check = .{ .name = "segmentDistance: far out or turned about x" };
    for (SHAPES) |shape| for (PLACEMENTS) |placement| for (0..CASES) |_| {
        // The segment, and the point: the second segment's start (near the first, at its
        // band, where the shape puts it)
        const s = segmentPair(g, shape, placement);
        const p0 = s[0];
        const p1 = s[1];
        const q = s[2];
        const l = incidence.lesserFirst(p0, p1);
        const lsw = incidence.lesserFirst(p1, p0);
        lesser_swap.expect(sameVec(l[0], lsw[0]) and sameVec(l[1], lsw[1]), "{any} {any}", .{ p0, p1 });
        // Which end is lesser is an order of coordinates a mirror reverses: the two ends
        // are the same pair, whichever is first
        for (EXACT) |m| {
            const lx = incidence.lesserFirst(m.apply(p0), m.apply(p1));
            const b0 = m.back(lx[0]);
            const b1 = m.back(lx[1]);
            lesser_exact.expect((sameVec(b0, l[0]) and sameVec(b1, l[1])) or (sameVec(b0, l[1]) and sameVec(b1, l[0])), "{t} {any} {any}", .{ m, p0, p1 });
        }
        const d = incidence.segmentDistance(p0, p1, q);
        const f = incidence.segmentFoot(p0, p1, q);
        dist_swap.expect(same(d, incidence.segmentDistance(p1, p0, q)), "{any}", .{s[0..3]});
        foot_swap.expect(sameVec(f, incidence.segmentFoot(p1, p0, q)), "{any}", .{s[0..3]});
        // Bit for bit: measured from the end nearer the point, which moves with it (find A:
        // from the lesser end, which a mirror or a turn makes the other, the last bits
        // differed, and at the band's edge a verdict with them)
        for (EXACT) |m| {
            const dx = incidence.segmentDistance(m.apply(p0), m.apply(p1), m.apply(q));
            const fx = incidence.segmentFoot(m.apply(p0), m.apply(p1), m.apply(q));
            dist_exact.expect(same(d, dx), "{t} {any}: {e} against {e}", .{ m, s[0..3], d, dx });
            foot_exact.expect(sameVec(f, m.back(fx)), "{t} {any}: {any} against {any}", .{ m, s[0..3], f, m.back(fx) });
        }
        for (ROUNDING) |m| {
            const x = movedRounding(3, m, s[0..3].*);
            const dx = incidence.segmentDistance(x[0], x[1], x[2]);
            dist_rounding.expect(nearToRounding(d, dx, &x), "{t} {any}: {e} against {e}", .{ m, s[0..3], d, dx });
        }
    };
    try expectAll(&.{ lesser_swap, lesser_exact, dist_swap, foot_swap, dist_exact, foot_exact, dist_rounding });
}

test "symmetry: the decider's verdicts, either reading first, either gap first; its reach and band hold every distance not apart" {
    var prng = std.Random.DefaultPrng.init(SEED +% 3);
    const g: Gen = .{ .r = prng.random() };
    var either_swap: Check = .{ .name = "Decider.onEdgeOrLine: the readings' order (canonical.either)" };
    var gaps_swap: Check = .{ .name = "Decider.merged, Decider.edgesMeet: the gaps swapped (jointReach)" };
    var reach: Check = .{ .name = "Decider.reachOf: a distance past it is apart" };
    var band: Check = .{ .name = "Decider.band: past every limit's band" };
    for (PLACEMENTS) |placement| for (0..CASES * SHAPES.len) |_| {
        const scale = switch (placement) {
            .in_place => g.f(0, SPREAD),
            .far => g.f(0, 2) * FAR[0],
            .tiny => g.f(0, TINY),
        };
        const decide: incidence.Decider = .{ .tol = tol, .scale = scale };
        // Gaps of a vertex up to the zone, often 0 or the zone
        const ga = g.pick(&.{ 0, tol.zone }, tol.zone);
        const gb = g.pick(&.{ 0, tol.zone }, tol.zone);
        const limit = incidence.jointReach(tol, ga, gb);
        const d = @max(0, limit + g.pick(&.{ -1, 0, 1 }, 1) * g.sign() * g.f(0, 3) * canonical.Comparison.distance(0, limit, scale).band);
        // Bit for bit: the limit sums the gaps first, `xsect + (a + b)`, the same either way
        gaps_swap.expect(std.meta.eql(decide.merged(d, ga, gb), decide.merged(d, gb, ga)) and std.meta.eql(decide.edgesMeet(d, ga, gb), decide.edgesMeet(d, gb, ga)), "scale {e}, gaps {e} {e}, distance {e}", .{ scale, ga, gb, d });
        const vertex_reach = incidence.reach(tol, ga);
        const chord = d;
        const line = @max(0, d + g.sign() * g.f(0, 2) * canonical.Comparison.distance(0, vertex_reach, scale).band);
        const e1 = decide.onEdgeOrLine(chord, line, ga, gb);
        const e2 = canonical.either(decide.within(line, vertex_reach), decide.within(chord, incidence.jointReach(tol, ga, gb)));
        // The verdict reads the same; at the tolerance either part's comparison may be named
        either_swap.expect(std.meta.activeTag(e1) == std.meta.activeTag(e2), "scale {e}, chord {e}, line {e}", .{ scale, chord, line });
        const past = std.math.nextAfter(f64, decide.reachOf(limit), std.math.inf(f64));
        reach.expect(decide.within(past, limit) == .apart, "scale {e}, limit {e}: {any}", .{ scale, limit, decide.within(past, limit) });
        const widest = std.math.nextAfter(f64, limit + decide.band(), std.math.inf(f64));
        band.expect(decide.within(widest, limit) == .apart, "scale {e}, limit {e}", .{ scale, limit });
    };
    try expectAll(&.{ either_swap, gaps_swap, reach, band });
}

// ---------------------------------------------------------------------------------------
// canonical

/// A line through `p` and `q` (a model's edge's).
fn lineThrough(p: Vec3, q: Vec3) ?curves.Line {
    return curves.Line.through(p, q);
}

fn reversedLine(l: curves.Line) curves.Line {
    return .{ .o = l.o, .d = vec.neg(l.d), .known = null };
}

fn movedLine(m: Exact, l: curves.Line) curves.Line {
    return .{ .o = m.apply(l.o), .d = m.apply(l.d), .known = null };
}

fn planeOf(origin: Vec3, z: Vec3) surfaces.Plane {
    return .{ .frame = Frame.fromAxis(origin, z) };
}

/// The plane with its normal reversed (its `x` kept, `y` turned to keep it right-handed).
fn flipped(p: surfaces.Plane) surfaces.Plane {
    return .{ .frame = .{ .origin = p.frame.origin, .x = p.frame.x, .y = vec.neg(p.frame.y), .z = vec.neg(p.frame.z) } };
}

fn movedPlane(m: Exact, p: surfaces.Plane) surfaces.Plane {
    // A mirror turns the frame's handedness, which no comparison here reads
    return .{ .frame = .{ .origin = m.apply(p.frame.origin), .x = m.apply(p.frame.x), .y = m.apply(p.frame.y), .z = m.apply(p.frame.z) } };
}

test "symmetry: lines and planes the same, either way round, their points in either order, mirrored and turned" {
    var prng = std.Random.DefaultPrng.init(SEED +% 4);
    const g: Gen = .{ .r = prng.random() };
    var line_rev: Check = .{ .name = "sameLine: either line reversed" };
    var line_ends: Check = .{ .name = "sameLine: the piece's ends swapped" };
    var line_exact: Check = .{ .name = "sameLine: mirrored or turned about z" };
    var piece_rev: Check = .{ .name = "holdsPiece: the line or the piece reversed, its ends swapped" };
    var piece_exact: Check = .{ .name = "holdsPiece: mirrored or turned about z" };
    var offset_exact: Check = .{ .name = "lineOffset: reversed, mirrored or turned about z" };
    var offset_rounding: Check = .{ .name = "lineOffset: far out or turned about x" };
    var parallel_sym: Check = .{ .name = "parallel: swapped, either reversed, mirrored or turned about z" };
    var plane_flip: Check = .{ .name = "samePlane: either normal reversed" };
    var plane_swap: Check = .{ .name = "samePlane: swapped, the angle and the key" };
    var plane_exact: Check = .{ .name = "samePlane: mirrored or turned about z" };
    var holds: Check = .{ .name = "planeHolds: the normal reversed, mirrored or turned about z" };
    var holds_rounding: Check = .{ .name = "planeHolds: far out or turned about x, the height" };
    var tie: Check = .{ .name = "tieToRounding: swapped, both negated" };
    var largest: Check = .{ .name = "largestBand: at least every band a coordinate the tolerance takes has" };
    for (SHAPES) |shape| for (PLACEMENTS) |placement| for (0..CASES) |_| {
        const s = segmentPair(g, shape, placement);
        const a = lineThrough(s[0], s[1]) orelse continue;
        const b = lineThrough(s[2], s[3]) orelse continue;
        const at = s[0];
        const p = s[2];
        const q = s[3];
        const r = canonical.sameLine(a, b, at, p, q, tol);
        for ([_]curves.Line{ reversedLine(a), a }, [_]curves.Line{ b, reversedLine(b) }) |ax, bx| {
            line_rev.expect(sameComparisons(&r, &canonical.sameLine(ax, bx, at, p, q, tol)), "{any}", .{s});
        }
        const rq = canonical.sameLine(a, b, at, q, p, tol);
        line_ends.expect(sameComparisons(r[0..2], rq[0..2]) and sameComparison(r[2], rq[3]) and sameComparison(r[3], rq[2]), "{any}", .{s});
        for (EXACT) |m| {
            const rx = canonical.sameLine(movedLine(m, a), movedLine(m, b), m.apply(at), m.apply(p), m.apply(q), tol);
            line_exact.expect(sameComparisons(&r, &rx), "{t} {any}: {any} against {any}", .{ m, s, r, rx });
        }
        const scale = canonical.magnitude(&s);
        const h = canonical.holdsPiece(a, b.d, p, q, scale, tol);
        const hx = canonical.holdsPiece(reversedLine(a), vec.neg(b.d), q, p, scale, tol);
        piece_rev.expect(sameComparison(h[0], hx[0]) and sameComparison(h[1], hx[2]) and sameComparison(h[2], hx[1]), "{any}", .{s});
        for (EXACT) |m| {
            const hm = canonical.holdsPiece(movedLine(m, a), m.apply(b.d), m.apply(p), m.apply(q), scale, tol);
            piece_exact.expect(sameComparisons(&h, &hm), "{t} {any}", .{ m, s });
        }
        const off = canonical.lineOffset(a, p);
        offset_exact.expect(same(off, canonical.lineOffset(reversedLine(a), p)), "reversed {any}", .{s});
        for (EXACT) |m| offset_exact.expect(same(off, canonical.lineOffset(movedLine(m, a), m.apply(p))), "{t} {any}", .{ m, s });
        for (ROUNDING) |m| {
            const x = movedRounding(3, m, s[0..3].*);
            const ax = lineThrough(x[0], x[1]) orelse continue;
            // The line through the moved ends: its direction rounds, a lever over the
            // point's distance along it, so measured at the points' size times the lever
            const offx = canonical.lineOffset(ax, x[2]);
            const lever = @max(1, vec.distance(s[0], s[2]) / @max(vec.distance(s[0], s[1]), 1e-300));
            offset_rounding.expect(@abs(off - offx) <= lever * canonical.roundingAt(canonical.magnitude(&x)), "{t} {any}: {e} against {e}", .{ m, s, off, offx });
        }
        const par = canonical.parallel(a.d, b.d, tol);
        parallel_sym.expect(sameComparison(par, canonical.parallel(b.d, a.d, tol)), "swapped {any}", .{s});
        parallel_sym.expect(sameComparison(par, canonical.parallel(vec.neg(a.d), b.d, tol)), "reversed {any}", .{s});
        for (EXACT) |m| parallel_sym.expect(sameComparison(par, canonical.parallel(m.apply(a.d), m.apply(b.d), tol)), "{t} {any}", .{ m, s });

        // Planes: the first through `s[0]` square to the first segment, the second through
        // `s[2]` square to the second (near parallel, the shape's nearly one plane)
        const pa = planeOf(s[0], a.d);
        const pb = planeOf(s[2], b.d);
        const sp = canonical.samePlane(pa, pb, at, tol);
        for ([_]surfaces.Plane{ flipped(pa), pa, flipped(pa) }, [_]surfaces.Plane{ pb, flipped(pb), flipped(pb) }) |x, y| {
            plane_flip.expect(sameComparisons(&sp, &canonical.samePlane(x, y, at, tol)), "{any}", .{s});
        }
        // `b`'s origin on `a` is one-sided by design (the kept plane against the asked
        // one); the angle and the key are both planes'
        const spw = canonical.samePlane(pb, pa, at, tol);
        plane_swap.expect(sameComparisons(sp[0..2], spw[0..2]), "{any}: {any} against {any}", .{ s, sp, spw });
        for (EXACT) |m| {
            const spx = canonical.samePlane(movedPlane(m, pa), movedPlane(m, pb), m.apply(at), tol);
            plane_exact.expect(sameComparisons(&sp, &spx), "{t} {any}: {any} against {any}", .{ m, s, sp, spx });
        }
        const ph = canonical.planeHolds(pa, q, tol);
        holds.expect(sameComparison(ph, canonical.planeHolds(flipped(pa), q, tol)), "flipped {any}", .{s});
        for (EXACT) |m| holds.expect(sameComparison(ph, canonical.planeHolds(movedPlane(m, pa), m.apply(q), tol)), "{t} {any}", .{ m, s });
        for (ROUNDING) |m| {
            const o = m.apply(s[0]);
            const z = switch (m) {
                .far => a.d,
                .quarter_x => m.apply(a.d),
            };
            const phx = canonical.planeHolds(planeOf(o, z), m.apply(q), tol);
            holds_rounding.expect(nearToRounding(ph.measured, phx.measured, &.{ o, m.apply(q) }), "{t} {any}: {e} against {e}", .{ m, s, ph.measured, phx.measured });
        }

        const x = g.f(-1, 1) * tol.zone;
        const y = x + g.sign() * g.f(0, 2) * canonical.largestBand(tol);
        const t = canonical.tieToRounding(tol, x, y);
        tie.expect(t == canonical.tieToRounding(tol, y, x) and t == canonical.tieToRounding(tol, -x, -y), "{e} {e}", .{ x, y });
        const size = g.f(0, 1) * tol.zone / SCALE_GUARD;
        largest.expect(canonical.Comparison.distance(x, tol.zone, size).band <= canonical.largestBand(tol), "size {e}", .{size});
    };
    try expectAll(&.{ line_rev, line_ends, line_exact, piece_rev, piece_exact, offset_exact, offset_rounding, parallel_sym, plane_flip, plane_swap, plane_exact, holds, holds_rounding, tie, largest });
}

// ---------------------------------------------------------------------------------------
// The paves' edge–edge: closest points of two lines and of two segments (incidence)

fn sameSegmentsNear(a: incidence.SegmentsNear, b: incidence.SegmentsNear) bool {
    return a.parallel == b.parallel and same(a.distance, b.distance) and sameVec(a.p, b.p) and sameVec(a.q, b.q);
}

test "symmetry: the paves' closest points of two lines and of two segments, swapped, reversed, mirrored and turned" {
    var prng = std.Random.DefaultPrng.init(SEED +% 5);
    const g: Gen = .{ .r = prng.random() };
    var lines_swap: Check = .{ .name = "closestOnLines: swapped" };
    var lines_rev: Check = .{ .name = "closestOnLines: a direction reversed" };
    var lines_exact: Check = .{ .name = "closestOnLines: mirrored or turned about z" };
    var segs_swap: Check = .{ .name = "segmentsNearest: swapped" };
    var segs_rev: Check = .{ .name = "segmentsNearest: either segment or both reversed" };
    var segs_exact: Check = .{ .name = "segmentsNearest: mirrored or turned about z" };
    var segs_rounding: Check = .{ .name = "segmentsNearest: far out or turned about x, the distance" };
    for (SHAPES) |shape| for (PLACEMENTS) |placement| for (0..CASES) |_| {
        const s = segmentPair(g, shape, placement);
        const p = s[0];
        const d = vec.sub(s[1], s[0]);
        const q = s[2];
        const e = vec.sub(s[3], s[2]);
        const l = incidence.closestOnLines(p, d, q, e);
        const lsw = incidence.closestOnLines(q, e, p, d);
        lines_swap.expect((l == null) == (lsw == null) and (l == null or (same(l.?[0], lsw.?[1]) and same(l.?[1], lsw.?[0]))), "{any}: {any} against {any}", .{ s, l, lsw });
        const lrev = incidence.closestOnLines(p, vec.neg(d), q, e);
        lines_rev.expect((l == null) == (lrev == null) and (l == null or (same(l.?[0], -lrev.?[0]) and same(l.?[1], lrev.?[1]))), "{any}: {any} against {any}", .{ s, l, lrev });
        for (EXACT) |m| {
            const lx = incidence.closestOnLines(m.apply(p), m.apply(d), m.apply(q), m.apply(e));
            lines_exact.expect((l == null) == (lx == null) and (l == null or (same(l.?[0], lx.?[0]) and same(l.?[1], lx.?[1]))), "{t} {any}: {any} against {any}", .{ m, s, l, lx });
        }
        // Every rewrite that rounds nothing, bit for bit: each segment read from its middle,
        // the ties at their centroid
        const r = incidence.segmentsNearest(s[0], s[1], s[2], s[3]);
        const sw = incidence.segmentsNearest(s[2], s[3], s[0], s[1]);
        segs_swap.expect(sw.parallel == r.parallel and same(r.distance, sw.distance) and sameVec(r.p, sw.q) and sameVec(r.q, sw.p), "{any}: {any} against {any}", .{ s, r, sw });
        for ([_][4]Vec3{ .{ s[1], s[0], s[2], s[3] }, .{ s[0], s[1], s[3], s[2] }, .{ s[1], s[0], s[3], s[2] } }) |x| {
            const rx = incidence.segmentsNearest(x[0], x[1], x[2], x[3]);
            segs_rev.expect(sameSegmentsNear(r, rx), "{any}: {any} against {any}", .{ x, r, rx });
        }
        for (EXACT) |m| {
            const x = moved(4, m, s);
            var rx = incidence.segmentsNearest(x[0], x[1], x[2], x[3]);
            rx.p = m.back(rx.p);
            rx.q = m.back(rx.q);
            segs_exact.expect(sameSegmentsNear(r, rx), "{t} {any}: {any} against {any}", .{ m, s, r, rx });
        }
        for (ROUNDING) |m| {
            const x = movedRounding(4, m, s);
            const rx = incidence.segmentsNearest(x[0], x[1], x[2], x[3]);
            segs_rounding.expect(nearToRounding(r.distance, rx.distance, &x), "{t} {any}: {e} against {e}", .{ m, s, r.distance, rx.distance });
        }
    };
    try expectAll(&.{ lines_swap, lines_rev, lines_exact, segs_swap, segs_rev, segs_exact, segs_rounding });
}

// ---------------------------------------------------------------------------------------
// predicates

/// The sign of a predicate's value.
fn signOf(x: f64) i2 {
    return if (x > 0) 1 else if (x < 0) -1 else 0;
}

/// A permutation of four, and its parity.
const Permutation = struct { p: [4]usize, odd: bool };

/// The permutations of four.
fn permutations4() [24]Permutation {
    var out: [24]Permutation = undefined;
    var n: usize = 0;
    for (0..4) |a| for (0..4) |b| for (0..4) |c| for (0..4) |d| {
        if (a == b or a == c or a == d or b == c or b == d or c == d) continue;
        const p = [4]usize{ a, b, c, d };
        var inversions: usize = 0;
        for (0..4) |i| for (i + 1..4) |j| {
            if (p[i] > p[j]) inversions += 1;
        };
        out[n] = .{ .p = p, .odd = inversions % 2 == 1 };
        n += 1;
    };
    return out;
}

/// Points for the predicates: random, or on a line or a plane or a circle to the last
/// bits (Shewchuk's near-degenerate grid: a hair off exact degeneracy).
fn predicatePoints(g: Gen, degenerate: bool, placement: Placement) [4]Vec3 {
    var out: [4]Vec3 = .{ g.point(), g.point(), g.point(), g.point() };
    if (degenerate) {
        // Three on a line and the fourth in their plane (orient2d and orient3d at 0), each
        // nudged a few ulps
        const t = [4]f64{ 0, 1, g.f(-1, 2), g.f(-1, 2) };
        const d = vec.sub(out[1], out[0]);
        const e = vec.sub(out[3], out[0]);
        for (&out, 0..) |*p, k| {
            p.* = if (k < 3) vec.addScaled(out[0], d, t[k]) else vec.addScaled(vec.addScaled(out[0], d, t[2]), e, t[3]);
            for (p) |*c| {
                for (0..g.r.uintLessThan(usize, 4)) |_| c.* = std.math.nextAfter(f64, c.*, if (g.r.boolean()) std.math.inf(f64) else -std.math.inf(f64));
            }
        }
    }
    place(placement, &out);
    return out;
}

/// Four points of the plane on a circle to the last bits (incircle at 0).
fn cocircular(g: Gen, placement: Placement) [4]Vec2 {
    const c: Vec2 = .{ g.f(-SPREAD, SPREAD), g.f(-SPREAD, SPREAD) };
    const r = g.f(0.1, SPREAD);
    var out: [4]Vec2 = undefined;
    for (&out) |*p| {
        const angle = g.f(0, 2 * std.math.pi);
        p.* = .{ c[0] + r * @cos(angle), c[1] + r * @sin(angle) };
        if (g.r.boolean()) p.*[0] = std.math.nextAfter(f64, p.*[0], std.math.inf(f64));
    }
    for (&out) |*p| p.* = switch (placement) {
        .in_place => p.*,
        .far => .{ p.*[0] + FAR[0], p.*[1] + FAR[1] },
        .tiny => .{ p.*[0] * TINY, p.*[1] * TINY },
    };
    return out;
}

fn xy(p: Vec3) Vec2 {
    return .{ p[0], p[1] };
}

test "symmetry: the exact predicates' signs under every order of their points, mirrored, turned and scaled" {
    var prng = std.Random.DefaultPrng.init(SEED +% 6);
    const g: Gen = .{ .r = prng.random() };
    var o2: Check = .{ .name = "orient2d: reordered (the order's parity), mirrored, turned, doubled" };
    var o3: Check = .{ .name = "orient3d: reordered, mirrored, turned, doubled" };
    var ic: Check = .{ .name = "incircle: reordered, mirrored, turned, doubled" };
    for (PLACEMENTS) |placement| for (0..CASES * SHAPES.len) |k| {
        const pts = predicatePoints(g, k % 2 == 0, placement);
        // orient2d is a 3×3 determinant: antisymmetric in its three points
        const p2 = [3]Vec2{ xy(pts[0]), xy(pts[1]), xy(pts[2]) };
        const s2 = signOf(predicates.orient2d(p2[0], p2[1], p2[2]));
        for (PERMUTATIONS4) |perm| {
            if (perm.p[3] != 3) continue;
            const x = predicates.orient2d(p2[perm.p[0]], p2[perm.p[1]], p2[perm.p[2]]);
            o2.expect(signOf(x) == if (perm.odd) -s2 else s2, "{any} {any}", .{ p2, perm.p });
        }
        for (EXACT_2D) |m| {
            const x = predicates.orient2d(m.apply2(p2[0]), m.apply2(p2[1]), m.apply2(p2[2]));
            o2.expect(signOf(x) == if (m.mirrors()) -s2 else s2, "{t} {any}", .{ m, p2 });
        }
        o2.expect(signOf(predicates.orient2d(vec.scale2(p2[0], 2), vec.scale2(p2[1], 2), vec.scale2(p2[2], 2))) == s2, "doubled {any}", .{p2});
        // orient3d is a 4×4 determinant: antisymmetric in its four points
        const s3 = signOf(predicates.orient3d(pts[0], pts[1], pts[2], pts[3]));
        for (PERMUTATIONS4) |perm| {
            const x = predicates.orient3d(pts[perm.p[0]], pts[perm.p[1]], pts[perm.p[2]], pts[perm.p[3]]);
            o3.expect(signOf(x) == if (perm.odd) -s3 else s3, "{any} {any}", .{ pts, perm.p });
        }
        for (EXACT) |m| {
            const x = predicates.orient3d(m.apply(pts[0]), m.apply(pts[1]), m.apply(pts[2]), m.apply(pts[3]));
            o3.expect(signOf(x) == if (m.mirrors()) -s3 else s3, "{t} {any}", .{ m, pts });
        }
        // A quarter turn about x swaps y and z: exact, and no mirror
        const qx = movedRounding(4, .quarter_x, pts);
        o3.expect(signOf(predicates.orient3d(qx[0], qx[1], qx[2], qx[3])) == s3, "turned about x {any}", .{pts});
        o3.expect(signOf(predicates.orient3d(vec.scale(pts[0], 2), vec.scale(pts[1], 2), vec.scale(pts[2], 2), vec.scale(pts[3], 2))) == s3, "doubled {any}", .{pts});
        // incircle is the 4×4 determinant of (x, y, x² + y², 1): antisymmetric in its four
        const c = if (k % 2 == 0) cocircular(g, placement) else [4]Vec2{ xy(pts[0]), xy(pts[1]), xy(pts[2]), xy(pts[3]) };
        const si = signOf(predicates.incircle(c[0], c[1], c[2], c[3]));
        for (PERMUTATIONS4) |perm| {
            const x = predicates.incircle(c[perm.p[0]], c[perm.p[1]], c[perm.p[2]], c[perm.p[3]]);
            ic.expect(signOf(x) == if (perm.odd) -si else si, "{any} {any}", .{ c, perm.p });
        }
        for (EXACT_2D) |m| {
            const x = predicates.incircle(m.apply2(c[0]), m.apply2(c[1]), m.apply2(c[2]), m.apply2(c[3]));
            ic.expect(signOf(x) == if (m.mirrors()) -si else si, "{t} {any}", .{ m, c });
        }
        ic.expect(signOf(predicates.incircle(vec.scale2(c[0], 2), vec.scale2(c[1], 2), vec.scale2(c[2], 2), vec.scale2(c[3], 2))) == si, "doubled {any}", .{c});
    };
    try expectAll(&.{ o2, o3, ic });
}

// ---------------------------------------------------------------------------------------
// overlay

/// A closed outline of an overlay input: a triangle, or a disc as two arcs.
const Outline = struct {
    edges: [OUTLINE_MOST]overlay.InputEdge = undefined,
    len: usize = 0,

    fn add(o: *Outline, e: overlay.InputEdge) void {
        o.edges[o.len] = e;
        o.len += 1;
    }

    fn triangle(p: [3]Vec2) Outline {
        var o: Outline = .{};
        for (0..3) |i| o.add(.{ .a = p[i], .b = p[(i + 1) % 3] });
        return o;
    }

    /// The disc about `c` of radius `r`, cut at the angles `start` and `start + π + skew`.
    fn disc(c: Vec2, r: f64, start: f64, skew: f64) Outline {
        const at = struct {
            fn at(cc: Vec2, rr: f64, angle: f64) Vec2 {
                return .{ cc[0] + rr * @cos(angle), cc[1] + rr * @sin(angle) };
            }
        }.at;
        const a = at(c, r, start);
        const b = at(c, r, start + std.math.pi + skew);
        var o: Outline = .{};
        o.add(.{ .a = a, .b = b, .arc = .{ .c = c, .r = r, .ccw = true } });
        o.add(.{ .a = b, .b = a, .arc = .{ .c = c, .r = r, .ccw = true } });
        return o;
    }

    /// Started at its `k`-th edge.
    fn startedAt(o: Outline, k: usize) Outline {
        var out: Outline = .{};
        for (0..o.len) |i| out.add(o.edges[(i + k) % o.len]);
        return out;
    }

    /// Run the other way: each edge from its end to its start, an arc turning the other way.
    fn reversed(o: Outline) Outline {
        var out: Outline = .{};
        var i = o.len;
        while (i > 0) {
            i -= 1;
            const e = o.edges[i];
            out.add(.{ .a = e.b, .b = e.a, .arc = if (e.arc) |arc| .{ .c = arc.c, .r = arc.r, .ccw = !arc.ccw } else null });
        }
        return out;
    }

    /// Moved by an exact move of the plane: a mirror turns an arc's way round.
    fn moved(o: Outline, m: Exact) Outline {
        var out: Outline = .{};
        for (o.edges[0..o.len]) |e| out.add(.{ .a = m.apply2(e.a), .b = m.apply2(e.b), .arc = if (e.arc) |arc| .{ .c = m.apply2(arc.c), .r = arc.r, .ccw = arc.ccw != m.mirrors() } else null });
        return out;
    }
};

/// What an overlay of two outlines decides: refused (and why), or its corners that edges
/// use, sorted, mapped back by `back`, how many smooth vertices (a circle is cut where it is
/// greatest and least by x, `Overlay.Anchors`: they stand elsewhere on one turned a quarter,
/// and decide nothing), edges and faces, and the nearest features of the two inputs below the
/// minimum feature size.
const Arranged = struct {
    refused: ?anyerror = null,
    vertices: [ARRANGED_MOST]Vec2 = undefined,
    count: usize = 0,
    smooth: usize = 0,
    edges: usize = 0,
    faces: usize = 0,
    near: ?overlay.Near = null,

    /// The same to D27's band at the coordinates' size: the refusal, the counts, each
    /// vertex (when `vertices`), the nearest features' distance.
    fn alike(x: Arranged, y: Arranged, size: f64, vertices: bool) bool {
        if (x.refused != null or y.refused != null) return sameRefusal(x.refused, y.refused);
        if (x.count != y.count or x.smooth != y.smooth or x.edges != y.edges or x.faces != y.faces) return false;
        const band = canonical.roundingAt(size);
        // Each vertex has one in the other within the band (sorted, two a rounding apart
        // in x may come in either order)
        if (vertices) for (x.vertices[0..x.count]) |p| {
            for (y.vertices[0..y.count]) |q| {
                if (vec.distance2(p, q) <= band) break;
            } else return false;
        };
        if ((x.near == null) != (y.near == null)) return false;
        if (x.near) |n| return @abs(n.distance - y.near.?.distance) <= band and n.limit == y.near.?.limit;
        return true;
    }

    fn same(x: Arranged, y: Arranged) bool {
        if (x.refused != null or y.refused != null) return sameRefusal(x.refused, y.refused);
        if (x.count != y.count or x.smooth != y.smooth or x.edges != y.edges or x.faces != y.faces) return false;
        for (x.vertices[0..x.count], y.vertices[0..y.count]) |p, q| if (!sameVec2(p, q)) return false;
        if ((x.near == null) != (y.near == null)) return false;
        if (x.near) |n| return n.distance == y.near.?.distance and n.limit == y.near.?.limit;
        return true;
    }
};

fn lessVec2(_: void, p: Vec2, q: Vec2) bool {
    return p[0] < q[0] or (p[0] == q[0] and p[1] < q[1]);
}

/// The overlay of `first` and then `second` as inputs, its answers mapped back by `m`
/// (null: none).
fn arrange(first: Outline, second: Outline, m: ?Exact) !Arranged {
    var o = overlay.Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    for ([2]Outline{ first, second }) |outline| {
        _ = try o.addInput();
        for (outline.edges[0..outline.len]) |e| try o.addEdge(e);
    }
    var out: Arranged = .{};
    o.run() catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return .{ .refused = err },
    };
    out.near = o.nearAcrossInputs() catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return .{ .refused = err },
    };
    var used: std.ArrayList(u32) = .empty;
    defer used.deinit(talloc.allocator());
    for (o.edges.items) |e| try used.appendSlice(talloc.allocator(), &.{ e.a, e.b });
    std.mem.sort(u32, used.items, {}, std.sort.asc(u32));
    var last: ?u32 = null;
    for (used.items) |v| {
        if (last == v) continue;
        last = v;
        if (o.joints.items[v] == .smooth) {
            out.smooth += 1;
            continue;
        }
        if (out.count == ARRANGED_MOST) return error.TestUnexpectedResult;
        const p = o.point(v);
        out.vertices[out.count] = if (m) |move| move.back2(p) else p;
        out.count += 1;
    }
    std.mem.sort(Vec2, out.vertices[0..out.count], {}, lessVec2);
    out.edges = o.edges.items.len;
    out.faces = o.faces.items.len;
    return out;
}

const OverlayShape = enum { lines, line_arc, arcs, line_near_arc, arcs_near };

fn point2(g: Gen) Vec2 {
    return .{ g.f(-SPREAD, SPREAD), g.f(-SPREAD, SPREAD) };
}

/// A triangle with corners `p` (any way round) whose first side runs `off` from the
/// circle about `c` of radius `r`, outside it: a side near tangent to it.
fn triangleBeside(g: Gen, c: Vec2, r: f64, off: f64) [3]Vec2 {
    const angle = g.f(0, 2 * std.math.pi);
    const n: Vec2 = .{ @cos(angle), @sin(angle) };
    const foot = vec.addScaled2(c, n, r + off);
    const along: Vec2 = .{ -n[1], n[0] };
    return .{ vec.addScaled2(foot, along, -g.f(0.3, 2)), vec.addScaled2(foot, along, g.f(0.3, 2)), vec.addScaled2(foot, n, g.f(0.5, 2)) };
}

/// Two outlines of a shape: triangles crossing, a triangle across a disc, two discs
/// crossing; a triangle's side about the zone off a disc, two discs about the zone apart
/// (or at the zone to a band, `at_band`).
fn outlinePair(g: Gen, shape: OverlayShape, at_band: bool, placement: Placement) [2]Outline {
    const zone = tol.zone;
    const off = if (at_band) zone + BAND_STEPS[g.r.uintLessThan(usize, BAND_STEPS.len)] * bandAt(placement) else zone * g.f(-1.5, 1.5);
    const c = point2(g);
    const r = g.f(0.3, 1.5);
    const disc = Outline.disc(c, r, g.f(0, 2 * std.math.pi), g.f(-1, 1));
    var pair: [2]Outline = switch (shape) {
        .lines => .{ Outline.triangle(.{ point2(g), point2(g), point2(g) }), Outline.triangle(.{ point2(g), point2(g), point2(g) }) },
        .line_arc => .{ disc, Outline.triangle(.{ c, point2(g), point2(g) }) },
        .arcs => .{ disc, Outline.disc(vec.addScaled2(c, .{ 1, 0 }, g.f(0.1, 2 * r)), g.f(0.3, 1.5), g.f(0, 2 * std.math.pi), g.f(-1, 1)) },
        .line_near_arc => .{ disc, Outline.triangle(triangleBeside(g, c, r, off)) },
        .arcs_near => blk: {
            const angle = g.f(0, 2 * std.math.pi);
            const r2 = g.f(0.3, 1.5);
            // Outside, or inside the larger
            const outside = g.r.boolean();
            const dist = if (outside) r + r2 + off else @abs(r - r2) - off;
            if (!outside and !(dist > 0.01)) break :blk .{ disc, Outline.disc(vec.addScaled2(c, .{ @cos(angle), @sin(angle) }, r + r2 + off), r2, g.f(0, 2 * std.math.pi), g.f(-1, 1)) };
            break :blk .{ disc, Outline.disc(vec.addScaled2(c, .{ @cos(angle), @sin(angle) }, dist), r2, g.f(0, 2 * std.math.pi), g.f(-1, 1)) };
        },
    };
    for (&pair) |*o| for (o.edges[0..o.len]) |*e| {
        e.* = switch (placement) {
            .in_place => e.*,
            .far => .{ .a = vec.add2(e.a, .{ FAR[0], FAR[1] }), .b = vec.add2(e.b, .{ FAR[0], FAR[1] }), .arc = if (e.arc) |arc| .{ .c = vec.add2(arc.c, .{ FAR[0], FAR[1] }), .r = arc.r, .ccw = arc.ccw } else null },
            .tiny => .{ .a = vec.scale2(e.a, TINY), .b = vec.scale2(e.b, TINY), .arc = if (e.arc) |arc| .{ .c = vec.scale2(arc.c, TINY), .r = arc.r * TINY, .ccw = arc.ccw } else null },
        };
    };
    return pair;
}

test "symmetry: the overlay's crossings and touches, either input first, each outline started anywhere and run either way, mirrored and turned" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(SEED +% 7);
    const g: Gen = .{ .r = prng.random() };
    var swap: Check = .{ .name = "overlay: the inputs swapped" };
    var start: Check = .{ .name = "overlay: an outline started at another edge, to rounding" };
    var reverse: Check = .{ .name = "overlay: an outline run the other way (a hole: the same vertices), to rounding" };
    var exact: Check = .{ .name = "overlay: mirrored or turned a quarter, to rounding" };
    // Tiny placements put the zone past the features: the shapes at a micron are all one
    // point; kept in place and far out
    for (OVERLAY_SHAPES) |shape| for ([_]Placement{ .in_place, .far }) |placement| for (0..OVERLAY_CASES) |k| {
        const pair = outlinePair(g, shape, k % 3 == 0, placement);
        const a = pair[0];
        const b = pair[1];
        const base = try arrange(a, b, null);
        const sw = try arrange(b, a, null);
        swap.expect(base.same(sw), "{t} {t} {any} {any}: {any} against {any}", .{ shape, placement, a.edges[0..a.len], b.edges[0..b.len], base.refused, sw.refused });
        // Not bit for bit otherwise: a crossing is computed from a given edge's start (two
        // lines' from the first's, a line's with an arc from the line's), which a reversal,
        // a mirror or a turn changes, and its rounding grows near a tangent; a circle cut
        // once keeps the seam vertex of the arc given first. A disc touched by a side or
        // another disc (`line_near_arc`, `arcs_near`) is compared by what was decided
        // alone: refused or not, the counts, the nearest features
        const size: f64 = if (placement == .far) FAR[0] else SPREAD * 3;
        const vertices = shape != .line_near_arc and shape != .arcs_near;
        for (1..a.len) |s| {
            const x = try arrange(a.startedAt(s), b, null);
            start.expect(base.alike(x, size, vertices), "{t} {t} {any} {any} from {d}", .{ shape, placement, a.edges[0..a.len], b.edges[0..b.len], s });
        }
        for (1..b.len) |s| {
            const x = try arrange(a, b.startedAt(s), null);
            start.expect(base.alike(x, size, vertices), "{t} {t} {any} {any} second from {d}", .{ shape, placement, a.edges[0..a.len], b.edges[0..b.len], s });
        }
        // Run the other way an outline is a hole: the windings change, the arrangement's
        // vertices and edges do not
        for ([_][2]Outline{ .{ a.reversed(), b }, .{ a, b.reversed() } }) |x| {
            const rx = try arrange(x[0], x[1], null);
            reverse.expect(base.alike(rx, size, vertices), "{t} {t} {any} {any}", .{ shape, placement, x[0].edges[0..x[0].len], x[1].edges[0..x[1].len] });
        }
        for (EXACT_2D) |m| {
            const mx = try arrange(a.moved(m), b.moved(m), m);
            exact.expect(base.alike(mx, size, vertices), "{t} {t} {t} {any} {any}", .{ m, shape, placement, a.edges[0..a.len], b.edges[0..b.len] });
        }
    };
    try expectAll(&.{ swap, start, reverse, exact });
}

// ---------------------------------------------------------------------------------------
// in_face

/// A sheet of one planar face on z = 0 bounded by `ring` as given, its first corner first:
/// counter-clockwise faces up, clockwise down.
fn ringSheet(ring: []const Vec2, diag: *Diagnostics) !Body {
    var b = try primitives.Builder.init(talloc.allocator(), tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    var vertices: [FACE_CORNERS_MOST]types.VertexIndex = undefined;
    for (ring, 0..) |p, i| vertices[i] = try b.vertex(.{ p[0], p[1], 0 });
    var edges: [FACE_CORNERS_MOST]sew.EdgeSpec = undefined;
    for (0..ring.len) |i| edges[i] = try b.straight(vertices[i], vertices[(i + 1) % ring.len]);
    var area: f64 = 0;
    var box = geometry_types.Box2.empty;
    for (ring, 0..) |p, i| {
        const q = ring[(i + 1) % ring.len];
        area += p[0] * q[1] - q[0] * p[1];
        box.min = .{ @min(box.min[0], p[0]), @min(box.min[1], p[1]) };
        box.max = .{ @max(box.max[0], p[0]), @max(box.max[1], p[1]) };
    }
    const plane = try b.plane(Frame.world, &.{});
    const up = area > 0;
    // Faced down, the plane's u runs the same way: its box is the corners' box either way
    const specs = [1]sew.FaceSpec{.{ .surface = plane, .same_sense = up, .loops = &.{.{ .edges = edges[0..ring.len] }}, .uv_box = box }};
    return b.finish(&specs, .sheet);
}

/// Where `p` lies against the face of `ring` (`in_face.placeWithin`, a point of no gap),
/// at the decider of the ring's and the point's size.
fn placed(ring: []const Vec2, p: Vec2, diag: *Diagnostics) !in_face.Placed {
    var sheet = try ringSheet(ring, diag);
    defer sheet.deinit();
    var size: f64 = @max(@abs(p[0]), @abs(p[1]));
    for (ring) |q| size = @max(size, @max(@abs(q[0]), @abs(q[1])));
    const decide: incidence.Decider = .{ .tol = tol, .scale = size };
    return in_face.placeWithin(decide, .own, &sheet, types.FaceIndex.of(0), .{ p[0], p[1], 0 }, 0, null, diag);
}

fn samePlaced(a: in_face.Placed, b: in_face.Placed) bool {
    if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
    return switch (a) {
        .at_tolerance => |c| sameComparison(c, b.at_tolerance),
        else => true,
    };
}

test "symmetry: a point near a face's boundary, the loop started at any corner, mirrored and turned" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var prng = std.Random.DefaultPrng.init(SEED +% 8);
    const g: Gen = .{ .r = prng.random() };
    var start: Check = .{ .name = "in_face.placeWithin: the loop started at another corner" };
    var reverse: Check = .{ .name = "in_face.placeWithin: the loop run the other way" };
    var exact: Check = .{ .name = "in_face.placeWithin: mirrored or turned a quarter" };
    for ([_]Placement{ .in_place, .far }) |placement| for (0..FACE_CASES) |_| {
        // A convex ring counter-clockwise, its corners at angles drawn about a centre
        const n = 3 + g.r.uintLessThan(usize, FACE_CORNERS_MOST - 2);
        var angles: [FACE_CORNERS_MOST]f64 = undefined;
        for (angles[0..n]) |*a| a.* = g.f(0, 2 * std.math.pi);
        std.mem.sort(f64, angles[0..n], {}, std.sort.asc(f64));
        const c = point2(g);
        const r = g.f(0.5, SPREAD);
        const shift: Vec2 = if (placement == .far) .{ FAR[0], FAR[1] } else .{ 0, 0 };
        var ring: [FACE_CORNERS_MOST]Vec2 = undefined;
        for (ring[0..n], angles[0..n]) |*p, a| p.* = .{ shift[0] + c[0] + r * @cos(a), shift[1] + c[1] + r * @sin(a) };
        // Corners nearer than a few zones make a face the builder refuses: drawn again
        const ok = for (0..n) |i| {
            if (vec.distance2(ring[i], ring[(i + 1) % n]) < 0.05) break false;
        } else true;
        if (!ok) continue;
        for (0..FACE_POINTS) |_| {
            // Off a side, at a share along it (its ends, a hair in, anywhere), out or in by
            // about the reach, or at it to a band
            const i = g.r.uintLessThan(usize, n);
            const a = ring[i];
            const b = ring[(i + 1) % n];
            const t = g.pick(&ALONG, 1);
            const along = vec.sub2(b, a);
            const out = vec.normalized2(.{ along[1], -along[0] }).?;
            const band = bandAt(placement);
            const off = g.sign() * (if (g.r.boolean()) tol.xsect + BAND_STEPS[g.r.uintLessThan(usize, BAND_STEPS.len)] * band else tol.xsect * g.f(0, 2));
            const p = vec.addScaled2(vec.addScaled2(a, along, t), out, off);
            const base = placed(ring[0..n], p, &diag) catch |err| {
                std.debug.print("{any} {any}: {t}\n", .{ ring[0..n], p, err });
                return err;
            };
            for (1..n) |k| {
                var x: [FACE_CORNERS_MOST]Vec2 = undefined;
                for (0..n) |j| x[j] = ring[(j + k) % n];
                const px = try placed(x[0..n], p, &diag);
                start.expect(samePlaced(base, px), "{any} {any} from {d}: {any} against {any}", .{ ring[0..n], p, k, base, px });
            }
            // Run the other way, bit for bit: each edge's line is drawn through its middle,
            // the same line from either end (find E: through its start, from the other end
            // the distance rounded otherwise, and at the band's edge the verdict with it)
            var rev: [FACE_CORNERS_MOST]Vec2 = undefined;
            for (0..n) |j| rev[j] = ring[n - 1 - j];
            const pr = try placed(rev[0..n], p, &diag);
            reverse.expect(samePlaced(base, pr), "{any} {any} reversed: {any} against {any}", .{ ring[0..n], p, base, pr });
            for (EXACT_2D) |m| {
                var x: [FACE_CORNERS_MOST]Vec2 = undefined;
                for (0..n) |j| x[j] = m.apply2(ring[j]);
                const px = try placed(x[0..n], m.apply2(p), &diag);
                exact.expect(samePlaced(base, px), "{t} {any} {any}: {any} against {any}", .{ m, ring[0..n], p, base, px });
            }
        }
    };
    try expectAll(&.{ start, reverse, exact });
}

// ---------------------------------------------------------------------------------------
// weld_set, intern_set

/// A weld's outcome: refused (and why), or where each point stands.
const Welded = struct {
    refused: ?anyerror = null,
    places: [WELD_POINTS_MOST]Vec3 = undefined,

    fn same(x: Welded, y: Welded, n: usize) bool {
        if (x.refused != null or y.refused != null) return sameRefusal(x.refused, y.refused);
        for (x.places[0..n], y.places[0..n]) |p, q| if (!sameVec(p, q)) return false;
        return true;
    }
};

/// `points` welded at the zone in the order `order`, each point's place given back in the
/// points' own order and mapped back by `m`.
fn welded(points: []const Vec3, order: []const usize, m: ?Exact) !Welded {
    var given: [WELD_POINTS_MOST]Vec3 = undefined;
    for (order, 0..) |k, i| given[i] = if (m) |move| move.apply(points[k]) else points[k];
    var of: [WELD_POINTS_MOST]u32 = undefined;
    var out: std.ArrayList(Vec3) = .empty;
    defer out.deinit(talloc.allocator());
    weld_set.weld(talloc.allocator(), given[0..points.len], 0, tol.zone, 0, of[0..points.len], &out) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return .{ .refused = err },
    };
    var w: Welded = .{};
    for (order, of[0..points.len]) |k, o| w.places[k] = if (m) |move| move.back(out.items[o]) else out.items[o];
    return w;
}

fn shuffled(g: Gen, n: usize) [WELD_POINTS_MOST]usize {
    var order: [WELD_POINTS_MOST]usize = undefined;
    for (0..n) |i| order[i] = i;
    g.r.shuffle(usize, order[0..n]);
    return order;
}

fn identity(n: usize) [WELD_POINTS_MOST]usize {
    var order: [WELD_POINTS_MOST]usize = undefined;
    for (0..n) |i| order[i] = i;
    return order;
}

test "symmetry: points welded as a set, in any order, mirrored and turned" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(SEED +% 9);
    const g: Gen = .{ .r = prng.random() };
    var order_check: Check = .{ .name = "weld_set.weld: the points in another order" };
    var exact: Check = .{ .name = "weld_set.weld: mirrored or turned a quarter" };
    for ([_]Placement{ .in_place, .far }) |placement| for (0..WELD_CASES) |_| {
        // Clusters, each of points within 0.45 zones of a centre (one point), or a pair
        // the zone apart to a band, or an exact copy; the clusters many zones apart
        var points: [WELD_POINTS_MOST]Vec3 = undefined;
        var n: usize = 0;
        const z: f64 = if (placement == .far) FAR[2] else g.f(-SPREAD, SPREAD);
        const shift: Vec2 = if (placement == .far) .{ FAR[0], FAR[1] } else .{ 0, 0 };
        for (0..1 + g.r.uintLessThan(usize, 3)) |cluster| {
            const c: Vec2 = .{ shift[0] + g.f(-SPREAD, SPREAD) + 10 * @as(f64, @floatFromInt(cluster)), shift[1] + g.f(-SPREAD, SPREAD) };
            switch (g.r.uintLessThan(usize, 3)) {
                0 => for (0..1 + g.r.uintLessThan(usize, 3)) |_| {
                    const angle = g.f(0, 2 * std.math.pi);
                    const r = 0.45 * tol.zone * g.f(0, 1);
                    points[n] = .{ c[0] + r * @cos(angle), c[1] + r * @sin(angle), z };
                    n += 1;
                },
                1 => {
                    const angle = g.f(0, 2 * std.math.pi);
                    const d = tol.zone + BAND_STEPS[g.r.uintLessThan(usize, BAND_STEPS.len)] * bandAt(placement);
                    points[n] = .{ c[0], c[1], z };
                    points[n + 1] = .{ c[0] + d * @cos(angle), c[1] + d * @sin(angle), z };
                    n += 2;
                },
                else => {
                    points[n] = .{ c[0], c[1], z };
                    points[n + 1] = points[n];
                    points[n + 2] = .{ c[0] + 0.3 * tol.zone, c[1] - 0.2 * tol.zone, z };
                    n += 3;
                },
            }
        }
        const base = try welded(points[0..n], identity(n)[0..n], null);
        for (0..SHUFFLES) |_| {
            const order = shuffled(g, n);
            const x = try welded(points[0..n], order[0..n], null);
            order_check.expect(base.same(x, n), "{any} in {any}: {any} {any} against {any} {any}", .{ points[0..n], order[0..n], base.refused, base.places[0..n], x.refused, x.places[0..n] });
        }
        for (EXACT_2D) |m| {
            const x = try welded(points[0..n], identity(n)[0..n], m);
            exact.expect(base.same(x, n), "{t} {any}: {any} {any} against {any} {any}", .{ m, points[0..n], base.refused, base.places[0..n], x.refused, x.places[0..n] });
        }
    };
    try expectAll(&.{ order_check, exact });
}

/// Which items share a record: for each, the least item sharing its record (`null`:
/// refused), in the items' own order.
fn grouping(of: []const u32, order: []const usize) [SET_ITEMS_MOST]usize {
    var by_item: [SET_ITEMS_MOST]u32 = undefined;
    for (order, of) |k, l| by_item[k] = l;
    var out: [SET_ITEMS_MOST]usize = undefined;
    for (0..order.len) |k| {
        out[k] = for (0..order.len) |j| {
            if (by_item[j] == by_item[k]) break j;
        } else unreachable;
    }
    return out;
}

/// The pieces' lines decided in `order`, each run backwards where `backwards`, moved by `m`:
/// the grouping, or null where refused.
fn lineGroups(pieces: []const intern_set.Piece, order: []const usize, backwards: bool, m: ?Exact) !?[SET_ITEMS_MOST]usize {
    var given: [SET_ITEMS_MOST]intern_set.Piece = undefined;
    for (order, 0..) |k, i| {
        var p = pieces[k];
        if (m) |move| p = .{ move.apply(p[0]), move.apply(p[1]) };
        given[i] = if (backwards) .{ p[1], p[0] } else p;
    }
    var lines: intern_set.Decided(curves.Line) = .{};
    defer lines.deinit(talloc.allocator());
    intern_set.lines(talloc.allocator(), tol, given[0..order.len], &lines) catch |err| switch (err) {
        error.AtTolerance => return null,
        else => return err,
    };
    return grouping(lines.of.items, order);
}

/// The faces' planes decided in `order`, moved by `m`: the grouping, or null where refused.
fn planeGroups(corners: []const [3]Vec3, order: []const usize, m: ?Exact) !?[SET_ITEMS_MOST]usize {
    var moved_corners: [SET_ITEMS_MOST][3]Vec3 = undefined;
    var faces: [SET_ITEMS_MOST]intern_set.Face = undefined;
    for (order, 0..) |k, i| {
        for (&moved_corners[i], corners[k]) |*q, p| q.* = if (m) |move| move.apply(p) else p;
        const c = moved_corners[i];
        const x = vec.normalized(vec.sub(c[1], c[0])).?;
        const n = vec.normalized(vec.cross(vec.sub(c[1], c[0]), vec.sub(c[2], c[0]))).?;
        faces[i] = .{ .frame = Frame.init(c[0], x, n), .holds = &moved_corners[i] };
    }
    var planes: intern_set.Decided(surfaces.Plane) = .{};
    defer planes.deinit(talloc.allocator());
    intern_set.planes(talloc.allocator(), tol, faces[0..order.len], &planes) catch |err| switch (err) {
        error.AtTolerance => return null,
        else => return err,
    };
    return grouping(planes.of.items, order);
}

fn sameGroups(a: ?[SET_ITEMS_MOST]usize, b: ?[SET_ITEMS_MOST]usize, n: usize) bool {
    if (a == null or b == null) return a == null and b == null;
    return std.mem.eql(usize, a.?[0..n], b.?[0..n]);
}

/// A lift off the common line or plane: within the zone, or at it to a band.
fn lift(g: Gen, placement: Placement) f64 {
    return if (g.r.uintLessThan(usize, 3) == 0) tol.zone + BAND_STEPS[g.r.uintLessThan(usize, BAND_STEPS.len)] * bandAt(placement) else g.f(-0.6, 0.6) * tol.zone;
}

test "symmetry: lines and planes decided as sets, the items in any order, run either way, mirrored and turned" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(SEED +% 10);
    const g: Gen = .{ .r = prng.random() };
    var line_order: Check = .{ .name = "intern_set.lines: the pieces in another order, or run backwards" };
    var line_exact: Check = .{ .name = "intern_set.lines: mirrored or turned about z" };
    var plane_order: Check = .{ .name = "intern_set.planes: the faces in another order" };
    var plane_exact: Check = .{ .name = "intern_set.planes: mirrored or turned about z" };
    for ([_]Placement{ .in_place, .far }) |placement| for (0..SET_CASES) |_| {
        const at: Vec3 = if (placement == .far) FAR else .{ 0, 0, 0 };
        // Pieces along one line, apart along it, each end lifted off it by up to 0.6 zones
        // across or at the zone to a band
        const o = vec.add(at, g.point());
        const d = g.unit();
        const n = 2 + g.r.uintLessThan(usize, SET_ITEMS_MOST - 1);
        var pieces: [SET_ITEMS_MOST]intern_set.Piece = undefined;
        for (pieces[0..n], 0..) |*p, i| {
            const s: f64 = 2 * @as(f64, @floatFromInt(i));
            const a = vec.addScaled(vec.addScaled(o, d, s), g.across(d), lift(g, placement));
            const b = vec.addScaled(vec.addScaled(o, d, s + g.f(0.3, 1.5)), g.across(d), lift(g, placement));
            p.* = if (g.r.boolean()) .{ a, b } else .{ b, a };
        }
        const base = try lineGroups(pieces[0..n], identity(n)[0..n], false, null);
        for (0..SHUFFLES) |k| {
            const order = shuffled(g, n);
            const x = try lineGroups(pieces[0..n], order[0..n], k % 2 == 1, null);
            line_order.expect(sameGroups(base, x, n), "{any} in {any}: {any} against {any}", .{ pieces[0..n], order[0..n], base, x });
        }
        for (EXACT) |m| {
            const x = try lineGroups(pieces[0..n], identity(n)[0..n], false, m);
            line_exact.expect(sameGroups(base, x, n), "{t} {any}: {any} against {any}", .{ m, pieces[0..n], base, x });
        }
        // Triangles in one plane, apart in it, each corner lifted off it as the pieces' ends
        const normal = g.unit();
        const u = g.across(normal);
        const v = vec.cross(normal, u);
        var corners: [SET_ITEMS_MOST][3]Vec3 = undefined;
        for (corners[0..n], 0..) |*c, i| {
            const base_point = vec.addScaled(o, u, 3 * @as(f64, @floatFromInt(i)));
            const shape = [3]Vec2{ .{ 0, 0 }, .{ g.f(0.5, 2), g.f(-0.3, 0.3) }, .{ g.f(-0.3, 0.3), g.f(0.5, 2) } };
            for (c, shape) |*q, s| q.* = vec.addScaled(vec.addScaled(vec.addScaled(base_point, u, s[0]), v, s[1]), normal, lift(g, placement));
        }
        const pbase = try planeGroups(corners[0..n], identity(n)[0..n], null);
        for (0..SHUFFLES) |_| {
            const order = shuffled(g, n);
            const x = try planeGroups(corners[0..n], order[0..n], null);
            plane_order.expect(sameGroups(pbase, x, n), "{any} in {any}: {any} against {any}", .{ corners[0..n], order[0..n], pbase, x });
        }
        for (EXACT) |m| {
            const x = try planeGroups(corners[0..n], identity(n)[0..n], m);
            plane_exact.expect(sameGroups(pbase, x, n), "{t} {any}: {any} against {any}", .{ m, corners[0..n], pbase, x });
        }
    };
    try expectAll(&.{ line_order, line_exact, plane_order, plane_exact });
}

// ---------------------------------------------------------------------------------------
// Find A (the symmetry audit, 2026-12-10): a segment measured from its lesser end, which a
// mirror makes the other

test "symmetry find A: a point the tolerance and a band off an edge is apart in place and at the tolerance mirrored in x (segmentDistance, segmentSegment)" {
    const p0: Vec3 = .{ 0.6, -0.3, 1.4 };
    const p1: Vec3 = .{ -0.3, -0.8, 0.9 };
    const q: Vec3 = .{ 0.1499902871413668, -0.5499825168544602, 1.15 };
    const q_end: Vec3 = .{ -0.3356526440372653, 0.3241747592670775, 1.15 };
    const m = Exact.mirror_x;
    const decide: incidence.Decider = .{ .tol = tol, .scale = canonical.magnitude(&.{ p0, p1, q, q_end }) };
    // In place 2.00000000199306e-5, apart; mirrored 2.0000000019849724e-5, at the tolerance
    const d = incidence.segmentDistance(p0, p1, q);
    const dm = incidence.segmentDistance(m.apply(p0), m.apply(p1), m.apply(q));
    errdefer std.debug.print("segmentDistance {e}, mirrored {e}\n", .{ d, dm });
    try testing.expectEqual(std.meta.activeTag(decide.within(d, tol.xsect)), std.meta.activeTag(decide.within(dm, tol.xsect)));
    const s = distance.segmentSegment(p0, p1, q, q_end).distance;
    const sm = distance.segmentSegment(m.apply(p0), m.apply(p1), m.apply(q), m.apply(q_end)).distance;
    errdefer std.debug.print("segmentSegment {e}, mirrored {e}\n", .{ s, sm });
    try testing.expectEqual(std.meta.activeTag(decide.edgesMeet(s, 0, 0)), std.meta.activeTag(decide.edgesMeet(sm, 0, 0)));
    try testing.expectEqual(d, dm);
    try testing.expectEqual(s, sm);
}

test "symmetry find A: two segments 1e-9 apart and parallel to 1e-9, mirrored in x, are measured 2.5e-11 apart, past the band (segmentSegment)" {
    // Whether the common perpendicular falls inside both was a rounding's: in place it did
    // (9.744896920478048e-10), mirrored not, and the end's distance was taken
    // (9.999999347380336e-10). Solved about the middles by the cross product, alike
    const s = [4]Vec3{ .{ -1.562569883048416, 1.9420658872680705, 0.20139661270471265 }, .{ 1.6921956616529172, -1.9360093934992115, 0.33628727042397744 }, .{ -1.1338221866382638, 1.4312100921567548, 0.21916565338743207 }, .{ 2.5834952707085344, -2.997998937253542, 0.3732263337591057 } };
    const m = Exact.mirror_x;
    const x = moved(4, m, s);
    const d = distance.segmentSegment(s[0], s[1], s[2], s[3]).distance;
    const dm = distance.segmentSegment(x[0], x[1], x[2], x[3]).distance;
    errdefer std.debug.print("{e}, mirrored {e}\n", .{ d, dm });
    try testing.expectEqual(d, dm);
}

// ---------------------------------------------------------------------------------------
// Find B (the symmetry audit, 2026-12-10): a triangle's nearest point solved from its first
// corner, the triangles' distance from their order

test "symmetry find B: a point the tolerance and a band over a triangle is apart, and at the tolerance with the corners started at the second (closestOnTriangle)" {
    const t = [3]Vec3{ .{ 1.6, -1.8, -0.9 }, .{ 0.1, 0.4, 1.4 }, .{ -0.5, 0.6, 0 } };
    const p: Vec3 = .{ 0.3999860293872273, -0.26668040048939234, 0.16667069209746554 };
    const decide: incidence.Decider = .{ .tol = tol, .scale = canonical.magnitude(&.{ t[0], t[1], t[2], p }) };
    // 2.000000002566053e-5 apart; from the second corner 2.0000000025455473e-5, at the
    // tolerance
    const a = vec.distance(p, distance.closestOnTriangle(p, t));
    const b = vec.distance(p, distance.closestOnTriangle(p, .{ t[1], t[2], t[0] }));
    errdefer std.debug.print("{e}, from the second corner {e}\n", .{ a, b });
    try testing.expectEqual(std.meta.activeTag(decide.within(a, tol.xsect)), std.meta.activeTag(decide.within(b, tol.xsect)));
    try testing.expectEqual(a, b);
}

test "symmetry find B: two triangles' distance changes with their corners' order (triangleTriangle)" {
    const a = [3]Vec3{ .{ 0.16249278379548437, 0.07302071235834529, 1.7113164750172625 }, .{ 0.38764737160642637, -1.0645246648335909, 1.7047076877078586 }, .{ -1.1354507168062165, -0.7053565281122505, 0.21996845580014668 } };
    const b = [3]Vec3{ .{ -0.34547284937513245, -1.9328879180290968, 0.6665982812643763 }, .{ -0.7602479732291669, 0.08262925290966638, -0.2932761868128524 }, .{ 0.3147305021299278, -1.0756303002918692, 0.4817959402869616 } };
    // 0.4528153468187005, and 0.4528153468187006 with the first started at its second
    // corner and the second run the other way from its first
    const d = distance.triangleTriangle(a, b).distance;
    const dx = distance.triangleTriangle(.{ a[1], a[2], a[0] }, .{ b[0], b[2], b[1] }).distance;
    errdefer std.debug.print("{e}, reordered {e}\n", .{ d, dx });
    try testing.expectEqual(d, dx);
}

// ---------------------------------------------------------------------------------------
// Find C (the symmetry audit, 2026-12-10): the decider's limit sums two gaps in the order
// given

test "symmetry find C: two vertices with gaps 9e-6 and 6e-6 are apart one way round and at the tolerance the other (Decider.merged, Decider.edgesMeet)" {
    // `(xsect + a) + b`: 3.5e-5 one way, 3.5000000000000004e-5 the other
    const decide: incidence.Decider = .{ .tol = tol, .scale = 1 };
    const d: f64 = 3.500000001421086e-5;
    errdefer std.debug.print("{any} against {any}\n", .{ decide.merged(d, 9e-6, 6e-6), decide.merged(d, 6e-6, 9e-6) });
    try testing.expectEqual(std.meta.activeTag(decide.merged(d, 9e-6, 6e-6)), std.meta.activeTag(decide.merged(d, 6e-6, 9e-6)));
    try testing.expectEqual(std.meta.activeTag(decide.edgesMeet(d, 9e-6, 6e-6)), std.meta.activeTag(decide.edgesMeet(d, 6e-6, 9e-6)));
}

// ---------------------------------------------------------------------------------------
// Find D (the symmetry audit, 2026-12-10): the paves' closest points of two segments
// nearly parallel were the lines' parameters each rounded apart

test "symmetry find D: two segments on one line, one tilted 1e-13, overlap and are read 9.1e-3 apart (segmentsNearest, was closestOnSegments)" {
    // The second along the first's line from 0.9 to -0.1 of it, its end lifted 1e-13 in z:
    // the lines' parameters (0.9029, 0.0016) both on the segments and were returned, the
    // points 9.1e-3 apart where the segments touch (segmentSegment: 0)
    const p: Vec3 = .{ 0.2, -0.1, 0 };
    const d: Vec3 = .{ 0, 1.4, 1.5 };
    const q: Vec3 = .{ 0.2, 1.16, 1.35 };
    const q_end: Vec3 = .{ 0.2, -0.24, -0.15 + 1e-13 };
    const near = incidence.segmentsNearest(p, vec.add(p, d), q, q_end);
    const gap = vec.distance(near.p, near.q);
    const least = distance.segmentSegment(p, vec.add(p, d), q, q_end).distance;
    const decide: incidence.Decider = .{ .tol = tol, .scale = canonical.magnitude(&.{ p, vec.add(p, d), q, q_end }) };
    errdefer std.debug.print("{any}: gap {e}, least {e}\n", .{ near, gap, least });
    try testing.expect(!near.parallel);
    try testing.expectEqual(std.meta.activeTag(decide.edgesMeet(least, 0, 0)), std.meta.activeTag(decide.edgesMeet(gap, 0, 0)));
    try testing.expectEqual(std.meta.activeTag(decide.edgesMeet(least, 0, 0)), std.meta.activeTag(decide.edgesMeet(near.distance, 0, 0)));
}

test "symmetry find D: two segments swapped meet at an end on one and a rounding inside it on the other (segmentsNearest, was closestOnSegments)" {
    // The parameters were { 0.9393025646004418, 1 }, swapped { 0.9999999999999996,
    // 0.9393025646004418 }
    const s = [4]Vec3{ .{ 0.006249676831911355, 1.7591766832664342, 1.636386667446827 }, .{ 0.13293698721507763, -1.1998981261115476, -0.9496201436459637 }, .{ 0.08059391068228694, 0.02271853288850604, 0.11884078161188638 }, .{ 0.1252481031423836, -1.0202832929778565, -0.792663657925032 } };
    const c = incidence.segmentsNearest(s[0], s[1], s[2], s[3]);
    const sw = incidence.segmentsNearest(s[2], s[3], s[0], s[1]);
    errdefer std.debug.print("{any}, swapped {any}\n", .{ c, sw });
    try testing.expectEqual(c.p, sw.q);
    try testing.expectEqual(c.q, sw.p);
    try testing.expectEqual(c.distance, sw.distance);
}

// ---------------------------------------------------------------------------------------
// Find E (the symmetry audit, 2026-12-10): a face's edge measured along the line drawn
// through its start, now through its middle

test "symmetry find E: a point the reach and a band off a triangle's side is at the tolerance, and outside with the loop run the other way (in_face.placeWithin)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const ring = [3]Vec2{ .{ 0, 0 }, .{ 1.3, 0.2 }, .{ 0.4, 1.1 } };
    const reversed = [3]Vec2{ ring[2], ring[1], ring[0] };
    const p: Vec2 = .{ 0.9100030411436878, 0.13998023256602873 };
    // At the tolerance, measured 2.0000000000018469518e-5 (a band of 1.8474e-14); the face
    // down, outside
    const x = try placed(&ring, p, &diag);
    const y = try placed(&reversed, p, &diag);
    errdefer std.debug.print("{any}, reversed {any}\n", .{ x, y });
    try testing.expect(samePlaced(x, y));
}
