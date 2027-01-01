//! Rays and points against solids whose every distance is known in closed form: a region of a plane
//! bounded by lines and circles' arcs, extruded or turned about an axis, measured by its profile
//! alone. The rays go through what a cast reads by more than one face: corners, edges, along faces, and
//! a hair beside them; where they are clear of the boundary the crossings so far say whether they are
//! in the solid.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const talloc = @import("../test_alloc.zig");
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const transform = @import("../construct/transform.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const Body = @import("../topology/body.zig").Body;
const FaceIndex = @import("index.zig").FaceIndex;
const point_in_body = @import("point_in_body.zig");
const raycast = @import("raycast.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

const tol = Tolerance.fromZone(1e-5);
const PI = std.math.pi;
/// How many rays and points each solid is asked by in each frame.
const RAYS = 250;
const POINTS = 250;
/// How far off a special place a ray's or a point's end may lie, in zones: on it, within the zone and
/// past it.
const BESIDE = [_]f64{ 0, 0, 0, 0.3, 0.9, 1.1, 1.9, 2.5, 7 };
/// How far past the zone a place is clear of the boundary, and how far within it is on it, in zones:
/// past the rounding of a frame far out.
const CLEAR = 1.02;
const ON = 0.98;
/// The sides of the many-sided outline: past what a face's edges are searched in a tree from.
const SIDES = 40;
/// How long at most a ray's way through the boundary is, in zones, where it goes through square
/// enough to be read by that face alone.
const SQUARE_ZONES = 20;
/// How far past square to a ray's way a normal may be that says it goes the other way.
const SQUARE = 1e-9;
/// How many steps along a ray the boundary is looked for in, at most.
const STEPS = 4000;

/// A profile's piece from `a` to `b`, straight or the arc about `c` between them, the shorter way round
/// or, past half a turn, never.
const Piece = struct { a: Vec2, b: Vec2, arc: ?primitives.OutlineArc = null };

const Region = struct {
    pieces: [48]Piece = undefined,
    count: usize = 0,
    /// Turned about the y axis, along which a piece bounds nothing.
    turned: bool = false,

    fn ring(self: *Region, points: []const Vec2) void {
        for (points, 0..) |p, i| self.add(.{ .a = p, .b = points[(i + 1) % points.len] });
    }

    fn circle(self: *Region, c: Vec2, r: f64, ccw: bool) void {
        const a = Vec2{ c[0] + r, c[1] };
        const b = Vec2{ c[0] - r, c[1] };
        self.add(.{ .a = a, .b = b, .arc = .{ .c = c, .r = r, .ccw = ccw } });
        self.add(.{ .a = b, .b = a, .arc = .{ .c = c, .r = r, .ccw = ccw } });
    }

    fn add(self: *Region, piece: Piece) void {
        self.pieces[self.count] = piece;
        self.count += 1;
    }

    /// How far `p` is from the region's boundary, less than 0 inside: the parity of a level line's
    /// crossings.
    fn distance(self: *const Region, p: Vec2) f64 {
        var least = std.math.inf(f64);
        var inside = false;
        for (self.pieces[0..self.count]) |piece| {
            if (!self.turned or piece.arc != null or piece.a[0] != 0 or piece.b[0] != 0) least = @min(least, fromPiece(piece, p));
            // An arc is its chord and the cap between the two
            if ((piece.a[1] > p[1]) != (piece.b[1] > p[1])) {
                const s = (p[1] - piece.a[1]) / (piece.b[1] - piece.a[1]);
                if (piece.a[0] + s * (piece.b[0] - piece.a[0]) > p[0]) inside = !inside;
            }
            if (piece.arc) |arc| {
                const in_circle = std.math.hypot(p[0] - arc.c[0], p[1] - arc.c[1]) < arc.r;
                const along = vec.sub2(piece.b, piece.a);
                const side = vec.cross2(along, vec.sub2(p, piece.a));
                // On the chord's line as a hair over it, or right of it, as the level line takes its ends
                const right = side < 0 or (side == 0 and (along[0] < 0 or (along[0] == 0 and along[1] > 0)));
                if (in_circle and right == arc.ccw) inside = !inside;
            }
        }
        return if (inside) -least else least;
    }
};

fn fromPiece(piece: Piece, p: Vec2) f64 {
    const ends = @min(vec.distance2(p, piece.a), vec.distance2(p, piece.b));
    const along = vec.sub2(piece.b, piece.a);
    const arc = piece.arc orelse {
        const t = vec.dot2(vec.sub2(p, piece.a), along) / vec.dot2(along, along);
        if (t <= 0 or t >= 1) return ends;
        return @abs(vec.cross2(along, vec.sub2(p, piece.a))) / vec.length2(along);
    };
    const off = vec.sub2(p, arc.c);
    const r = vec.length2(off);
    if (r == 0) return arc.r;
    const on = Vec2{ arc.c[0] + off[0] * arc.r / r, arc.c[1] + off[1] * arc.r / r };
    // On the arc's side of its chord, or on its circle where the chord is its diameter
    return if ((vec.cross2(along, vec.sub2(on, piece.a)) < 0) == arc.ccw) @abs(r - arc.r) else ends;
}

/// A region extruded along z from 0 to `height`, or turned whole about the y axis.
const Solid = struct {
    region: Region,
    height: ?f64,

    fn distance(self: *const Solid, p: Vec3) f64 {
        const height = self.height orelse return self.region.distance(.{ std.math.hypot(p[0], p[2]), p[1] });
        const flat = self.region.distance(.{ p[0], p[1] });
        const up = @max(-p[2], p[2] - height);
        if (flat > 0 or up > 0) return std.math.hypot(@max(flat, 0), @max(up, 0));
        return @max(flat, up);
    }

    /// How far `p`, on the boundary, is from any edge at least: the profile's corners and where its
    /// circles are split, swept, the rims of an extrusion's ends, and the half planes a turned face's
    /// seams lie in.
    fn fromEdges(self: *const Solid, p: Vec3) f64 {
        const q: Vec2 = if (self.height == null) .{ std.math.hypot(p[0], p[2]), p[1] } else .{ p[0], p[1] };
        var least = std.math.inf(f64);
        for (self.region.pieces[0..self.region.count]) |piece| {
            least = @min(least, vec.distance2(q, piece.a));
            // A latitude may part a turned arc where it is widest and where it is highest
            if (self.region.turned) if (piece.arc) |arc| {
                least = @min(least, @min(@abs(q[0] - arc.c[0]), @abs(q[1] - arc.c[1])));
            };
        }
        const height = self.height orelse return @min(least, @abs(p[2]));
        return @min(least, @max(@abs(self.region.distance(q)), @min(@abs(p[2]), @abs(p[2] - height))));
    }

    fn make(self: *const Solid, diag: *Diagnostics) !Body {
        const a = talloc.allocator();
        var edges: [48]primitives.OutlineEdge = undefined;
        var outlines: [4][]const primitives.OutlineEdge = undefined;
        var loops: usize = 0;
        var start: usize = 0;
        for (self.region.pieces[0..self.region.count], 0..) |piece, i| {
            edges[i] = .{ .a = piece.a, .b = piece.b, .arc = piece.arc };
            if (std.meta.eql(piece.b, self.region.pieces[start].a)) {
                outlines[loops] = edges[start .. i + 1];
                loops += 1;
                start = i + 1;
            }
        }
        var sheet = try primitives.outlines(a, tol, outlines[0..loops], diag);
        defer sheet.deinit();
        return if (self.height) |h| sweep.extrude(a, &sheet, .{ 0, 0, h }, .{}, diag) else sweep.revolve(a, &sheet, vec.ZERO3, vec.Y3, 2 * PI, .{}, diag);
    }
};

/// Where along the ray between `lo` and `hi` the solid's boundary is passed.
fn crossingOf(solid: *const Solid, from: Vec3, dir: Vec3, lo: f64, hi: f64) f64 {
    const starts_in = solid.distance(vec.addScaled(from, dir, lo)) < 0;
    var a = lo;
    var b = hi;
    for (0..80) |_| {
        const t = a + (b - a) / 2;
        if ((solid.distance(vec.addScaled(from, dir, t)) < 0) == starts_in) a = t else b = t;
    }
    return a;
}

const Kind = enum { block, step, holed, many, bar, slotted, ball, ring, cone, groove, tube };

fn solidOf(kind: Kind) Solid {
    const turned = switch (kind) {
        .block, .step, .holed, .many, .bar, .slotted => false,
        .ball, .ring, .cone, .groove, .tube => true,
    };
    var region: Region = .{ .turned = turned };
    switch (kind) {
        .block => region.ring(&.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 0, 1 } }),
        .step => region.ring(&.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 }, .{ 1, 2 }, .{ 0, 2 } }),
        .holed => {
            region.ring(&.{ .{ -1, -1 }, .{ 2, -1 }, .{ 2, 1 }, .{ -1, 1 } });
            region.circle(.{ 0.5, 0 }, 0.6, false);
        },
        .many => for (0..SIDES) |i| {
            const step = 2 * PI / @as(f64, SIDES);
            const from = step * @as(f64, @floatFromInt(i));
            const to = step * @as(f64, @floatFromInt((i + 1) % SIDES));
            region.add(.{ .a = .{ @cos(from), @sin(from) }, .b = .{ @cos(to), @sin(to) } });
        },
        .bar => region.circle(.{ 0.3, 0.2 }, 1, true),
        .slotted => region.ring(&.{ .{ 0, 0 }, .{ 3, 0 }, .{ 3, 1 }, .{ 2, 1 }, .{ 2, 0.5 }, .{ 1, 0.5 }, .{ 1, 1 }, .{ 0, 1 } }),
        .ball => {
            region.add(.{ .a = .{ 0, -1 }, .b = .{ 0, 1 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } });
            region.add(.{ .a = .{ 0, 1 }, .b = .{ 0, -1 } });
        },
        .ring => region.circle(.{ 2, 0 }, 0.7, true),
        .cone => region.ring(&.{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 2 } }),
        .groove => region.ring(&.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1.5, 1 }, .{ 1, 0.4 }, .{ 0.5, 1 }, .{ 0, 1 } }),
        .tube => region.ring(&.{ .{ 1, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 } }),
    }
    return .{ .region = region, .height = if (turned) null else 1.5 };
}

