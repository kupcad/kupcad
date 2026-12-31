//! `extract.zig` against the plain way: the body copied whole, the other shells' entities
//! taken away, compacted. The same entities in the same order, the same geometry behind
//! every reference, and no more geometry or tags than the part uses.

const std = @import("std");
const testing = std.testing;
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const geometry = @import("../geometry/types.zig");
const types = @import("types.zig");
const traverse = @import("traverse.zig");
const check = @import("check.zig");
const extract = @import("extract.zig");
const Body = @import("body.zig").Body;
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const transform = @import("../construct/transform.zig");
const pipeline = @import("../boolean/pipeline.zig");

const tol = Tolerance.fromZone(1e-5);

/// The shells `kept` of a copy of `body`, the others taken away one entity at a time.
fn plainly(body: *const Body, kept: []const types.ShellIndex) !Body {
    var out = try body.clone(testing.allocator);
    errdefer out.deinit();
    const used = try testing.allocator.alloc(bool, out.vertices.items.len);
    defer testing.allocator.free(used);
    @memset(used, false);
    for (0..out.shells.items.len) |i| {
        const s = types.ShellIndex.of(i);
        const keep = std.mem.indexOfScalar(types.ShellIndex, kept, s) != null;
        var faces = traverse.Faces.init(&out, s);
        while (try faces.next()) |f| {
            var loops = traverse.Loops.init(&out, f);
            while (try loops.next()) |l| {
                var it = traverse.Coedges.init(&out, l);
                while (try it.next()) |c| {
                    if (keep) used[@backingInt(out.coedgeStart(c))] = true;
                    out.coedge(c).tombstone = !keep;
                    out.edge(out.coedge(c).edge).flags.tombstone = !keep;
                }
                out.loop(l).tombstone = !keep;
            }
            out.face(f).flags.tombstone = !keep;
        }
        if (keep) continue;
        out.removeShell(s);
        out.shell(s).tombstone = true;
    }
    for (out.vertices.items, used) |*v, u| v.tombstone = !u;
    var remap = try out.compact();
    remap.deinit(testing.allocator);
    return out;
}

fn expectSame(want: *const Body, got: *const Body) !void {
    try testing.expectEqual(want.first_shell, got.first_shell);
    try testing.expectEqual(want.kind, got.kind);
    try testing.expectEqualSlices(types.Shell, want.shells.items, got.shells.items);
    try testing.expectEqualSlices(types.Loop, want.loops.items, got.loops.items);
    try testing.expectEqual(want.vertices.items.len, got.vertices.items.len);
    for (want.vertices.items, got.vertices.items) |x, y| {
        try testing.expectEqual(want.geometry.point(x.point), got.geometry.point(y.point));
        try testing.expectEqual(want.tags.nameOf(x.tag), got.tags.nameOf(y.tag));
        var z = y;
        z.point = x.point;
        z.tag = x.tag;
        // The plain way leaves a vertex whose coedge went without one
        if (x.coedge == .none) z.coedge = .none;
        try testing.expectEqual(x, z);
        try testing.expect(y.coedge != .none);
    }
    try testing.expectEqual(want.edges.items.len, got.edges.items.len);
    for (want.edges.items, got.edges.items) |x, y| {
        try testing.expectEqualDeep(want.geometry.curve(x.curve), got.geometry.curve(y.curve));
        var z = y;
        z.curve = x.curve;
        z.tag = x.tag;
        try testing.expectEqual(x, z);
    }
    try testing.expectEqual(want.coedges.items.len, got.coedges.items.len);
    for (want.coedges.items, got.coedges.items) |x, y| {
        try testing.expectEqual(x.pcurve.isNone(), y.pcurve.isNone());
        if (!x.pcurve.isNone()) try testing.expectEqualDeep(want.geometry.pcurve(x.pcurve), got.geometry.pcurve(y.pcurve));
        var z = y;
        z.pcurve = x.pcurve;
        try testing.expectEqual(x, z);
    }
    try testing.expectEqual(want.faces.items.len, got.faces.items.len);
    for (want.faces.items, got.faces.items) |x, y| {
        try testing.expectEqualDeep(want.geometry.surface(x.surface), got.geometry.surface(y.surface));
        try testing.expectEqual(want.tags.nameOf(x.tag), got.tags.nameOf(y.tag));
        var z = y;
        z.surface = x.surface;
        z.tag = x.tag;
        try testing.expectEqual(x, z);
    }
    for (got.tags.rows.items, 1..) |row, t| try testing.expect(row.parentsBefore(.of(t)));
}

