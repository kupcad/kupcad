//! Straight pieces' lines and planar faces' planes decided as sets (`intern_set.lines`,
//! `intern_set.planes`): which items share a record, and which record, follow the items,
//! never the order they come in nor the way each runs; a link or a group's record at the
//! tolerance to rounding is refused.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const canonical = @import("../geometry/canonical.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const intern_set = @import("intern_set.zig");
const scan = @import("scan.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const Frame = @import("../geometry/types.zig").Frame;
const Vec3 = vec.Vec3;

const tol = Tolerance.fromZone(1e-5);
/// Far out, where D27's band is large but under the zone.
const FAR: Vec3 = .{ 3e5, -3e5, 0 };
/// The orders three pieces can be given in (two: those of the first two), each also with
/// every piece run the other way.
const ORDERS = [_][3]usize{ .{ 0, 1, 2 }, .{ 0, 2, 1 }, .{ 1, 0, 2 }, .{ 1, 2, 0 }, .{ 2, 0, 1 }, .{ 2, 1, 0 } };
/// The most pieces a tie family's case has (`tieFamily`): every order of them, each piece
/// run either way, is asked.
const FAMILY_PIECES_MOST = 4;
/// A tie family case's lift off its line: a fifth of the zone, so every piece's own line
/// holds every other's ends (the farthest 0.8 zones off).
const FAMILY_LIFT_ZONES: f64 = 0.2;
/// The pieces' own order, the first of `tieFamily`'s.
const GIVEN_ORDER = [FAMILY_PIECES_MOST]usize{ 0, 1, 2, 3 };

/// Three pieces on y = 1, x 6 to 5, 4 to 3 and 1 to 0, the last's first end lifted by
/// `lift`, moved by `at`.
fn comb(lift: f64, at: Vec3) [3]intern_set.Piece {
    const base = [3]intern_set.Piece{
        .{ .{ 6, 1, 0 }, .{ 5, 1, 0 } },
        .{ .{ 4, 1, 0 }, .{ 3, 1, 0 } },
        .{ .{ 1, 1 + lift, 0 }, .{ 0, 1, 0 } },
    };
    var out: [3]intern_set.Piece = undefined;
    for (&out, base) |*o, b| o.* = .{ vec.add(at, b[0]), vec.add(at, b[1]) };
    return out;
}

/// What deciding `pieces` (two or three) in `order`, each run backwards when `backwards`,
/// comes to: for each piece, the least piece sharing its line (0 past the pieces); null
/// where refused.
fn sharing(pieces: []const intern_set.Piece, order: []const usize, backwards: bool) !?[3]usize {
    const allocator = talloc.allocator();
    var given: [3]intern_set.Piece = undefined;
    for (order, 0..) |k, i| given[i] = if (backwards) .{ pieces[k][1], pieces[k][0] } else pieces[k];
    var lines: intern_set.Decided(curves.Line) = .{};
    defer lines.deinit(allocator);
    intern_set.lines(allocator, tol, given[0..order.len], &lines) catch |err| switch (err) {
        error.AtTolerance => return null,
        else => return err,
    };
    var of: [3]u32 = undefined;
    for (order, lines.of.items) |k, l| of[k] = l;
    var out: [3]usize = @splat(0);
    for (0..order.len) |k| {
        out[k] = for (0..order.len) |m| {
            if (of[m] == of[k]) break m;
        } else unreachable;
    }
    return out;
}

/// `sharing` over every order and direction, all alike: the one outcome.
fn sharingEveryOrder(pieces: []const intern_set.Piece) !?[3]usize {
    var first: ??[3]usize = null;
    for (ORDERS) |order| for ([_]bool{ false, true }) |backwards| {
        if (pieces.len == 2 and order[2] != 2) continue;
        const got = try sharing(pieces, order[0..pieces.len], backwards);
        if (first) |f| try testing.expectEqual(f, got) else first = got;
    };
    return first.?;
}

test "intern_set: two pieces on one line, one's end lifted, are one line within the zone in every order and either way round, two past it, refused at it" {
    talloc.begin();
    defer talloc.end();
    for ([_]Vec3{ vec.ZERO3, FAR }) |at| {
        errdefer std.debug.print("at {any}\n", .{at});
        for ([_]f64{ 0.3, 0.5, 0.9 }) |zones| {
            const pieces = comb(zones * tol.zone, at);
            try testing.expectEqual(@as(?[3]usize, .{ 0, 0, 0 }), try sharingEveryOrder(&.{ pieces[1], pieces[2] }));
        }
        const apart = comb(1.2 * tol.zone, at);
        try testing.expectEqual(@as(?[3]usize, .{ 0, 1, 0 }), try sharingEveryOrder(&.{ apart[1], apart[2] }));
        const at_zone = comb(tol.zone, at);
        try testing.expectEqual(@as(?[3]usize, null), try sharingEveryOrder(&.{ at_zone[1], at_zone[2] }));
    }
}

test "intern_set: three pieces on one line are one line in every order, the two on it as near exactly, the line through the farthest ends; a third lifted past the zone keeps its own" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    for ([_]Vec3{ vec.ZERO3, FAR }) |at| {
        errdefer std.debug.print("at {any}\n", .{at});
        for ([_]f64{ 0, 0.5 }) |zones| {
            const pieces = comb(zones * tol.zone, at);
            try testing.expectEqual(@as(?[3]usize, .{ 0, 0, 0 }), try sharingEveryOrder(&pieces));
            // The two on the line as near exactly, a tie: the line through (6, 1) and (0, 1)
            var lines: intern_set.Decided(curves.Line) = .{};
            defer lines.deinit(allocator);
            try intern_set.lines(allocator, tol, &pieces, &lines);
            try testing.expectEqual(@as(usize, 1), lines.records.items.len);
            const line = lines.records.items[0];
            for ([_]Vec3{ pieces[0][0], pieces[2][1] }) |end| try testing.expect(canonical.lineOffset(line, end) <= 1e-12 * @max(1, @abs(at[0])));
        }
        const apart = comb(1.2 * tol.zone, at);
        try testing.expectEqual(@as(?[3]usize, .{ 0, 0, 2 }), try sharingEveryOrder(&apart));
        const at_zone = comb(tol.zone, at);
        try testing.expectEqual(@as(?[3]usize, null), try sharingEveryOrder(&at_zone));
    }
}