const Draw = struct {
    random: std.Random,
    body: *const Body,

    /// A place of the body: a corner, one of an edge, between two of one face, or about it, a few zones
    /// off or none.
    fn place(self: Draw) Vec3 {
        const pick = struct {
            fn corner(d: Draw) Vec3 {
                const e = &d.body.edges.items[@intCast(d.random.uintLessThan(u64, d.body.edges.items.len))];
                return d.body.point(e.start);
            }
            fn edge(d: Draw) Vec3 {
                const e = &d.body.edges.items[@intCast(d.random.uintLessThan(u64, d.body.edges.items.len))];
                return d.body.geometry.curve(e.curve).eval(e.t0 + (e.t1 - e.t0) * if (d.random.boolean()) 0.5 else d.random.float(f64));
            }
        };
        var p = switch (self.random.uintLessThan(u32, 4)) {
            0 => pick.corner(self),
            1 => pick.edge(self),
            2 => vec.lerp(pick.corner(self), pick.edge(self), self.random.float(f64)),
            else => Vec3{ 3 * self.random.float(f64) - 1, 3 * self.random.float(f64) - 1, 3 * self.random.float(f64) - 1 },
        };
        for (&p) |*c| {
            const sign: f64 = if (self.random.boolean()) 1 else -1;
            c.* += sign * tol.zone * BESIDE[@intCast(self.random.uintLessThan(u64, BESIDE.len))];
        }
        return p;
    }
};

