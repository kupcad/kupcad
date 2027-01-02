//! The index-vs-scan contract (research/brepkit-booleans.md, idea 4; MILESTONES, checks for
//! closing M4): every spatial index the kernel decides with answers what a full scan would,
//! the order or tie its caller picks by included. The grid of the welders and of the
//! paves' merged vertices (`grid.Grid`, `PointWelder`, `Paves.cells`), the 2D set weld
//! (`weld_set`), the interner's record grids, the BVH broad phase and the overlay's sorted
//! searches (`cutPass`, `nearAcrossInputs`) are each asked by random and adversarial inputs: points on cells' boundaries, at a query's reach to
//! rounding, far out (3e5, 1e9), mirrored, many copies of one point. Where a test can
//! measure directly it compares with a brute-force scan; where the index sits inside an
//! operation (the paves, the overlay's welds, the interner under the builders) it runs the
//! operation twice, with the indexes and with the reference scan (`spatial/scan.zig`,
//! every query answered by every item in index order), and the results must be the same
//! to the bit or refused alike.

const std = @import("std");
const testing = std.testing;
const talloc = @import("test_alloc.zig");
const vec = @import("math/vec.zig");
const mat = @import("math/mat.zig");
const Tolerance = @import("tolerance.zig").Tolerance;
const diagnostics = @import("diagnostics.zig");
const geometry = @import("geometry/types.zig");
const curves = @import("geometry/curves.zig");
const surfaces = @import("geometry/surfaces.zig");
const Geometry = @import("geometry/arena.zig").Geometry;
const types = @import("topology/types.zig");
const Body = @import("topology/body.zig").Body;
const cover = @import("topology/cover.zig");
const grid = @import("spatial/grid.zig");
const scan = @import("spatial/scan.zig");
const degeneracy = @import("boolean/degeneracy_test.zig");
const weld_set = @import("spatial/weld_set.zig");
const intern = @import("spatial/intern.zig");
const intern_set = @import("spatial/intern_set.zig");
const Interner = intern.Interner;
const bvh = @import("spatial/bvh.zig");
const primitives = @import("construct/primitives.zig");
const hull = @import("construct/hull.zig");
const transform = @import("construct/transform.zig");
const pipeline = @import("boolean/pipeline.zig");
const sketch_boolean = @import("sketch/boolean.zig");
const sketch_hull = @import("sketch/hull.zig");
const sweep = @import("construct/sweep.zig");
const overlap = @import("query/overlap.zig");
const planar_faces = @import("intersect/planar_faces.zig");
const Smooth = @import("topology/smooth.zig").Smooth;
const body_json = @import("io/body_json.zig");
const test_moves = @import("test_moves.zig");
const canonical = @import("geometry/canonical.zig");
const Vec3 = vec.Vec3;
const Vec2 = vec.Vec2;
const Box3 = geometry.Box3;
const Diagnostics = diagnostics.Diagnostics;

const tol = Tolerance.fromZone(1e-5);
const SEED = 0x5ca7;
/// Where the point sets are placed: in place, far out where a coordinate's rounding is the
/// band's (3e5), and where it is past the zone's (1e9, which the grids still index).
const BASES = [_]Vec3{ vec.ZERO3, .{ 3e5, -3e5, 3e5 }, .{ 1e9, 1e9, -1e9 } };
/// The radii the grids are asked at: the zone, the paves' reach (the tolerance and two
/// zones), a unit and one of no short binary form.
const RADII = [_]f64{ 1e-5, 4e-5, 1, 0.37 };
/// Points per random set, and queries per set.
const POINTS = 300;
const QUERIES = 300;
/// The nearest boxes asked for.
const NEAREST = 6;
/// Copies of one point in the duplicates' set.
const COPIES = 40;
/// The gapped corners' moves along x, by twentieths of a zone: the probe's 130, over six
/// zones and a half, so the corners cross a grid cell's boundary more than once.
const GAPPED_STEPS = 130;
/// The family's moves under the symmetries: every tenth of them.
const GAPPED_FAMILY_EVERY = 10;
/// The near sheets' comb: a square 10 wide whose top is this many teeth, so its edges are
/// past the overlay's scan (`SCAN_MOST`) and its sweeps answer; the triangle's tip under
/// its bottom side, at its middle, and the triangle's base below.
const COMB_SIDE: f64 = 10;
const COMB_TEETH = 20;
const COMB_TOOTH: f64 = 0.5;
const NEAR_TIP_X: f64 = 5;
const NEAR_BASE = [2]Vec2{ .{ 6, -5 }, .{ 4, -5 } };
/// The interner's sets: sets per place and way round, and items a set (a family of many
/// parallel items, past a direction cell's tree, `intern_set.TREE_CELL`).
const SETS = 24;
const SET_ITEMS = 60;
/// The spreads of a set's items across their line or plane, in zones: one record jittered
/// within the zone, about it, past it, and apart.
const SET_SPREADS = [_]f64{ 0, 0.5, 1.5, 4 };
/// The sets' directions' tilts, in the angular tolerance's chord (`√(2·angle)`): within it,
/// at it to a part in 1e9 either side, past it, and either side of z = 0, where the search
/// by direction turns a direction to its reverse: so little (1e-4 and 3e-5 chords) that
/// items either side still lie within the zone of one line or plane, and link.
/// A short item's length: tilted by the angle (0.014), its far end 2.8e-6 off.
const SET_SHORT: f64 = 2e-4;
const SET_TILTS = [_]f64{ 0, 1e-4, -1e-4, 3e-5, -3e-5, 0.3, -0.3, 0.5, -0.5, 1 - 1e-9, 1 + 1e-9, -(1 - 1e-9), 2 };

/// The adversarial points about `base` for queries of `radius` in cells `cell` wide: on
/// cells' boundaries and a rounding either side, at the radius from a boundary point along
/// an axis and a diagonal and a rounding either side, copies of one point, and random
/// points within a few radii; mirrored in every axis when `mirrored`.
fn pointSet(allocator: std.mem.Allocator, random: std.Random, base: Vec3, radius: f64, cell: f64, mirrored: bool) ![]Vec3 {
    var out: std.ArrayList(Vec3) = .empty;
    errdefer out.deinit(allocator);
    // A boundary of the cells near `base`: a whole number of cells
    var corner: Vec3 = undefined;
    for (&corner, base) |*c, b| c.* = @round(b / cell) * cell;
    const sign: f64 = if (mirrored) -1 else 1;
    const steps = [_]f64{ 0, 1, -1 };
    for (steps) |sx| for (steps) |sy| for (steps) |sz| {
        var p = corner;
        for (&p, [3]f64{ sx, sy, sz }) |*c, s| {
            if (s > 0) c.* = std.math.nextAfter(f64, c.*, std.math.inf(f64));
            if (s < 0) c.* = std.math.nextAfter(f64, c.*, -std.math.inf(f64));
        }
        try out.append(allocator, p);
    };
    // At the radius from the corner along each axis and the diagonal, a rounding either way
    const directions = [_]Vec3{ vec.X3, vec.Y3, vec.Z3, vec.neg(vec.X3), vec.normalized(.{ 1, 1, 1 }).?, vec.normalized(.{ -1, 1, -1 }).? };
    for (directions) |d| for ([_]f64{ 1, 1 + 1e-15, 1 - 1e-15 }) |k| {
        try out.append(allocator, vec.addScaled(corner, d, sign * k * radius));
    };
    // Copies of one point, beside its neighbours
    for (0..COPIES) |_| try out.append(allocator, vec.addScaled(corner, vec.X3, 0.5 * radius));
    while (out.items.len < POINTS) {
        var p = corner;
        for (&p) |*c| c.* += sign * (random.float(f64) - 0.5) * 6 * radius;
        try out.append(allocator, p);
    }
    if (mirrored) for (out.items) |*p| {
        p.* = .{ 2 * corner[0] - p[0], 2 * corner[1] - p[1], 2 * corner[2] - p[2] };
    };
    return out.toOwnedSlice(allocator);
}

