//! Measures that judge the kernel, by formulas of their own in `f128`: none calls the kernel,
//! so a mistake there is not repeated here. Distances between points, segments and
//! triangles; the volume and widest reach of a triangle mesh; the area of an outline of lines
//! and arcs, and what it encloses turned about an axis (Pappus).

const std = @import("std");

pub const P = [3]f128;

pub fn point(v: [3]f64) P {
    return .{ v[0], v[1], v[2] };
}

pub fn sub(a: P, b: P) P {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

pub fn dot(a: P, b: P) f128 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

pub fn cross(a: P, b: P) P {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

/// The point `t` of the way along `d` from `a`.
pub fn along(a: P, d: P, t: f128) P {
    return .{ a[0] + d[0] * t, a[1] + d[1] * t, a[2] + d[2] * t };
}

pub fn length(a: P) f128 {
    return @sqrt(dot(a, a));
}

pub fn pointSegment(p: P, a: P, b: P) f128 {
    const d = sub(b, a);
    const l = dot(d, d);
    const t: f128 = if (l > 0) @max(0, @min(1, dot(sub(p, a), d) / l)) else 0;
    return length(sub(p, along(a, d, t)));
}

/// The least distance between segments `a b` and `c d`.
pub fn segments(a: P, b: P, c: P, d: P) f128 {
    const ends = @min(@min(pointSegment(a, c, d), pointSegment(b, c, d)), @min(pointSegment(c, a, b), pointSegment(d, a, b)));
    const u = sub(b, a);
    const v = sub(d, c);
    const n = cross(u, v);
    const n2 = dot(n, n);
    if (n2 == 0) return ends;
    const w = sub(c, a);
    const s = dot(cross(w, v), n) / n2;
    const t = dot(cross(w, u), n) / n2;
    if (s < 0 or s > 1 or t < 0 or t > 1) return ends;
    return @min(ends, @abs(dot(w, n)) / @sqrt(n2));
}

/// How far `p` is over the plane of `t`, on the side its corners run counter-clockwise from;
/// null for a triangle with no plane.
pub fn height(p: P, t: [3]P) ?f128 {
    const n = cross(sub(t[1], t[0]), sub(t[2], t[0]));
    const l = length(n);
    return if (l == 0) null else dot(sub(p, t[0]), n) / l;
}

/// Whether `p`, moved square onto the plane of `t`, falls in `t`.
fn over(p: P, t: [3]P, n: P) bool {
    for (0..3) |k| if (dot(cross(sub(t[(k + 1) % 3], t[k]), sub(p, t[k])), n) < 0) return false;
    return true;
}

pub fn pointTriangle(p: P, t: [3]P) f128 {
    const n = cross(sub(t[1], t[0]), sub(t[2], t[0]));
    if (height(p, t)) |h| if (over(p, t, n)) return @abs(h);
    return @min(pointSegment(p, t[0], t[1]), @min(pointSegment(p, t[1], t[2]), pointSegment(p, t[2], t[0])));
}

/// Whether segment `a b` passes through the inside of triangle `t`, from one side to the other.
pub fn pierces(a: P, b: P, t: [3]P) bool {
    const n = cross(sub(t[1], t[0]), sub(t[2], t[0]));
    const ha = dot(sub(a, t[0]), n);
    const hb = dot(sub(b, t[0]), n);
    if (!((ha > 0 and hb < 0) or (ha < 0 and hb > 0))) return false;
    return over(along(a, sub(b, a), ha / (ha - hb)), t, n);
}

/// The least distance between two triangles, 0 where they cross.
pub fn triangles(s: [3]P, t: [3]P) f128 {
    var best: f128 = std.math.floatMax(f128);
    for (0..3) |i| {
        if (pierces(s[i], s[(i + 1) % 3], t) or pierces(t[i], t[(i + 1) % 3], s)) return 0;
        best = @min(best, @min(pointTriangle(s[i], t), pointTriangle(t[i], s)));
        for (0..3) |j| best = @min(best, segments(s[i], s[(i + 1) % 3], t[j], t[(j + 1) % 3]));
    }
    return best;
}

/// The volume a closed mesh encloses, its triangles counter-clockwise seen from outside. Taken
/// about its first corner, so a mesh far from the origin loses nothing.
pub fn volume(points: []const [3]f64, mesh: []const [3]u32) f128 {
    if (mesh.len == 0) return 0;
    const o = point(points[mesh[0][0]]);
    var six: f128 = 0;
    for (mesh) |t| six += dot(sub(point(points[t[0]]), o), cross(sub(point(points[t[1]]), o), sub(point(points[t[2]]), o)));
    return six / 6;
}

/// The farthest any of `points` lies outside the planes of a convex mesh: 0 when it holds them
/// all. Triangles with no plane are left out.
pub fn outside(points: []const [3]f64, corners: []const [3]f64, mesh: []const [3]u32) f128 {
    var worst: f128 = 0;
    for (mesh) |t| {
        const plane: [3]P = .{ point(corners[t[0]]), point(corners[t[1]]), point(corners[t[2]]) };
        for (points) |p| if (height(point(p), plane)) |h| {
            worst = @max(worst, h);
        };
    }
    return worst;
}

/// An outline's edge: a line, or an arc about `c` turned by `turn` (counter-clockwise when
/// positive), so an arc near half a turn or a whole one is never read back from its ends.
pub const Edge = struct {
    a: [2]f64,
    b: [2]f64,
    c: [2]f64 = .{ 0, 0 },
    r: f64 = 0,
    turn: f64 = 0,
};

/// What an outline encloses: its area and the first moment about `x = 0` (`∫ x dA`), positive
/// for one run counter-clockwise.
pub const Region = struct {
    area: f128 = 0,
    moment: f128 = 0,

    /// The volume it sweeps turned by `angle` about the line `x = 0` it lies beside.
    pub fn revolved(self: Region, angle: f128) f128 {
        return self.moment * angle;
    }
};

/// The region of a closed outline, each edge ending where the next starts. The arcs' sines are
/// taken in `f64`, good to 1e-16 of the arc's own area.
pub fn region(edges: []const Edge) Region {
    if (edges.len == 0) return .{};
    const ox: f128 = edges[0].a[0];
    const oy: f128 = edges[0].a[1];
    var out: Region = .{};
    for (edges) |e| {
        const ax = @as(f128, e.a[0]) - ox;
        const ay = @as(f128, e.a[1]) - oy;
        const bx = @as(f128, e.b[0]) - ox;
        const by = @as(f128, e.b[1]) - oy;
        // The triangle from the first corner, and its centroid
        const triangle = (ax * by - ay * bx) / 2;
        out.area += triangle;
        out.moment += triangle * ((ax + bx) / 3 + ox);
        if (e.turn == 0) continue;
        // The segment between the arc and its chord: r²(φ − sin φ)/2, its centroid
        // 4r sin³(φ/2) / 3(φ − sin φ) from the centre towards the arc's middle
        const r: f128 = e.r;
        const cut = segment(e.turn);
        const half: f128 = @sin(e.turn / 2);
        const middle = std.math.atan2(e.a[1] - e.c[1], e.a[0] - e.c[0]) + e.turn / 2;
        out.area += r * r * cut / 2;
        out.moment += r * r * cut / 2 * e.c[0] + 2 * r * r * r * half * half * half / 3 * @as(f128, @cos(middle));
    }
    return out;
}

/// `φ − sin φ`, by its series where the two are nearly equal.
pub fn segment(turn: f64) f128 {
    if (@abs(turn) > 0.5) return @as(f128, turn) - @as(f128, @sin(turn));
    const x: f128 = turn;
    var term = x * x * x / 6;
    var sum: f128 = 0;
    var k: f128 = 4;
    while (@abs(term) > 1e-40 * @abs(x * x * x)) : (k += 2) {
        sum += term;
        term = -term * x * x / (k * (k + 1));
    }
    return sum;
}

const testing = std.testing;

fn expectNear(expected: f128, actual: f128, within: f128) !void {
    if (@abs(expected - actual) <= within) return;
    std.debug.print("expected {e}, found {e}\n", .{ expected, actual });
    return error.TestExpectedEqual;
}

test "Probe exact: distances of a point, segments and triangles whose answers are known" {
    const o: P = .{ 0, 0, 0 };
    try expectNear(5, pointSegment(.{ 3, 4, 0 }, o, .{ 0, 0, 9 }), 1e-30);
    try expectNear(5, pointSegment(.{ 3, 4, 7 }, o, .{ 0, 0, 7 }), 1e-30);
    // Crossing seen from above, 2 apart; the same with the crossing past an end; parallel
    try expectNear(2, segments(.{ -1, 0, 0 }, .{ 1, 0, 0 }, .{ 0, -1, 2 }, .{ 0, 1, 2 }), 1e-30);
    try expectNear(@sqrt(@as(f128, 5)), segments(.{ -1, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 2 }, .{ 0, 3, 2 }), 1e-30);
    try expectNear(3, segments(o, .{ 4, 0, 0 }, .{ 1, 3, 0 }, .{ 9, 3, 0 }), 1e-30);
    const t: [3]P = .{ o, .{ 2, 0, 0 }, .{ 0, 2, 0 } };
    try expectNear(1, pointTriangle(.{ 0.5, 0.5, 1 }, t), 1e-30);
    try expectNear(-1, height(.{ 0.5, 0.5, -1 }, t).?, 1e-30);
    try expectNear(0, triangles(t, .{ .{ 0.5, 0.5, -1 }, .{ 0.5, 0.5, 1 }, .{ 9, 9, 1 } }), 0);
    try expectNear(1, triangles(t, .{ .{ 0, 0, 1 }, .{ 2, 0, 1 }, .{ 0, 2, 5 } }), 1e-30);
}

test "Probe exact: a tetrahedron's volume, near and far from the origin, and what lies outside it" {
    const mesh = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 1, 2, 3 }, .{ 2, 0, 3 } };
    for ([_]f64{ 0, 1 << 30 }) |x| {
        const points = [_][3]f64{ .{ x, 0, 0 }, .{ x + 1, 0, 0 }, .{ x, 1, 0 }, .{ x, 0, 1 } };
        try expectNear(1.0 / 6.0, volume(&points, &mesh), 1e-16);
        try expectNear(0, outside(&points, &points, &mesh), 1e-30);
        try expectNear(2, outside(&.{.{ x + 0.1, 0.1, -2 }}, &points, &mesh), 1e-30);
    }
}

