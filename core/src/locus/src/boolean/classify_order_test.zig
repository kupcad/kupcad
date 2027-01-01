//! The tests of classification's order (the structural audit's S11 and S12, 2026-12-14): a
//! component of fragments no seam decides is read by every fragment of it, and a seam by
//! every piece and every edge of a piece, so neither its class nor its refusal rests on
//! which fragment, piece or edge comes first. Each probe is a pair whose components are
//! read by rays (a peg standing on a plate, its foot in one plane with the plate's top; a
//! tetrahedron's apex or edge on a box's top; a peg's side flush with the plate's within
//! the zone), made again with its operands renumbered (`test_renumber`, the order every
//! table and list stores), swapped, mirrored and moved far out and turned: made or refused
//! alike, with the same counts and volume. Each probe's classification counts are pinned:
//! every fragment of a component no seam decides reads (its readings past the first each a
//! check, none of its fragments by contagion), and the counts sum to the fragments no twin
//! decided. And classification itself is run on one pair's fragments in shuffled orders,
//! with the other operand swapped for a box the paves never saw (a fault no input makes:
//! the component's fragments then read on both sides of it): refused in every order, as
//! a disagreement anywhere in the component is, not only between its first two fragments.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const transform = @import("../construct/transform.zig");
const pipeline = @import("pipeline.zig");
const helpers = @import("pipeline_test.zig");
const test_renumber = @import("../test_renumber.zig");
const test_moves = @import("../test_moves.zig");
const check = @import("../topology/check.zig");
const pave = @import("pave.zig");
const imprint = @import("imprint.zig");
const classify = @import("classify.zig");
const about_edge = @import("about_edge.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Vec3 = vec.Vec3;
const Op = pipeline.Op;
const Diagnostics = diagnostics.Diagnostics;

const OPS = [_]Op{ .@"union", .intersection, .difference };
/// The seeds each probe's operands are renumbered by.
const SEEDS = 12;
/// The far move: out to 3e5 and turned off the axes, where D27's band at the coordinates is
/// ten thousand times the origin's.
const FAR_TURN: f64 = 0.014142253476507214;
const FAR_AXIS: Vec3 = .{ 1, 2, 3 };
/// How far the volumes of a result and its moved copy may differ, relative to the larger:
/// the rounding of coordinates out to 3e5 and back.
const VOLUME_CLOSE: f64 = 1e-7;
/// The tests' zone (`pipeline_test`'s tolerance).
const ZONE: f64 = 1e-5;
const tol = Tolerance.fromZone(ZONE);
/// The shuffles of a pair's fragments the classification test runs.
const SHUFFLES = 24;

/// A made boolean's classification counts (`pipeline.Report`): fragments read by a ray (or
/// beyond the other's box), by their own seams, by their component's class, and the
/// readings that checked an earlier one of their component.
const Counts = struct { rays: u32, by_seam: u32, by_contagion: u32, checks: u32 };
const Refusal = struct { code: diagnostics.Code, label: []const u8 };

/// A boolean's outcome: made with its counts, volume and readings, or refused with a code.
const Outcome = union(enum) {
    made: struct { counts: Body.Counts, volume: f64, classified: Counts },
    refused: diagnostics.Code,

    fn of(a: *const Body, b: *const Body, op: Op) !Outcome {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var r = pipeline.Report.init(talloc.allocator());
        defer r.deinit();
        var result = pipeline.boolean(talloc.allocator(), a, b, op, .{}, &diag, &r) catch |err| {
            if (err == error.OutOfMemory) return err;
            return .{ .refused = if (diag.first()) |f| f.code else .unclassified };
        };
        defer result.deinit();
        var report = try check.run(talloc.allocator(), &result, .geometric);
        defer report.deinit(talloc.allocator());
        try testing.expect(report.first() == null);
        // Every fragment no twin decided is counted once: by a reading, its seams or its
        // component
        var undecided: u32 = 0;
        for (r.fragments) |row| undecided += row[@backingInt(classify.Class.inside)] + row[@backingInt(classify.Class.outside)];
        try testing.expectEqual(undecided, r.rays + r.by_seam + r.by_contagion);
        return .{ .made = .{ .counts = result.counts(), .volume = try helpers.volume(&result), .classified = .{ .rays = r.rays, .by_seam = r.by_seam, .by_contagion = r.by_contagion, .checks = r.checks } } };
    }

    /// Alike: made in both with the same counts and volume (and, when `classified`, the
    /// same classification counts), or refused in both with the same code.
    fn expectAlike(self: Outcome, other: Outcome, classified: bool) !void {
        switch (self) {
            .refused => |code| {
                try testing.expect(other == .refused);
                try testing.expectEqual(code, other.refused);
            },
            .made => |m| {
                try testing.expect(other == .made);
                const o = other.made;
                try testing.expectEqual(m.counts, o.counts);
                try testing.expectApproxEqAbs(m.volume, o.volume, VOLUME_CLOSE * @max(1, @abs(m.volume)));
                if (classified) try testing.expectEqual(m.classified, o.classified);
            },
        }
    }
};

fn affineMoved(body: *const Body, move: *const mat.Affine) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return transform.transform(talloc.allocator(), body, move, .{}, &diag);
}