test "intern_set: pieces no one line holds keep their own lines in every order" {
    talloc.begin();
    defer talloc.end();
    // Two pieces tilted half a zone over their length either side of one on y = 0, each
    // one's line holding it (their near ends 1 zone up, their far ends 1.5): joined
    // through it, and no line of the three holds the other two
    const z = tol.zone;
    const pieces = [3]intern_set.Piece{
        .{ .{ 0, 1.5 * z, 0 }, .{ 1, z, 0 } },
        .{ .{ 2, 0, 0 }, .{ 3, 0, 0 } },
        .{ .{ 4, z, 0 }, .{ 5, 1.5 * z, 0 } },
    };
    try testing.expectEqual(@as(?[3]usize, .{ 0, 1, 2 }), try sharingEveryOrder(&pieces));
}

test "intern_set: two pieces tilted either way, each line holding the other, tie and take the line through their farthest ends in every order" {
    // Mirror images about x = 2: (0, 0) to (1, h) and (3, h) to (4, 0), h a fifth of the
    // zone: each line holds the other piece 0.8 zones off at most, the two lines apart
    // by that at the far ends, a tie no measure breaks: the line through (0, 0) and
    // (4, 0)
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const h = 0.2 * tol.zone;
    for ([_]Vec3{ vec.ZERO3, FAR }) |at| {
        const pieces = [2]intern_set.Piece{
            .{ vec.add(at, .{ 0, 0, 0 }), vec.add(at, .{ 1, h, 0 }) },
            .{ vec.add(at, .{ 3, h, 0 }), vec.add(at, .{ 4, 0, 0 }) },
        };
        try testing.expectEqual(@as(?[3]usize, .{ 0, 0, 0 }), try sharingEveryOrder(&pieces));
        var lines: intern_set.Decided(curves.Line) = .{};
        defer lines.deinit(allocator);
        try intern_set.lines(allocator, tol, &pieces, &lines);
        const line = lines.records.items[0];
        for ([_]Vec3{ pieces[0][0], pieces[1][1] }) |end| try testing.expect(canonical.lineOffset(line, end) <= 1e-12 * @max(1, @abs(at[0])));
    }
}

/// Two triangles of `faces`: one on z = 0 and one beside it, its third corner lifted by
/// `lift`, moved by `at`; their corners in `corners`.
fn twoFaces(lift: f64, at: Vec3, corners: *[2][3]Vec3) [2]intern_set.Face {
    corners.* = .{
        .{ vec.add(at, .{ 0, 0, 0 }), vec.add(at, .{ 1, 0, 0 }), vec.add(at, .{ 0, 1, 0 }) },
        .{ vec.add(at, .{ 3, 0, 0 }), vec.add(at, .{ 4, 0, 0 }), vec.add(at, .{ 3, 1, lift }) },
    };
    var faces: [2]intern_set.Face = undefined;
    for (&faces, corners) |*face, *c| {
        const x = vec.normalized(vec.sub(c[1], c[0])).?;
        const n = vec.normalized(vec.cross(vec.sub(c[1], c[0]), vec.sub(c[2], c[0]))).?;
        face.* = .{ .frame = Frame.init(c[0], x, n), .holds = c };
    }
    return faces;
}

