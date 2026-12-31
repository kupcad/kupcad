//! Where an arc's chord comes inside another edge (docs/architecture.md §7.7). A polyline can cross
//! an arc's only where one of its points lies between the arc and its chord: a stretch of it that
//! enters there leaves again across the chord. The arc is cut right above such a point, seen from its
//! centre, and the two chords there have it below them. The edge inside stays as it is, so places
//! go outwards from arc to arc, and end. Where the chords changed a wall, its arcs are cut besides
//! over one another's points until none takes more than `walls.SHARE` of the way between them.

const std = @import("std");
const vec = @import("../math/vec.zig");
const types = @import("../topology/types.zig");
const geometry = @import("../geometry/types.zig");
const canonical = @import("../geometry/canonical.zig");
const curves = @import("../geometry/curves.zig");
const bvh = @import("../spatial/bvh.zig");
const edges = @import("edges.zig");
const walls = @import("walls.zig");
const Body = @import("../topology/body.zig").Body;
const Vec3 = vec.Vec3;
const Box3 = geometry.Box3;

/// Every edge's polyline: edge `e` runs through `points[starts[e]..starts[e + 1]]`.
pub const Polylines = struct {
    points: []const Vec3,
    starts: []const u32,

    fn of(self: Polylines, e: usize) []const Vec3 {
        return self.points[self.starts[e]..self.starts[e + 1]];
    }
};

/// A place to cut edge `edge` at: the parameter on its circle, and the point.
pub const Place = struct { edge: u32, t: f64, p: Vec3 };

/// A chord of an arc, over the stretch `t0` to `t1` of its circle.
const Chord = struct { edge: u32, a: Vec3, b: Vec3, t0: f64, t1: f64 };

/// A point some chord has beside it, and the place on the arc right above it.
const Under = struct {
    chord: u32,
    t: f64,
    p: Vec3,
    /// How far the arc is from the point, for one asked to keep the way between them; 0 else.
    gap: f64,

    fn lessThan(_: void, a: Under, b: Under) bool {
        if (a.chord != b.chord) return a.chord < b.chord;
        return a.t < b.t;
    }
};

/// Appends to `places` where the arcs among the edges `asked` are to be cut for their chords to
/// clear the points of the others asked, in the order of the edges and along each. Of two edges
/// `thin` an arc's chord is to take no more of the way to a point of the other than a wall may lose.
pub fn find(allocator: std.mem.Allocator, body: *const Body, lines: Polylines, asked: []const bool, thin: []const bool, places: *std.ArrayList(Place)) error{OutOfMemory}!void {
    var chords: std.ArrayList(Chord) = .empty;
    defer chords.deinit(allocator);
    var boxes: std.ArrayList(Box3) = .empty;
    defer boxes.deinit(allocator);
    for (body.edges.items, asked, 0..) |e, ask, i| {
        if (!ask or e.flags.tombstone or e.flags.degenerate) continue;
        const curve = body.geometry.curve(e.curve);
        if (curve != .circle) continue;
        const points = lines.of(i);
        var t0 = e.t0;
        for (points[0 .. points.len - 1], points[1..], 1..) |a, b, k| {
            const t1 = if (k + 1 == points.len) e.t1 else geometry.atOrAfter(curve.circle.project(b), e.t0);
            defer t0 = t1;
            var box = Box3.empty;
            box.grow(a);
            box.grow(b);
            const bow = curve.circle.r * (1 - @cos((t1 - t0) / 2));
            try boxes.append(allocator, box.inflated(if (thin[i]) bow * (1 + 1 / walls.SHARE) else bow));
            try chords.append(allocator, .{ .edge = @intCast(i), .a = a, .b = b, .t0 = t0, .t1 = t1 });
        }
    }
    if (chords.items.len == 0) return;
    var tree = try bvh.Bvh.build(allocator, boxes.items);
    defer tree.deinit(allocator);
    var under: std.ArrayList(Under) = .empty;
    defer under.deinit(allocator);
    var ask: Ask = .{ .allocator = allocator, .body = body, .chords = chords.items, .thin = thin, .under = &under };
    for (body.edges.items, asked, 0..) |e, yes, i| {
        if (!yes or e.flags.tombstone or e.flags.degenerate) continue;
        for (lines.of(i)) |p| {
            ask.p = p;
            ask.edge = i;
            tree.query(.ofPoint(p), &ask, Ask.visit);
            if (ask.failed) return error.OutOfMemory;
        }
    }
    std.mem.sort(Under, under.items, {}, Under.lessThan);
    var from: usize = 0;
    while (from < under.items.len) {
        const k = under.items[from].chord;
        var to = from + 1;
        while (to < under.items.len and under.items[to].chord == k) to += 1;
        const chord = chords.items[k];
        try split(allocator, body, chord, chord.a, chord.b, under.items[from..to], places);
        from = to;
    }
}