/// The query points for a set: every point of it (a point is often at its own reach of
/// another), and random ones among them.
fn queryAt(random: std.Random, points: []const Vec3, k: usize, radius: f64) Vec3 {
    const p = points[k % points.len];
    if (k < points.len) return p;
    return .{ p[0] + (random.float(f64) - 0.5) * 2 * radius, p[1] + (random.float(f64) - 0.5) * 2 * radius, p[2] + (random.float(f64) - 0.5) * 2 * radius };
}

const Visited = struct {
    seen: []bool,
    fn visit(self: *@This(), index: u32) bool {
        self.seen[index] = true;
        return true;
    }
};

test "index vs scan: a grid query visits every point a scan finds within its radius, on cells' boundaries, at the reach to rounding, far out, mirrored, copied" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var prng = std.Random.DefaultPrng.init(SEED);
    const random = prng.random();
    for (BASES) |base| for (RADII) |radius| for ([_]bool{ false, true }) |mirrored| for ([_]f64{ 2, 8 }) |cells| {
        errdefer std.debug.print("at {any}, radius {e}, cells {d} radii wide, mirrored {}\n", .{ base, radius, cells, mirrored });
        // Tight cells (twice the radius: a box straddles cells most often) and a welder's
        var g = grid.Grid.init(cells * radius);
        defer g.deinit(allocator);
        const points = try pointSet(allocator, random, base, radius, cells * radius, mirrored);
        defer allocator.free(points);
        for (points, 0..) |p, i| try g.insert(allocator, @intCast(i), p);
        const seen = try allocator.alloc(bool, points.len);
        defer allocator.free(seen);
        for (0..QUERIES) |k| {
            const q = queryAt(random, points, k, radius);
            @memset(seen, false);
            var visited: Visited = .{ .seen = seen };
            try g.query(q, radius, &visited, Visited.visit);
            for (points, 0..) |p, i| {
                if (!(vec.distance(p, q) <= radius) or seen[i]) continue;
                std.debug.print("query {any}: point {d} at {any}, {e} away, not visited\n", .{ q, i, p, vec.distance(p, q) });
                return error.TestUnexpectedResult;
            }
        }
    };
}

test "index vs scan: a welder's first point within the radius, and every point within a reach are the scan's, in its order" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var prng = std.Random.DefaultPrng.init(SEED + 1);
    const random = prng.random();
    for (BASES) |base| for (RADII) |radius| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("at {any}, radius {e}, mirrored {}\n", .{ base, radius, mirrored });
        const margin = 0.25 * radius;
        var welder = grid.PointWelder.initWithMargin(radius, margin);
        defer welder.deinit(allocator);
        const points = try pointSet(allocator, random, base, radius, 8 * (radius + margin), mirrored);
        defer allocator.free(points);
        for (0..points.len) |i| try welder.add(allocator, points, @intCast(i));
        var near: std.ArrayList(u32) = .empty;
        defer near.deinit(allocator);
        var expected: std.ArrayList(u32) = .empty;
        defer expected.deinit(allocator);
        for (0..QUERIES) |k| {
            const q = queryAt(random, points, k, radius);
            // The scan: the least index within the radius
            var first: ?u32 = null;
            const reach = radius + margin;
            expected.clearRetainingCapacity();
            for (points, 0..) |p, i| {
                if (first == null and vec.distanceSq(p, q) <= radius * radius) first = @intCast(i);
                if (vec.distanceSq(p, q) <= reach * reach) try expected.append(allocator, @intCast(i));
            }
            try testing.expectEqual(first, try welder.find(points, q));
            try welder.near(allocator, points, q, reach, &near);
            try testing.expectEqualSlices(u32, expected.items, near.items);
        }
    };
}

/// What an operation gave: its body's canonical dump, or the code it refused with (or the
/// error, when it gave no finding).
const Outcome = struct {
    text: ?[]u8 = null,
    code: ?diagnostics.Code = null,
    err: ?anyerror = null,

    fn deinit(self: *Outcome, allocator: std.mem.Allocator) void {
        if (self.text) |t| allocator.free(t);
    }

    fn expectSame(a: Outcome, b: Outcome) !void {
        if (a.text != null and b.text != null) return testing.expectEqualStrings(a.text.?, b.text.?);
        try testing.expectEqual(a.text == null, b.text == null);
        try testing.expectEqual(a.code, b.code);
        try testing.expectEqual(a.err, b.err);
    }
};

fn outcomeOf(allocator: std.mem.Allocator, made: anyerror!Body, diag: *const Diagnostics) !Outcome {
    var body = made catch |e| {
        if (e == error.OutOfMemory) return e;
        return .{ .code = if (diag.first()) |f| f.code else null, .err = e };
    };
    defer body.deinit();
    return .{ .text = try body_json.dump(allocator, &body) };
}

/// `run(case)` with the indexes, then with the reference scan: the same outcome.
fn expectScanAlike(case: anytype, comptime run: fn (@TypeOf(case), std.mem.Allocator, *Diagnostics) anyerror!Body) !void {
    const allocator = talloc.allocator();
    var outcomes: [2]Outcome = undefined;
    for (&outcomes, [2]bool{ false, true }) |*o, scanning| {
        scan.reference = scanning;
        defer scan.reference = false;
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        o.* = try outcomeOf(allocator, run(case, allocator, &diag), &diag);
    }
    defer for (&outcomes) |*o| o.deinit(allocator);
    try Outcome.expectSame(outcomes[0], outcomes[1]);
}

test "index vs scan: the set weld's components and places are the scan's, points on cells' boundaries, at the radius to rounding, far out, mirrored, copied" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var prng = std.Random.DefaultPrng.init(SEED + 2);
    const random = prng.random();
    const radius = tol.zone;
    for (BASES[0..2]) |base| for ([_]bool{ false, true }) |mirrored| for ([_]f64{ 0.4, 1, 3 }) |spread| {
        errdefer std.debug.print("at {any}, mirrored {}, spread {d}\n", .{ base, mirrored, spread });
        // In the plane z = 0 as the overlay welds; clusters a radius or so across, so
        // components form, chain and are refused
        const set = try pointSet(allocator, random, .{ base[0], base[1], 0 }, spread * radius, 16 * radius, mirrored);
        defer allocator.free(set);
        for (set) |*p| p[2] = 0;
        for ([_]usize{ 0, 9 }) |fixed| {
            var results: [2]struct { of: []u32, out: std.ArrayList(Vec3), err: ?weld_set.Error } = undefined;
            for (&results, [2]bool{ false, true }) |*r, scanning| {
                scan.reference = scanning;
                defer scan.reference = false;
                r.of = try allocator.alloc(u32, set.len);
                r.out = .empty;
                try r.out.appendSlice(allocator, set[0..fixed]);
                r.err = null;
                weld_set.weld(allocator, set, fixed, radius, 0, r.of, &r.out) catch |e| {
                    if (e == error.OutOfMemory) return e;
                    r.err = e;
                };
            }
            defer for (&results) |*r| {
                allocator.free(r.of);
                r.out.deinit(allocator);
            };
            try testing.expectEqual(results[0].err, results[1].err);
            if (results[0].err != null) continue;
            try testing.expectEqualSlices(u32, results[0].of, results[1].of);
            try testing.expectEqual(results[0].out.items.len, results[1].out.items.len);
            for (results[0].out.items, results[1].out.items) |a, b| try testing.expect(std.meta.eql(a, b));
        }
    };
}