/// Whether the two faces share a plane, deciding them in either order; null where refused.
fn facesShare(faces: [2]intern_set.Face) !?bool {
    var first: ??bool = null;
    for ([_][2]usize{ .{ 0, 1 }, .{ 1, 0 } }) |order| {
        const given = [2]intern_set.Face{ faces[order[0]], faces[order[1]] };
        var planes: intern_set.Decided(surfaces.Plane) = .{};
        defer planes.deinit(talloc.allocator());
        const got: ?bool = if (intern_set.planes(talloc.allocator(), tol, &given, &planes)) planes.of.items[0] == planes.of.items[1] else |err| switch (err) {
            error.AtTolerance => null,
            else => return err,
        };
        if (first) |f| try testing.expectEqual(f, got) else first = got;
    }
    return first.?;
}

test "intern_set: two faces beside each other, a corner of one lifted, share a plane within the zone in either order, keep their own past it, and are refused at it" {
    talloc.begin();
    defer talloc.end();
    for ([_]Vec3{ vec.ZERO3, FAR }) |at| {
        errdefer std.debug.print("at {any}\n", .{at});
        var corners: [2][3]Vec3 = undefined;
        for ([_]f64{ 0, 0.3, 0.5, 0.9 }) |zones| try testing.expectEqual(@as(?bool, true), try facesShare(twoFaces(zones * tol.zone, at, &corners)));
        try testing.expectEqual(@as(?bool, false), try facesShare(twoFaces(1.2 * tol.zone, at, &corners)));
        try testing.expectEqual(@as(?bool, null), try facesShare(twoFaces(tol.zone, at, &corners)));
    }
}

/// The record piece 0 of `pieces` (two or three) takes, deciding them in every order and
/// each way round, all alike: the one record; null where refused.
fn recordEveryOrder(pieces: []const intern_set.Piece) !?curves.Line {
    const allocator = talloc.allocator();
    var first: ??curves.Line = null;
    for (ORDERS) |order| for ([_]bool{ false, true }) |backwards| {
        if (pieces.len == 2 and order[2] != 2) continue;
        var given: [3]intern_set.Piece = undefined;
        var at: usize = 0;
        for (order[0..pieces.len], 0..) |k, i| {
            given[i] = if (backwards) .{ pieces[k][1], pieces[k][0] } else pieces[k];
            if (k == 0) at = i;
        }
        var lines: intern_set.Decided(curves.Line) = .{};
        defer lines.deinit(allocator);
        const got: ?curves.Line = if (intern_set.lines(allocator, tol, given[0..pieces.len], &lines)) lines.records.items[lines.of.items[at]] else |err| switch (err) {
            error.AtTolerance => null,
            else => return err,
        };
        if (first) |f| {
            errdefer std.debug.print("order {any} backwards {}: {any} against {any}\n", .{ order[0..pieces.len], backwards, got, f });
            try testing.expect(std.meta.eql(f, got));
        } else first = got;
    };
    return first.?;
}

test "intern_set: pieces exactly on one line, their own lines as near exactly, take the line through the group's farthest ends in every order and either way round, never a member's by its order" {
    talloc.begin();
    defer talloc.end();
    for ([_]Vec3{ vec.ZERO3, FAR }) |at| {
        errdefer std.debug.print("at {any}\n", .{at});
        const pieces = comb(0, at);
        const line = (try recordEveryOrder(&pieces)).?;
        // Through the middle of (6, 1) and (0, 1), along x
        try testing.expectEqual(vec.add(at, .{ 3, 1, 0 }), line.o);
        try testing.expectEqual(@as(f64, 0), line.d[1]);
        try testing.expectEqual(@as(f64, 1), @abs(line.d[0]));
    }
}

/// An exact mirror or quarter turn about z (they round nothing), or none.
const Move = enum {
    none,
    mirror_x,
    mirror_y,
    mirror_z,
    quarter_z,

    fn apply(m: Move, p: Vec3) Vec3 {
        return switch (m) {
            .none => p,
            .mirror_x => .{ -p[0], p[1], p[2] },
            .mirror_y => .{ p[0], -p[1], p[2] },
            .mirror_z => .{ p[0], p[1], -p[2] },
            .quarter_z => .{ -p[1], p[0], p[2] },
        };
    }
};

