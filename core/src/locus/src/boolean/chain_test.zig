//! A chain of many operands (`pipeline.chain`) against its definition, one boolean an operand
//! from the left: the operands lying apart taken together make the same solid.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const check = @import("../topology/check.zig");
const mass = @import("../measure/mass.zig");
const overlap = @import("../query/overlap.zig");
const primitives = @import("../construct/primitives.zig");
const pipeline = @import("pipeline.zig");
const pipeline_test = @import("pipeline_test.zig");
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Op = pipeline.Op;

const tol = Tolerance.fromZone(1e-5);
const CLOSE = 1e-7;
/// The random lists: how many, the operands in each, the places their corners take along an
/// axis (a quarter apart: many share a face's plane, touch or cross) and their sides.
const LISTS = 60;
const MOST = 12;
const PLACES = 24;
const STEP: f64 = 0.25;
/// Gaps between two boxes in zones: within the reach of a boolean, about the minimum feature
/// size, and past what groups are kept clear by.
const GAPS = [_]f64{ 0, 0.5, 1.5, 2.5, 3.5, 4.5, 8, 13, 20 };

/// `operands[0] op operands[1] op …`, one boolean at a time.
fn folded(operands: []const *const Body, op: Op, t: Tolerance, diag: *Diagnostics) !Body {
    const allocator = talloc.allocator();
    var held = try operands[0].clone(allocator);
    errdefer held.deinit();
    for (operands[1..]) |next| {
        const made = try pipeline.boolean(allocator, &held, next, op, .{ .common = .{ .tolerance = t } }, diag, null);
        held.deinit();
        held = made;
    }
    return held;
}

/// The chain and the fold of `operands`, both made with one shape or both refused; whether made.
fn expectAsFolded(operands: []const *const Body, op: Op, t: Tolerance) !bool {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var report = pipeline.Report.init(allocator);
    defer report.deinit();
    var want: ?Body = folded(operands, op, t, &diag) catch |e| switch (e) {
        error.OutOfMemory => return e,
        else => null,
    };
    defer if (want) |*b| b.deinit();
    var got: ?Body = pipeline.chain(allocator, operands, op, .{}, &diag, &report) catch |e| switch (e) {
        error.OutOfMemory => return e,
        else => null,
    };
    defer if (got) |*b| b.deinit();
    try testing.expectEqual(want != null, got != null);
    if (got == null) {
        try testing.expect(report.failed_in != null and report.failed_step != null);
        return false;
    }
    try testing.expectEqual(t.zone, got.?.tol.zone);
    const x = try mass.mass(&want.?, .{}, &diag);
    const y = try mass.mass(&got.?, .{}, &diag);
    try testing.expectApproxEqAbs(x.volume, y.volume, CLOSE);
    try testing.expectApproxEqAbs(x.area, y.area, CLOSE);
    try testing.expectEqual(want.?.counts(), got.?.counts());
    var checked = try check.run(allocator, &got.?, .global);
    defer checked.deinit(allocator);
    try testing.expect(checked.first() == null);
    try overlap.check(allocator, &got.?, .{}, &diag);
    // Every face of the result is some operand's, which lies in its plane, facing its way or,
    // from what a difference takes, the other
    const seen = try allocator.alloc(bool, got.?.faces.items.len);
    defer allocator.free(seen);
    @memset(seen, false);
    for (report.faces.items) |m| {
        seen[m.result] = true;
        const from = operands[m.operand].faces.items[m.input];
        const to = got.?.faces.items[m.result];
        const a = operands[m.operand].geometry.surface(from.surface).plane.frame;
        const b = got.?.geometry.surface(to.surface).plane.frame;
        const facing = vec.dot(a.z, b.z) * @as(f64, if (from.same_sense == to.same_sense) 1 else -1);
        try testing.expectApproxEqAbs(@as(f64, if (m.reversed) -1 else 1), facing, CLOSE);
        try testing.expectEqual(op == .difference and m.operand > 0, m.reversed);
        try testing.expect(@abs(vec.dot(vec.sub(a.origin, b.origin), b.z)) <= 2 * t.zone);
    }
    for (seen, got.?.faces.items) |s, f| try testing.expect(s or f.flags.tombstone);
    return true;
}

test "chain: random lists of boxes, apart, touching and crossing, make what one boolean at a time makes" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(0x5eed);
    const random = prng.random();
    var made: usize = 0;
    for (0..LISTS) |_| {
        const n = random.intRangeAtMost(usize, 3, MOST);
        var bodies: [MOST]Body = undefined;
        var list: [MOST]*const Body = undefined;
        var count: usize = 0;
        defer for (bodies[0..count]) |*b| b.deinit();
        for (bodies[0..n], list[0..n]) |*b, *at| {
            var lo: Vec3 = undefined;
            var hi: Vec3 = undefined;
            for (0..3) |k| {
                lo[k] = STEP * @as(f64, @floatFromInt(random.uintLessThan(u32, if (k == 2) 4 else PLACES)));
                hi[k] = lo[k] + STEP * @as(f64, @floatFromInt(random.intRangeAtMost(u32, 2, 8)));
            }
            b.* = try pipeline_test.box(lo, hi);
            count += 1;
            at.* = b;
        }
        for ([_]Op{ .@"union", .difference, .intersection }) |op| made += @intFromBool(try expectAsFolded(list[0..n], op, tol));
    }
    // Two solids meeting along an edge or at a corner alone are refused; most lists hold none
    try testing.expect(made > 2 * LISTS);
}