test "index vs scan: the interner keeps and finds the records a scan of every kept one would, points, lines, planes and spheres near each other, far out, mirrored" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var prng = std.Random.DefaultPrng.init(SEED + 3);
    const random = prng.random();
    const z = tol.zone;
    for (BASES[0..2]) |base| for ([_]f64{ 1, -1 }) |sign| {
        errdefer std.debug.print("at {any}, sign {d}\n", .{ base, sign });
        // The same draws for both runs
        const seed = random.int(u64);
        var refs: [2]std.ArrayList(u64) = .{ .empty, .empty };
        defer for (&refs) |*r| r.deinit(allocator);
        for (&refs, [2]bool{ false, true }) |*r, scanning| {
            scan.reference = scanning;
            defer scan.reference = false;
            var draws = std.Random.DefaultPrng.init(seed);
            const d = draws.random();
            var g: Geometry = .empty;
            defer g.deinit(allocator);
            var interner = Interner.init(tol);
            defer interner.deinit(allocator);
            for (0..400) |k| {
                // About a few anchors, jittered by up to two zones, so records weld, miss and
                // land at the zone to rounding
                const anchor: Vec3 = .{ base[0] + sign * @as(f64, @floatFromInt(k % 5)) * 0.1, base[1], base[2] + sign * @as(f64, @floatFromInt(k % 3)) * 0.1 };
                const jitter: Vec3 = .{ (d.float(f64) - 0.5) * 4 * z, (d.float(f64) - 0.5) * 4 * z, (d.float(f64) - 0.5) * 4 * z };
                const p = vec.add(anchor, jitter);
                const answer: intern.Error!u64 = switch (k % 4) {
                    0 => if (interner.point(allocator, &g, p)) |i| @backingInt(i) else |e| e,
                    1 => line: {
                        const q = vec.add(p, .{ sign, 0.25 * (d.float(f64) - 0.5) * z, 0 });
                        const l = curves.Line.through(p, q).?;
                        break :line if (interner.line(allocator, &g, l, p, q)) |c| c.index else |e| e;
                    },
                    2 => plane: {
                        const n = vec.normalized(.{ (d.float(f64) - 0.5) * z, (d.float(f64) - 0.5) * z, sign }).?;
                        break :plane if (interner.plane(allocator, &g, .{ .frame = geometry.Frame.init(p, vec.X3, n) }, &.{p})) |s| s.index else |e| e;
                    },
                    else => if (interner.sphere(allocator, &g, .{ .frame = geometry.Frame.init(p, vec.X3, vec.Z3), .r = 1 + (d.float(f64) - 0.5) * 2 * z })) |s| s.index else |e| e,
                };
                try r.append(allocator, answer catch |e| switch (e) {
                    error.OutOfMemory => return e,
                    // A refusal as a value of its own, compared too
                    else => std.math.maxInt(u64) - @as(u64, @intFromError(e)),
                });
            }
        }
        try testing.expectEqualSlices(u64, refs[0].items, refs[1].items);
    };
}

test "index vs scan: a BVH query, segment and pairs are the scan's, boxes touching exactly, flat, copied, far out and mirrored" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var prng = std.Random.DefaultPrng.init(SEED + 4);
    const random = prng.random();
    for (BASES) |base| for ([_]f64{ 1, -1 }) |sign| {
        errdefer std.debug.print("at {any}, sign {d}\n", .{ base, sign });
        var boxes: std.ArrayList(Box3) = .empty;
        defer boxes.deinit(allocator);
        // A lattice of unit cells touching face to face, edge to edge and corner to corner;
        // flat boxes on their shared faces; points; copies; random boxes among them
        for (0..4) |i| for (0..4) |j| for (0..2) |k| {
            const lo = vec.add(base, vec.scale(.{ @floatFromInt(i), @floatFromInt(j), @floatFromInt(k) }, sign));
            const hi = vec.add(lo, vec.scale(.{ 1, 1, 1 }, sign));
            try boxes.append(allocator, spanning(lo, hi));
            try boxes.append(allocator, spanning(lo, vec.add(lo, vec.scale(.{ 1, 1, 0 }, sign))));
            try boxes.append(allocator, Box3.ofPoint(lo));
        };
        for (0..COPIES) |_| try boxes.append(allocator, boxes.items[5]);
        for (0..200) |_| {
            const lo = vec.add(base, vec.scale(.{ random.float(f64) * 4, random.float(f64) * 4, random.float(f64) * 2 }, sign));
            const size: Vec3 = .{ random.float(f64), random.float(f64) * 0.01, random.float(f64) };
            try boxes.append(allocator, spanning(lo, vec.add(lo, vec.scale(size, sign))));
        }
        var tree = try bvh.Bvh.build(allocator, boxes.items);
        defer tree.deinit(allocator);
        const Collect = struct {
            list: *std.ArrayList(u32),
            pairs: *std.ArrayList([2]u32),
            allocator: std.mem.Allocator,
            fn visit(self: *@This(), item: u32) bool {
                self.list.append(self.allocator, item) catch return false;
                return true;
            }
            fn visitPair(self: *@This(), a: u32, b: u32) bool {
                self.pairs.append(self.allocator, .{ a, b }) catch return false;
                return true;
            }
        };
        var lists: [2]std.ArrayList(u32) = .{ .empty, .empty };
        defer for (&lists) |*l| l.deinit(allocator);
        var pairs: [2]std.ArrayList([2]u32) = .{ .empty, .empty };
        defer for (&pairs) |*l| l.deinit(allocator);
        // Each box as a query (touching ones meet it), and segments along the lattice's lines
        for (boxes.items, 0..) |query, n| for (&lists, &pairs, [2]bool{ false, true }) |*list, *pair_list, scanning| {
            scan.reference = scanning;
            defer scan.reference = false;
            list.clearRetainingCapacity();
            var collect: Collect = .{ .list = list, .pairs = pair_list, .allocator = allocator };
            tree.query(query, &collect, Collect.visit);
            const origin = query.min;
            const dir = vec.scale(.{ 1, @as(f64, @floatFromInt(n % 3)) * 0.5, 0 }, sign);
            tree.querySegment(origin, dir, 0, 2, 0, &collect, Collect.visit);
            std.mem.sort(u32, list.items, {}, std.sort.asc(u32));
            // The nearest few, in their order: from a corner, many as near, and from off them all
            for ([_]Vec3{ origin, vec.add(origin, .{ 0.3, -7, 0.1 }) }) |p| {
                var near: [NEAREST]u32 = undefined;
                try list.appendSlice(allocator, tree.nearest(p, NEAREST, &near));
                // The nearest by a measure of the caller's, to the box's middle, within a reach
                // that has some and one that has none
                const Middle = struct {
                    tree: *const bvh.Bvh,
                    p: Vec3,
                    fn distance(self: @This(), item: u32) f64 {
                        return vec.distance(self.tree.boxes[item].center(), self.p);
                    }
                };
                for ([_]f64{ 10, 1e-3 }) |within| try list.append(allocator, tree.nearestBy(p, within, Middle{ .tree = &tree, .p = p }, Middle.distance) orelse std.math.maxInt(u32));
            }
        };
        try testing.expectEqualSlices(u32, lists[1].items, lists[0].items);
        for (&pairs, [2]bool{ false, true }) |*pair_list, scanning| {
            scan.reference = scanning;
            defer scan.reference = false;
            var unused: std.ArrayList(u32) = .empty;
            var collect: Collect = .{ .list = &unused, .pairs = pair_list, .allocator = allocator };
            tree.selfPairs(&collect, Collect.visitPair);
            tree.queryPairs(&tree, &collect, Collect.visitPair);
            std.mem.sort([2]u32, pair_list.items, {}, vec.pairBefore);
        }
        try testing.expectEqualSlices([2]u32, pairs[1].items, pairs[0].items);
    };
}

/// The box with corners `a` and `b`.
fn spanning(a: Vec3, b: Vec3) Box3 {
    return Box3.merge(Box3.ofPoint(a), Box3.ofPoint(b));
}

/// A unit box from `lo`.
fn boxAt(allocator: std.mem.Allocator, lo: Vec3, diag: *Diagnostics) !Body {
    var unit = try primitives.box(allocator, tol, 1, 1, 1, false, diag);
    defer unit.deinit();
    return transform.transform(allocator, &unit, &mat.Affine.translate(lo), .{}, diag);
}