/// Lines `a` and `b` one record but for the way (a record a member's own follows the way
/// its piece runs): the same origin and span, the direction exactly or exactly negated.
fn sameLineEitherWay(a: curves.Line, b: curves.Line) bool {
    return std.meta.eql(a.o, b.o) and std.meta.eql(a.known, b.known) and (std.meta.eql(a.d, b.d) or std.meta.eql(a.d, vec.neg(b.d)));
}

/// The record piece 0 of `pieces` takes, given in the order `order`, piece `k` run the other
/// way where bit `k` of `reversed` is set; null where refused.
fn recordOf(pieces: []const intern_set.Piece, order: []const usize, reversed: usize) !?curves.Line {
    const allocator = talloc.allocator();
    var given: [FAMILY_PIECES_MOST]intern_set.Piece = undefined;
    var at: usize = 0;
    for (order, 0..) |k, i| {
        given[i] = if (reversed & (@as(usize, 1) << @intCast(k)) != 0) .{ pieces[k][1], pieces[k][0] } else pieces[k];
        if (k == 0) at = i;
    }
    var lines: intern_set.Decided(curves.Line) = .{};
    defer lines.deinit(allocator);
    intern_set.lines(allocator, tol, given[0..pieces.len], &lines) catch |err| switch (err) {
        error.AtTolerance => return null,
        else => return err,
    };
    for (lines.of.items) |l| if (l != lines.of.items[at]) return error.TestUnexpectedResult; // one group
    return lines.records.items[lines.of.items[at]];
}

/// The next order after `order` lexicographically; false after the last.
fn nextOrder(order: []usize) bool {
    var i = order.len - 1;
    while (i > 0 and order[i - 1] >= order[i]) i -= 1;
    if (i == 0) return false;
    var j = order.len - 1;
    while (order[j] <= order[i - 1]) j -= 1;
    std.mem.swap(usize, &order[i - 1], &order[j]);
    std.mem.reverse(usize, order[i..]);
    return true;
}

/// `pieces` decided in every order, each piece run either way, all one record (bit for
/// bit where the record is one a tie names, which has no way of its own; else but for the
/// way, `sameLineEitherWay`); the record, or null where refused in every one.
fn tieFamily(pieces: []const intern_set.Piece, named: bool) !?curves.Line {
    const base = try recordOf(pieces, GIVEN_ORDER[0..pieces.len], 0);
    var order_buffer = GIVEN_ORDER;
    const order = order_buffer[0..pieces.len];
    while (true) {
        for (0..@as(usize, 1) << @intCast(pieces.len)) |reversed| {
            const got = try recordOf(pieces, order, reversed);
            errdefer std.debug.print("order {any} reversed {b}: {any} against {any}\n", .{ order, reversed, got, base });
            if (base == null or got == null) {
                try testing.expect(base == null and got == null);
            } else if (named) {
                try testing.expect(std.meta.eql(base.?, got.?));
            } else try testing.expect(sameLineEitherWay(base.?, got.?));
        }
        if (!nextOrder(order)) break;
    }
    return base;
}

/// A tie family's case: pieces, the two points the group's line must pass through, and
/// whether the record is one a tie names.
const TieCase = struct { name: []const u8, pieces: []const intern_set.Piece, through: [2]Vec3, named: bool };

