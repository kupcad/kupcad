//! A body renumbered (only tests import it): the same body, its vertices, edges, coedges,
//! loops, faces, shells and points stored in a seeded shuffled order, each face's inner
//! loops, each shell's faces and the body's shells linked in a shuffled order, and each
//! loop starting at a shuffled coedge of its own. Nothing about the body changes but where
//! its entities sit and the order its lists give them in, so an operation on it must give
//! the result the body gives, up to renumbering. The idea is springrep's test
//! `edges_meetings_are_placed_whatever_order_they_were_found_in` (src/boolean/tests.rs; the
//! idea alone, no code taken): a boolean's decisions must not depend on the order its
//! operands store their entities in. Locus shuffles the inputs of its primitive decisions
//! (symmetry_test.zig); this shuffles a whole operand.

const std = @import("std");
const types = @import("topology/types.zig");
const Body = @import("topology/body.zig").Body;
const check = @import("topology/check.zig");
const talloc = @import("test_alloc.zig");
const helpers = @import("boolean/pipeline_test.zig");
const Vec3 = @import("math/vec.zig").Vec3;
const testing = std.testing;

/// How many seeds the test below renumbers each body by.
const SEEDS = 8;
/// The test's bodies: a box, the box less a void inside it, and less a hole through it.
const BOX = [2]Vec3{ .{ 0, 0, 0 }, .{ 2, 3, 4 } };
const VOID = [2]Vec3{ .{ 0.5, 0.5, 0.5 }, .{ 1.5, 1.5, 1.5 } };
const HOLE = [2]Vec3{ .{ 0.5, 0.5, -1 }, .{ 1.5, 1.5, 5 } };

/// One table's shuffle: old index → new index, and new → old.
const Order = struct {
    to: []u32,
    from: []u32,

    fn init(allocator: std.mem.Allocator, n: usize, random: std.Random) !Order {
        const from = try allocator.alloc(u32, n);
        errdefer allocator.free(from);
        for (from, 0..) |*f, i| f.* = @intCast(i);
        random.shuffleWithIndex(u32, from, u32);
        const to = try allocator.alloc(u32, n);
        for (from, 0..) |old, new| to[old] = @intCast(new);
        return .{ .to = to, .from = from };
    }

    fn deinit(self: Order, allocator: std.mem.Allocator) void {
        allocator.free(self.to);
        allocator.free(self.from);
    }

    fn map(self: Order, i: anytype) @TypeOf(i) {
        if (i == .none) return .none;
        return @fromBackingInt(self.to[@backingInt(i)]);
    }
};

/// `body` renumbered by `seed`, in `allocator`'s memory: a copy with its tombstoned entities
/// dropped (`Body.compact`), then every table and list shuffled as the file says, drawn with
/// 32-bit indices so a seed shuffles alike on every target (wasm32's `usize` drew another
/// order). The caller frees it. It passes the checker wherever `body` does (the tests check it).
pub fn renumbered(allocator: std.mem.Allocator, body: *const Body, seed: u64) !Body {
    var out = try body.clone(allocator);
    errdefer out.deinit();
    var remap = try out.compact();
    remap.deinit(allocator);
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();

    const vertices = try Order.init(allocator, out.vertices.items.len, random);
    defer vertices.deinit(allocator);
    const edges = try Order.init(allocator, out.edges.items.len, random);
    defer edges.deinit(allocator);
    const coedges = try Order.init(allocator, out.coedges.items.len, random);
    defer coedges.deinit(allocator);
    const loops = try Order.init(allocator, out.loops.items.len, random);
    defer loops.deinit(allocator);
    const faces = try Order.init(allocator, out.faces.items.len, random);
    defer faces.deinit(allocator);
    const shells = try Order.init(allocator, out.shells.items.len, random);
    defer shells.deinit(allocator);
    const points = try Order.init(allocator, out.geometry.points.items.len, random);
    defer points.deinit(allocator);

    // Every index rewritten in place, then each table put in its new order
    for (out.vertices.items) |*v| {
        v.point = points.map(v.point);
        v.coedge = coedges.map(v.coedge);
    }
    for (out.edges.items) |*e| {
        e.start = vertices.map(e.start);
        e.end = vertices.map(e.end);
        e.coedge = coedges.map(e.coedge);
    }
    for (out.coedges.items) |*c| {
        c.edge = edges.map(c.edge);
        c.partner = coedges.map(c.partner);
        c.next = coedges.map(c.next);
        c.prev = coedges.map(c.prev);
        c.loop = loops.map(c.loop);
    }
    for (out.loops.items) |*l| {
        l.face = faces.map(l.face);
        l.first = coedges.map(l.first);
        l.vertex = vertices.map(l.vertex);
        l.next_in_face = loops.map(l.next_in_face);
    }
    for (out.faces.items) |*f| {
        f.first_loop = loops.map(f.first_loop);
        f.shell = shells.map(f.shell);
        f.next_in_shell = faces.map(f.next_in_shell);
    }
    for (out.shells.items) |*s| {
        s.first_face = faces.map(s.first_face);
        s.next_in_body = shells.map(s.next_in_body);
    }
    out.first_shell = shells.map(out.first_shell);
    try reorder(allocator, types.Vertex, out.vertices.items, vertices);
    try reorder(allocator, types.Edge, out.edges.items, edges);
    try reorder(allocator, types.Coedge, out.coedges.items, coedges);
    try reorder(allocator, types.Loop, out.loops.items, loops);
    try reorder(allocator, types.Face, out.faces.items, faces);
    try reorder(allocator, types.Shell, out.shells.items, shells);
    try reorder(allocator, Vec3, out.geometry.points.items, points);

    try relink(allocator, &out, random);
    return out;
}