/// A unit box from `lo` whose corner (its far one, or its near one) is moved along the
/// box's diagonal away from it by `by` on each axis, off its three edges' lines, its edges'
/// ranges ending at its foot on their lines and its gap covering it (overlap_test's fixture
/// of find eh; the audit of 2026-12-04, probe 12).
fn boxWithCornerOut(allocator: std.mem.Allocator, lo: Vec3, far: bool, by: f64, diag: *Diagnostics) !Body {
    var body = try boxAt(allocator, lo, diag);
    errdefer body.deinit();
    const at: Vec3 = if (far) vec.add(lo, .{ 1, 1, 1 }) else lo;
    const to: Vec3 = if (far) vec.add(at, .{ by, by, by }) else vec.sub(at, .{ by, by, by });
    for (body.vertices.items, 0..) |v, k| {
        if (v.tombstone or vec.distance(body.point(.of(k)), at) > tol.zone) continue;
        body.geometry.points.items[@backingInt(v.point)] = to;
        for (body.edges.items) |*e| {
            if (e.flags.tombstone) continue;
            const line = body.geometry.curve(e.curve).line;
            if (e.start == types.VertexIndex.of(k)) e.t0 = line.project(body.point(e.start));
            if (e.end == types.VertexIndex.of(k)) e.t1 = line.project(body.point(e.end));
        }
    }
    try cover.coverBody(&body, .declared, diag);
    return body;
}

/// Two boxes whose gapped corners face each other `apart` along x past the tolerance and
/// a zone, within the tolerance and both gaps, both moved along x by `shift`.
const GappedCorners = struct {
    apart: f64,
    shift: f64,
    op: pipeline.Op,
    /// The second box first.
    swapped: bool = false,
    /// Both mirrored (`test_moves.MIRRORS`) and then moved out by `far`.
    mirror: usize = 0,
    far: Vec3 = vec.ZERO3,

    fn run(self: GappedCorners, allocator: std.mem.Allocator, diag: *Diagnostics) anyerror!Body {
        // Each corner 2.9e-5 off its edges' lines, its gap then 9e-6
        const by = 2.9e-5 * @sqrt(1.5) / @sqrt(3.0);
        var a = try boxWithCornerOut(allocator, .{ self.shift, 0, 0 }, true, by, diag);
        defer a.deinit();
        var b = try boxWithCornerOut(allocator, .{ self.shift + 1 + 2 * by + self.apart, 1 + 2 * by, 1 + 2 * by }, false, by, diag);
        defer b.deinit();
        const place = mat.Affine.translate(self.far).compose(&test_moves.MIRRORS[self.mirror]);
        var placed_a = try transform.transform(allocator, &a, &place, .{}, diag);
        defer placed_a.deinit();
        var placed_b = try transform.transform(allocator, &b, &place, .{}, diag);
        defer placed_b.deinit();
        const first = if (self.swapped) &placed_b else &placed_a;
        const second = if (self.swapped) &placed_a else &placed_b;
        return pipeline.boolean(allocator, first, second, self.op, .{}, diag, null);
    }

    /// Whether the corners are apart for the paves: past the tolerance and both gaps.
    fn apartForPaves(self: GappedCorners) bool {
        return self.apart > tol.xsect + 2 * GAPPED_GAP;
    }
};

/// The gapped corners' gap (`GappedCorners`), what `cover` gives a corner 2.9e-5 off its
/// edges' lines, less D27's band.
const GAPPED_GAP: f64 = 9e-6;

/// The gapped corners' outcome as the paves decide it: made where they are apart, else one
/// merged vertex whose ball passes the zone, refused (`gap_too_large`).
fn expectGappedOutcome(case: GappedCorners) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var made = case.run(allocator, &diag) catch |e| {
        if (e == error.OutOfMemory or case.apartForPaves()) return e;
        try testing.expectEqual(diagnostics.Code.gap_too_large, diag.first().?.code);
        return;
    };
    defer made.deinit();
    try testing.expect(case.apartForPaves());
}

test "index vs scan: the paves merge two gapped corners as a scan of every merged vertex does, wherever the grid's cells fall (the audit of 2026-12-04, A1)" {
    // Two boxes, each with a corner 2.9e-5 off its edges' lines (its gap 9e-6), the corners
    // 3.4 to 3.7 zones apart along x: within the tolerance and both gaps (3.8e-5), past the
    // tolerance and one zone (3e-5), which the paves' vertex grid was searched within. Moved
    // along x by twentieths of a zone, the union was made in 8 to 14 of 130 places and
    // refused in the rest, as the grid's cells fell; a scan finds the corners one vertex
    // everywhere, a ball past the zone, refused. Corners 2.5 zones apart merge however the
    // grid falls, 4.2 zones apart never
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    for ([_]f64{ 3.4 * z, 3.7 * z, 2.5 * z, 4.2 * z }) |apart| for (0..GAPPED_STEPS) |k| for ([_]pipeline.Op{ .@"union", .difference }) |op| {
        const case: GappedCorners = .{ .apart = apart, .shift = 0.05 * z * @as(f64, @floatFromInt(k)), .op = op };
        errdefer std.debug.print("corners {e} apart, moved {e}, {t}\n", .{ apart, case.shift, case.op });
        try expectScanAlike(case, GappedCorners.run);
        try expectGappedOutcome(case);
    };
}

test "index vs scan: two gapped corners within the tolerance and both gaps are refused alike swapped, mirrored and far out, past it made alike (A1's family)" {
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    for ([_]f64{ 3.4 * z, 3.7 * z, 4.2 * z }) |apart| for (0..GAPPED_STEPS / GAPPED_FAMILY_EVERY) |k| for ([_]bool{ false, true }) |swapped| for (0..test_moves.MIRRORS.len) |mirror| for ([_]Vec3{ vec.ZERO3, test_moves.FAR }) |far| {
        const shift = 0.05 * z * @as(f64, @floatFromInt(k * GAPPED_FAMILY_EVERY));
        const case: GappedCorners = .{ .apart = apart, .shift = shift, .op = .@"union", .swapped = swapped, .mirror = mirror, .far = far };
        errdefer std.debug.print("corners {e} apart, moved {e}, swapped {}, mirror {d}, at {any}\n", .{ apart, shift, swapped, mirror, far });
        try expectGappedOutcome(case);
    };
}

/// A boolean of two boxes, the second `size` wide moved by `offset`, both moved by
/// `test_moves` move `move`.
const Boxes = struct {
    size: Vec3,
    offset: Vec3,
    op: pipeline.Op,
    move: usize,

    fn run(self: Boxes, allocator: std.mem.Allocator, diag: *Diagnostics) anyerror!Body {
        const place = test_moves.MOVES[self.move].affine;
        var unit = try primitives.box(allocator, tol, 1, 1, 1, false, diag);
        defer unit.deinit();
        var other = try primitives.box(allocator, tol, self.size[0], self.size[1], self.size[2], false, diag);
        defer other.deinit();
        var a = try transform.transform(allocator, &unit, &place, .{}, diag);
        defer a.deinit();
        var b = try transform.transform(allocator, &other, &place.compose(&mat.Affine.translate(self.offset)), .{}, diag);
        defer b.deinit();
        return pipeline.boolean(allocator, &a, &b, self.op, .{}, diag, null);
    }
};

test "index vs scan: booleans of boxes overlapping, touching, within the tolerance and at it to rounding are the scan's, under every move" {
    talloc.begin();
    defer talloc.end();
    const x = tol.xsect;
    const cases = [_]struct { size: Vec3, offset: Vec3 }{
        .{ .size = .{ 1, 1, 1 }, .offset = .{ 0.5, 0.25, 0.125 } },
        .{ .size = .{ 1, 1, 1 }, .offset = .{ 1, 0, 0 } },
        .{ .size = .{ 0.5, 0.5, 0.5 }, .offset = .{ 1 + 0.5 * x, 0.25, 0.25 } },
        .{ .size = .{ 1, 1, 1 }, .offset = .{ 1 + x, 1 + x, 0 } },
        .{ .size = .{ 0.3, 2, 0.3 }, .offset = .{ 0.35, -0.5, 0.35 } },
        .{ .size = .{ 1, 1, 1 }, .offset = .{ 0.5 * x, 0.5 * x, 0.5 * x } },
    };
    for (cases) |c| for ([_]pipeline.Op{ .@"union", .difference, .intersection }) |op| for (0..test_moves.MOVES.len) |m| {
        const case: Boxes = .{ .size = c.size, .offset = c.offset, .op = op, .move = m };
        errdefer std.debug.print("box {any} moved {any}, {t}, {s}\n", .{ c.size, c.offset, op, test_moves.MOVES[m].name });
        try expectScanAlike(case, Boxes.run);
    };
}