test "chain: boxes a hair apart in one list are joined, kept apart or refused as one at a time" {
    talloc.begin();
    defer talloc.end();
    for (GAPS) |gap| for ([_]f64{ 0, 0.5 }) |across| {
        const g = gap * tol.zone;
        var a = try pipeline_test.box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
        defer a.deinit();
        var b = try pipeline_test.box(.{ 1 + g, across, 0 }, .{ 2, 1 + across, 1 });
        defer b.deinit();
        var far = try pipeline_test.box(.{ 5, 0, 0 }, .{ 6, 1, 1 });
        defer far.deinit();
        var plate = try pipeline_test.box(.{ -1, -1, -1 }, .{ 7, 3, 0.5 });
        defer plate.deinit();
        _ = try expectAsFolded(&.{ &far, &a, &b }, .@"union", tol);
        _ = try expectAsFolded(&.{ &plate, &a, &far, &b }, .@"union", tol);
        // The wall between two pockets
        _ = try expectAsFolded(&.{ &plate, &a, &far, &b }, .difference, tol);
    };
}

test "chain: a list works at its largest tolerance, an operand not valid there refused by its place" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const coarse = Tolerance.fromZone(1e-4);
    var a = try pipeline_test.box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer a.deinit();
    var b = try pipeline_test.boxAt(coarse, .{ 5, 0, 0 }, .{ 6, 1, 1 });
    defer b.deinit();
    var c = try pipeline_test.box(.{ 10, 0, 0 }, .{ 11, 1, 1 });
    defer c.deinit();
    // Valid at its own zone, too thin at the list's
    var thin = try pipeline_test.box(.{ 15, 0, 0 }, .{ 16, 1, 1.5e-4 });
    defer thin.deinit();
    try testing.expect(try expectAsFolded(&.{ &a, &b, &c }, .@"union", coarse));
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var report = pipeline.Report.init(allocator);
    defer report.deinit();
    try testing.expectError(error.InvalidInput, pipeline.chain(allocator, &.{ &a, &b, &c, &thin }, .@"union", .{}, &diag, &report));
    try testing.expectEqual(diagnostics.Code.mixed_tolerance, diag.first().?.code);
    try testing.expectEqual(@as(?u32, 3), report.failed_step);
}

test "chain: empty operands in a list change nothing, a list of them is empty" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var a = try pipeline_test.box(.{ 0, 0, 0 }, .{ 4, 1, 1 });
    defer a.deinit();
    var b = try pipeline_test.box(.{ 1, 0.25, -1 }, .{ 2, 0.75, 2 });
    defer b.deinit();
    var none = Body.empty(allocator, tol);
    defer none.deinit();
    for ([_]Op{ .@"union", .difference, .intersection }) |op| {
        try testing.expect(try expectAsFolded(&.{ &a, &none, &b, &none }, op, tol));
        try testing.expect(try expectAsFolded(&.{ &none, &a, &b }, op, tol));
        try testing.expect(try expectAsFolded(&.{ &none, &none, &none }, op, tol));
    }
}

/// Lists where two operands meet only along an edge or at a corner until one between them in the
/// list takes that place away, and a farther one that sends them into groups the other way round.
/// Each box its corner and its sides; a difference's first is the plate.
const BETWEEN = [_]struct { op: Op, boxes: []const [2]Vec3 }{
    .{ .op = .difference, .boxes = &.{ .{ .{ 0, 0, 0 }, .{ 5, 5, 1 } }, .{ .{ 1, 1, 0 }, .{ 1, 2, 2 } }, .{ .{ 2, 1, 0 }, .{ 1, 2, 2 } }, .{ .{ 2, 0, 0 }, .{ 1, 1, 2 } }, .{ .{ 3, 0, 0 }, .{ 1, 1, 2 } } } },
    .{ .op = .difference, .boxes = &.{ .{ .{ 0, 0, 0 }, .{ 5, 5, 1 } }, .{ .{ 0, 2, 0 }, .{ 2, 1, 2 } }, .{ .{ 0, 3, 1 }, .{ 2, 1, 1 } }, .{ .{ 2, 2, 0 }, .{ 1, 2, 2 } }, .{ .{ 2, 1, 0 }, .{ 2, 1, 1 } } } },
    .{ .op = .@"union", .boxes = &.{ .{ .{ 1, 2, 1 }, .{ 1, 2, 2 } }, .{ .{ 2, 2, 0 }, .{ 2, 1, 1 } }, .{ .{ 2, 2, 0 }, .{ 1, 1, 2 } }, .{ .{ 3, 1, 1 }, .{ 1, 2, 2 } } } },
    // The last but one near two of the boxes before it, the one in the later group not the last the tree finds
    .{ .op = .@"union", .boxes = &.{ .{ .{ 2, 0, 1 }, .{ 1, 2, 1 } }, .{ .{ 1, 1, 2 }, .{ 1, 1, 1 } }, .{ .{ 2, 0, 1 }, .{ 2, 1, 1 } }, .{ .{ 2, 1, 1 }, .{ 2, 2, 2 } }, .{ .{ 2, 1, 0 }, .{ 2, 2, 1 } } } },
};