test "Probe exact: a disc's and a half disc's region, and their turns about the axis" {
    const pi: f128 = std.math.pi;
    // A disc of radius 1 at x = 3, in two arcs: a torus when turned whole
    const disc = [_]Edge{
        .{ .a = .{ 4, 0 }, .b = .{ 2, 0 }, .c = .{ 3, 0 }, .r = 1, .turn = std.math.pi },
        .{ .a = .{ 2, 0 }, .b = .{ 4, 0 }, .c = .{ 3, 0 }, .r = 1, .turn = std.math.pi },
    };
    try expectNear(pi, region(&disc).area, 1e-15);
    try expectNear(6 * pi * pi, region(&disc).revolved(2 * pi), 1e-13);
    // The half disc on the axis: a ball
    const half = [_]Edge{
        .{ .a = .{ 0, -1 }, .b = .{ 0, 1 }, .c = .{ 0, 0 }, .r = 1, .turn = std.math.pi },
        .{ .a = .{ 0, 1 }, .b = .{ 0, -1 } },
    };
    try expectNear(pi / 2, region(&half).area, 1e-15);
    try expectNear(4 * pi / 3, region(&half).revolved(2 * pi), 1e-14);
}

test "Probe exact: a shallow arc's sliver keeps its digits" {
    // φ − sin φ is φ³/6 to a relative φ²/20
    const turn = 1e-5;
    const third: f128 = @as(f128, turn) * turn * turn / 6;
    try expectNear(1, segment(turn) / third, 1e-11);
    try expectNear(@as(f128, 0.6) - @as(f128, @sin(0.6)), segment(0.6), 1e-16);
}