/// Probe `a`, `b` through every operation: made with the classification counts `want`
/// (alike for each operation: the classes differ by none), then renumbered by each seed
/// (the same counts), swapped (union and intersection), mirrored in x, and moved far out
/// turned, alike.
fn expectOrderFree(name: []const u8, a: *const Body, b: *const Body, want: Counts) !void {
    const far = mat.Affine.translate(.{ 1e5, -2e5, 3e5 }).compose(&mat.Affine.rotate(vec.normalized(FAR_AXIS).?, FAR_TURN));
    const mirror = mat.Affine.mirror(vec.X3);
    var a_far = try affineMoved(a, &far);
    defer a_far.deinit();
    var b_far = try affineMoved(b, &far);
    defer b_far.deinit();
    var a_mirrored = try affineMoved(a, &mirror);
    defer a_mirrored.deinit();
    var b_mirrored = try affineMoved(b, &mirror);
    defer b_mirrored.deinit();
    for (OPS) |op| {
        errdefer std.debug.print("{s}, the {t}\n", .{ name, op });
        const stored = try Outcome.of(a, b, op);
        try testing.expect(stored == .made);
        try testing.expectEqual(want, stored.made.classified);
        for (0..SEEDS) |seed| {
            errdefer std.debug.print("renumbered by seed {d}\n", .{seed});
            var ra = try test_renumber.renumberedChecked(a, seed, .geometric);
            defer ra.deinit();
            var rb = try test_renumber.renumberedChecked(b, seed +% 1, .geometric);
            defer rb.deinit();
            try stored.expectAlike(try Outcome.of(&ra, &rb, op), true);
        }
        if (op != .difference) {
            errdefer std.debug.print("swapped\n", .{});
            try stored.expectAlike(try Outcome.of(b, a, op), false);
        }
        {
            errdefer std.debug.print("mirrored in x\n", .{});
            try stored.expectAlike(try Outcome.of(&a_mirrored, &b_mirrored, op), false);
        }
        {
            errdefer std.debug.print("far out, turned\n", .{});
            try stored.expectAlike(try Outcome.of(&a_far, &b_far, op), false);
        }
    }
}

test "classification's order: a peg standing on a plate, its foot in one plane with the top" {
    var plate = try helpers.box(.{ 0, 0, 0 }, .{ 4, 4, 1 });
    defer plate.deinit();
    var peg = try helpers.box(.{ 1, 1, 1 }, .{ 2, 2, 3 });
    defer peg.deinit();
    // The plate's six fragments one component no seam decides (its top's pieces lie on the
    // peg's foot's boundary): six readings, five checks; the peg's four sides by their
    // seams, its top by theirs
    try expectOrderFree("peg on a plate", &plate, &peg, .{ .rays = 6, .by_seam = 4, .by_contagion = 1, .checks = 5 });
}

test "classification's order: a second peg on a plate holding one, a component of many fragments" {
    var plate = try helpers.box(.{ 0, 0, 0 }, .{ 4, 4, 1 });
    defer plate.deinit();
    var first = try helpers.box(.{ 0.5, 0.5, 1 }, .{ 1.5, 1.5, 3 });
    defer first.deinit();
    var studded = try helpers.sound(&plate, &first, .@"union");
    defer studded.deinit();
    var second = try helpers.box(.{ 2.5, 2.5, 1 }, .{ 3.5, 3.5, 3 });
    defer second.deinit();
    // The studded plate's eleven fragments one component no seam decides, every one read
    // (ten checks: the third to the eleventh fragment each a reading of its own)
    try expectOrderFree("second peg", &studded, &second, .{ .rays = 11, .by_seam = 4, .by_contagion = 1, .checks = 10 });
}