/// Holes along a side of the inlaid plate below, with its outline enough edges for its top's trees.
const INLAY_HOLES = 3;
/// How far an inlay lies off its hole, in zones, along x and over the plate's top: within the zone,
/// the tolerance, and past both.
const INLAY_OFFS = [_]f64{ 0, 0.6, 1.5, 2, 2.6 };

/// A plate with square holes, a unit each, and an inlay of another material put in each, `wide` wide
/// and `off` zones off its hole along x and over the plate's top.
const Inlaid = struct {
    off: [2]f64,
    wide: f64,
    move: usize,
    op: pipeline.Op,
    swapped: bool,

    fn run(self: Inlaid, allocator: std.mem.Allocator, diag: *Diagnostics) anyerror!Body {
        const place = test_moves.MOVES[self.move].affine;
        const side = 2 * INLAY_HOLES + 1;
        var rings: [2][INLAY_HOLES * INLAY_HOLES + 1][4]Vec2 = undefined;
        for (&rings, [2]f64{ 1, self.wide }, [2]f64{ 0, self.off[0] * tol.zone }) |*set, wide, off| {
            set[0] = .{ .{ 0, 0 }, .{ side, 0 }, .{ side, side }, .{ 0, side } };
            for (set[1..], 0..) |*ring, i| {
                const x = @as(f64, @floatFromInt(2 * (i % INLAY_HOLES) + 1)) + off;
                const y: f64 = @floatFromInt(2 * (i / INLAY_HOLES) + 1);
                ring.* = .{ .{ x, y }, .{ x + wide, y }, .{ x + wide, y + 1 }, .{ x, y + 1 } };
            }
        }
        var bodies: [2]Body = undefined;
        var made: usize = 0;
        defer for (bodies[0..made]) |*b| b.deinit();
        for (&bodies, 0..) |*b, i| {
            var contours: [INLAY_HOLES * INLAY_HOLES + 1][]const Vec2 = undefined;
            for (&contours, &rings[i]) |*c, *ring| c.* = ring;
            var sheet = try primitives.polygonsEvenOdd(allocator, tol, contours[i..], diag);
            defer sheet.deinit();
            var level = try sweep.extrude(allocator, &sheet, .{ 0, 0, if (i == 0) 1 else 1 + self.off[1] * tol.zone }, .{}, diag);
            defer level.deinit();
            b.* = try transform.transform(allocator, &level, &place, .{}, diag);
            made += 1;
        }
        for (bodies[1].faces.items) |*f| f.attribute = 2;
        var inlaid = try pipeline.boolean(allocator, &bodies[@intFromBool(self.swapped)], &bodies[1 - @intFromBool(self.swapped)], self.op, .{}, diag, null);
        errdefer inlaid.deinit();
        try overlap.check(allocator, &inlaid, .{}, diag);
        return inlaid;
    }
};

test "index vs scan: inlays in a plate's holes, in another material, are the scan's, flush with it or off it about the zone and the tolerance, as wide as their holes or through the next ones, under every move" {
    talloc.begin();
    defer talloc.end();
    for (INLAY_OFFS) |x| for (INLAY_OFFS) |z| for ([_]f64{ 1, 2.5 }) |wide| for (0..test_moves.MOVES.len) |move| {
        // One order and one operation a case, each met with each of the others
        const turn = move + @intFromBool(wide > 1);
        const case: Inlaid = .{ .off = .{ x, z }, .wide = wide, .move = move, .op = if (turn % 3 == 2) .difference else .@"union", .swapped = turn % 2 == 1 };
        errdefer std.debug.print("inlays {d} wide, {d} and {d} zones off, {s}\n", .{ wide, x, z, test_moves.MOVES[move].name });
        try expectScanAlike(case, Inlaid.run);
    };
}

/// A plate of `side` by `side` cells with a pocket of `corners` corners in each, uneven, an inlay in every
/// pocket `off` zones off it along x and y and `over` zones over the plate's top, from `low` of its
/// thickness up, and a second plate with a hole laid on both, flush: what the boolean with that one asks
/// near a face hangs on few of its edges or loops, found wherever they are.
const Covered = struct {
    side: usize,
    corners: usize,
    off: Vec2,
    over: f64,
    low: f64,
    op: pipeline.Op,
    move: usize,

    const MOST = 9;
    const CORNERS = 12;
    const THICK = 0.3;

    fn run(self: Covered, allocator: std.mem.Allocator, diag: *Diagnostics) anyerror!Body {
        const place = test_moves.MOVES[self.move].affine;
        const count = self.side * self.side;
        const wide: f64 = @floatFromInt(self.side);
        var pockets: [2][MOST][CORNERS]Vec2 = undefined;
        for (0..count) |i| for (0..self.corners) |j| {
            const turn = 0.4 + 2 * std.math.pi * @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(self.corners));
            const r = 0.35 * (1 - 0.1 * @as(f64, @floatFromInt((j * 7 + i * 3) % 5)));
            const p = Vec2{ @as(f64, @floatFromInt(i % self.side)) + 0.5 + r * @cos(turn), @as(f64, @floatFromInt(i / self.side)) + 0.5 + r * @sin(turn) };
            pockets[0][i][j] = p;
            pockets[1][i][j] = vec.add2(p, vec.scale2(self.off, tol.zone));
        };
        const outline = [_]Vec2{ .{ 0, 0 }, .{ wide, 0 }, .{ wide, wide }, .{ 0, wide } };
        const laid = [_]Vec2{ .{ 0.12 * wide, 0.05 * wide }, .{ 0.96 * wide, 0.06 * wide }, .{ 1.08 * wide, 1.4 * wide }, .{ 0.06 * wide, 0.96 * wide } };
        const hole = [_]Vec2{ .{ 0.36 * wide, 0.36 * wide }, .{ 0.84 * wide, 0.36 * wide }, .{ 0.84 * wide, 0.72 * wide }, .{ 0.36 * wide, 0.72 * wide } };
        var rings: [2][MOST + 1][]const Vec2 = undefined;
        for (0..count) |i| for (0..2) |k| {
            rings[k][i] = pockets[k][i][0..self.corners];
        };
        rings[0][count] = &outline;
        var bodies: [3]Body = undefined;
        var made: usize = 0;
        defer for (bodies[0..made]) |*b| b.deinit();
        for ([3][]const []const Vec2{ rings[0][0 .. count + 1], rings[1][0..count], &.{ &laid, &hole } }, [3][2]f64{ .{ 0, THICK }, .{ self.low * THICK, THICK + self.over * tol.zone }, .{ THICK, 2 * THICK } }) |contours, level| {
            var sheet = try primitives.polygonsEvenOdd(allocator, tol, contours, diag);
            defer sheet.deinit();
            var solid = try sweep.extrude(allocator, &sheet, .{ 0, 0, level[1] - level[0] }, .{}, diag);
            defer solid.deinit();
            bodies[made] = try transform.transform(allocator, &solid, &place.compose(&mat.Affine.translate(.{ 0, 0, level[0] })), .{}, diag);
            made += 1;
        }
        for (bodies[1].faces.items) |*f| f.attribute = 2;
        var inlaid = try pipeline.boolean(allocator, &bodies[0], &bodies[1], .@"union", .{}, diag, null);
        defer inlaid.deinit();
        return pipeline.boolean(allocator, &inlaid, &bodies[2], self.op, .{}, diag, null);
    }
};