/// `items` put in `order`'s new order.
fn reorder(allocator: std.mem.Allocator, comptime T: type, items: []T, order: Order) !void {
    const old = try allocator.dupe(T, items);
    defer allocator.free(old);
    for (items, order.from) |*item, from| item.* = old[from];
}

/// The body's lists linked in a shuffled order: its shells, each shell's faces and each
/// face's inner loops (the outer loop stays first, as the body's layout has it), and each
/// loop started at a coedge of its own drawn by `random`.
fn relink(allocator: std.mem.Allocator, body: *Body, random: std.Random) !void {
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(allocator);

    // The shells
    list.clearRetainingCapacity();
    var s = body.first_shell;
    while (s != .none) : (s = body.shell(s).next_in_body) try list.append(allocator, @backingInt(s));
    random.shuffleWithIndex(u32, list.items, u32);
    body.first_shell = .none;
    for (list.items) |i| body.appendShell(.of(i));

    // Each shell's faces
    for (body.shells.items, 0..) |*shell, si| {
        list.clearRetainingCapacity();
        var f = shell.first_face;
        while (f != .none) : (f = body.face(f).next_in_shell) try list.append(allocator, @backingInt(f));
        random.shuffleWithIndex(u32, list.items, u32);
        shell.first_face = .none;
        for (list.items) |i| body.appendFace(.of(si), .of(i));
    }

    // Each face's inner loops, the outer one first
    for (body.faces.items) |*face| {
        if (face.first_loop == .none) continue;
        list.clearRetainingCapacity();
        var l = body.loop(face.first_loop).next_in_face;
        while (l != .none) : (l = body.loop(l).next_in_face) try list.append(allocator, @backingInt(l));
        random.shuffleWithIndex(u32, list.items, u32);
        var last = face.first_loop;
        for (list.items) |i| {
            body.loop(last).next_in_face = .of(i);
            last = .of(i);
        }
        body.loop(last).next_in_face = .none;
    }

    // Each loop's first coedge
    for (body.loops.items) |*loop| {
        if (loop.first == .none) continue;
        var n: usize = 1;
        var c = body.coedge(loop.first).next;
        while (c != loop.first) : (c = body.coedge(c).next) n += 1;
        var start = loop.first;
        for (0..random.uintLessThan(u32, @intCast(n))) |_| start = body.coedge(start).next;
        loop.first = start;
    }
}

/// `body` renumbered by `seed` (`renumbered`) in the tests' allocator, the checker passing
/// it at `level` as it passes `body`.
pub fn renumberedChecked(body: *const Body, seed: u64, level: check.Level) !Body {
    var out = try renumbered(talloc.allocator(), body, seed);
    errdefer out.deinit();
    var report = try check.run(talloc.allocator(), &out, level);
    defer report.deinit(talloc.allocator());
    if (report.first()) |f| {
        std.debug.print("renumbered by seed {d}: the checker finds {t} at {any}\n", .{ seed, f.code, f.entity });
        return error.RenumberedNotValid;
    }
    return out;
}

test "renumbered: a box, a box with a void and one with a hole through it, renumbered by several seeds, are the same bodies in another order and pass the checker" {
    talloc.begin();
    defer talloc.end();
    var box = try helpers.box(BOX[0], BOX[1]);
    defer box.deinit();
    var inner = try helpers.box(VOID[0], VOID[1]);
    defer inner.deinit();
    var hollow = try helpers.sound(&box, &inner, .difference);
    defer hollow.deinit();
    var through = try helpers.box(HOLE[0], HOLE[1]);
    defer through.deinit();
    var holed = try helpers.sound(&box, &through, .difference);
    defer holed.deinit();
    for ([_]*const Body{ &box, &hollow, &holed }) |body| for (0..SEEDS) |seed| {
        var out = try renumberedChecked(body, seed, .global);
        defer out.deinit();
        try testing.expectEqual(body.counts(), out.counts());
        const a = try sortedPoints(body);
        defer talloc.allocator().free(a);
        const b = try sortedPoints(&out);
        defer talloc.allocator().free(b);
        try testing.expectEqualSlices(Vec3, a, b);
    };
}

/// The points of `body`'s live vertices, sorted (`lessPoint`); the caller frees them.
pub fn sortedPoints(body: *const Body) ![]Vec3 {
    var out: std.ArrayList(Vec3) = .empty;
    errdefer out.deinit(talloc.allocator());
    for (body.vertices.items, 0..) |v, i| if (!v.tombstone) try out.append(talloc.allocator(), body.point(.of(i)));
    std.mem.sort(Vec3, out.items, {}, lessPoint);
    return out.toOwnedSlice(talloc.allocator());
}

/// Points ordered by x, then y, then z.
pub fn lessPoint(_: void, p: Vec3, q: Vec3) bool {
    for (p, q) |x, y| if (x != y) return x < y;
    return false;
}