test "classification's order: a peg on a plate, its side flush with the plate's within the zone" {
    var plate = try helpers.box(.{ 0, 0, 0 }, .{ 4, 4, 1 });
    defer plate.deinit();
    var peg = try helpers.box(.{ 3, 1, 1 }, .{ 4 + 0.4 * ZONE, 2, 3 });
    defer peg.deinit();
    try expectOrderFree("flush peg", &plate, &peg, .{ .rays = 6, .by_seam = 3, .by_contagion = 2, .checks = 5 });
}

test "classification's order: a tetrahedron's apex on a box's top" {
    var slab = try helpers.box(.{ 0, 0, 0 }, .{ 2, 2, 1 });
    defer slab.deinit();
    var tip = try helpers.tetrahedron(.{ 1, 1, 1 }, .{ 0.5, 0.5, 2 }, .{ 1.6, 0.7, 2 }, .{ 0.9, 1.5, 2 });
    defer tip.deinit();
    // Touching at a point, no seam: two components, of six and four fragments, every one
    // read (5 + 3 checks)
    try expectOrderFree("apex on a top", &slab, &tip, .{ .rays = 10, .by_seam = 0, .by_contagion = 0, .checks = 8 });
}

test "classification's order: a tetrahedron's apex within the zone over a box's top" {
    var slab = try helpers.box(.{ 0, 0, 0 }, .{ 2, 2, 1 });
    defer slab.deinit();
    var tip = try helpers.tetrahedron(.{ 1, 1, 1 + 0.5 * ZONE }, .{ 0.5, 0.5, 2 }, .{ 1.6, 0.7, 2 }, .{ 0.9, 1.5, 2 });
    defer tip.deinit();
    try expectOrderFree("apex over a top", &slab, &tip, .{ .rays = 10, .by_seam = 0, .by_contagion = 0, .checks = 8 });
}

test "classification's order: a tetrahedron's edge lying on a box's top" {
    var slab = try helpers.box(.{ 0, 0, 0 }, .{ 2, 2, 1 });
    defer slab.deinit();
    var wedge = try helpers.tetrahedron(.{ 1, 1.4, 2 }, .{ 0.5, 1, 1 }, .{ 1.5, 1, 1 }, .{ 1, 0.4, 1.8 });
    defer wedge.deinit();
    try expectOrderFree("edge on a top", &slab, &wedge, .{ .rays = 6, .by_seam = 2, .by_contagion = 2, .checks = 5 });
}

test "classification's order: a tetrahedron's apex on a box's top edge" {
    var slab = try helpers.box(.{ 0, 0, 0 }, .{ 2, 2, 1 });
    defer slab.deinit();
    var tip = try helpers.tetrahedron(.{ 1, 2, 1 }, .{ 0.5, 2.5, 2 }, .{ 1.6, 2.7, 2 }, .{ 0.9, 1.5, 2 });
    defer tip.deinit();
    try expectOrderFree("apex on an edge", &slab, &tip, .{ .rays = 10, .by_seam = 0, .by_contagion = 0, .checks = 8 });
}