test "chain: what one boolean at a time makes is made, whichever way round the groups take two near operands" {
    talloc.begin();
    defer talloc.end();
    for (BETWEEN) |case| {
        var bodies: [MOST]Body = undefined;
        var list: [MOST]*const Body = undefined;
        var count: usize = 0;
        defer for (bodies[0..count]) |*b| b.deinit();
        for (case.boxes, bodies[0..case.boxes.len], list[0..case.boxes.len]) |b, *body, *at| {
            body.* = try pipeline_test.box(b[0], vec.add(b[0], b[1]));
            count += 1;
            at.* = body;
        }
        try testing.expect(try expectAsFolded(list[0..count], case.op, tol));
    }
}

test "chain: a list taken out of its order keeps its warnings and its report, a curved operand its place" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    // The first three in a row, each across the next; the last touches the third along an edge
    var a = try pipeline_test.box(.{ 0, 0, 0 }, .{ 2, 1, 1 });
    defer a.deinit();
    var b = try pipeline_test.box(.{ 1.5, 0.25, 0.25 }, .{ 4, 2, 2 });
    defer b.deinit();
    var c = try pipeline_test.box(.{ 3.5, 0.5, 0.5 }, .{ 6, 1.5, 1.5 });
    defer c.deinit();
    var d = try pipeline_test.box(.{ 6, 1.5, 0.5 }, .{ 7, 2.5, 1.5 });
    defer d.deinit();
    var report = pipeline.Report.init(allocator);
    defer report.deinit();
    var made = try pipeline.chain(allocator, &.{ &a, &b, &c, &d }, .@"union", .{}, &diag, &report);
    defer made.deinit();
    try testing.expectEqual(@as(usize, 0), diag.failures());
    try testing.expectEqual(diagnostics.Code.solids_touch, for (diag.findings.items) |f| {
        if (f.severity == .warning) break f.code;
    } else return error.TestUnexpectedResult);
    var from: [4]bool = @splat(false);
    for (report.faces.items) |m| from[m.operand] = true;
    try testing.expectEqual([4]bool{ true, true, true, true }, from);
    var round = try primitives.cylinder(allocator, tol, 1, 2, false, &diag);
    defer round.deinit();
    try testing.expectError(error.NotImplemented, pipeline.chain(allocator, &.{ &a, &b, &round, &c }, .@"union", .{}, &diag, &report));
    try testing.expectEqual(@as(?u32, 2), report.failed_step);
}

test "chain: operands of several shells keep them all, side by side with others" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var outside = try pipeline_test.box(.{ 0, 0, 0 }, .{ 3, 3, 3 });
    defer outside.deinit();
    var inside = try pipeline_test.box(.{ 1, 1, 1 }, .{ 2, 2, 2 });
    defer inside.deinit();
    var hollow = try pipeline.boolean(allocator, &outside, &inside, .difference, .{}, &diag, null);
    defer hollow.deinit();
    var left = try pipeline_test.box(.{ 5, 0, 0 }, .{ 6, 1, 3 });
    defer left.deinit();
    var right = try pipeline_test.box(.{ 5, 2, 0 }, .{ 6, 3, 3 });
    defer right.deinit();
    var two = try pipeline.boolean(allocator, &left, &right, .@"union", .{}, &diag, null);
    defer two.deinit();
    var last = try pipeline_test.box(.{ 8, 0, 0 }, .{ 9, 1, 3 });
    defer last.deinit();
    var plate = try pipeline_test.box(.{ -1, -1, 0.5 }, .{ 10, 4, 1.5 });
    defer plate.deinit();
    for ([_]Op{ .@"union", .difference }) |op| {
        try testing.expect(try expectAsFolded(&.{ &plate, &hollow, &two, &last }, op, tol));
        try testing.expect(try expectAsFolded(&.{ &last, &two, &hollow }, op, tol));
    }
}

test "chain: a tolerance the options give is the result's, whatever the operands'" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const given = Tolerance.fromZone(4e-5);
    var a = try pipeline_test.box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer a.deinit();
    var b = try pipeline_test.box(.{ 3, 0, 0 }, .{ 4, 1, 1 });
    defer b.deinit();
    var c = try pipeline_test.box(.{ 6, 0, 0 }, .{ 7, 1, 1 });
    defer c.deinit();
    var made = try pipeline.chain(allocator, &.{ &a, &b, &c }, .@"union", .{ .common = .{ .tolerance = given } }, &diag, null);
    defer made.deinit();
    try testing.expectEqual(given, made.tol);
}