test "index vs scan: a plate laid on pockets and their inlays is the scan's, whatever its faces' few or many edges near the other's" {
    talloc.begin();
    defer talloc.end();
    for ([_]Covered{
        .{ .side = 1, .corners = 6, .off = .{ 0, 0.06 }, .over = 0, .low = 0.5, .op = undefined, .move = undefined },
        .{ .side = 2, .corners = 11, .off = .{ -0.84, 0 }, .over = 0.54, .low = 0.5, .op = undefined, .move = undefined },
        .{ .side = 1, .corners = 5, .off = .{ 1.01, -4.15 }, .over = -2.41, .low = 0, .op = undefined, .move = undefined },
        .{ .side = 3, .corners = 7, .off = .{ 0.5, 0.3 }, .over = 0, .low = 0.5, .op = undefined, .move = undefined },
        .{ .side = 3, .corners = 4, .off = .{ 0, 0 }, .over = 1.5, .low = 0.5, .op = undefined, .move = undefined },
    }, 0..) |shape, k| for ([_]pipeline.Op{ .@"union", .difference, .intersection }) |op| for (0..test_moves.MOVES.len) |move| {
        var case = shape;
        case.op = op;
        case.move = move;
        errdefer std.debug.print("shape {d}, {t}, {s}\n", .{ k, op, test_moves.MOVES[move].name });
        try expectScanAlike(case, Covered.run);
    };
}

/// How many corners the front of the roof below bends at, past those whose faces are asked in trees,
/// and how far out they go, in zones.
const FRONT_CORNERS = 39;
const FRONT_OUT: f64 = 5;

/// A roof in triangles whose front's many corners bow out, with a hole through it, moved.
const DrilledRoof = struct {
    move: usize,

    fn run(self: DrilledRoof, allocator: std.mem.Allocator, diag: *Diagnostics) anyerror!Body {
        const place = test_moves.MOVES[self.move].affine;
        var out: [FRONT_CORNERS]f64 = undefined;
        for (&out, 1..) |*o, i| {
            const t = @as(f64, @floatFromInt(i)) / (FRONT_CORNERS + 1);
            o.* = 4 * FRONT_OUT * t * (1 - t);
        }
        var roof = try degeneracy.frontRoof(&out, degeneracy.ROOF_SLOPE);
        defer roof.deinit();
        const ends = degeneracy.ROOF_TOOLS[0];
        var tool = try primitives.box(allocator, tol, ends[1][0] - ends[0][0], ends[1][1] - ends[0][1], ends[1][2] - ends[0][2], false, diag);
        defer tool.deinit();
        var a = try transform.transform(allocator, &roof, &place, .{}, diag);
        defer a.deinit();
        var b = try transform.transform(allocator, &tool, &place.compose(&mat.Affine.translate(ends[0])), .{}, diag);
        defer b.deinit();
        return pipeline.boolean(allocator, &a, &b, .difference, .{}, diag, null);
    }
};

test "index vs scan: which triangles of a roof with a front of many corners become one face is the scan's, under every move (find vc2)" {
    talloc.begin();
    defer talloc.end();
    for (0..test_moves.MOVES.len) |m| {
        errdefer std.debug.print("{s}\n", .{test_moves.MOVES[m].name});
        try expectScanAlike(DrilledRoof{ .move = m }, DrilledRoof.run);
    }
}

/// A sketch boolean of a square and a circle moved by `offset`, both mirrored by
/// `mirror` (`test_moves.PLANE_MIRRORS`) and moved out by `far`.
const Sheets = struct {
    offset: Vec2,
    op: sketch_boolean.Op,
    mirror: usize,
    far: Vec3,

    fn run(self: Sheets, allocator: std.mem.Allocator, diag: *Diagnostics) anyerror!Body {
        const place = mat.Affine.translate(self.far).compose(&test_moves.PLANE_MIRRORS[self.mirror]);
        var square = try primitives.square(allocator, tol, 1, 1, false, diag);
        defer square.deinit();
        var circle = try primitives.circle(allocator, tol, 0.5, diag);
        defer circle.deinit();
        var a = try transform.transform(allocator, &square, &place, .{}, diag);
        defer a.deinit();
        var b = try transform.transform(allocator, &circle, &place.compose(&mat.Affine.translate(.{ self.offset[0], self.offset[1], 0 })), .{}, diag);
        defer b.deinit();
        return sketch_boolean.boolean(allocator, &.{ &a, &b }, self.op, .{}, diag);
    }
};

test "index vs scan: sketch booleans, whose overlay welds its points as a set, are the scan's: touching, tangent, crossing at corners, far out, mirrored" {
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    const offsets = [_]Vec2{ .{ 1, 0.5 }, .{ 1.5, 0.5 }, .{ 1.5 + 0.5 * z, 0.5 }, .{ 1, 1 }, .{ 0.5, 0.5 }, .{ 1 + 0.5 * z, 1 - 0.5 * z } };
    for (offsets) |offset| for ([_]sketch_boolean.Op{ .@"union", .difference, .intersection }) |op| for (0..test_moves.PLANE_MIRRORS.len) |mirror| for ([_]Vec3{ vec.ZERO3, .{ 3e5, -3e5, 0 } }) |far| {
        const case: Sheets = .{ .offset = offset, .op = op, .mirror = mirror, .far = far };
        errdefer std.debug.print("circle at {any}, {t}, mirror {d}, at {any}\n", .{ offset, op, mirror, far });
        try expectScanAlike(case, Sheets.run);
    };
}

/// A comb (`COMB_TEETH` or none) and a triangle whose tip lies `below` its bottom side,
/// placed by `mirror` and moved `far`: the overlay's searches for edges within the zone of
/// each other and vertices within the zone (`cutPass`) or the minimum feature size
/// (`nearAcrossInputs`) of an edge, at their limits to rounding.
const NearSheets = struct {
    below: f64,
    teeth: bool,
    op: sketch_boolean.Op,
    mirror: usize,
    far: Vec3,
    swapped: bool,

    fn run(self: NearSheets, allocator: std.mem.Allocator, diag: *Diagnostics) anyerror!Body {
        const place = mat.Affine.translate(self.far).compose(&test_moves.PLANE_MIRRORS[self.mirror]);
        var comb_points: [3 + 2 * COMB_TEETH]Vec2 = undefined;
        comb_points[0] = .{ 0, 0 };
        comb_points[1] = .{ COMB_SIDE, 0 };
        comb_points[2] = .{ COMB_SIDE, COMB_SIDE };
        var used: usize = 3;
        if (self.teeth) {
            for (0..COMB_TEETH) |k| {
                const x = COMB_SIDE * @as(f64, @floatFromInt(COMB_TEETH - k)) / COMB_TEETH;
                const step = COMB_SIDE / COMB_TEETH;
                comb_points[used] = .{ x - 0.5 * step, COMB_SIDE + COMB_TOOTH };
                comb_points[used + 1] = .{ x - step, COMB_SIDE };
                used += 2;
            }
        } else {
            comb_points[used] = .{ 0, COMB_SIDE };
            used += 1;
        }
        var comb = try primitives.polygon(allocator, tol, comb_points[0..used], diag);
        defer comb.deinit();
        var triangle = try primitives.polygon(allocator, tol, &.{ .{ NEAR_TIP_X, -self.below }, NEAR_BASE[0], NEAR_BASE[1] }, diag);
        defer triangle.deinit();
        var a = try transform.transform(allocator, &comb, &place, .{}, diag);
        defer a.deinit();
        var b = try transform.transform(allocator, &triangle, &place, .{}, diag);
        defer b.deinit();
        const operands: [2]*const Body = if (self.swapped) .{ &b, &a } else .{ &a, &b };
        return sketch_boolean.boolean(allocator, &operands, self.op, .{}, diag);
    }
};

test "index vs scan: sketch booleans with a vertex at the zone or the minimum feature size of another sheet's side to rounding are the scan's, swept or scanned, far out, mirrored, either way round" {
    // The overlay's searches skip only what their comparison reads clearly apart: a box
    // grown by the limit alone skipped the triangle's tip half a band past twice the zone
    // that `nearAcrossInputs` reads at the tolerance (2026-12-09)
    talloc.begin();
    defer talloc.end();
    const band = canonical.roundingAt(NEAR_TIP_X);
    const pasts = [_]f64{ -0.5 * band, 0, 0.5 * band };
    for ([_]f64{ tol.zone, tol.xsect }) |limit| for (pasts) |past| for ([_]bool{ false, true }) |teeth| for ([_]sketch_boolean.Op{ .@"union", .difference, .intersection }) |op| for (0..test_moves.PLANE_MIRRORS.len) |mirror| for ([_]Vec3{ vec.ZERO3, .{ 3e5, -3e5, 0 } }) |far| for ([_]bool{ false, true }) |swapped| {
        const case: NearSheets = .{ .below = limit + past, .teeth = teeth, .op = op, .mirror = mirror, .far = far, .swapped = swapped };
        errdefer std.debug.print("the tip {e} below, teeth {}, {t}, mirror {d}, at {any}, swapped {}\n", .{ case.below, teeth, op, mirror, far, swapped });
        try expectScanAlike(case, NearSheets.run);
    };
}

