//! The tests of classification's order (the structural audit's S11 and S12, 2026-12-14): a
//! component of fragments no seam decides is read by every fragment of it, and a seam by
//! every piece and every edge of a piece, so neither its class nor its refusal rests on
//! which fragment, piece or edge comes first. Each probe is a pair whose components are
//! read by rays (a peg standing on a plate, its foot in one plane with the plate's top; a
//! tetrahedron's apex or edge on a box's top; a peg's side flush with the plate's within
//! the zone), made again with its operands renumbered (`test_renumber`, the order every
//! table and list stores), swapped, mirrored and moved far out and turned: made or refused
//! alike, with the same counts and volume, and the renumbered runs reading as many
//! fragments as the stored one (the set read is the component's, not its first two).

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

/// A boolean's outcome: made with its counts, volume and readings, or refused with a code.
const Outcome = union(enum) {
    made: struct { counts: Body.Counts, volume: f64, rays: u32 },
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
        return .{ .made = .{ .counts = result.counts(), .volume = try helpers.volume(&result), .rays = r.rays } };
    }

    /// Alike: made in both with the same counts and volume (and, when `rays`, as many
    /// readings), or refused in both with the same code.
    fn expectAlike(self: Outcome, other: Outcome, rays: bool) !void {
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
                if (rays) try testing.expectEqual(m.rays, o.rays);
            },
        }
    }
};

fn affineMoved(body: *const Body, move: *const mat.Affine) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return transform.transform(talloc.allocator(), body, move, .{}, &diag);
}

/// Probe `a`, `b` through every operation: renumbered by each seed, swapped (union and
/// intersection), mirrored in x, and moved far out turned, alike.
fn expectOrderFree(name: []const u8, a: *const Body, b: *const Body) !void {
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
    try expectOrderFree("peg on a plate", &plate, &peg);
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
    try expectOrderFree("second peg", &studded, &second);
}

test "classification's order: a peg on a plate, its side flush with the plate's within the zone" {
    var plate = try helpers.box(.{ 0, 0, 0 }, .{ 4, 4, 1 });
    defer plate.deinit();
    var peg = try helpers.box(.{ 3, 1, 1 }, .{ 4 + 0.4 * ZONE, 2, 3 });
    defer peg.deinit();
    try expectOrderFree("flush peg", &plate, &peg);
}

test "classification's order: a tetrahedron's apex on a box's top" {
    var slab = try helpers.box(.{ 0, 0, 0 }, .{ 2, 2, 1 });
    defer slab.deinit();
    var tip = try helpers.tetrahedron(.{ 1, 1, 1 }, .{ 0.5, 0.5, 2 }, .{ 1.6, 0.7, 2 }, .{ 0.9, 1.5, 2 });
    defer tip.deinit();
    try expectOrderFree("apex on a top", &slab, &tip);
}

test "classification's order: a tetrahedron's apex within the zone over a box's top" {
    var slab = try helpers.box(.{ 0, 0, 0 }, .{ 2, 2, 1 });
    defer slab.deinit();
    var tip = try helpers.tetrahedron(.{ 1, 1, 1 + 0.5 * ZONE }, .{ 0.5, 0.5, 2 }, .{ 1.6, 0.7, 2 }, .{ 0.9, 1.5, 2 });
    defer tip.deinit();
    try expectOrderFree("apex over a top", &slab, &tip);
}

test "classification's order: a tetrahedron's edge lying on a box's top" {
    var slab = try helpers.box(.{ 0, 0, 0 }, .{ 2, 2, 1 });
    defer slab.deinit();
    var wedge = try helpers.tetrahedron(.{ 1, 1.4, 2 }, .{ 0.5, 1, 1 }, .{ 1.5, 1, 1 }, .{ 1, 0.4, 1.8 });
    defer wedge.deinit();
    try expectOrderFree("edge on a top", &slab, &wedge);
}

test "classification's order: a tetrahedron's apex on a box's top edge" {
    var slab = try helpers.box(.{ 0, 0, 0 }, .{ 2, 2, 1 });
    defer slab.deinit();
    var tip = try helpers.tetrahedron(.{ 1, 2, 1 }, .{ 0.5, 2.5, 2 }, .{ 1.6, 2.7, 2 }, .{ 0.9, 1.5, 2 });
    defer tip.deinit();
    try expectOrderFree("apex on an edge", &slab, &tip);
}
