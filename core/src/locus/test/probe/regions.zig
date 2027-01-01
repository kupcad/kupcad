//! The area of what is made of outlines of lines and arcs, by a method that is not the kernel's:
//! the plane cut into upright strips at every end, every crossing and every arc's side, where no
//! two edges cross within a strip; between two edges next to each other the point is inside each
//! outline or outside it (even-odd), and the strip's area is a trapezoid and two segments. Two
//! edges as good as on each other cost a sliver of their gap, never a wrong side. `f128` but for
//! an arc's angle, good to 1e-16 of its own segment. For judging, and slow: every pair of edges.

const std = @import("std");
const exact = @import("exact.zig");
const Edge = exact.Edge;

const Error = error{OutOfMemory};

/// A set of the plane: what its outlines enclose, even-odd.
pub const Set = []const []const Edge;

/// What is counted of the sets a point is in.
pub const Rule = enum {
    /// In any.
    any,
    /// In every.
    every,
    /// In the first and in none of the others.
    first_only,

    fn holds(self: Rule, in: []const bool) bool {
        return switch (self) {
            .any => std.mem.indexOfScalar(bool, in, true) != null,
            .every => std.mem.indexOfScalar(bool, in, false) == null,
            .first_only => in[0] and std.mem.indexOfScalar(bool, in[1..], true) == null,
        };
    }
};

/// A stretch of an edge over one range of `x`: a line, or a circle's upper or lower half.
const Piece = struct {
    set: u32,
    x: [2]f128,
    y: [2]f128,
    c: [2]f128 = .{ 0, 0 },
    /// 0 for a line; negative for a circle's lower half.
    r: f128 = 0,

    fn at(self: Piece, x: f128) f128 {
        if (self.r == 0) {
            const t = (x - self.x[0]) / (self.x[1] - self.x[0]);
            return self.y[0] + (self.y[1] - self.y[0]) * t;
        }
        const u = x - self.c[0];
        const v = @sqrt(@max(0, self.r * self.r - u * u));
        return self.c[1] + if (self.r > 0) v else -v;
    }

    /// The area under it from `a` to `b`.
    fn under(self: Piece, a: f128, b: f128) f128 {
        const ya = self.at(a);
        const yb = self.at(b);
        const straight = (ya + yb) / 2 * (b - a);
        if (self.r == 0) return straight;
        // By the turn between its two ends about the centre: by the chord's sine it is lost near a
        // half turn, a disc of radius 8100 run from side to side 32 too large
        const u = [2]f128{ a - self.c[0], ya - self.c[1] };
        const v = [2]f128{ b - self.c[0], yb - self.c[1] };
        const turn = std.math.atan2(@as(f64, @floatCast(@abs(u[0] * v[1] - u[1] * v[0]))), @as(f64, @floatCast(u[0] * v[0] + u[1] * v[1])));
        const bulge = self.r * self.r * exact.segment(turn) / 2;
        return straight + if (self.r > 0) bulge else -bulge;
    }
};

const Pieces = struct {
    allocator: std.mem.Allocator,
    list: std.ArrayList(Piece) = .empty,

    fn of(allocator: std.mem.Allocator, sets: []const Set) Error!Pieces {
        var self: Pieces = .{ .allocator = allocator };
        errdefer self.list.deinit(allocator);
        for (sets, 0..) |set, s| for (set) |outline| for (outline) |e| try self.add(@intCast(s), e);
        return self;
    }

    fn add(self: *Pieces, set: u32, e: Edge) Error!void {
        if (e.turn == 0) return self.stretch(set, .{ e.a[0], e.a[1] }, .{ e.b[0], e.b[1] }, .{ 0, 0 }, 0);
        // Cut where it turns back in x: at the angles 0 and π
        const from = std.math.atan2(e.a[1] - e.c[1], e.a[0] - e.c[0]);
        const to = from + e.turn;
        const step: f64 = if (e.turn > 0) 1 else -1;
        var side = if (e.turn > 0) @floor(from / std.math.pi) + 1 else @ceil(from / std.math.pi) - 1;
        var p = [2]f128{ e.a[0], e.a[1] };
        var last = from;
        while ((side * std.math.pi - to) * step < 0) : (side += step) {
            const even = @mod(side, 2) == 0;
            const q = [2]f128{ @as(f128, e.c[0]) + if (even) @as(f128, e.r) else -@as(f128, e.r), e.c[1] };
            try self.stretch(set, p, q, e.c, half(e.r, (last + side * std.math.pi) / 2));
            p = q;
            last = side * std.math.pi;
        }
        try self.stretch(set, p, .{ e.b[0], e.b[1] }, e.c, half(e.r, (last + to) / 2));
    }

    fn half(r: f64, middle: f64) f128 {
        return if (@sin(middle) > 0) r else -@as(f128, r);
    }

    fn stretch(self: *Pieces, set: u32, a: [2]f128, b: [2]f128, c: [2]f64, r: f128) Error!void {
        if (a[0] == b[0]) return;
        const ends: [2][2]f128 = if (a[0] < b[0]) .{ a, b } else .{ b, a };
        try self.list.append(self.allocator, .{ .set = set, .x = .{ ends[0][0], ends[1][0] }, .y = .{ ends[0][1], ends[1][1] }, .c = .{ c[0], c[1] }, .r = r });
    }

    /// Those over `x`, from the lowest up.
    fn over(self: *const Pieces, x: f128, out: *std.ArrayList(Over)) Error!void {
        out.clearRetainingCapacity();
        for (self.list.items) |*p| if (p.x[0] < x and x < p.x[1]) try out.append(self.allocator, .{ .y = p.at(x), .piece = p });
        std.mem.sort(Over, out.items, {}, Over.lower);
    }
};