/// A comb whose tips and floors stand up to `off` zones off their lines, with a bar across its teeth
/// or its end cut off beside a tooth, and what the overlap rules say of the result. The marks of its
/// top on a tip's plane are many, near and far, some at one place along the line.
const Combs = struct {
    seed: u64,
    off: f64,
    lean: f64,
    move: mat.Affine,
    op: pipeline.Op,

    const TEETH = 9;

    fn comb(self: Combs, allocator: std.mem.Allocator, diag: *Diagnostics) !Body {
        var prng = std.Random.DefaultPrng.init(self.seed);
        const random = prng.random();
        var points: [4 * TEETH + 2]Vec2 = undefined;
        for (0..TEETH) |i| {
            const x: f64 = @floatFromInt(i);
            points[4 * i ..][0..4].* = .{ .{ x, 1 }, .{ x + 0.5, 1 }, .{ x + 0.5, 2 }, .{ x + 1, 2 } };
            for (points[4 * i ..][0..4]) |*p| p[1] += (random.float(f64) - 0.5) * 2 * self.off * tol.zone;
        }
        points[4 * TEETH ..][0..2].* = .{ .{ TEETH, 0 }, .{ 0, 0 } };
        var sheet = try primitives.polygon(allocator, tol, &points, diag);
        defer sheet.deinit();
        var straight = try sweep.extrude(allocator, &sheet, .{ self.lean, 0, 1 }, .{}, diag);
        defer straight.deinit();
        return transform.transform(allocator, &straight, &self.move, .{}, diag);
    }

    fn run(self: Combs, allocator: std.mem.Allocator, diag: *Diagnostics) anyerror!Body {
        var made_comb = try self.comb(allocator, diag);
        defer made_comb.deinit();
        const lo: Vec3, const hi: Vec3 = if (self.op == .@"union") .{ .{ -1, 1.25, 0.5 }, .{ TEETH + 1, 1.5, 3 } } else .{ .{ -1, -1, -1 }, .{ 2, 3, 3 } };
        var corners: [8]Vec3 = undefined;
        for (&corners, 0..) |*c, i| c.* = self.move.point(.{ if (i & 1 == 0) lo[0] else hi[0], if (i & 2 == 0) lo[1] else hi[1], if (i & 4 == 0) lo[2] else hi[2] });
        var other = try hull.hull(allocator, tol, &corners, diag);
        defer other.deinit();
        try overlap.check(allocator, &made_comb, .{}, diag);
        var made = try pipeline.boolean(allocator, &made_comb, &other, self.op, .{}, diag, null);
        errdefer made.deinit();
        try overlap.check(allocator, &made, .{}, diag);
        return made;
    }
};

test "index vs scan: a comb's booleans and the overlap rules' reading of it are the scan's, its tips on one line, about the zone and past it, leaning, turned and far out" {
    talloc.begin();
    defer talloc.end();
    for (0..6) |k| for ([_]f64{ 0, 0.4, 3 }) |off| for ([_]f64{ 0, 0.3 }) |lean| for (test_moves.AFFINES) |move| for ([_]pipeline.Op{ .@"union", .difference }) |op| {
        try expectScanAlike(Combs{ .seed = SEED + k, .off = off, .lean = lean, .move = move, .op = op }, Combs.run);
    };
}

/// What two faces share, or why they are refused.
const Shared = struct {
    relation: ?planar_faces.Relation = null,
    refused: ?diagnostics.Code = null,
    pieces: std.ArrayList(planar_faces.Piece) = .empty,
};

test "index vs scan: what a comb's top shares with another comb's faces across it is the scan's, square to it, leaning, nearly level, and by hairs off its tips" {
    // Two bodies through each other: of one sound solid the rules find nothing, whatever is missed
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var found: usize = 0;
    for (0..12) |k| for ([_]f64{ std.math.pi / 2.0, 0.3, 0.0145, 3e-3, 3e-4 }) |lean| for ([_]f64{ 0, 1.5, 3 }) |off| {
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        var prng = std.Random.DefaultPrng.init(SEED + k);
        const random = prng.random();
        const comb: Combs = .{ .seed = SEED + k, .off = off, .lean = 0, .move = mat.Affine.identity, .op = .@"union" };
        var a = try comb.comb(allocator, &diag);
        defer a.deinit();
        // The other leans about a line along the first's tips or its floors, or across them, in its top
        const along: Vec3 = if (k % 3 == 2) .{ 0, 1, 0 } else .{ 1, 0, 0 };
        const place = mat.Affine.rotateAbout(.{ 4.25, if (k % 2 == 0) 2 else 1, 1 }, along, lean)
            .compose(&mat.Affine.translate(.{ @as(f64, @floatFromInt(random.uintLessThan(u32, 4))) * 0.25, (random.float(f64) - 0.5) * 4 * tol.zone, 0 }));
        var b = try transform.transform(allocator, &a, &place, .{}, &diag);
        defer b.deinit();
        var smooth = try Smooth.init(allocator, &a);
        defer smooth.deinit(allocator);
        for (0..a.faces.items.len) |f| for (0..b.faces.items.len) |g| {
            var both: [2]Shared = .{ .{}, .{} };
            defer for (&both) |*s| s.pieces.deinit(allocator);
            for (&both, 0..) |*s, scanned| {
                diag.clear();
                scan.reference = scanned == 1;
                defer scan.reference = false;
                var band: planar_faces.Band = .{};
                s.relation = planar_faces.meet(allocator, &a, &smooth, .of(f), &b, &smooth, .of(g), .{ null, null }, tol, &band, &s.pieces, &diag) catch |err| refused: {
                    if (err == error.OutOfMemory) return err;
                    s.refused = diag.first().?.code;
                    break :refused null;
                };
            }
            errdefer std.debug.print("comb {d} leaning {d}, off {d}, faces {d} {d}\n", .{ k, lean, off, f, g });
            try testing.expectEqual(both[1].refused, both[0].refused);
            try testing.expectEqual(both[1].relation, both[0].relation);
            try testing.expectEqual(both[1].pieces.items.len, both[0].pieces.items.len);
            for (both[1].pieces.items, both[0].pieces.items) |x, y| {
                try testing.expectEqual(x.a, y.a);
                try testing.expectEqual(x.b, y.b);
            }
            found += both[0].pieces.items.len;
        };
    };
    try testing.expect(found > 1000);
}

/// The hull of a few sheets: polygons of many corners, discs side by side, one in another and
/// touching from inside, by hairs about the zone.
const SheetHull = struct {
    seed: u64,
    base: Vec2,
    discs: bool,

    fn run(self: SheetHull, allocator: std.mem.Allocator, diag: *Diagnostics) anyerror!Body {
        var prng = std.Random.DefaultPrng.init(self.seed);
        const random = prng.random();
        var sheets: [6]Body = undefined;
        var given: [6]*const Body = undefined;
        var made: usize = 0;
        defer for (sheets[0..made]) |*s| s.deinit();
        for (&sheets, &given, 0..) |*s, *g, i| {
            const x = self.base[0] + @as(f64, @floatFromInt(random.uintLessThan(u32, 3)));
            const y = self.base[1];
            const r = 1 + @as(f64, @floatFromInt(random.uintLessThan(u32, 3)));
            if (self.discs and i % 3 != 2) {
                const by = r + (random.float(f64) - 0.5) * 4 * tol.zone;
                s.* = try primitives.outlines(allocator, tol, &.{&.{
                    .{ .a = .{ x + by, y }, .b = .{ x - by, y }, .arc = .{ .c = .{ x, y }, .r = by, .ccw = true } },
                    .{ .a = .{ x - by, y }, .b = .{ x + by, y }, .arc = .{ .c = .{ x, y }, .r = by, .ccw = true } },
                }}, diag);
            } else {
                var points: [24]Vec2 = undefined;
                for (&points, 0..) |*p, k| {
                    const turn = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / points.len;
                    p.* = .{ x + r * @cos(turn), y + r * @sin(turn) };
                }
                s.* = try primitives.polygon(allocator, tol, &points, diag);
            }
            made += 1;
            g.* = s;
        }
        return sketch_hull.hull(allocator, &given, .{}, diag);
    }
};