test "intern_set: a family of groups whose members' lines are as near exactly (exactly on one line, mirror images, tied farthest ends) take one record in every order, each piece either way, mirrored, turned and moved far out" {
    talloc.begin();
    defer talloc.end();
    const h = FAMILY_LIFT_ZONES * tol.zone;
    const cases = [_]TieCase{
        // Exactly on y = 1, one way: the line through the farthest ends
        .{ .name = "three on a line", .pieces = &.{ .{ .{ 6, 1, 0 }, .{ 5, 1, 0 } }, .{ .{ 4, 1, 0 }, .{ 3, 1, 0 } }, .{ .{ 1, 1, 0 }, .{ 0, 1, 0 } } }, .through = .{ .{ 6, 1, 0 }, .{ 0, 1, 0 } }, .named = true },
        // Exactly on the x axis, the two running apart
        .{ .name = "two on a line facing apart", .pieces = &.{ .{ .{ -1, 0, 0 }, .{ -3, 0, 0 } }, .{ .{ 1, 0, 0 }, .{ 3, 0, 0 } } }, .through = .{ .{ -3, 0, 0 }, .{ 3, 0, 0 } }, .named = true },
        // Exactly on a slanted line in z = 2, its own lines as near by rounding or exactly
        .{ .name = "two on a slanted line", .pieces = &.{ .{ .{ 0, 0, 2 }, .{ 1, 3, 2 } }, .{ .{ 2, 6, 2 }, .{ 3, 9, 2 } } }, .through = .{ .{ 0, 0, 2 }, .{ 3, 9, 2 } }, .named = false },
        // Mirror images about x = 0, tilted: no measure breaks it
        .{ .name = "two tilted mirror images", .pieces = &.{ .{ .{ -2, 0, 0 }, .{ -1, h, 0 } }, .{ .{ 1, h, 0 }, .{ 2, 0, 0 } } }, .through = .{ .{ -2, 0, 0 }, .{ 2, 0, 0 } }, .named = true },
        // Four tilted, mirror images about x = 0 and y = 0: the farthest pairs the two
        // diagonals, exactly as long, each side's ends at their middle
        .{ .name = "four tilted, farthest ends tied", .pieces = &.{ .{ .{ -2, h, 0 }, .{ -1, 0, 0 } }, .{ .{ -2, -h, 0 }, .{ -1, 0, 0 } }, .{ .{ 1, 0, 0 }, .{ 2, h, 0 } }, .{ .{ 1, 0, 0 }, .{ 2, -h, 0 } } }, .through = .{ .{ -2, 0, 0 }, .{ 2, 0, 0 } }, .named = true },
    };
    for (cases) |c| for ([_]Vec3{ vec.ZERO3, FAR }) |at| for (std.enums.values(Move)) |m| {
        errdefer std.debug.print("{s} at {any} {t}\n", .{ c.name, at, m });
        var pieces: [FAMILY_PIECES_MOST]intern_set.Piece = undefined;
        for (pieces[0..c.pieces.len], c.pieces) |*q, p| q.* = .{ vec.add(at, m.apply(p[0])), vec.add(at, m.apply(p[1])) };
        const line = (try tieFamily(pieces[0..c.pieces.len], c.named)).?;
        // The points the line passes through: exactly in place, to rounding far out
        for (c.through) |p| try testing.expect(canonical.lineOffset(line, vec.add(at, m.apply(p))) <= 1e-12 * @max(1, @abs(at[0])));
        // Mirrored or turned, the record moved, exactly
        if (at[0] == 0 and m != .none) {
            var plain: [FAMILY_PIECES_MOST]intern_set.Piece = undefined;
            for (plain[0..c.pieces.len], c.pieces) |*q, p| q.* = p;
            const base = (try recordOf(plain[0..c.pieces.len], GIVEN_ORDER[0..c.pieces.len], 0)).?;
            const moved: curves.Line = .{ .o = m.apply(base.o), .d = m.apply(base.d), .known = base.known };
            errdefer std.debug.print("{any} against {any} moved\n", .{ line, moved });
            try testing.expect(sameLineEitherWay(line, moved));
        }
    };
}

/// The plane face 0 of `faces` takes, deciding them in the order `order`.
fn planeOf(faces: []const intern_set.Face, order: []const usize) !surfaces.Plane {
    var given: [2]intern_set.Face = undefined;
    var at: usize = 0;
    for (order, 0..) |k, i| {
        given[i] = faces[k];
        if (k == 0) at = i;
    }
    var planes: intern_set.Decided(surfaces.Plane) = .{};
    defer planes.deinit(talloc.allocator());
    try intern_set.planes(talloc.allocator(), tol, given[0..faces.len], &planes);
    try testing.expectEqual(planes.of.items[0], planes.of.items[1]);
    return planes.records.items[planes.of.items[at]];
}

test "intern_set: two faces exactly in one plane, their own planes as near exactly, take the middle plane in either order, mirrored and turned, never the first face's" {
    talloc.begin();
    defer talloc.end();
    for ([_]Vec3{ vec.ZERO3, FAR }) |at| for (std.enums.values(Move)) |m| {
        errdefer std.debug.print("at {any} {t}\n", .{ at, m });
        var corners: [2][3]Vec3 = undefined;
        var faces = twoFaces(0, vec.ZERO3, &corners);
        for (&corners) |*c| for (c) |*p| {
            p.* = vec.add(at, m.apply(p.*));
        };
        for (&faces, &corners) |*face, *c| {
            const x = vec.normalized(vec.sub(c[1], c[0])).?;
            const n = vec.normalized(vec.cross(vec.sub(c[1], c[0]), vec.sub(c[2], c[0]))).?;
            face.* = .{ .frame = Frame.init(c[0], x, n), .holds = c };
        }
        const plane = try planeOf(&faces, &.{ 0, 1 });
        const other = try planeOf(&faces, &.{ 1, 0 });
        errdefer std.debug.print("{any} against {any}\n", .{ plane, other });
        try testing.expect(std.meta.eql(plane, other));
        // Through the corners' centroid, (4/3, 1/3) moved, its normal the faces'
        var sum = vec.ZERO3;
        for (corners) |c| for (c) |p| {
            sum = vec.add(sum, p);
        };
        try testing.expect(vec.distance(plane.frame.origin, vec.scale(sum, 1.0 / 6.0)) <= 1e-12 * @max(1, @abs(at[0])));
        try testing.expect(std.meta.eql(plane.frame.z, faces[0].frame.z));
    };
}

