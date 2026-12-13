//! Oracles from cadrs's boolean stress tests (the kernels research of 2026-12-13, item 6):
//! answers worked out without the kernel, held against the booleans. A cube with its copy
//! turned by tiny angles (1e-13 to 1e-2 rad) about each axis and skew ones, against the
//! first-order volumes of the two (`firstOrderVolumes`); the intersection of convex
//! operands, turned boxes and tetrahedra, against their common part clipped half-space by
//! half-space (`Polytope`, independent of `construct/hull.zig`): its volume and its corners;
//! iterated unions of axis-aligned boxes against the exact volume of their union over the
//! grid of their faces (`boxesUnionVolume`), and of a cube's turned copies against what each
//! turn sweeps. On every step of the chains no tolerance grows: the result's tolerance is
//! its operands', each gap within the zone, and on the exact grid no gap at all.
//!
//! Already covered, so not taken: cadrs's metamorphic identities (the solids fuzzer's
//! `oracle.expectStep`), its drill chain (curved, M5), and of the tiny turns the angles of
//! a single feature pair (the edge matrix's `ANGLES`, band_test.zig's hinge and run turns);
//! no Locus test turned a whole solid's copy against it.
//!
//! Ported from cadrs (MIT OR Apache-2.0), Copyright (c) 2026 Rouan van der Ende:
//! `crates/cadrs_kernel/tests/stress_booleans.rs` (`first_order_volumes`, `tiny_rotations`,
//! `boxes_union_volume`, `iterated_box_unions`, `iterated_rotated_unions`) and
//! `crates/cadrs_kernel/src/native/polytope.rs` (`Polytope::of_box`, `volume`, `clip`),
//! restated in Zig.
//!
//! Locus policy, not a bug: the fan chain (`FAN_CUBE`) is refused `edge_too_short` at its
//! fourth step, where cadrs makes all 11. The new copy's side runs within reach of a
//! vertical edge's end without merging with it, and `pave.Filler.stripAt` refuses the
//! short edge left beside the end. The refusal is the rule under test, pinned on purpose;
//! do not change the kernel, or this test, toward cadrs's result. A change to the rule is
//! Leo's decision first.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Affine = @import("../math/mat.zig").Affine;
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const types = @import("../topology/types.zig");
const transform = @import("../construct/transform.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const test_helpers = @import("../test_helpers.zig");
const pipeline = @import("pipeline.zig");
const helpers = @import("pipeline_test.zig");
const oracle = @import("oracle_test.zig");
const step_corpus = @import("step_corpus.zig");
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Code = diagnostics.Code;
const Op = pipeline.Op;

/// The cases' zone (`helpers.box`'s).
const tol = Tolerance.fromZone(1e-5);
/// A closed-form measure's rounding, relative to the measure.
const CLOSE = 1e-9;

/// The cube of the tiny turns, [0, `CUBE`]³, and the angles: each decade from
/// `TURN_FIRST` to `TURN_LAST` (cadrs's 1e-13 to 1e-2) about x, y, z and the diagonal
/// through the cube's middle, and the diagonal through its corner; then `TURN_RANDOM`
/// turns log-uniform over that range about random axes through random points of the
/// cube, either way, drawn from `TURN_SEED`.
const CUBE: f64 = 10;
const TURN_FIRST: f64 = 1e-13;
const TURN_LAST: f64 = 1e-2;
const TURN_DECADE: f64 = 10;
const TURN_AXES = [_]Vec3{ vec.X3, vec.Y3, vec.Z3, .{ 1, 1, 1 } };
const TURN_MIDDLE: Vec3 = .{ CUBE / 2, CUBE / 2, CUBE / 2 };
const TURN_RANDOM = 8;
const TURN_SEED = 7;
/// The first-order volumes' error, second order in the angle: cadrs's 6e4 · angle² for the
/// 10 mm cube (its six faces' second moments about the axis).
const SECOND_ORDER: f64 = 6e4;

/// The convex pairs: `CONVEX_PAIRS` of each kind (box and box, box and tetrahedron,
/// tetrahedron and tetrahedron), drawn from `CONVEX_SEED`: boxes `CONVEX_SIZE` on a side
/// at most, turned about a random axis, tetrahedra on random points; each about the middle
/// `CONVEX_MIDDLE`, within `CONVEX_SPREAD` of it, so they overlap. A tetrahedron thinner
/// than `CONVEX_MIN_VOLUME` is drawn again.
const CONVEX_PAIRS = 4;
const CONVEX_SEED = 13;
const CONVEX_SIZE: f64 = 3;
const CONVEX_MIDDLE: Vec3 = .{ 2, 2, 2 };
const CONVEX_SPREAD: f64 = 2;
const CONVEX_MIN_VOLUME: f64 = 0.5;
/// The most faces and corners a face of the clipped polytopes has (a box cut by six
/// planes: twelve faces, a face cut by the rest).
const MAX_FACES = 16;
const MAX_RING = 16;

/// The staircase of boxes united one at a time (cadrs's `iterated_box_unions`): `STAIR_N`
/// boxes, the i-th at x = i · `STAIR_STEP` jittered by a multiple of `STAIR_JITTER` up to
/// `STAIR_JITTER_STEPS` of them either way (drawn from `STAIR_SEED`), y and z cycling
/// through `STAIR_Y` and `STAIR_Z`, 5 long, 4 to 5.5 wide, 3 high.
const STAIR_N = 12;
const STAIR_STEP: f64 = 2.5;
const STAIR_JITTER: f64 = 0.25;
const STAIR_JITTER_STEPS = 2;
const STAIR_SEEDS = [_]u64{ 11, 12, 13 };
const STAIR_Y: f64 = 1.5;
const STAIR_Z: f64 = 1.25;
const STAIR_SIZE: Vec3 = .{ 5, 4, 3 };
const STAIR_WIDEN: f64 = 0.5;

/// The cube turned about its vertical axis by growing angles and united with what came
/// before (cadrs's `iterated_rotated_unions`): the i-th copy turned i · `FAN_STEP`. Each
/// turn adds to the union no more than four slivers of ½ · 5 · 5 · `FAN_STEP` over its
/// height (`FAN_SWEEP`). The fourth copy's side runs within the tolerance of the union's
/// vertex where the first and third copies' sides cross, a zone from it along the vertical
/// edge's end: refused `edge_too_short` (`pave.Filler.stripAt`), as the band's edge
/// beside an end is (band_test.zig).
const FAN_CUBE = [2]Vec3{ .{ -5, -5, 0 }, .{ 5, 5, 10 } };
const FAN_STEP: f64 = 1e-3;
const FAN_SWEEP: f64 = 4 * 0.5 * 5 * 5 * 10;
const FAN_MADE = 3;

/// A result's measures and its boolean's gap and shift; or the code it was refused for.
const Made = struct { volume: f64, area: f64, gap: f64, shift: f64 };
const Outcome = union(enum) { made: Made, refused: Code };

/// `a op b`: refused by design (`oracle.clean`), or made, its report fitting it, the result
/// sound (and in the STEP corpus) and no tolerance grown (`expectNoGrowth`). The result is
/// handed back in `out` when given.
fn run(a: *const Body, b: *const Body, op: Op, out: ?*Body) !Outcome {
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
    try oracle.expectSolid(&result, &diag);
    try expectNoGrowth(&result, a, b);
    var what_buf: [64]u8 = undefined;
    try step_corpus.add(&result, std.fmt.bufPrint(&what_buf, "cadrs oracle {t}", .{op}) catch "cadrs oracle", report.max_gap, report.shift);
    const made: Made = .{ .volume = try oracle.solidVolume(&result, &diag), .area = try test_helpers.areaOf(&result), .gap = report.max_gap, .shift = report.shift };
    if (out) |o| {
        o.* = result;
        result = Body.init(talloc.allocator(), tol);
    }
    return .{ .made = made };
}

/// No tolerance grown (cadrs's `TOL_CAP` on every chain step): the result's tolerance is
/// its operands' merged, field by field, and no vertex or edge carries a gap past its zone.
fn expectNoGrowth(result: *const Body, a: *const Body, b: *const Body) !void {
    try testing.expectEqual(Tolerance.merge(a.tol, b.tol), result.tol);
    try testing.expect(largestGap(result) <= result.tol.zone);
}

/// The largest gap of a live vertex or edge of `body`.
fn largestGap(body: *const Body) f64 {
    var gap: f64 = 0;
    for (body.vertices.items) |v| if (!v.tombstone) {
        gap = @max(gap, v.gap);
    };
    for (body.edges.items) |e| if (!e.flags.tombstone) {
        gap = @max(gap, e.gap);
    };
    return gap;
}

/// cadrs's `first_order_volumes`: the union's and the common part's volumes of the cube
/// [0, `CUBE`]³ and its copy turned `angle` about `axis` through `about`, to first order.
/// Each face of the turned cube lies off the cube's by δ = angle · (ω × (x − c)) · n, linear
/// over the face, so the union gains ∫ max(δ, 0) over every face and the common part loses
/// ∫ max(−δ, 0): each the face's square clipped to one side of δ = 0 (Sutherland–Hodgman),
/// integrated by triangles (area × the mean of the corners' values).
fn firstOrderVolumes(axis: Vec3, angle: f64, about: Vec3) [2]f64 {
    const w = vec.scale(vec.normalized(axis).?, angle);
    const square = [4][2]f64{ .{ 0, 0 }, .{ CUBE, 0 }, .{ CUBE, CUBE }, .{ 0, CUBE } };
    var gain: f64 = 0;
    var loss: f64 = 0;
    for (0..3) |i| for ([_]f64{ 0, CUBE }) |side| for ([_]f64{ 1, -1 }) |sign| {
        const face: FaceDelta = .{ .i = i, .side = side, .sign = sign, .w = w, .about = about };
        var poly: [square.len + 2][2]f64 = undefined;
        var n: usize = 0;
        for (square, 0..) |p, e| {
            const q = square[(e + 1) % square.len];
            const fp = face.at(p);
            const fq = face.at(q);
            if (fp > 0) {
                poly[n] = p;
                n += 1;
            }
            if ((fp > 0) != (fq > 0)) {
                const u = fp / (fp - fq);
                poly[n] = .{ p[0] + u * (q[0] - p[0]), p[1] + u * (q[1] - p[1]) };
                n += 1;
            }
        }
        var v: f64 = 0;
        for (1..@max(n, 2) - 1) |e| {
            const p = poly[0];
            const q = poly[e];
            const r = poly[e + 1];
            const area = @abs((q[0] - p[0]) * (r[1] - p[1]) - (r[0] - p[0]) * (q[1] - p[1])) / 2;
            v += area * (face.at(p) + face.at(q) + face.at(r)) / 3;
        }
        if (sign > 0) gain += v else loss += v;
    };
    const cube = CUBE * CUBE * CUBE;
    return .{ cube + gain, cube - loss };
}

/// δ over one face of the cube (the axis `i` at `side`), times `sign`, at a point of its
/// square in the face's other two coordinates.
const FaceDelta = struct {
    i: usize,
    side: f64,
    sign: f64,
    w: Vec3,
    about: Vec3,

    fn at(self: FaceDelta, p: [2]f64) f64 {
        var x: Vec3 = undefined;
        var n: Vec3 = vec.ZERO3;
        x[self.i] = self.side;
        x[(self.i + 1) % 3] = p[0];
        x[(self.i + 2) % 3] = p[1];
        n[self.i] = if (self.side == 0) -1 else 1;
        return self.sign * vec.dot(vec.cross(self.w, vec.sub(x, self.about)), n);
    }
};

/// The cube and its copy turned `angle` about `axis` through `about`: the union and the
/// intersection either way round made (cadrs asks one body of each), each within the
/// first-order volume, its second-order error and what Locus's merges may move (the gap
/// over the area and the shift, as validate-locus-step.py reads a result); the union and
/// the intersection adding up to both cubes to the same.
fn expectTinyTurn(cube: *const Body, axis: Vec3, angle: f64, about: Vec3) !void {
    errdefer std.debug.print("turned {e} about {any} through {any}\n", .{ angle, axis, about });
    var turned = try helpers.turned(cube, about, axis, angle);
    defer turned.deinit();
    const truth = firstOrderVolumes(axis, angle, about);
    const second = SECOND_ORDER * angle * angle + CLOSE * CUBE * CUBE * CUBE;
    var made: [2]Made = undefined;
    for ([_]Op{ .@"union", .intersection }, 0..) |op, k| for (0..2) |order| {
        const outcome = if (order == 0) try run(cube, &turned, op, null) else try run(&turned, cube, op, null);
        errdefer std.debug.print("the {t}{s}: {any}, first order {d}\n", .{ op, if (order == 1) " the other way round" else "", outcome, truth[k] });
        try testing.expect(outcome == .made);
        const m = outcome.made;
        try testing.expect(@abs(m.volume - truth[k]) <= second + m.gap * m.area + m.shift);
        if (order == 0) made[k] = m;
    };
    const both = 2 * CUBE * CUBE * CUBE;
    var slack = CLOSE * both;
    for (made) |m| slack += m.gap * m.area + m.shift;
    try testing.expectApproxEqAbs(both, made[0].volume + made[1].volume, slack);
}

test "corpus cadrs: a cube and its copy turned 1e-13 to 1e-2 rad about each axis and skew ones unite and intersect within the first-order volumes either way round" {
    talloc.begin();
    defer talloc.end();
    var cube = try helpers.box(vec.ZERO3, .{ CUBE, CUBE, CUBE });
    defer cube.deinit();
    var angle = TURN_FIRST;
    while (angle <= TURN_LAST * (1 + CLOSE)) : (angle *= TURN_DECADE) {
        for (TURN_AXES) |axis| try expectTinyTurn(&cube, axis, angle, TURN_MIDDLE);
        try expectTinyTurn(&cube, TURN_AXES[TURN_AXES.len - 1], angle, vec.ZERO3);
    }
    var prng = std.Random.DefaultPrng.init(TURN_SEED);
    const random = prng.random();
    for (0..TURN_RANDOM) |_| {
        const axis: Vec3 = .{ random.float(f64) * 2 - 1, random.float(f64) * 2 - 1, random.float(f64) * 2 - 1 };
        const exponent = @log10(TURN_FIRST) + random.float(f64) * (@log10(TURN_LAST) - @log10(TURN_FIRST));
        const sign: f64 = if (random.boolean()) 1 else -1;
        const about: Vec3 = .{ random.float(f64) * CUBE, random.float(f64) * CUBE, random.float(f64) * CUBE };
        try expectTinyTurn(&cube, axis, sign * std.math.pow(f64, 10, exponent), about);
    }
}

/// A convex polytope kept as its faces' polygons (cadrs's `Polytope`): each face's plane
/// (a point of it and its unit normal, out of the solid) and its corners counter-clockwise
/// about the normal. Cutting it by a plane clips each face's polygon and closes the cut with
/// the points left on the plane, in order round it.
const Polytope = struct {
    const Flat = struct { o: Vec3, n: Vec3, ring: [MAX_RING]Vec3 = undefined, len: usize = 0 };
    faces: [MAX_FACES]Flat = undefined,
    len: usize = 0,

    /// The box `lo`–`hi` moved by `place` (a rigid move).
    fn ofBox(lo: Vec3, hi: Vec3, place: Affine) Polytope {
        const corner = struct {
            fn at(l: Vec3, h: Vec3, i: usize) Vec3 {
                return .{ if (i & 1 == 0) l[0] else h[0], if (i & 2 == 0) l[1] else h[1], if (i & 4 == 0) l[2] else h[2] };
            }
        }.at;
        // Each face's corners counter-clockwise seen from outside
        const sides = [6]struct { c: [4]usize, n: Vec3 }{
            .{ .c = .{ 0, 4, 6, 2 }, .n = .{ -1, 0, 0 } },
            .{ .c = .{ 1, 3, 7, 5 }, .n = .{ 1, 0, 0 } },
            .{ .c = .{ 0, 1, 5, 4 }, .n = .{ 0, -1, 0 } },
            .{ .c = .{ 2, 6, 7, 3 }, .n = .{ 0, 1, 0 } },
            .{ .c = .{ 0, 2, 3, 1 }, .n = .{ 0, 0, -1 } },
            .{ .c = .{ 4, 5, 7, 6 }, .n = .{ 0, 0, 1 } },
        };
        var p: Polytope = .{};
        for (sides) |s| {
            var f: Flat = .{ .o = place.point(corner(lo, hi, s.c[0])), .n = place.vector(s.n), .len = s.c.len };
            for (s.c, 0..) |c, k| f.ring[k] = place.point(corner(lo, hi, c));
            p.faces[p.len] = f;
            p.len += 1;
        }
        return p;
    }

    /// The tetrahedron on four corners.
    fn ofTetrahedron(corners: [4]Vec3) Polytope {
        var p: Polytope = .{};
        for (0..4) |skip| {
            var tri: [3]Vec3 = undefined;
            var n: usize = 0;
            for (corners, 0..) |c, k| if (k != skip) {
                tri[n] = c;
                n += 1;
            };
            var normal = vec.normalized(vec.cross(vec.sub(tri[1], tri[0]), vec.sub(tri[2], tri[0]))).?;
            if (vec.dot(normal, vec.sub(corners[skip], tri[0])) > 0) {
                normal = vec.neg(normal);
                std.mem.swap(Vec3, &tri[1], &tri[2]);
            }
            var f: Flat = .{ .o = tri[0], .n = normal, .len = 3 };
            @memcpy(f.ring[0..3], &tri);
            p.faces[p.len] = f;
            p.len += 1;
        }
        return p;
    }

    /// The volume: a third of each face's area times its plane's height over the origin.
    fn volume(self: *const Polytope) f64 {
        var v: f64 = 0;
        for (self.faces[0..self.len]) |*f| v += vec.dot(f.o, f.n) * area2(f.ring[0..f.len], f.n) / 6;
        return v;
    }

    /// Cut by the plane through `o` with unit normal `n`, keeping what lies behind it;
    /// points within `eps` of the plane are on it.
    fn clip(self: *Polytope, o: Vec3, n: Vec3, eps: f64) void {
        const side = struct {
            fn of(p: Vec3, oo: Vec3, nn: Vec3, e: f64) f64 {
                const d = vec.dot(vec.sub(p, oo), nn);
                return if (@abs(d) <= e) 0 else d;
            }
        }.of;
        var outside = false;
        for (self.faces[0..self.len]) |*f| for (f.ring[0..f.len]) |p| {
            outside = outside or side(p, o, n, eps) > 0;
        };
        if (!outside) return;
        var on: [2 * MAX_FACES]Vec3 = undefined;
        var on_len: usize = 0;
        var kept: Polytope = .{};
        for (self.faces[0..self.len]) |*f| {
            var ring: Flat = .{ .o = f.o, .n = f.n };
            for (0..f.len) |i| {
                const p = f.ring[i];
                const q = f.ring[(i + 1) % f.len];
                const dp = side(p, o, n, eps);
                const dq = side(q, o, n, eps);
                if (dp <= 0) {
                    ring.ring[ring.len] = p;
                    ring.len += 1;
                    if (dp == 0) {
                        on[on_len] = p;
                        on_len += 1;
                    }
                }
                if (dp * dq < 0) {
                    const x = vec.add(p, vec.scale(vec.sub(q, p), dp / (dp - dq)));
                    ring.ring[ring.len] = x;
                    ring.len += 1;
                    on[on_len] = x;
                    on_len += 1;
                }
            }
            ring.len = distinct(ring.ring[0..ring.len], eps);
            if (ring.len >= 3 and area2(ring.ring[0..ring.len], ring.n) > eps * eps) {
                kept.faces[kept.len] = ring;
                kept.len += 1;
            }
        }
        // The cut's corners in order round the plane's normal about their middle (the cut
        // of a convex solid is convex)
        var cap: Flat = .{ .o = o, .n = n };
        for (on[0..on_len]) |p| {
            var new = true;
            for (cap.ring[0..cap.len]) |q| new = new and vec.distance(p, q) > eps;
            if (new) {
                cap.ring[cap.len] = p;
                cap.len += 1;
            }
        }
        if (cap.len >= 3) {
            var mid: Vec3 = vec.ZERO3;
            for (cap.ring[0..cap.len]) |p| mid = vec.add(mid, p);
            mid = vec.scale(mid, 1 / @as(f64, @floatFromInt(cap.len)));
            const x = anyPerpendicular(n);
            const y = vec.cross(n, x);
            const Order = struct {
                mid: Vec3,
                x: Vec3,
                y: Vec3,
                fn less(ctx: @This(), a: Vec3, b: Vec3) bool {
                    return ctx.angle(a) < ctx.angle(b);
                }
                fn angle(ctx: @This(), p: Vec3) f64 {
                    const d = vec.sub(p, ctx.mid);
                    return std.math.atan2(vec.dot(d, ctx.y), vec.dot(d, ctx.x));
                }
            };
            std.mem.sort(Vec3, cap.ring[0..cap.len], Order{ .mid = mid, .x = x, .y = y }, Order.less);
            if (area2(cap.ring[0..cap.len], n) > eps * eps) {
                kept.faces[kept.len] = cap;
                kept.len += 1;
            }
        }
        self.* = kept;
    }

    /// Clipped by every face's plane of `other`: the two's common part.
    fn clipBy(self: *Polytope, other: *const Polytope, eps: f64) void {
        for (other.faces[0..other.len]) |*f| self.clip(f.o, f.n, eps);
    }
};

/// Twice the polygon's area about `n`.
fn area2(ring: []const Vec3, n: Vec3) f64 {
    var a: f64 = 0;
    if (ring.len < 3) return 0;
    for (1..ring.len - 1) |i| a += vec.dot(vec.cross(vec.sub(ring[i], ring[0]), vec.sub(ring[i + 1], ring[0])), n);
    return a;
}

/// The ring's length less the corners within `eps` of the one before (round the ring),
/// those dropped.
fn distinct(ring: []Vec3, eps: f64) usize {
    var n: usize = 0;
    for (ring) |p| {
        if (n > 0 and vec.distance(ring[n - 1], p) <= eps) continue;
        ring[n] = p;
        n += 1;
    }
    while (n > 1 and vec.distance(ring[0], ring[n - 1]) <= eps) n -= 1;
    return n;
}

/// A unit vector square to the unit `n`.
fn anyPerpendicular(n: Vec3) Vec3 {
    const least: Vec3 = if (@abs(n[0]) <= @abs(n[1]) and @abs(n[0]) <= @abs(n[2])) vec.X3 else if (@abs(n[1]) <= @abs(n[2])) vec.Y3 else vec.Z3;
    return vec.normalized(vec.cross(n, least)).?;
}

/// A convex operand: its body and its polytope, built from the same numbers.
const Convex = struct {
    body: Body,
    polytope: Polytope,

    fn deinit(self: *Convex) void {
        self.body.deinit();
    }
};

/// A box up to `CONVEX_SIZE` on a side about `CONVEX_MIDDLE`, turned about a random axis.
fn randomBox(random: std.Random) !Convex {
    const size: Vec3 = .{ 1 + random.float(f64) * (CONVEX_SIZE - 1), 1 + random.float(f64) * (CONVEX_SIZE - 1), 1 + random.float(f64) * (CONVEX_SIZE - 1) };
    const lo = vec.scale(size, -0.5);
    const hi = vec.scale(size, 0.5);
    const axis = vec.normalized(.{ random.float(f64) * 2 - 1, random.float(f64) * 2 - 1, random.float(f64) * 2 - 1 }).?;
    const shift: Vec3 = .{ random.float(f64) - 0.5, random.float(f64) - 0.5, random.float(f64) - 0.5 };
    const place = Affine.translate(vec.add(CONVEX_MIDDLE, shift)).compose(&Affine.rotate(axis, random.float(f64) * std.math.pi));
    var unit = try helpers.box(lo, hi);
    defer unit.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return .{ .body = try transform.transform(talloc.allocator(), &unit, &place, .{}, &diag), .polytope = Polytope.ofBox(lo, hi, place) };
}

/// A tetrahedron on four random points within `CONVEX_SPREAD` of `CONVEX_MIDDLE`, at least
/// `CONVEX_MIN_VOLUME`.
fn randomTetrahedron(random: std.Random) !Convex {
    while (true) {
        var corners: [4]Vec3 = undefined;
        for (&corners) |*c| c.* = .{
            CONVEX_MIDDLE[0] + (random.float(f64) * 2 - 1) * CONVEX_SPREAD,
            CONVEX_MIDDLE[1] + (random.float(f64) * 2 - 1) * CONVEX_SPREAD,
            CONVEX_MIDDLE[2] + (random.float(f64) * 2 - 1) * CONVEX_SPREAD,
        };
        const six = vec.dot(vec.sub(corners[1], corners[0]), vec.cross(vec.sub(corners[2], corners[0]), vec.sub(corners[3], corners[0])));
        if (@abs(six) / 6 < CONVEX_MIN_VOLUME) continue;
        return .{ .body = try helpers.tetrahedron(corners[0], corners[1], corners[2], corners[3]), .polytope = Polytope.ofTetrahedron(corners) };
    }
}

/// `a ∩ b` either way round against the polytopes' common part: made, of its volume within
/// what Locus's merges may move (the gap over the area, the shift) and rounding, and its
/// corners the clipped polytope's within the intersection tolerance, each way.
fn expectConvex(a: *const Convex, b: *const Convex) !void {
    var common = a.polytope;
    common.clipBy(&b.polytope, tol.zone * CLOSE);
    const want = common.volume();
    var corners: [MAX_FACES * MAX_RING]Vec3 = undefined;
    var n: usize = 0;
    for (common.faces[0..common.len]) |*f| for (f.ring[0..f.len]) |p| {
        var new = true;
        for (corners[0..n]) |q| new = new and vec.distance(p, q) > tol.zone;
        if (new) {
            corners[n] = p;
            n += 1;
        }
    };
    for (0..2) |order| {
        var result: Body = undefined;
        const outcome = if (order == 0) try run(&a.body, &b.body, .intersection, &result) else try run(&b.body, &a.body, .intersection, &result);
        errdefer std.debug.print("the intersection{s}: {any}, the polytopes' {d}\n", .{ if (order == 1) " the other way round" else "", outcome, want });
        try testing.expect(outcome == .made);
        defer result.deinit();
        const m = outcome.made;
        try testing.expectApproxEqAbs(want, m.volume, CLOSE * @max(want, 1) + m.gap * m.area + m.shift);
        var live: usize = 0;
        for (result.vertices.items, 0..) |v, i| if (!v.tombstone) {
            live += 1;
            const p = result.point(types.VertexIndex.of(i));
            var nearest = std.math.inf(f64);
            for (corners[0..n]) |q| nearest = @min(nearest, vec.distance(p, q));
            errdefer std.debug.print("vertex {any}: {e} from the nearest corner\n", .{ p, nearest });
            try testing.expect(nearest <= tol.xsect);
        };
        for (corners[0..n]) |q| {
            var nearest = std.math.inf(f64);
            for (result.vertices.items, 0..) |v, i| if (!v.tombstone) {
                nearest = @min(nearest, vec.distance(result.point(types.VertexIndex.of(i)), q));
            };
            errdefer std.debug.print("corner {any}: {e} from the nearest vertex\n", .{ q, nearest });
            try testing.expect(nearest <= tol.xsect);
        }
        try testing.expectEqual(n, live);
    }
}

test "corpus cadrs: convex operands' intersection is their common part clipped half-space by half-space, its volume and its corners, either way round" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(CONVEX_SEED);
    const random = prng.random();
    for (0..3) |kind| for (0..CONVEX_PAIRS) |i| {
        errdefer std.debug.print("pair {d} of kind {d}\n", .{ i, kind });
        var a = if (kind < 2) try randomBox(random) else try randomTetrahedron(random);
        defer a.deinit();
        var b = if (kind < 1) try randomBox(random) else try randomTetrahedron(random);
        defer b.deinit();
        try expectConvex(&a, &b);
    };
}

