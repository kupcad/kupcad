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

test "intern_set: three pieces on one line are one line in every order, the two on it exactly one line to rounding, the least's; a third lifted past the zone keeps its own" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    for ([_]Vec3{ vec.ZERO3, FAR }) |at| {
        errdefer std.debug.print("at {any}\n", .{at});
        for ([_]f64{ 0, 0.5 }) |zones| {
            const pieces = comb(zones * tol.zone, at);
            try testing.expectEqual(@as(?[3]usize, .{ 0, 0, 0 }), try sharingEveryOrder(&pieces));
            // The two on the line exactly tie and are one line: the first's, through (6, 1)
            // and (0, 1)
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