test "intern_set: a flat side of many triangles takes the record measuring every one over all finds, each corner, or one alone, lifted by nothing up to the zone, level, turned and far out" {
    // `PlaneKind.flat` tells the group's tie from its box, and `Corners` how far each plane is
    // from the farthest corner; the reference scan measures every one
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const SIDE = 7;
    const CASES = 6;
    var prng = std.Random.DefaultPrng.init(0x5f);
    const random = prng.random();
    var alike: usize = 0;
    var apart: usize = 0;
    // Up to the lifts at which a tie ends (about 1e-7) and past them, to the zone
    for ([_]f64{ 0, 1e-15, 1e-12, 1e-9, 1e-8, 5e-8, 1e-7, 2e-7, 1e-6, 0.4 * tol.zone, 1.2 * tol.zone }) |lift| for ([_]bool{ false, true }) |one| for ([_]Vec3{ vec.ZERO3, FAR }) |at| for (0..CASES) |k| {
        errdefer std.debug.print("lift {e}, of one {}, at {any} case {d}\n", .{ lift, one, at, k });
        const a: f64 = if (k < 2) 0 else random.float(f64) * 6;
        const b: f64 = if (k < 2) 0 else random.float(f64) * 6;
        const frame = Frame.fromAxis(at, .{ @sin(a) * @cos(b), @sin(a) * @sin(b), @cos(a) });
        const y = vec.cross(frame.z, frame.x);
        var grid: [SIDE + 1][SIDE + 1]Vec3 = undefined;
        for (&grid, 0..) |*row, i| for (row, 0..) |*p, j| {
            p.* = vec.addScaled(vec.addScaled(vec.addScaled(at, frame.x, @floatFromInt(i)), y, @floatFromInt(j)), frame.z, if (!one) lift * (2 * random.float(f64) - 1) else if (i == 3 and j == 2) lift else 0);
        };
        var corners: [2 * SIDE * SIDE][3]Vec3 = undefined;
        for (0..SIDE) |i| for (0..SIDE) |j| {
            corners[2 * (i * SIDE + j)] = .{ grid[i][j], grid[i + 1][j], grid[i + 1][j + 1] };
            corners[2 * (i * SIDE + j) + 1] = .{ grid[i][j], grid[i + 1][j + 1], grid[i][j + 1] };
        };
        var faces: [corners.len]intern_set.Face = undefined;
        for (&faces, &corners) |*face, *c| {
            const x = vec.normalized(vec.sub(c[1], c[0])).?;
            const n = vec.normalized(vec.cross(vec.sub(c[1], c[0]), vec.sub(c[2], c[0]))).?;
            face.* = .{ .frame = Frame.init(c[0], x, n), .holds = c };
        }
        var got: [2]intern_set.Decided(surfaces.Plane) = .{ .{}, .{} };
        defer for (&got) |*g| g.deinit(allocator);
        var refused: [2]bool = .{ false, false };
        for (&got, &refused, [_]bool{ false, true }) |*g, *no, scanning| {
            scan.reference = scanning;
            defer scan.reference = false;
            intern_set.planes(allocator, tol, &faces, g) catch |err| switch (err) {
                error.AtTolerance => no.* = true,
                else => return err,
            };
        }
        try testing.expectEqual(refused[1], refused[0]);
        if (refused[0]) continue;
        try testing.expectEqualSlices(u32, got[1].of.items, got[0].of.items);
        for (got[1].records.items, got[0].records.items) |x, z| try testing.expect(std.meta.eql(x, z));
        if (got[0].records.items.len == 1) alike += 1 else apart += 1;
    };
    // The sides within the tolerance are one plane, those past it several
    try testing.expect(alike > 0 and apart > 0);
}