/// cadrs's `boxes_union_volume`: the volume of the union of axis-aligned boxes (`lo`,
/// `size`), exactly: over the cells of the grid their faces make, a cell counted where its
/// middle is inside some box.
fn boxesUnionVolume(lo: []const Vec3, size: []const Vec3) f64 {
    var planes: [3][2 * STAIR_N]f64 = undefined;
    var counts: [3]usize = undefined;
    for (0..3) |k| {
        var n: usize = 0;
        for (lo, size) |l, s| {
            planes[k][n] = l[k];
            planes[k][n + 1] = l[k] + s[k];
            n += 2;
        }
        std.mem.sort(f64, planes[k][0..n], {}, std.sort.asc(f64));
        var m: usize = 0;
        for (planes[k][0..n]) |c| if (m == 0 or c != planes[k][m - 1]) {
            planes[k][m] = c;
            m += 1;
        };
        counts[k] = m;
    }
    var v: f64 = 0;
    for (0..counts[0] - 1) |x| for (0..counts[1] - 1) |y| for (0..counts[2] - 1) |z| {
        const cell = [3][2]f64{ .{ planes[0][x], planes[0][x + 1] }, .{ planes[1][y], planes[1][y + 1] }, .{ planes[2][z], planes[2][z + 1] } };
        const mid: Vec3 = .{ (cell[0][0] + cell[0][1]) / 2, (cell[1][0] + cell[1][1]) / 2, (cell[2][0] + cell[2][1]) / 2 };
        var inside = false;
        for (lo, size) |l, s| inside = inside or (mid[0] > l[0] and mid[0] < l[0] + s[0] and mid[1] > l[1] and mid[1] < l[1] + s[1] and mid[2] > l[2] and mid[2] < l[2] + s[2]);
        if (inside) v += (cell[0][1] - cell[0][0]) * (cell[1][1] - cell[1][0]) * (cell[2][1] - cell[2][0]);
    };
    return v;
}

