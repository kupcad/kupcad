const std = @import("std");
const builtin = @import("builtin");
const Parallel = @import("parallel.zig").Parallel;
const vec = @import("math/vec.zig");
const Tolerance = @import("tolerance.zig").Tolerance;
const Diagnostics = @import("diagnostics.zig").Diagnostics;
const locus_body = @import("topology/body.zig");
const primitives = @import("construct/primitives.zig");
const sweep = @import("construct/sweep.zig");
const index_mod = @import("query/index.zig");
const point_in_body = @import("query/point_in_body.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

/// Indices of the range the tests run over.
const START = 100;
const END = 1124;
const tol = Tolerance.fromZone(1e-5);
/// The hammered plate's holes along a side (64 holes: its top a face of 260 edges, past
/// `face_edges.INDEXED_AT_LEAST`), and the rounds, each a fresh index whose first asks race.
const HAMMER_SIDE = 8;
const HAMMER_ROUNDS = 6;

/// Each index's runs, and the order they came in.
const Tally = struct {
    runs: [END]u32 = @splat(0),
    order: std.ArrayList(usize) = .empty,
    allocator: std.mem.Allocator,

    fn visit(i: usize, self: *Tally) void {
        self.runs[i] += 1;
        self.order.append(self.allocator, i) catch @panic("out of memory");
    }
};

test "Parallel.serial: every index of the range runs exactly once, in order, on one thread" {
    var tally: Tally = .{ .allocator = std.testing.allocator };
    defer tally.order.deinit(std.testing.allocator);
    Parallel.serial.forRange(START, END, Tally, &tally, Tally.visit);
    for (tally.runs, 0..) |runs, i| {
        errdefer std.debug.print("index {d}\n", .{i});
        try std.testing.expectEqual(@as(u32, if (i >= START) 1 else 0), runs);
    }
    for (tally.order.items, START..) |ran, expected| try std.testing.expectEqual(expected, ran);
    try std.testing.expectEqual(@as(usize, 1), Parallel.serial.threads());
}

test "Parallel: an empty or backwards range runs nothing, before the implementation is asked" {
    const Refusing = struct {
        fn forRange(_: ?*anyopaque, _: usize, _: usize, _: *anyopaque, _: Parallel.Body) void {
            @panic("asked to run an empty range");
        }
        fn threads(_: ?*anyopaque) usize {
            return 7;
        }
        const vtable: Parallel.VTable = .{ .forRange = forRange, .threads = threads };
    };
    const refusing: Parallel = .{ .context = null, .vtable = &Refusing.vtable };
    var tally: Tally = .{ .allocator = std.testing.allocator };
    defer tally.order.deinit(std.testing.allocator);
    refusing.forRange(START, START, Tally, &tally, Tally.visit);
    refusing.forRange(END - 1, START, Tally, &tally, Tally.visit);
    try std.testing.expectEqual(@as(usize, 0), tally.order.items.len);
    try std.testing.expectEqual(@as(usize, 7), refusing.threads());
}

/// A `Parallel` over threads of the test's own: each call splits the range into
/// `THREADS` strided parts, one thread each.
const Threads = struct {
    const THREADS = 8;

    fn forRange(_: ?*anyopaque, start: usize, end: usize, body_context: *anyopaque, body: Parallel.Body) void {
        const Part = struct {
            fn run(first: usize, last: usize, context: *anyopaque, call: Parallel.Body) void {
                var i = first;
                while (i < last) : (i += THREADS) call(i, context);
            }
        };
        var spawned: [THREADS]?std.Thread = @splat(null);
        for (&spawned, 0..) |*t, k| t.* = std.Thread.spawn(.{}, Part.run, .{ start + k, end, body_context, body }) catch null;
        for (spawned, 0..) |t, k| if (t) |thread| thread.join() else Part.run(start + k, end, body_context, body);
    }

    fn threads(_: ?*anyopaque) usize {
        return THREADS;
    }

    const vtable: Parallel.VTable = .{ .forRange = forRange, .threads = threads };
    const parallel: Parallel = .{ .context = null, .vtable = &vtable };
};

/// A plate `2·side` square and 1 thick with `side²` square holes through it.
fn holedPlate(allocator: std.mem.Allocator, side: usize) !locus_body.Body {
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const s: f64 = @floatFromInt(2 * side);
    var contours: std.ArrayList([]const Vec2) = .empty;
    defer contours.deinit(allocator);
    var rings: std.ArrayList([4]Vec2) = .empty;
    defer rings.deinit(allocator);
    try rings.ensureTotalCapacity(allocator, side * side);
    const outer = [_]Vec2{ .{ 0, 0 }, .{ s, 0 }, .{ s, s }, .{ 0, s } };
    try contours.append(allocator, &outer);
    for (0..side) |i| for (0..side) |j| {
        const x = @as(f64, @floatFromInt(2 * i)) + 0.5;
        const y = @as(f64, @floatFromInt(2 * j)) + 0.5;
        rings.appendAssumeCapacity(.{ .{ x, y }, .{ x + 1, y }, .{ x + 1, y + 1 }, .{ x, y + 1 } });
    };
    for (rings.items) |*r| try contours.append(allocator, r);
    var sheet = try primitives.polygonsEvenOdd(allocator, tol, contours.items, &diag);
    defer sheet.deinit();
    return sweep.extrude(allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag);
}

test "Parallel: one face index asked by many threads at once builds each face's trees once in effect, every answer the serial one's" {
    if (builtin.single_threaded) return error.SkipZigTest;
    var debug: std.heap.DebugAllocator(.{ .thread_safe = true }) = .init;
    defer std.testing.expect(debug.deinit() == .ok) catch @panic("leaked");
    const allocator = debug.allocator();
    var body = try holedPlate(allocator, HAMMER_SIDE);
    defer body.deinit();
    // Points in the holes, in the plate beside them, on its top and in its holes' walls
    var points: std.ArrayList(Vec3) = .empty;
    defer points.deinit(allocator);
    for (0..HAMMER_SIDE) |i| for (0..HAMMER_SIDE) |j| {
        const x = @as(f64, @floatFromInt(2 * i)) + 1;
        const y = @as(f64, @floatFromInt(2 * j)) + 1;
        try points.appendSlice(allocator, &.{ .{ x, y, 0.5 }, .{ x + 1, y, 0.5 }, .{ x + 1, y + 1, 1 }, .{ x - 0.5, y, 0.25 } });
    };
    // The serial answers, on an index of their own
    const serial = try allocator.alloc(point_in_body.Place, points.items.len);
    defer allocator.free(serial);
    {
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        var index = try index_mod.FaceIndex.build(allocator, &body, &diag);
        defer index.deinit(allocator);
        for (points.items, serial) |p, *out| out.* = try point_in_body.classify(allocator, &body, &index, p, .{}, &diag);
    }
    // Each round a fresh index, every thread asking every point from its own start, so
    // the first asks of each face race
    const Hammer = struct {
        allocator: std.mem.Allocator,
        body: *const locus_body.Body,
        index: *const index_mod.FaceIndex,
        points: []const Vec3,
        serial: []const point_in_body.Place,
        wrong: std.atomic.Value(u32) = .init(0),

        fn run(k: usize, self: *@This()) void {
            var diag = Diagnostics.init(self.allocator);
            defer diag.deinit();
            for (0..self.points.len) |n| {
                const i = (n + k * 7) % self.points.len;
                const place = point_in_body.classify(self.allocator, self.body, self.index, self.points[i], .{}, &diag) catch {
                    _ = self.wrong.fetchAdd(1, .monotonic);
                    continue;
                };
                if (place != self.serial[i]) _ = self.wrong.fetchAdd(1, .monotonic);
            }
        }
    };
    for (0..HAMMER_ROUNDS) |_| {
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        var index = try index_mod.FaceIndex.build(allocator, &body, &diag);
        defer index.deinit(allocator);
        var hammer: Hammer = .{ .allocator = allocator, .body = &body, .index = &index, .points = points.items, .serial = serial };
        Threads.parallel.forRange(0, 2 * Threads.THREADS, Hammer, &hammer, Hammer.run);
        try std.testing.expectEqual(@as(u32, 0), hammer.wrong.load(.monotonic));
    }
}