test "intern_set: a comb's tips and floors, in turn on two lines, take the records measuring every one over all finds, each end, or one alone, lifted by nothing up to the zone, along x, turned and far out" {
    // `LineKind.flat` tells the group's tie from its ends' distances to one line; the reference scan
    // measures every line over every piece
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const TEETH = 24;
    const CASES = 8;
    var prng = std.Random.DefaultPrng.init(0xc0);
    const random = prng.random();
    var shared: usize = 0;
    var apart: usize = 0;
    // Up to the lifts at which a tie ends (about 1e-7) and past them, to the zone
    for ([_]f64{ 0, 1e-15, 1e-12, 1e-9, 1e-8, 3e-8, 5e-8, 1e-7, 2e-7, 1e-6, 0.4 * tol.zone, 1.2 * tol.zone }) |lift| for ([_]bool{ false, true }) |one| for ([_]Vec3{ vec.ZERO3, FAR }) |at| for (0..CASES) |k| {
        errdefer std.debug.print("lift {e}, of one {}, at {any} case {d}\n", .{ lift, one, at, k });
        const turn: f64 = if (k < 2) 0 else random.float(f64) * 6;
        const frame = Frame.fromAxis(at, .{ @sin(turn) * 0.8, @sin(turn) * 0.6, @cos(turn) });
        const y = vec.cross(frame.z, frame.x);
        // Few of them too, where no other lies as near as the nearest and it is taken alone
        var drawn: [2 * TEETH]intern_set.Piece = undefined;
        const pieces = drawn[0..if (k % 2 == 0) 6 else drawn.len];
        for (pieces, 0..) |*piece, i| {
            const from: f64 = @floatFromInt(i);
            for (piece, [_]f64{ from, from + 0.1 + 0.9 * random.float(f64) }, 0..) |*p, x, end| {
                const off = if (!one) lift * (2 * random.float(f64) - 1) else if (i == 5 and end == 1) lift else 0;
                p.* = vec.addScaled(vec.addScaled(at, frame.x, x), y, off + @as(f64, @floatFromInt(i % 2)));
            }
            if (random.boolean()) std.mem.swap(Vec3, &piece[0], &piece[1]);
        }
        var got: [2]intern_set.Decided(curves.Line) = .{ .{}, .{} };
        defer for (&got) |*g| g.deinit(allocator);
        var refused: [2]bool = .{ false, false };
        for (&got, &refused, [_]bool{ false, true }) |*g, *no, scanning| {
            scan.reference = scanning;
            defer scan.reference = false;
            intern_set.lines(allocator, tol, pieces, g) catch |err| switch (err) {
                error.AtTolerance => no.* = true,
                else => return err,
            };
        }
        try testing.expectEqual(refused[1], refused[0]);
        if (refused[0]) continue;
        try testing.expectEqualSlices(u32, got[1].of.items, got[0].of.items);
        for (got[1].records.items, got[0].records.items) |x, z| try testing.expect(std.meta.eql(x, z));
        if (got[0].records.items.len == 2) shared += 1 else apart += 1;
    };
    // The lines within the tolerance are two, those past it several
    try testing.expect(shared > 0 and apart > 0);
}

test "intern_set: a star's sides, doubled on the far side of it, take the records the reference scan finds, in place, turned and far out" {
    // Its sides on both sides of the middle point one way, so the tree parts them by where they lie
    // (`bvh.Split`), and the scan asks each line of every side
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const TIPS = 900;
    var pieces: [2 * TIPS + 1]intern_set.Piece = undefined;
    for ([_]Vec3{ vec.ZERO3, FAR }) |at| for ([_]f64{ 0, 0.7 }) |turn| {
        const frame = Frame.fromAxis(at, .{ @sin(turn) * 0.8, @sin(turn) * 0.6, @cos(turn) });
        const y = vec.cross(frame.z, frame.x);
        for (pieces[0 .. 2 * TIPS], 0..) |*piece, i| for (piece, 0..) |*p, end| {
            const a = std.math.pi * @as(f64, @floatFromInt(i + end)) / TIPS;
            const radius: f64 = if ((i + end) % 2 == 0) 10 else 6;
            p.* = vec.addScaled(vec.addScaled(at, frame.x, radius * @cos(a)), y, radius * @sin(a));
        };
        // One more on the first side's line, past the star's far side: the two are one record
        const d = vec.sub(pieces[0][1], pieces[0][0]);
        pieces[2 * TIPS] = .{ vec.addScaled(pieces[0][0], d, 5), vec.addScaled(pieces[0][0], d, 6) };
        var got: [2]intern_set.Decided(curves.Line) = .{ .{}, .{} };
        defer for (&got) |*g| g.deinit(allocator);
        for (&got, [_]bool{ false, true }) |*g, scanning| {
            scan.reference = scanning;
            defer scan.reference = false;
            try intern_set.lines(allocator, tol, &pieces, g);
        }
        try testing.expectEqualSlices(u32, got[1].of.items, got[0].of.items);
        for (got[1].records.items, got[0].records.items) |x, z| try testing.expect(std.meta.eql(x, z));
        try testing.expectEqual(got[0].of.items[0], got[0].of.items[2 * TIPS]);
    };
}