test "corpus cadrs: a staircase of boxes united one at a time is the exact union of the boxes at every step, no tolerance grown and no gap" {
    talloc.begin();
    defer talloc.end();
    for (STAIR_SEEDS) |seed| {
        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();
        var lo: [STAIR_N]Vec3 = undefined;
        var size: [STAIR_N]Vec3 = undefined;
        for (0..STAIR_N) |i| {
            const jitter: f64 = if (i == 0) 0 else @as(f64, @floatFromInt(random.intRangeAtMost(i32, -STAIR_JITTER_STEPS, STAIR_JITTER_STEPS))) * STAIR_JITTER;
            lo[i] = .{ @as(f64, @floatFromInt(i)) * STAIR_STEP + jitter, @as(f64, @floatFromInt(i % 3)) * STAIR_Y, @as(f64, @floatFromInt(i % 2)) * STAIR_Z };
            size[i] = .{ STAIR_SIZE[0], STAIR_SIZE[1] + @as(f64, @floatFromInt(i % 4)) * STAIR_WIDEN, STAIR_SIZE[2] };
        }
        var chain = try helpers.box(lo[0], vec.add(lo[0], size[0]));
        defer chain.deinit();
        for (1..STAIR_N) |i| {
            errdefer std.debug.print("seed {d}, step {d}\n", .{ seed, i });
            var b = try helpers.box(lo[i], vec.add(lo[i], size[i]));
            defer b.deinit();
            var next: Body = undefined;
            const outcome = try run(&chain, &b, .@"union", &next);
            try testing.expect(outcome == .made);
            chain.deinit();
            chain = next;
            const want = boxesUnionVolume(lo[0 .. i + 1], size[0 .. i + 1]);
            try testing.expectApproxEqAbs(want, outcome.made.volume, CLOSE * want);
            // The grid is exact: nothing merged, no gap and no face moved
            try testing.expectEqual(@as(f64, 0), largestGap(&chain));
            try testing.expectEqual(@as(f64, 0), outcome.made.gap);
            try testing.expectEqual(@as(f64, 0), outcome.made.shift);
            try testing.expectEqual(@as(usize, 1), helpers.shellKinds(&chain)[0]);
        }
    }
}

