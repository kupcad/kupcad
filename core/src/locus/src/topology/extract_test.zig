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
                if (keep and out.loop(l).vertex != .none) used[@backingInt(out.loop(l).vertex)] = true;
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

/// The rows of the two tags alike, and those they come from.
fn expectTag(want: *const Body, x: types.Tag, got: *const Body, y: types.Tag) !void {
    const a = want.tags.row(x) orelse return testing.expectEqual(types.Tag.untagged, y);
    const b = got.tags.row(y).?;
    try testing.expectEqual(a.op, b.op);
    try testing.expectEqual(std.meta.activeTag(a.source), std.meta.activeTag(b.source));
    switch (a.source) {
        .named => |name| try testing.expectEqual(name, b.source.named),
        .split => |parent| try expectTag(want, parent, got, b.source.split),
        .merged => |parents| for (parents, b.source.merged) |p, q| try expectTag(want, p, got, q),
        .pair => |parents| for (parents, b.source.pair) |p, q| try expectTag(want, p, got, q),
    }
}

fn expectSame(want: *const Body, got: *const Body) !void {
    try testing.expectEqual(want.first_shell, got.first_shell);
    try testing.expectEqual(want.kind, got.kind);
    try testing.expectEqualSlices(types.Shell, want.shells.items, got.shells.items);
    try testing.expectEqualSlices(types.Loop, want.loops.items, got.loops.items);
    try testing.expectEqual(want.vertices.items.len, got.vertices.items.len);
    for (want.vertices.items, got.vertices.items) |x, y| {
        try testing.expectEqual(want.geometry.point(x.point), got.geometry.point(y.point));
        try expectTag(want, x.tag, got, y.tag);
        var z = y;
        z.point = x.point;
        z.tag = x.tag;
        // The plain way leaves a vertex whose coedge went without one
        if (x.coedge == .none) z.coedge = .none;
        try testing.expectEqual(x, z);
        const lone = for (got.loops.items) |l| {
            if (l.vertex != .none and got.vertex(l.vertex).point == y.point) break true;
        } else false;
        try testing.expectEqual(lone, y.coedge == .none);
    }
    try testing.expectEqual(want.edges.items.len, got.edges.items.len);
    for (want.edges.items, got.edges.items) |x, y| {
        try testing.expectEqualDeep(want.geometry.curve(x.curve), got.geometry.curve(y.curve));
        var z = y;
        try expectTag(want, x.tag, got, y.tag);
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
        try expectTag(want, x.tag, got, y.tag);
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

test "extract: tags made from others, a generator no edge lies on, a vertex two shells share and one alone in its loop go with the shell that uses them, and with no other" {
    const allocator = testing.allocator;
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var sheet = try outlines();
    defer sheet.deinit();
    var body = try sweep.extrude(allocator, &sheet, .{ 0, 0, 2 }, .{}, &diag);
    defer body.deinit();
    // Every face named, some split or merged since, and a row nothing uses between them
    for (body.faces.items, 0..) |*f, i| {
        const own = try body.tags.named(allocator, 1, @intCast(i));
        const other = try body.tags.named(allocator, 2, @intCast(i));
        f.tag = switch (i % 4) {
            0 => own,
            1 => try body.tags.split(allocator, 3, own),
            2 => try body.tags.merged(allocator, 4, own, other),
            else => try body.tags.pair(allocator, 5, own, .untagged),
        };
    }
    for (body.edges.items, 0..) |*e, i| e.tag = body.faces.items[i % body.faces.items.len].tag;
    // Nothing here reads the geometry: a swept surface in each shell, its generator its own
    const g = &body.geometry;
    var first: [3]types.VertexIndex = undefined;
    for (0..body.shells.items.len) |s| {
        const f = body.shell(.of(s)).first_face;
        const line = try g.addLine(allocator, .{ .o = .{ @floatFromInt(s), 0, 0 }, .d = vec.Z3 });
        const circle = try g.addLine(allocator, .{ .o = .{ 0, @floatFromInt(s), 0 }, .d = vec.X3 });
        body.face(f).surface = try g.addExtrusion(allocator, line, vec.X3);
        body.face(body.face(f).next_in_shell).surface = try g.addRevolution(allocator, circle, geometry.Frame.world);
        const lone = try body.addVertex(.{ .point = try g.addPoint(allocator, .{ 0, 0, @floatFromInt(s) }) });
        body.appendLoop(f, try body.addLoop(.{ .face = f, .vertex = lone }));
        first[s] = body.coedgeStart(body.loop(body.face(f).first_loop).first);
    }
    // The first shell's vertex the second's too, its coedge the first's
    for (body.edges.items) |*e| for ([_]*types.VertexIndex{ &e.start, &e.end }) |v| {
        if (v.* == first[1]) v.* = first[0];
    };
    body.vertex(first[1]).tombstone = true;
    var extractor = try extract.Extractor.init(allocator, &body);
    defer extractor.deinit();
    for (0..body.shells.items.len) |s| {
        var want = try plainly(&body, &.{.of(s)});
        defer want.deinit();
        var got = try extractor.of(&.{.of(s)});
        defer got.deinit();
        try expectSame(&want, &got);
        // What the shell's own faces and edges come from, no row more
        var made_from: usize = 0;
        for (got.tags.rows.items, 1..) |_, t| {
            const reached = for (got.faces.items) |f| {
                if (try got.tags.descendsFrom(allocator, f.tag, .of(t))) break true;
            } else for (got.edges.items) |e| {
                if (try got.tags.descendsFrom(allocator, e.tag, .of(t))) break true;
            } else false;
            made_from += @intFromBool(reached);
        }
        try testing.expectEqual(got.tags.rows.items.len, made_from);
    }
}

test "extract: no shells are the empty body" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var box = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
    defer box.deinit();
    var extractor = try extract.Extractor.init(testing.allocator, &box);
    defer extractor.deinit();
    var none = try extractor.of(&.{});
    defer none.deinit();
    try testing.expect(none.isEmpty());
    try testing.expectEqual(0, none.faces.items.len);
    // And leaves nothing behind for the next
    var all = try extractor.of(&.{.of(0)});
    defer all.deinit();
    try testing.expectEqual(box.counts(), all.counts());
}