const Over = struct {
    y: f128,
    piece: *const Piece,

    fn lower(_: void, a: Over, b: Over) bool {
        return a.y < b.y;
    }
};

/// The area of the points `rule` takes.
pub fn area(allocator: std.mem.Allocator, sets: []const Set, rule: Rule) Error!f128 {
    var pieces = try Pieces.of(allocator, sets);
    defer pieces.list.deinit(allocator);
    var cuts: std.ArrayList(f128) = .empty;
    defer cuts.deinit(allocator);
    for (pieces.list.items, 0..) |p, i| {
        try cuts.appendSlice(allocator, &p.x);
        for (pieces.list.items[i + 1 ..]) |q| {
            if (@min(p.x[1], q.x[1]) <= @max(p.x[0], q.x[0])) continue;
            for (crossings(p, q)) |maybe| if (maybe) |x| {
                if (x > @max(p.x[0], q.x[0]) and x < @min(p.x[1], q.x[1])) try cuts.append(allocator, x);
            };
        }
    }
    std.mem.sort(f128, cuts.items, {}, std.sort.asc(f128));
    const in = try allocator.alloc(bool, sets.len);
    defer allocator.free(in);
    var stack: std.ArrayList(Over) = .empty;
    defer stack.deinit(allocator);
    var sum: f128 = 0;
    for (1..cuts.items.len) |k| {
        const a = cuts.items[k - 1];
        const b = cuts.items[k];
        // Nothing lies between two numbers next to each other
        const middle = (a + b) / 2;
        if (middle <= a or middle >= b) continue;
        try pieces.over(middle, &stack);
        @memset(in, false);
        for (stack.items, 0..) |o, i| {
            in[o.piece.set] = !in[o.piece.set];
            if (rule.holds(in)) sum += stack.items[i + 1].piece.under(a, b) - o.piece.under(a, b);
        }
    }
    return sum;
}

/// How long the upright line at `x` runs inside the set.
pub fn chord(allocator: std.mem.Allocator, set: Set, x: f64) Error!f128 {
    var pieces = try Pieces.of(allocator, &.{set});
    defer pieces.list.deinit(allocator);
    var stack: std.ArrayList(Over) = .empty;
    defer stack.deinit(allocator);
    try pieces.over(x, &stack);
    var sum: f128 = 0;
    for (stack.items, 0..) |o, i| {
        if (i % 2 == 0) sum += stack.items[i + 1].y - o.y;
    }
    return sum;
}

/// Where the line or the circle of each may meet the other's, in `x`; a place off either is
/// one more cut and no harm.
fn crossings(p: Piece, q: Piece) [2]?f128 {
    if (p.r == 0 and q.r == 0) {
        const mp = (p.y[1] - p.y[0]) / (p.x[1] - p.x[0]);
        const mq = (q.y[1] - q.y[0]) / (q.x[1] - q.x[0]);
        if (mp == mq) return .{ null, null };
        return .{ p.x[0] + (q.y[0] + mq * (p.x[0] - q.x[0]) - p.y[0]) / (mp - mq), null };
    }
    // The line both cross on (a circle's and a circle's: their radical line), against a circle
    const round = if (p.r != 0) p else q;
    const other = if (p.r != 0) q else p;
    var n: [2]f128 = undefined;
    var d: f128 = undefined;
    if (other.r == 0) {
        n = .{ other.y[0] - other.y[1], other.x[1] - other.x[0] };
        d = n[0] * (other.x[0] - round.c[0]) + n[1] * (other.y[0] - round.c[1]);
    } else {
        n = .{ other.c[0] - round.c[0], other.c[1] - round.c[1] };
        d = (round.r * round.r - other.r * other.r + n[0] * n[0] + n[1] * n[1]) / 2;
    }
    const long = n[0] * n[0] + n[1] * n[1];
    if (long == 0) return .{ null, null };
    const under = round.r * round.r * long - d * d;
    if (under < 0) return .{ null, null };
    const root = @sqrt(under);
    return .{ round.c[0] + (n[0] * d - n[1] * root) / long, round.c[0] + (n[0] * d + n[1] * root) / long };
}