test "intern_set: a piece or a corner the zone and half a band off is found by the search, and refused, in place and far out" {
    // The search reaches past the zone by the bands (`SEARCH_BANDS`): by the zone alone, the two
    // never met, and each kept its own record
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    for ([_]Vec3{ vec.ZERO3, .{ 0, 0, 3e5 } }) |at| {
        const off = tol.zone + 0.5 * canonical.roundingAt(vec.length(at) + 10);
        const pieces = [_]intern_set.Piece{
            .{ at, vec.add(at, .{ 10, 0, 0 }) },
            .{ vec.add(at, .{ 3, off, 0 }), vec.add(at, .{ 7, off, 0 }) },
        };
        var lines: intern_set.Decided(curves.Line) = .{};
        defer lines.deinit(allocator);
        try testing.expectError(error.AtTolerance, intern_set.lines(allocator, tol, &pieces, &lines));
        const low = [_]Vec3{ vec.add(at, .{ 10, 0, 0 }), vec.add(at, .{ 14, 0, 0 }), vec.add(at, .{ 10, 0, 4 }) };
        const high = [_]Vec3{ vec.add(low[0], .{ 0, off, 0 }), vec.add(low[1], .{ 0, off, 0 }), vec.add(low[2], .{ 0, off, 0 }) };
        const faces = [_]intern_set.Face{
            .{ .frame = Frame.fromAxis(low[0], vec.Y3), .holds = &low },
            .{ .frame = Frame.fromAxis(high[0], vec.Y3), .holds = &high },
        };
        var planes: intern_set.Decided(surfaces.Plane) = .{};
        defer planes.deinit(allocator);
        try testing.expectError(error.AtTolerance, intern_set.planes(allocator, tol, &faces, &planes));
    }
}

test "intern_set: a flat side with corners lifted within the zone to both sides keeps the plane its flat faces share, in any order, mirrored, turned and far out" {
    // Through its corners' centroid the plane lay 0.4 zones off that of the flat faces, and past
    // the zone from the corner on the other side: a solid was refused for it
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const SIDE = 4;
    const LIFT = 0.9 * tol.zone;
    var prng = std.Random.DefaultPrng.init(0x5f2);
    const random = prng.random();
    for ([_]Vec3{ vec.ZERO3, FAR }) |at| for (std.enums.values(Move)) |m| for (0..4) |order| {
        errdefer std.debug.print("at {any} {t} order {d}\n", .{ at, m, order });
        var grid: [SIDE + 1][SIDE + 1]Vec3 = undefined;
        for (&grid, 0..) |*row, i| for (row, 0..) |*p, j| {
            // Two rows up, the corner across from them down, the rest in the plane
            const lift: f64 = if (i < 2) LIFT else if (i == SIDE and j == SIDE) -LIFT else 0;
            p.* = vec.add(at, m.apply(.{ @floatFromInt(i), @floatFromInt(j), lift }));
        };
        var corners: [2 * SIDE * SIDE][3]Vec3 = undefined;
        for (0..SIDE) |i| for (0..SIDE) |j| {
            corners[2 * (i * SIDE + j)] = .{ grid[i][j], grid[i + 1][j], grid[i + 1][j + 1] };
            corners[2 * (i * SIDE + j) + 1] = .{ grid[i][j], grid[i + 1][j + 1], grid[i][j + 1] };
        };
        if (order > 0) random.shuffle([3]Vec3, &corners);
        var faces: [corners.len]intern_set.Face = undefined;
        for (&faces, &corners) |*face, *c| {
            const x = vec.normalized(vec.sub(c[1], c[0])).?;
            const n = vec.normalized(vec.cross(vec.sub(c[1], c[0]), vec.sub(c[2], c[0]))).?;
            face.* = .{ .frame = Frame.init(c[0], x, n), .holds = c };
        }
        var got: intern_set.Decided(surfaces.Plane) = .{};
        defer got.deinit(allocator);
        try intern_set.planes(allocator, tol, &faces, &got);
        try testing.expectEqual(1, got.records.items.len);
        const plane = got.records.items[0];
        for ([_]Vec3{ grid[2][0], grid[2][SIDE], grid[SIDE][0] }) |p| {
            try testing.expect(@abs(plane.height(p)) <= canonical.largestBand(tol));
        }
    };
}