/// A stretch of a ray clear of the boundary.
const Stretch = struct { from: f64, to: f64, inside: bool };

/// The stretches of the segment from `from` along the unit `dir` for `length` that are clear of the
/// boundary, in order, by steps no longer than how far off the boundary is; and how far along they
/// were looked for, a ray long beside the boundary being left after `STEPS`.
fn clearOf(solid: *const Solid, from: Vec3, dir: Vec3, length: f64, out: *std.ArrayList(Stretch)) !f64 {
    var t: f64 = 0;
    var start: ?f64 = null;
    var inside = false;
    for (0..STEPS) |_| {
        const d = solid.distance(vec.addScaled(from, dir, @min(t, length)));
        const clear = @abs(d) > CLEAR * tol.zone;
        if (start != null and (!clear or (d < 0) != inside or t >= length)) {
            const to = @min(t, length);
            if (to > start.?) try out.append(talloc.allocator(), .{ .from = start.?, .to = to, .inside = inside });
            start = null;
        }
        if (t >= length) return length;
        if (clear and start == null) {
            start = t;
            inside = d < 0;
        }
        t += @max(@abs(d) - CLEAR * tol.zone, tol.zone / 20);
    }
    return t;
}

test "ray cast: through corners and edges, along faces and a hair beside them, a ray is in the solid wherever its profile says so, its places on the boundary, and goes in and out by turns, the same back" {
    talloc.begin();
    defer talloc.end();
    const out = mat.Affine.translate(.{ 3e3, -2e3, 1e3 }).compose(&mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 2.1));
    for (std.enums.values(Kind)) |kind| for ([_]mat.Affine{ .identity, .scaleBy(.{ -1, 1, 1 }), out }, 0..) |move, m| {
        const solid = solidOf(kind);
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var drawn = try solid.make(&diag);
        defer drawn.deinit();
        var body = try transform.transform(talloc.allocator(), &drawn, &move, .{}, &diag);
        defer body.deinit();
        var index = try FaceIndex.build(talloc.allocator(), &body, &diag);
        defer index.deinit(talloc.allocator());
        var prng = std.Random.DefaultPrng.init(0x7a11 + 31 * @as(u64, @backingInt(kind)) + m);
        const draw: Draw = .{ .random = prng.random(), .body = &drawn };
        // The rounding of a place far out, by a shallow way in
        const place_error: f64 = if (m == 2) 1e-8 else 1e-11;
        for (0..RAYS) |k| {
            var a = draw.place();
            var b = draw.place();
            const way = vec.normalized(vec.sub(b, a)) orelse continue;
            if (vec.distance(a, b) < 100 * tol.zone) continue;
            if (draw.random.uintLessThan(u32, 3) > 0) a = vec.addScaled(a, way, -6);
            if (draw.random.uintLessThan(u32, 3) > 0) b = vec.addScaled(b, way, 6);
            const length = vec.distance(a, b);
            const way_on = vec.normalized(vec.sub(b, a)).?;
            const hits = try raycast.cast(talloc.allocator(), &body, &index, move.point(a), move.point(b), .{}, &diag);
            defer talloc.allocator().free(hits);
            errdefer std.debug.print("{t}, move {d}, ray {d}: {any} to {any}, {any}\n", .{ kind, m, k, a, b, hits });
            var stretches: std.ArrayList(Stretch) = .empty;
            defer stretches.deinit(talloc.allocator());
            const seen = try clearOf(&solid, a, way_on, length, &stretches);
            // A ray that starts on the boundary may be given an entry there or not
            const first = solid.distance(a);
            var inside: i32 = if (@abs(first) >= CLEAR * tol.zone) @intFromBool(first < 0) else if (hits.len > 0) @intFromBool(hits[0].crossing < 0) else if (stretches.items.len > 0) @intFromBool(stretches.items[0].inside) else 0;
            for (hits, 0..) |hit, i| {
                errdefer std.debug.print("hit {d}\n", .{i});
                // On the boundary, so not where the ray begins clear of it
                try testing.expect(@abs(solid.distance(vec.addScaled(a, way_on, hit.t))) <= CLEAR * tol.zone);
                // At one place with the one before or past the zone of it
                const pair_before = i > 0 and hit.t == hits[i - 1].t;
                if (i > 0 and !pair_before) try testing.expect(hit.t - hits[i - 1].t > tol.zone);
                // In against the face's normal and out with it, where it is no touch
                if (pair_before or (i + 1 < hits.len and hits[i + 1].t == hit.t)) continue;
                const way_moved = vec.normalized(vec.sub(move.point(b), move.point(a))).?;
                try testing.expect(vec.dot(hit.normal, way_moved) * @as(f64, @floatFromInt(hit.crossing)) <= SQUARE);
            }
            {
                // The way back is the same way
                const back = try raycast.cast(talloc.allocator(), &body, &index, move.point(b), move.point(a), .{}, &diag);
                defer talloc.allocator().free(back);
                errdefer std.debug.print("back {any}\n", .{back});
                try testing.expectEqual(hits.len, back.len);
                for (hits, 0..) |hit, i| try testing.expectEqual(-hit.crossing, back[back.len - 1 - i].crossing);
            }
            var h: usize = 0;
            for (stretches.items) |stretch| {
                errdefer std.debug.print("at {any}\n", .{stretch});
                while (h < hits.len and hits[h].t < (stretch.from + stretch.to) / 2) : (h += 1) {
                    // Each on the boundary, and the other way from the one before
                    try testing.expect(hits[h].t <= stretch.from + tol.zone);
                    inside += hits[h].crossing;
                    try testing.expect(inside == 0 or inside == 1);
                }
                try testing.expectEqual(@intFromBool(stretch.inside), inside);
                if (h < hits.len and hits[h].t < seen) try testing.expect(hits[h].t >= stretch.to - tol.zone);
            }
            for (hits[h..]) |hit| {
                inside += hit.crossing;
                try testing.expect(inside == 0 or inside == 1);
            }
            if (stretches.items.len > 1) for (stretches.items[1..], stretches.items[0 .. stretches.items.len - 1]) |after, before| {
                if (after.inside == before.inside or after.from - before.to > SQUARE_ZONES * tol.zone) continue;
                const at = crossingOf(&solid, a, way_on, before.to, after.from);
                if (solid.fromEdges(vec.addScaled(a, way_on, at)) < 2 * SQUARE_ZONES * tol.zone) continue;
                // Through one face alone: one hit, where the profile says
                var held: usize = 0;
                for (hits) |hit| if (hit.t > before.to - tol.zone and hit.t < after.from + tol.zone) {
                    held += 1;
                    errdefer std.debug.print("{d} off {d}, {d} zones from an edge\n", .{ hit.t - at, at, solid.fromEdges(vec.addScaled(a, way_on, at)) / tol.zone });
                    try testing.expectApproxEqAbs(at, hit.t, place_error);
                    try testing.expectEqual(after.inside, hit.crossing > 0);
                };
                try testing.expectEqual(1, held);
            };
        }
    };
}

