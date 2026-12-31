//! Convex solids by their faces, cut by planes in `f128`: the volume two have in common, by a
//! method that is not the kernel's. For judging: every face is cut by every plane.

const std = @import("std");
const exact = @import("exact.zig");
const P = exact.P;

const Error = error{OutOfMemory};
const Loop = std.ArrayList(P);

pub const Solid = struct {
    allocator: std.mem.Allocator,
    /// Each face's corners, counter-clockwise seen from outside.
    faces: std.ArrayList(Loop) = .empty,

    /// The prism over a convex outline of `low.len` corners, `high` its corners at the other end.
    pub fn prism(allocator: std.mem.Allocator, low: []const [3]f64, high: []const [3]f64) Error!Solid {
        var self: Solid = .{ .allocator = allocator };
        errdefer self.deinit();
        const n = low.len;
        const bottom = try self.face();
        for (0..n) |i| try bottom.append(allocator, exact.point(low[n - 1 - i]));
        const top = try self.face();
        for (high) |p| try top.append(allocator, exact.point(p));
        for (0..n) |i| {
            const j = (i + 1) % n;
            const side = try self.face();
            try side.appendSlice(allocator, &.{ exact.point(low[i]), exact.point(low[j]), exact.point(high[j]), exact.point(high[i]) });
        }
        // Mirrored, or its ends the other way about: every face the other way round
        if (self.volume() < 0) for (self.faces.items) |f| std.mem.reverse(P, f.items);
        return self;
    }

    pub fn deinit(self: *Solid) void {
        for (self.faces.items) |*f| f.deinit(self.allocator);
        self.faces.deinit(self.allocator);
    }

    fn face(self: *Solid) Error!*Loop {
        try self.faces.append(self.allocator, .empty);
        return &self.faces.items[self.faces.items.len - 1];
    }

    pub fn volume(self: *const Solid) f128 {
        if (self.faces.items.len == 0) return 0;
        const o = self.faces.items[0].items[0];
        var six: f128 = 0;
        for (self.faces.items) |f| for (2..f.items.len) |i| {
            six += exact.dot(exact.sub(f.items[0], o), exact.cross(exact.sub(f.items[i - 1], o), exact.sub(f.items[i], o)));
        };
        return six / 6;
    }

    pub fn surface(self: *const Solid) f128 {
        var sum: f128 = 0;
        for (self.faces.items) |f| sum += exact.length(normal(f.items)) / 2;
        return sum;
    }

    /// Cuts away what lies in front of the plane through `at` with normal `n`.
    fn cut(self: *Solid, at: P, n: P) Error!void {
        const allocator = self.allocator;
        // A plane along a face takes nothing, and that face is there already
        const takes = for (self.faces.items) |f| {
            const past = for (f.items) |p| {
                if (exact.dot(exact.sub(p, at), n) > 0) break true;
            } else false;
            if (past) break true;
        } else false;
        if (!takes) return;
        var rim: Loop = .empty;
        errdefer rim.deinit(allocator);
        var kept: usize = 0;
        for (0..self.faces.items.len) |k| {
            var f = self.faces.items[k];
            var out: Loop = .empty;
            errdefer out.deinit(allocator);
            for (f.items, 0..) |p, i| {
                const q = f.items[(i + 1) % f.items.len];
                const hp = exact.dot(exact.sub(p, at), n);
                const hq = exact.dot(exact.sub(q, at), n);
                if (hp <= 0) try out.append(allocator, p);
                if ((hp < 0 and hq > 0) or (hp > 0 and hq < 0)) {
                    const x = exact.along(p, exact.sub(q, p), hp / (hp - hq));
                    try out.append(allocator, x);
                    try rim.append(allocator, x);
                } else if (hp == 0) try rim.append(allocator, p);
            }
            f.deinit(allocator);
            self.faces.items[k] = .empty;
            if (out.items.len < 3) {
                out.deinit(allocator);
                continue;
            }
            self.faces.items[kept] = out;
            kept += 1;
        }
        self.faces.shrinkRetainingCapacity(kept);
        if (rim.items.len < 3 or kept == 0) return rim.deinit(allocator);
        // The rim's points round their middle, in the plane
        var middle: P = .{ 0, 0, 0 };
        for (rim.items) |p| middle = exact.along(middle, p, 1 / @as(f128, @floatFromInt(rim.items.len)));
        const u = exact.cross(n, if (@abs(n[0]) < @abs(n[1])) .{ 1, 0, 0 } else P{ 0, 1, 0 });
        const around: Around = .{ .middle = middle, .u = u, .v = exact.cross(n, u), .long = exact.length(n) };
        std.mem.sort(P, rim.items, around, Around.before);
        try self.faces.append(allocator, rim);
    }

    const Around = struct {
        middle: P,
        u: P,
        v: P,
        long: f128,

        fn angle(self: Around, p: P) f64 {
            const d = exact.sub(p, self.middle);
            return std.math.atan2(@as(f64, @floatCast(exact.dot(d, self.v) / self.long)), @as(f64, @floatCast(exact.dot(d, self.u))));
        }

        fn before(self: Around, a: P, b: P) bool {
            return self.angle(a) < self.angle(b);
        }
    };
};