test "corpus cadrs: a cube united with its copies turned by growing small angles grows by at most what each turn sweeps, no tolerance grown, until a side runs within reach of an edge's end" {
    talloc.begin();
    defer talloc.end();
    var cube = try helpers.box(FAN_CUBE[0], FAN_CUBE[1]);
    defer cube.deinit();
    var chain = try cube.clone(talloc.allocator());
    defer chain.deinit();
    var last = try helpers.volume(&cube);
    for (1..FAN_MADE + 2) |i| {
        errdefer std.debug.print("step {d}\n", .{i});
        var b = try helpers.turned(&cube, vec.ZERO3, vec.Z3, FAN_STEP * @as(f64, @floatFromInt(i)));
        defer b.deinit();
        var next: Body = undefined;
        const outcome = try run(&chain, &b, .@"union", &next);
        if (i > FAN_MADE) {
            // Locus policy, not a bug (edge_too_short under non-merging proximity): see the
            // file's doc; do not make this step toward cadrs's.
            try testing.expectEqual(Outcome{ .refused = .edge_too_short }, outcome);
            break;
        }
        try testing.expect(outcome == .made);
        chain.deinit();
        chain = next;
        const m = outcome.made;
        errdefer std.debug.print("volume {d} after {d}\n", .{ m.volume, last });
        const moved = m.gap * m.area + m.shift;
        try testing.expect(m.volume >= last - moved - CLOSE * last and m.volume <= last + FAN_SWEEP * FAN_STEP + moved + CLOSE * last);
        last = m.volume;
    }
}