test "containment: a point at a corner, an edge, a face or about one, a few zones off or none, is in the solid, on its boundary or out of it as its profile says" {
    talloc.begin();
    defer talloc.end();
    const out = mat.Affine.translate(.{ 3e3, -2e3, 1e3 }).compose(&mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 2.1));
    for (std.enums.values(Kind)) |kind| for ([_]mat.Affine{ .identity, .scaleBy(.{ -1, 1, 1 }), out }, 0..) |move, m| {
        const solid = solidOf(kind);
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var drawn = try solid.make(&diag);
        defer drawn.deinit();
        var body = try transform.transform(talloc.allocator(), &drawn, &move, .{}, &diag);
        defer body.deinit();
        var index = try FaceIndex.build(talloc.allocator(), &body, &diag);
        defer index.deinit(talloc.allocator());
        var prng = std.Random.DefaultPrng.init(0x9b0c + 31 * @as(u64, @backingInt(kind)) + m);
        const draw: Draw = .{ .random = prng.random(), .body = &drawn };
        for (0..POINTS) |k| {
            const p = draw.place();
            const d = solid.distance(p);
            const place = try point_in_body.classify(talloc.allocator(), &body, &index, move.point(p), .{}, &diag);
            errdefer std.debug.print("{t}, move {d}, point {d}: {any}, {d} zones off: {t}\n", .{ kind, m, k, p, d / tol.zone, place });
            if (@abs(d) <= ON * tol.zone) try testing.expectEqual(.boundary, place) else if (@abs(d) >= CLEAR * tol.zone) try testing.expectEqual(if (d < 0) point_in_body.Place.inside else .outside, place);
        }
    };
}