/// Classification of `a` and `b`'s fragments with their list shuffled by `seed` (`seed` 0
/// keeps the imprint's order), against `other` in place of `b` when given: each fragment's
/// class by its index in the imprint's order, or the refusal (its code and label, a
/// literal).
fn classifiedShuffled(a: *const Body, b: *const Body, other: ?*const Body, seed: u64, out: []classify.Class) !?Refusal {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var stage: pave.Stage = .vertex_vertex;
    var paves = try pave.run(talloc.allocator(), a, b, tol, .{}, &diag, &stage);
    defer paves.deinit();
    var fragments = try imprint.run(talloc.allocator(), &paves, .{}, &diag);
    defer fragments.deinit();
    try testing.expectEqual(out.len, fragments.items.items.len);
    // The imprint's index of each fragment in the shuffled list
    const from = try talloc.allocator().alloc(u32, out.len);
    defer talloc.allocator().free(from);
    for (from, 0..) |*f, i| f.* = @intCast(i);
    if (seed != 0) {
        var prng = std.Random.DefaultPrng.init(seed);
        prng.random().shuffleWithIndex(u32, from, u32);
        const items = try talloc.allocator().dupe(imprint.Fragment, fragments.items.items);
        defer talloc.allocator().free(items);
        for (fragments.items.items, from) |*item, f| item.* = items[f];
    }
    if (other) |o| paves.operands[1] = o;
    var fans = try about_edge.Fans.build(talloc.allocator(), &paves);
    defer fans.deinit(talloc.allocator());
    const twin_of = try classify.twins(talloc.allocator(), &fragments);
    defer talloc.allocator().free(twin_of);
    var stats: classify.Stats = .{};
    const classes = classify.run(talloc.allocator(), &paves, &fans, &fragments, twin_of, .{}, true, &diag, &stats) catch |err| {
        if (err == error.OutOfMemory) return err;
        const f = diag.first().?;
        return .{ .code = f.code, .label = f.label };
    };
    defer talloc.allocator().free(classes);
    for (classes, from) |c, f| out[f] = c.class;
    return null;
}

/// The number of fragments of `a` and `b`'s imprint.
fn fragmentCount(a: *const Body, b: *const Body) !usize {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var stage: pave.Stage = .vertex_vertex;
    var paves = try pave.run(talloc.allocator(), a, b, tol, .{}, &diag, &stage);
    defer paves.deinit();
    var fragments = try imprint.run(talloc.allocator(), &paves, .{}, &diag);
    defer fragments.deinit();
    return fragments.items.items.len;
}

test "classification's order: a pair's fragments shuffled are classified alike" {
    var slab = try helpers.box(.{ 0, 0, 0 }, .{ 2, 2, 1 });
    defer slab.deinit();
    var tip = try helpers.tetrahedron(.{ 1, 1, 1 }, .{ 0.5, 0.5, 2 }, .{ 1.6, 0.7, 2 }, .{ 0.9, 1.5, 2 });
    defer tip.deinit();
    const n = try fragmentCount(&slab, &tip);
    const stored = try talloc.allocator().alloc(classify.Class, n);
    defer talloc.allocator().free(stored);
    const shuffled = try talloc.allocator().alloc(classify.Class, n);
    defer talloc.allocator().free(shuffled);
    try testing.expect(try classifiedShuffled(&slab, &tip, null, 0, stored) == null);
    for (1..SHUFFLES + 1) |seed| {
        errdefer std.debug.print("shuffled by seed {d}\n", .{seed});
        try testing.expect(try classifiedShuffled(&slab, &tip, null, seed, shuffled) == null);
        try testing.expectEqualSlices(classify.Class, stored, shuffled);
    }
}

test "classification's order: a component read on both sides of the other is refused in every order" {
    // The slab's six fragments are one component (the tip touches its top at a point).
    // Classified against a box the paves never saw, holding the slab's bottom and the lower
    // part of its sides, they read inside and outside: a contradiction, refused whichever
    // two of them come first (the first two in an order could agree, and a reading of the
    // third or a later one disagree)
    var slab = try helpers.box(.{ 0, 0, 0 }, .{ 2, 2, 1 });
    defer slab.deinit();
    var tip = try helpers.tetrahedron(.{ 1, 1, 1 }, .{ 0.5, 0.5, 2 }, .{ 1.6, 0.7, 2 }, .{ 0.9, 1.5, 2 });
    defer tip.deinit();
    var under = try helpers.box(.{ -1, -1, -1 }, .{ 3, 3, 0.45 });
    defer under.deinit();
    const n = try fragmentCount(&slab, &tip);
    const classes = try talloc.allocator().alloc(classify.Class, n);
    defer talloc.allocator().free(classes);
    for (0..SHUFFLES + 1) |seed| {
        errdefer std.debug.print("shuffled by seed {d}\n", .{seed});
        const refused = (try classifiedShuffled(&slab, &tip, &under, seed, classes)) orelse {
            std.debug.print("shuffled by seed {d}: classified, not refused\n", .{seed});
            return error.TestUnexpectedResult;
        };
        try testing.expectEqual(diagnostics.Code.unclassified, refused.code);
        try testing.expect(std.mem.indexOf(u8, refused.label, "ray disagrees") != null);
    }
}