/// A face's normal, twice its area long.
fn normal(f: []const P) P {
    var n: P = .{ 0, 0, 0 };
    for (2..f.len) |i| n = exact.along(n, exact.cross(exact.sub(f[i - 1], f[0]), exact.sub(f[i], f[0])), 1);
    return n;
}

/// The volume both hold.
pub fn common(allocator: std.mem.Allocator, a: *const Solid, b: *const Solid) Error!f128 {
    var left: Solid = .{ .allocator = allocator };
    defer left.deinit();
    for (a.faces.items) |f| {
        const own = try left.face();
        try own.appendSlice(allocator, f.items);
    }
    for (b.faces.items) |f| try left.cut(f.items[0], normal(f.items));
    return left.volume();
}

const testing = std.testing;

fn box(low: [3]f64, high: [3]f64) !Solid {
    return .prism(testing.allocator, &.{ low, .{ high[0], low[1], low[2] }, .{ high[0], high[1], low[2] }, .{ low[0], high[1], low[2] } }, &.{ .{ low[0], low[1], high[2] }, .{ high[0], low[1], high[2] }, high, .{ low[0], high[1], high[2] } });
}

fn expectCommon(expected: f128, a: *const Solid, b: *const Solid) !void {
    for ([_]f128{ try common(testing.allocator, a, b), try common(testing.allocator, b, a) }) |found| {
        if (@abs(found - expected) > 1e-14) {
            std.debug.print("expected {e}, found {e}\n", .{ expected, found });
            return error.TestExpectedEqual;
        }
    }
}

test "Probe convex: boxes in common, on each other's faces, apart, and a corner cut by a slanted prism" {
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 2 });
    defer a.deinit();
    try testing.expectEqual(8, a.volume());
    try testing.expectEqual(24, a.surface());
    for ([_]struct { [3]f64, [3]f64, f128 }{
        .{ .{ 1, 1, 1 }, .{ 3, 3, 3 }, 1 },
        .{ .{ 0, 0, 1 }, .{ 2, 2, 5 }, 4 },
        .{ .{ 2, 0, 0 }, .{ 3, 2, 2 }, 0 },
        .{ .{ 5, 0, 0 }, .{ 6, 2, 2 }, 0 },
        .{ .{ -1, -1, -1 }, .{ 3, 3, 3 }, 8 },
    }) |case| {
        var b = try box(case[0], case[1]);
        defer b.deinit();
        try expectCommon(case[2], &a, &b);
    }
    // Upright, over the triangle under x + y = 1; given clockwise too
    for ([_][3][2]f64{ .{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 } }, .{ .{ 0, 0 }, .{ 0, 1 }, .{ 1, 0 } } }) |t| {
        var low: [3][3]f64 = undefined;
        var high: [3][3]f64 = undefined;
        for (t, &low, &high) |p, *l, *h| {
            l.* = .{ p[0], p[1], -1 };
            h.* = .{ p[0], p[1], 1.5 };
        }
        var c = try Solid.prism(testing.allocator, &low, &high);
        defer c.deinit();
        try expectCommon(0.75, &a, &c);
    }
}