const testing = std.testing;
const PI: f64 = std.math.pi;

fn expectNear(expected: f128, actual: f128, within: f128) !void {
    if (@abs(expected - actual) <= within) return;
    std.debug.print("expected {e}, found {e}\n", .{ expected, actual });
    return error.TestExpectedEqual;
}

fn square(x: f64, y: f64, s: f64) [4]Edge {
    return .{ .{ .a = .{ x, y }, .b = .{ x + s, y } }, .{ .a = .{ x + s, y }, .b = .{ x + s, y + s } }, .{ .a = .{ x + s, y + s }, .b = .{ x, y + s } }, .{ .a = .{ x, y + s }, .b = .{ x, y } } };
}

/// A whole circle in arcs of a third, so that ends stand off its sides.
fn disc(x: f64, y: f64, r: f64, way: f64) [3]Edge {
    var out: [3]Edge = undefined;
    for (&out, 0..) |*e, k| {
        const a = way * (0.3 + 2 * PI / 3.0 * @as(f64, @floatFromInt(k)));
        const b = way * (0.3 + 2 * PI / 3.0 * @as(f64, @floatFromInt((k + 1) % 3)));
        e.* = .{ .a = .{ x + r * @cos(a), y + r * @sin(a) }, .b = .{ x + r * @cos(b), y + r * @sin(b) }, .c = .{ x, y }, .r = r, .turn = way * 2 * PI / 3.0 };
    }
    return out;
}

test "Probe regions: squares and discs, together, in common and one less the other, either way round" {
    const a = testing.allocator;
    const s = square(0, 0, 2);
    const t = square(1, 1, 2);
    const both = [_]Set{ &.{&s}, &.{&t} };
    try expectNear(7, try area(a, &both, .any), 1e-28);
    try expectNear(1, try area(a, &both, .every), 1e-28);
    try expectNear(3, try area(a, &both, .first_only), 1e-28);
    // On each other but for a hair, which costs no more than it
    const u = square(1e-13, 0, 2);
    try expectNear(4, try area(a, &.{ &.{&s}, &.{&u} }, .any), 1e-12);
    try expectNear(0, try area(a, &.{ &.{&s}, &.{&u} }, .first_only), 1e-12);
    for ([_]f64{ 1, -1 }) |way| {
        const d = disc(5, 7, 3, way);
        try expectNear(9 * PI, try area(a, &.{&.{&d}}, .any), 1e-13);
        // The lens of two circles a radius apart
        const e = disc(8, 7, 3, 1);
        const lens = 9 * (2 * PI / 3.0 - @sqrt(3.0) / 2.0);
        try expectNear(lens, try area(a, &.{ &.{&d}, &.{&e} }, .every), 1e-13);
        try expectNear(18 * PI - lens, try area(a, &.{ &.{&d}, &.{&e} }, .any), 1e-13);
        // A hole
        const h = disc(5, 7, 1, way);
        try expectNear(8 * PI, try area(a, &.{&.{ &d, &h }}, .any), 1e-13);
        try expectNear(6, try chord(a, &.{&d}, 5), 1e-14);
        try expectNear(4, try chord(a, &.{ &d, &h }, 5), 1e-14);
    }
}

test "Probe regions: agrees with an outline's own area where the outline crosses nothing" {
    const bowed = [_]Edge{
        .{ .a = .{ 0, 0 }, .b = .{ 4, 0 }, .c = .{ 2, 5 }, .r = @sqrt(29.0), .turn = 2 * std.math.asin(@as(f64, 2.0 / @sqrt(29.0))) },
        .{ .a = .{ 4, 0 }, .b = .{ 3, 3 } },
        .{ .a = .{ 3, 3 }, .b = .{ 0, 0 } },
    };
    try expectNear(exact.region(&bowed).area, try area(testing.allocator, &.{&.{&bowed}}, .any), 1e-14);
}

test "Probe regions: a disc in two halves, cut at or near its west and east, whatever its radius and place" {
    for ([_]f64{ 1, 8100, 1e6 }) |r| for ([_]f64{ 0, 1e5 }) |x| for ([_]f64{ 0, 1e-7, 1e-4, 1e-2 }) |angle| {
        const a = [2]f64{ x + r * @cos(angle), r * @sin(angle) };
        const b = [2]f64{ x - r * @cos(angle), -r * @sin(angle) };
        const halves = [_]Edge{ .{ .a = a, .b = b, .c = .{ x, 0 }, .r = r, .turn = PI }, .{ .a = b, .b = a, .c = .{ x, 0 }, .r = r, .turn = PI } };
        try expectNear(1, try area(testing.allocator, &.{&.{&halves}}, .any) / (PI * r * r), 1e-14);
    };
}