const Ask = struct {
    allocator: std.mem.Allocator,
    body: *const Body,
    chords: []const Chord,
    under: *std.ArrayList(Under),
    thin: []const bool,
    p: Vec3 = undefined,
    edge: usize = undefined,
    failed: bool = false,

    fn visit(self: *Ask, k: u32) bool {
        const chord = self.chords[k];
        const edge = self.body.edge(types.EdgeIndex.of(chord.edge));
        const circle = self.body.geometry.curve(edge.curve).circle;
        if (@abs(vec.dot(vec.sub(self.p, circle.c), circle.normal())) > self.body.tol.zone) return true;
        const way = circle.r - vec.distance(self.p, circle.c);
        const keeps = self.thin[chord.edge] and self.thin[self.edge] and @abs(way) > self.body.tol.zone;
        if (!keeps and !(way > roundingOf(circle, self.p))) return true;
        const t = geometry.atOrAfter(circle.project(self.p), edge.t0);
        if (!(t > chord.t0 and t < chord.t1)) return true;
        const over = circle.eval(t);
        const gap: f64 = if (keeps) @abs(way) else 0;
        if (!(short(circle, chord.a, chord.b, .{ .chord = k, .t = t, .p = self.p, .gap = gap }) > 0)) return true;
        for ([2]types.VertexIndex{ edge.start, edge.end }) |v| if (edges.standsFor(circle, self.body.point(v), over, self.body.tol)) return true;
        self.under.append(self.allocator, .{ .chord = k, .t = t, .p = self.p, .gap = gap }) catch {
            self.failed = true;
            return false;
        };
        return true;
    }
};

fn roundingOf(circle: curves.Circle, p: Vec3) f64 {
    return canonical.roundingAt(vec.length(p) + circle.r);
}

/// How far `p` lies past the chord from `a` to `b` of `circle` on the arc's side, 0 for one on it
/// to rounding.
fn past(circle: curves.Circle, a: Vec3, b: Vec3, p: Vec3) f64 {
    const outward = vec.normalized(vec.cross(vec.sub(b, a), circle.normal())) orelse return 0;
    const far = vec.dot(vec.sub(p, a), outward);
    return if (far > roundingOf(circle, p)) far else 0;
}

/// By how much the chord from `a` to `b` comes too near the point of `u`, or takes too much of the way
/// to it; 0 where it does not.
fn short(circle: curves.Circle, a: Vec3, b: Vec3, u: Under) f64 {
    if (u.gap == 0) return past(circle, a, b, u.p);
    return @max(0, past(circle, a, b, circle.eval(u.t)) - walls.SHARE * u.gap);
}

/// Cuts the stretch from `a` to `b` above the point farthest past its chord, and either side alike
/// until no point is: what the first cuts leave below them asks for no place of its own.
fn split(allocator: std.mem.Allocator, body: *const Body, chord: Chord, a: Vec3, b: Vec3, under: []const Under, places: *std.ArrayList(Place)) error{OutOfMemory}!void {
    const circle = body.geometry.curve(body.edge(types.EdgeIndex.of(chord.edge)).curve).circle;
    var most: f64 = 0;
    var at: usize = 0;
    for (under, 0..) |u, i| {
        const far = short(circle, a, b, u);
        if (far > most) {
            most = far;
            at = i;
        }
    }
    if (most == 0) return;
    const t = under[at].t;
    const over = circle.eval(t);
    var before = at;
    while (before > 0 and under[before - 1].t == t) before -= 1;
    var after = at + 1;
    while (after < under.len and under[after].t == t) after += 1;
    try split(allocator, body, chord, a, over, under[0..before], places);
    try places.append(allocator, .{ .edge = chord.edge, .t = t, .p = over });
    try split(allocator, body, chord, over, b, under[after..], places);
}