/// A slanted quadrilateral with a square hole, a disc and a square, apart, right of the y axis.
fn outlines() !Body {
    const Edge = primitives.OutlineEdge;
    const disc: primitives.OutlineArc = .{ .c = .{ 9, 1 }, .r = 1, .ccw = true };
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    return primitives.outlines(testing.allocator, tol, &.{
        &.{ Edge{ .a = .{ 2, 0 }, .b = .{ 6, 0 } }, .{ .a = .{ 6, 0 }, .b = .{ 5, 4 } }, .{ .a = .{ 5, 4 }, .b = .{ 2, 4 } }, .{ .a = .{ 2, 4 }, .b = .{ 2, 0 } } },
        &.{ Edge{ .a = .{ 3, 1 }, .b = .{ 4, 1 } }, .{ .a = .{ 4, 1 }, .b = .{ 4, 2 } }, .{ .a = .{ 4, 2 }, .b = .{ 3, 2 } }, .{ .a = .{ 3, 2 }, .b = .{ 3, 1 } } },
        &.{ Edge{ .a = .{ 10, 1 }, .b = .{ 8, 1 }, .arc = disc }, .{ .a = .{ 8, 1 }, .b = .{ 10, 1 }, .arc = disc } },
        &.{ Edge{ .a = .{ 8, 5 }, .b = .{ 9, 5 } }, .{ .a = .{ 9, 5 }, .b = .{ 9, 6 } }, .{ .a = .{ 9, 6 }, .b = .{ 8, 6 } }, .{ .a = .{ 8, 6 }, .b = .{ 8, 5 } } },
    }, &diag);
}

/// Every one of the body's shells alone, every two and all: as the plain way leaves them, with
/// no geometry but what they use.
fn expectParts(body: *const Body, shells: usize) !void {
    const allocator = testing.allocator;
    var extractor = try extract.Extractor.init(allocator, body);
    defer extractor.deinit();
    var order: std.ArrayList(types.ShellIndex) = .empty;
    defer order.deinit(allocator);
    var it = traverse.Shells.init(body);
    while (try it.next()) |s| try order.append(allocator, s);
    try testing.expectEqual(shells, order.items.len);
    for (0..shells) |i| for (i..shells) |j| {
        const pair = [2]types.ShellIndex{ order.items[i], order.items[j] };
        const kept: []const types.ShellIndex = if (i == j) pair[0..1] else &pair;
        var want = try plainly(body, kept);
        defer want.deinit();
        var got = try extractor.of(kept);
        defer got.deinit();
        try expectSame(&want, &got);
        try testing.expectEqual(got.vertices.items.len, got.geometry.points.items.len);
        try testing.expect(got.tags.rows.items.len <= body.tags.rows.items.len);
        for (std.enums.values(geometry.SurfaceKind)) |kind| {
            const used = for (got.faces.items) |f| {
                if (f.surface.kind == kind) break true;
            } else false;
            try testing.expectEqual(used, got.geometry.count(kind) > 0);
        }
    };
    var whole = try extractor.of(order.items);
    defer whole.deinit();
    var want = try plainly(body, order.items);
    defer want.deinit();
    try expectSame(&want, &whole);
    var report = try check.run(allocator, &whole, .global);
    defer report.deinit(allocator);
    try testing.expect(report.ok());
}

test "extract: shells of a sweep straight, askew and turned about an axis, alone, two by two and all, are as taking the others away leaves them, with no geometry but their own" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sheet = try outlines();
    defer sheet.deinit();
    for ([_]vec.Vec3{ .{ 0, 0, 2 }, .{ 0.5, 0.25, 2 } }) |direction| {
        var body = try sweep.extrude(testing.allocator, &sheet, direction, .{}, &diag);
        defer body.deinit();
        try expectParts(&body, 3);
    }
    var turned = try sweep.revolve(testing.allocator, &sheet, vec.ZERO3, vec.Y3, 2 * std.math.pi, .{}, &diag);
    defer turned.deinit();
    // The hole a ring of its own inside the first
    try expectParts(&turned, 4);
}

test "extract: parts of a boolean's result, its faces' tags made from its operands', a void among them" {
    const allocator = testing.allocator;
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var outer = try primitives.box(allocator, tol, 4, 4, 4, true, &diag);
    defer outer.deinit();
    var inner = try primitives.box(allocator, tol, 2, 2, 2, true, &diag);
    defer inner.deinit();
    var hollow = try pipeline.boolean(allocator, &outer, &inner, .difference, .{}, &diag, null);
    defer hollow.deinit();
    var aside = try transform.transform(allocator, &inner, &mat.Affine.translate(.{ 9, 0, 0 }), .{}, &diag);
    defer aside.deinit();
    var both = try pipeline.boolean(allocator, &hollow, &aside, .@"union", .{}, &diag, null);
    defer both.deinit();
    try expectParts(&both, 3);
}