test "index vs scan: hulls of sheets of corners alone, and of discs in and beside each other by the zone, are the scan's, far out too" {
    talloc.begin();
    defer talloc.end();
    for (0..60) |k| for ([_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } }) |base| for ([_]bool{ false, true }) |discs| {
        try expectScanAlike(SheetHull{ .seed = SEED + k, .base = base, .discs = discs }, SheetHull.run);
    };
}

/// The hull of points about `base` (the interner welds their copies, near points miss or
/// meet at the zone), mirrored by `mirror`.
const Hull = struct {
    base: Vec3,
    mirror: usize,
    seed: u64,

    fn run(self: Hull, allocator: std.mem.Allocator, diag: *Diagnostics) anyerror!Body {
        var prng = std.Random.DefaultPrng.init(self.seed);
        const random = prng.random();
        var points: [40]Vec3 = undefined;
        const corners = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ 1, 1, 1 } };
        for (&points, 0..) |*p, k| {
            const c = corners[k % corners.len];
            const jitter: Vec3 = if (k < corners.len) vec.ZERO3 else .{ (random.float(f64) - 0.5) * 3 * tol.zone, (random.float(f64) - 0.5) * 3 * tol.zone, (random.float(f64) - 0.5) * 3 * tol.zone };
            p.* = test_moves.MIRRORS[self.mirror].point(vec.add(vec.add(self.base, c), jitter));
        }
        return hull.hull(allocator, tol, &points, diag);
    }
};

test "index vs scan: hulls of points copied and jittered about the zone, whose interner welds them, are the scan's, far out and mirrored" {
    talloc.begin();
    defer talloc.end();
    for ([_]Vec3{ vec.ZERO3, .{ 3e5, -3e5, 3e5 } }) |base| for (0..test_moves.MIRRORS.len) |mirror| for (0..6) |seed| {
        const case: Hull = .{ .base = base, .mirror = mirror, .seed = SEED + seed };
        errdefer std.debug.print("hull at {any}, mirror {d}, seed {d}\n", .{ base, mirror, seed });
        try expectScanAlike(case, Hull.run);
    };
}

/// The outcome of a set decided, as words: each record's bits and each item's record, or
/// the refusal and what it measured.
fn setOutcome(comptime Record: type, allocator: std.mem.Allocator, decided: anyerror!void, out: *const intern_set.Decided(Record), words: *std.ArrayList(u64)) !void {
    decided catch |e| switch (e) {
        error.AtTolerance => {
            try words.appendSlice(allocator, &.{ std.math.maxInt(u64), @bitCast(out.refused.?.measured), @bitCast(out.refused.?.limit) });
            return;
        },
        else => return e,
    };
    for (out.records.items) |r| {
        const points: []const Vec3 = if (Record == curves.Line) &.{ r.o, r.d } else &.{ r.frame.origin, r.frame.x, r.frame.y, r.frame.z };
        for (points) |p| for (p) |c| try words.append(allocator, @bitCast(c));
        if (Record == curves.Line) {
            const known = r.known orelse [2]f64{ std.math.nan(f64), std.math.nan(f64) };
            for (known) |c| try words.append(allocator, @bitCast(c));
        }
    }
    for (out.of.items) |k| try words.append(allocator, k);
}

/// A unit direction turned from `d` towards `across` (unit, perpendicular to it) by `tilt`
/// chords of the angular tolerance.
fn tilted(d: Vec3, across: Vec3, tilt: f64) Vec3 {
    return vec.normalized(vec.addScaled(d, across, tilt * @sqrt(2 * tol.angle))).?;
}

test "index vs scan: the interner's sets decide what a scan of every item's box would: parallel families past a cell's tree, at the angle to a part in 1e9, either side of z = 0, coplanar, far out, mirrored" {
    // The sets' search takes the items by direction, then by box (`intern_set.Index`): the
    // records, which items share them and the refusals must be a scan's, which asks every
    // item whose box the record's search meets
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const z = tol.zone;
    // Two ways a family runs: along x (its tilts towards z cross z = 0) and slanting
    const ways = [_][2]Vec3{ .{ vec.X3, vec.Z3 }, .{ vec.normalized(.{ 0.6, 0.8, 0 }).?, vec.Z3 } };
    for (BASES[0..2]) |base| for ([_]f64{ 1, -1 }) |sign| for (0..SETS) |set| {
        errdefer std.debug.print("at {any}, sign {d}, set {d}\n", .{ base, sign, set });
        const seed = SEED + 7 + set;
        const spread = SET_SPREADS[set % SET_SPREADS.len] * z;
        var words: [2][2]std.ArrayList(u64) = .{ .{ .empty, .empty }, .{ .empty, .empty } };
        defer for (&words) |*w| for (w) |*l| l.deinit(allocator);
        for (0..2) |run| {
            scan.reference = run == 1;
            defer scan.reference = false;
            var draws = std.Random.DefaultPrng.init(seed);
            const d = draws.random();
            var pieces: [SET_ITEMS]intern_set.Piece = undefined;
            var corners: [SET_ITEMS][3]Vec3 = undefined;
            var faces: [SET_ITEMS]intern_set.Face = undefined;
            for (0..SET_ITEMS) |k| {
                const way = ways[(set / 4 + k) % ways.len];
                // Tilted towards z, or every other item towards a random side, so a tilt of
                // a chord lands anywhere about a direction cell's boundaries
                const turn = if (k % 2 == 0) 0 else d.float(f64) * 2 * std.math.pi;
                const across = vec.add(vec.scale(way[1], @cos(turn)), vec.scale(vec.cross(way[1], way[0]), @sin(turn)));
                const along = tilted(way[0], across, SET_TILTS[d.uintLessThan(usize, SET_TILTS.len)]);
                const side = vec.cross(way[1], along);
                const at: Vec3 = vec.add(base, .{ sign * (@as(f64, @floatFromInt(k % 7)) + (d.float(f64) - 0.5) * spread), (d.float(f64) - 0.5) * spread, (d.float(f64) - 0.5) * spread });
                // Long, or so short that tilted by the whole angle its far end still lies
                // within the zone of a line or plane it starts on
                const length = if (d.boolean()) 0.5 + d.float(f64) else SET_SHORT;
                pieces[k] = .{ at, vec.addScaled(at, .{ sign * along[0], along[1], along[2] }, length) };
                // A face whose normal is the tilted direction, its corners off its plane by
                // up to the spread
                const n: Vec3 = .{ sign * along[0], along[1], along[2] };
                const u = vec.normalized(vec.cross(n, way[1])) orelse side;
                const v = vec.cross(n, u);
                corners[k] = .{
                    at,
                    vec.addScaled(vec.addScaled(at, u, length), n, (d.float(f64) - 0.5) * spread),
                    vec.addScaled(vec.addScaled(at, v, length), n, (d.float(f64) - 0.5) * spread),
                };
                faces[k] = .{ .frame = geometry.Frame.init(at, u, n), .holds = &corners[k] };
            }
            var lines: intern_set.Decided(curves.Line) = .{};
            defer lines.deinit(allocator);
            try setOutcome(curves.Line, allocator, intern_set.lines(allocator, tol, &pieces, &lines), &lines, &words[run][0]);
            var planes: intern_set.Decided(surfaces.Plane) = .{};
            defer planes.deinit(allocator);
            try setOutcome(surfaces.Plane, allocator, intern_set.planes(allocator, tol, &faces, &planes), &planes, &words[run][1]);
        }
        try testing.expectEqualSlices(u64, words[0][0].items, words[1][0].items);
        try testing.expectEqualSlices(u64, words[0][1].items, words[1][1].items);
    };
}
