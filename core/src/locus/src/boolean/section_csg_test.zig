//! Plane sections of random solids, judged by the solids' own description, which knows no edge,
//! no seam and no tolerance: a sheet of random discs and rectangles joined and cut, extruded or
//! turned about an axis, whose distance is worked out from the numbers it was drawn by. Each solid is
//! built four times, its seams in four places, and stood, turned, mirrored and moved far, sliced
//! beside its corners, its arcs' turns and its crowns, by up to a few zones and by many. Every
//! slice is a valid sheet or a refusal known to be one (`mayRefuse`), no point of it more than
//! `WRONG` zones off the solid, and the four end alike with one area (D7: a seam decides nothing;
//! the review of 2026-12-25, which found three ways the slices of turned solids came out empty that
//! no other test asked, and the one of 2026-12-26, which found two more: a ring's rim with a corner
//! on it, and a hole a hair wide). More stands lean past where every face is known to be cut along
//! its axis or across it; there one place's slice may be made and another's `not_implemented`.
//!
//! `-Dslice-seeds=N` draws N solids of each kind; the ones that caught something (`CAUGHT`) are
//! asked in every run.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Affine = @import("../math/mat.zig").Affine;
const tolerance = @import("../tolerance.zig");
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const transform = @import("../construct/transform.zig");
const mass = @import("../measure/mass.zig");
const sketch_boolean = @import("../sketch/boolean.zig");
const sketch_query = @import("../sketch/query.zig");
const test_helpers = @import("../test_helpers.zig");
const section = @import("section.zig");
const Diagnostics = diagnostics.Diagnostics;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const PI = std.math.pi;

const tol = tolerance.Tolerance.fromZone(1e-5);
/// How many solids of each kind are drawn (`-Dslice-seeds`).
const SEEDS: u32 = @import("test_paths").slice_seeds;
/// The solids that caught something, asked whatever `SEEDS` is.
const CAUGHT = [_]struct { Kind, u64 }{
    // A lens's pole was no rim of its face: empty
    .{ .lens, 10 },
    .{ .lens, 12 },
    // A ball's highest point between two faces' ends, by rounding: at its pole, and at a latitude
    // of one that lies
    .{ .turned, 1 },
    .{ .turned, 2 },
    .{ .turned_lying, 11 },
    .{ .turned_lying, 88 },
    // A ring's highest point put wrong, its axis along the plane's normal to rounding: empty
    .{ .ring, 198 },
    .{ .lens, 118 },
    // A rim drawn twice, the bump over the plane that its strand started in taken for two
    .{ .ring, 381 },
    // An open strand's last stretch read as a closed one's: refused
    .{ .turned_lying, 248 },
    // A ring's other circle taken for drawn, its rim half in the plane: its hole filled
    .{ .pinched, 1100 },
    .{ .pinched, 1120 },
    // The way round a hole a hair wide told about its trace's centre: the rest of the turn
    .{ .hair, 24 },
    .{ .hair, 36 },
};
/// How often each solid is stood and sliced, and how often more leaning by up to `FAR_LEAN` zones
/// over its size, where it is the zone over some face or not.
const STANDS = 4;
const FAR_STANDS = 2;
const FAR_LEAN: f64 = 1.1;
/// Up to how many zones over its size a solid leans and is known to be cut along its axis or across
/// it: no face of it is three times its size.
const NEAR_LEAN: f64 = 1.0 / 3.0;
/// The least radius of a hair wide hole: past the minimum feature size.
const LEAST_HOLE: f64 = 3e-5;
/// How many places each solid's seams are in, a build of it for each.
const PLACES = 4;
/// The most shapes a sheet is made of.
const MAX_SHAPES = 6;
/// How far off a point of a slice may be on the wrong side of the solid's surface, in zones: the
/// zone, and what a part-turned ring's end arcs, their turns on the plane, still add.
const WRONG: f64 = 1.5;
/// How far from a feature of the solid it is sliced, in zones.
const BESIDE = [_]f64{ 0, 0.3, 0.9, 0.99, 1.01, 1.1, 1.5, 2.5, 6, 40, 500 };
/// How many points are asked: anywhere, beside each edge of the slice, and beside each edge of the
/// solid that comes near the plane.
const POINTS = 40;
const EDGE_POINTS = 6;
const NEAR: f64 = 100 * 1e-5;
/// How much the areas of one slice may differ by its seams' places and its frame: over its size,
/// and over the length of its outline.
const AREA_SLACK: f64 = 1e-7;
const LENGTH_SLACK: f64 = 1e-6;
/// How far apart, over the largest, the volumes of the four builds may be.
const VOLUME_SLACK: f64 = 1e-6;
const FAR: Vec3 = .{ 3e3, -1e3, 0 };

/// A solid's kind: a sheet extruded and lying or standing, or a plate tilted; turned about its axis
/// and standing or lying, a ball or block about it, a ring beside it, or a disc across it, a lens's
/// or an apple's.
/// A ring squared off with a rectangle only touching its rim's corner, and one whose hole is a hair
/// wide.
const Kind = enum { lying, standing, plate, turned, turned_lying, ring, lens, pinched, hair };

/// A disc of radius `s[0]`, or a rectangle of half sides `s` turned by `t`, about `c`.
const Shape = struct {
    disc: bool,
    c: Vec2,
    s: Vec2,
    t: f64 = 0,

    /// Negative in it, never farther than its rim is.
    fn off(self: *const Shape, p: Vec2) f64 {
        const d = vec.sub2(p, self.c);
        if (self.disc) return vec.length2(d) - self.s[0];
        const q = turn2(d, -self.t);
        return @max(@abs(q[0]) - self.s[0], @abs(q[1]) - self.s[1]);
    }

    /// It as a sheet, all turned by `by` about the origin.
    fn build(self: *const Shape, by: f64, diag: *Diagnostics) !Body {
        const a = talloc.allocator();
        var own = if (self.disc) try primitives.circle(a, tol, self.s[0], diag) else try primitives.square(a, tol, 2 * self.s[0], 2 * self.s[1], true, diag);
        defer own.deinit();
        const at = turn2(self.c, by);
        // A disc's seam is to +x of its centre however it is turned
        const place = Affine.translate(.{ at[0], at[1], 0 }).compose(&Affine.rotate(vec.Z3, if (self.disc) 0 else self.t + by));
        return transform.transform(a, &own, &place, .{}, diag);
    }
};

const Model = struct {
    shapes: [MAX_SHAPES]Shape = undefined,
    /// Whether each is joined to those before it, or cut from them.
    joined: [MAX_SHAPES]bool = undefined,
    n: usize = 0,
    /// How much it is turned about y, or how high it is extruded.
    turn: f64 = 0,
    high: f64 = 0,
    /// How far from the origin the sheet reaches.
    reach: f64 = 0,

    fn add(self: *Model, joined: bool, shape: Shape) void {
        self.shapes[self.n] = shape;
        self.joined[self.n] = joined;
        self.n += 1;
        if (joined) self.reach = @max(self.reach, vec.length2(shape.c) + if (shape.disc) shape.s[0] else vec.length2(shape.s));
    }

    fn size(self: *const Model) f64 {
        return self.reach + self.high;
    }

    fn sheetOff(self: *const Model, p: Vec2) f64 {
        var d = self.shapes[0].off(p);
        for (self.shapes[1..self.n], self.joined[1..self.n]) |*shape, joined| d = if (joined) @min(d, shape.off(p)) else @max(d, -shape.off(p));
        return d;
    }

    /// Negative in the solid, never farther than its surface is.
    fn off(self: *const Model, p: Vec3) f64 {
        if (self.turn == 0) return @max(self.sheetOff(.{ p[0], p[1] }), @max(-p[2], p[2] - self.high));
        const rho = std.math.hypot(p[0], p[2]);
        const in = self.sheetOff(.{ rho, p[1] });
        if (self.turn == 2 * PI) return in;
        const u = @mod(std.math.atan2(-p[2], p[0]), 2 * PI);
        const near = @min(@min(u, 2 * PI - u), @abs(u - self.turn));
        const wall = if (near >= PI / 2.0) rho else rho * @sin(near);
        return @max(in, if (u < self.turn) -wall else wall);
    }

    /// The solid, its sheet made turned by `by` and turned back: its seams to -`by` of its arcs'
    /// centres.
    fn build(self: *const Model, by: f64, diag: *Diagnostics) !Body {
        const a = talloc.allocator();
        var sheet = try self.shapes[0].build(by, diag);
        defer sheet.deinit();
        for (self.shapes[1..self.n], self.joined[1..self.n]) |*shape, joined| try combine(&sheet, shape, by, joined, diag);
        if (self.turn != 0) {
            // What is on the axis' other side
            const wide = 3 * self.reach + 1;
            try combine(&sheet, &.{ .disc = false, .c = .{ -wide, 0 }, .s = .{ wide, wide } }, by, false, diag);
        }
        const back = Affine.rotate(vec.Z3, -by);
        var own = try transform.transform(a, &sheet, &back, .{}, diag);
        defer own.deinit();
        return if (self.turn == 0) sweep.extrude(a, &own, .{ 0, 0, self.high }, .{}, diag) else sweep.revolve(a, &own, vec.ZERO3, vec.Y3, self.turn, .{}, diag);
    }

    fn combine(sheet: *Body, shape: *const Shape, by: f64, joined: bool, diag: *Diagnostics) !void {
        var other = try shape.build(by, diag);
        defer other.deinit();
        const next = try sketch_boolean.boolean(talloc.allocator(), &.{ sheet, &other }, if (joined) .@"union" else .difference, .{}, diag);
        sheet.deinit();
        sheet.* = next;
    }
};

/// Whether a slice of `kind`, leaning past `NEAR_LEAN` or not (`far`), may be refused with `code`:
/// for features, or the slice's own strips, nearer than the minimum feature size, and for a
/// distance at the zone to rounding; where the 2D overlay's cuts do not settle, a strip between two
/// curves the zone apart; and for a trace that is neither a line nor a circle, a tilted plate's
/// holes' alone and of what leans too far.
fn mayRefuse(kind: Kind, far: bool, code: diagnostics.Code) bool {
    return switch (code) {
        .below_feature_size, .at_tolerance, .limit_exceeded => true,
        .not_implemented => far or kind == .plate,
        else => false,
    };
}

/// How a slice ended: refused, or its area and its outline's length.
const Ended = struct {
    code: ?diagnostics.Code = null,
    area: f64 = 0,
    length: f64 = 0,

    fn like(self: Ended, other: Ended, size: f64) bool {
        if (self.code != null or other.code != null) return self.code == other.code;
        return @abs(self.area - other.area) <= AREA_SLACK * size + LENGTH_SLACK * @max(self.length, other.length);
    }
};

fn turn2(p: Vec2, by: f64) Vec2 {
    return .{ p[0] * @cos(by) - p[1] * @sin(by), p[0] * @sin(by) + p[1] * @cos(by) };
}

fn pick(rnd: std.Random, comptime list: []const f64) f64 {
    return list[rnd.uintLessThan(usize, list.len)];
}

fn between(rnd: std.Random, a: f64, b: f64) f64 {
    return a + (b - a) * rnd.float(f64);
}

/// A length from `a` to `b`, each size as likely.
fn sized(rnd: std.Random, a: f64, b: f64) f64 {
    return @exp(between(rnd, @log(a), @log(b)));
}

fn either(rnd: std.Random) f64 {
    return if (rnd.boolean()) 1 else -1;
}

/// A point of a shape's rim, at any angle or beside its highest, lowest or farthest point.
fn rimPoint(rnd: std.Random, shape: *const Shape) Vec2 {
    const t = if (rnd.uintLessThan(u8, 3) == 0) between(rnd, 0, 2 * PI) else pick(rnd, &.{ 0, PI / 2.0, PI, -PI / 2.0 }) + sized(rnd, 1e-5, 0.1) * either(rnd);
    const k: f64 = if (shape.disc) 1 else 1 / @max(@abs(@cos(t)), @abs(@sin(t)));
    return vec.add2(shape.c, turn2(.{ @cos(t) * k * shape.s[0], @sin(t) * k * shape.s[1] }, shape.t));
}

fn drawn(kind: Kind, rnd: std.Random) Model {
    var m: Model = .{};
    const r = sized(rnd, 0.3, 40);
    const about: Shape = .{ .disc = true, .c = .{ 0, 0 }, .s = .{ r, r } };
    m.add(true, switch (kind) {
        .lying, .standing => if (rnd.boolean()) about else .{ .disc = true, .c = .{ r * between(rnd, -1, 1), r * between(rnd, -1, 1) }, .s = .{ r, r } },
        .turned, .turned_lying => if (rnd.uintLessThan(u8, 3) > 0) about else .{ .disc = false, .c = .{ 0, 0 }, .s = .{ r * between(rnd, 0.3, 1), r * between(rnd, 0.1, 1) } },
        .ring => .{ .disc = true, .c = .{ r * (1 + sized(rnd, 1e-3, 20)), 0 }, .s = .{ r, r } },
        .lens => .{ .disc = true, .c = .{ r * between(rnd, -0.8, 0.98), 0 }, .s = .{ r, r } },
        .plate => .{ .disc = false, .c = .{ 0, 0 }, .s = .{ r, r * between(rnd, 0.1, 1) } },
        .pinched => .{ .disc = true, .c = .{ r * between(rnd, 1.1, 4), 0 }, .s = .{ r, r } },
        .hair => .{ .disc = true, .c = .{ r + @max(r * sized(rnd, 1e-5, 1e-2), LEAST_HOLE), 0 }, .s = .{ r, r } },
    });
    if (kind == .pinched) touched(&m, rnd);
    if (kind == .pinched or kind == .hair) {
        m.turn = if (rnd.boolean()) 2 * PI else between(rnd, 0.3, 6.2);
        return m;
    }
    for (0..1 + rnd.uintLessThan(usize, MAX_SHAPES - 1)) |_| {
        const on = m.shapes[rnd.uintLessThan(usize, m.n)];
        const at = rimPoint(rnd, &on);
        const s = r * sized(rnd, 1e-3, 0.8);
        const joined = rnd.uintLessThan(u8, 3) == 0;
        if (kind == .turned_lying) {
            // Lying, a ball, a cylinder and a level wall have a line or a circle for a trace: about
            // the axis alone
            const c = Vec2{ 0, r * between(rnd, -1, 1) };
            const small = r * between(rnd, 0.1, 1);
            m.add(joined, if (rnd.boolean()) .{ .disc = false, .c = c, .s = .{ small, r * sized(rnd, 1e-3, 0.6) } } else .{ .disc = true, .c = c, .s = .{ small, small } });
            continue;
        }
        const near = r * sized(rnd, 1e-4, 0.5) * either(rnd);
        m.add(joined, switch (rnd.uintLessThan(u8, 6)) {
            // About the same centre: a bore, a thin step; at the rim: a bite, a corner or a slot
            0 => .{ .disc = true, .c = on.c, .s = @splat(@max(0.02 * r, on.s[0] + near)) },
            1, 2 => .{ .disc = true, .c = at, .s = .{ s, s } },
            3, 4 => .{ .disc = false, .c = vec.add2(at, .{ s * pick(rnd, &.{ 0, 1, -1 }), s * pick(rnd, &.{ 0, 1, -1 }) }), .s = .{ s, s * sized(rnd, 0.1, 10) }, .t = if (rnd.boolean()) 0 else between(rnd, 0, 3) },
            else => .{ .disc = false, .c = at, .s = .{ s, sized(rnd, 3e-5, 1e-2) }, .t = if (rnd.boolean()) 0 else PI / 2.0 },
        });
    }
    switch (kind) {
        .lying, .standing, .plate => m.high = m.reach * sized(rnd, 1e-2, 2),
        .pinched, .hair => unreachable,
        .turned, .turned_lying, .ring, .lens => m.turn = if (rnd.boolean()) 2 * PI else if (rnd.uintLessThan(u8, 3) == 0) sized(rnd, 0.02, 0.5) else between(rnd, 0.3, 6.2),
    }
    return m;
}

/// `m`'s disc cut off along a chord, and a rectangle outside it with a corner at one of the chord's
/// ends, the two touching there alone.
fn touched(m: *Model, rnd: std.Random) void {
    const c = m.shapes[0].c;
    const r = m.shapes[0].s[0];
    const from = between(rnd, 0, 2 * PI);
    // Half the angle at the centre of the part the chord takes off, which goes from `from` round
    const half = between(rnd, 0.3, 2.2);
    const middle = from + half;
    m.add(false, .{ .disc = false, .c = vec.add2(c, turn2(.{ r * @cos(half) + 3 * r, 0 }, middle)), .s = .{ 3 * r, 3 * r }, .t = middle });
    // What is left lies at the corner between the chord, back along the turn, and the rim: the
    // rectangle's diagonal the other way from its middle
    const inward = middle + PI / 2.0 + (PI - half) / 2;
    const s = r * sized(rnd, 0.05, 0.8);
    m.add(true, .{ .disc = false, .c = vec.add2(vec.add2(c, turn2(.{ r, 0 }, from)), turn2(.{ -s * @sqrt(2.0), 0 }, inward)), .s = .{ s, s }, .t = inward + PI / 4.0 });
}

/// How the solid stands: its axis along the plane or across it, exactly or leaning by `most` zones
/// over its size at the most, where within `NEAR_LEAN` its faces' traces are lines and circles; a
/// plate by any slope.
fn stood(kind: Kind, m: *const Model, most: f64, rnd: std.Random) Affine {
    const small = if (rnd.boolean()) 0 else tol.zone * most / m.size() * rnd.float(f64);
    const lean = Affine.rotate(vec.Z3, between(rnd, 0, 6)).compose(&Affine.rotate(vec.X3, small)).compose(&Affine.rotate(vec.Z3, between(rnd, 0, 6)));
    const over = lean.compose(&if (rnd.boolean()) Affine.rotate(vec.X3, PI) else Affine.identity);
    const up = Affine.rotate(vec.X3, PI / 2.0);
    return switch (kind) {
        .standing => over,
        .turned, .ring, .lens, .pinched, .hair => over.compose(&up),
        .turned_lying => over.compose(&Affine.rotate(vec.Y3, between(rnd, 0, 6))),
        .lying => lean.compose(&up).compose(&Affine.rotate(vec.Z3, if (rnd.boolean()) pick(rnd, &.{ 0, PI / 2.0, PI, -PI / 2.0 }) else between(rnd, 0, 2 * PI))),
        .plate => Affine.rotate(vec.Z3, between(rnd, 0, 6)).compose(&Affine.rotate(vec.X3, pick(rnd, &.{ 0.011, 0.0145, 0.03, 0.2, 1, PI / 2.0 }))).compose(&Affine.rotate(vec.Z3, between(rnd, 0, 6))),
    };
}

/// A height a feature of `body` stands at: a vertex, an arc's turn, or a round face's own crown.
fn featureHeight(body: *const Body, rnd: std.Random) !f64 {
    const a = talloc.allocator();
    var heights: std.ArrayList(f64) = .empty;
    defer heights.deinit(a);
    const g = &body.geometry;
    for (body.vertices.items) |v| {
        if (!v.tombstone) try heights.append(a, g.point(v.point)[2]);
    }
    for (body.edges.items) |e| {
        if (e.flags.tombstone or e.flags.degenerate or e.curve.kind != .circle) continue;
        const c = g.curve(e.curve).circle;
        const k = c.r * std.math.hypot(c.x[2], c.y[2]);
        try heights.appendSlice(a, &.{ c.c[2] + k, c.c[2] - k });
    }
    for (body.faces.items) |f| {
        if (f.flags.tombstone or f.surface.kind == .plane) continue;
        const at, const r = switch (g.surface(f.surface)) {
            .sphere => |s| .{ s.frame.origin[2], s.r },
            .torus => |s| .{ s.frame.origin[2], s.minor },
            .cylinder => |s| .{ s.frame.origin[2], if (@abs(s.frame.z[2]) < 0.1) s.r else continue },
            .plane, .cone, .extrusion, .revolution, .nurbs => continue,
        };
        try heights.appendSlice(a, &.{ at + r, at - r });
    }
    return heights.items[rnd.uintLessThan(usize, heights.items.len)];
}

/// Points of the plane asked on which side of a solid they are, and of its slice.
const Judge = struct {
    model: *const Model,
    /// From the plane's frame to the solid's.
    back: Affine,
    z: f64,
    cut: *const Body,
    diag: *Diagnostics,

    fn point(self: *const Judge, p: Vec2) !void {
        const d = self.model.off(self.back.point(.{ p[0], p[1], self.z }));
        if (@abs(d) <= WRONG * tol.zone) return;
        const in = !self.cut.isEmpty() and try sketch_query.contains(self.cut, p, 0, self.diag);
        errdefer std.debug.print("a point {d:.2} zones {s} the solid is {s} the slice: {d}, {d}\n", .{ @abs(d) / tol.zone, if (d < 0) "in" else "off", if (in) "in" else "not in", p[0], p[1] });
        try testing.expectEqual(d < 0, in);
    }
};

/// The slice of `solid`, `model` placed by `place`, at `z`: valid and judged (`Judge`), or refused.
fn judged(kind: Kind, model: *const Model, solid: *const Body, place: Affine, z: f64, far: bool, rnd: std.Random) !Ended {
    const a = talloc.allocator();
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    var moved = try transform.transform(a, solid, &place, .{}, &diag);
    defer moved.deinit();
    var cut = section.slice(a, &moved, z, .{}, &diag) catch |err| {
        const code = (diag.first() orelse return err).code;
        errdefer std.debug.print("refused {t}\n", .{code});
        try testing.expect(mayRefuse(kind, far, code));
        return .{ .code = code };
    };
    defer cut.deinit();
    try test_helpers.expectValid(&cut);
    var ended: Ended = .{ .area = if (cut.isEmpty()) 0 else try test_helpers.areaOf(&cut) };
    const judge: Judge = .{ .model = model, .back = place.inverse().?, .z = z, .cut = &cut, .diag = &diag };
    const middle = place.point(vec.ZERO3);
    const reach = model.size();
    for (0..POINTS) |_| try judge.point(.{ middle[0] + between(rnd, -reach, reach), middle[1] + between(rnd, -reach, reach) });
    for (cut.edges.items) |e| {
        if (e.flags.tombstone) continue;
        const curve = cut.geometry.curve(e.curve);
        for (0..EDGE_POINTS) |_| {
            const at = curve.sample(between(rnd, e.t0, e.t1));
            const along = vec.normalized(at.d1).?;
            const aside = sized(rnd, 1e-5, 1e-2) * either(rnd);
            try judge.point(.{ at.p[0] - along[1] * aside, at.p[1] + along[0] * aside });
        }
        ended.length += vec.length(curve.d1((e.t0 + e.t1) / 2)) * (e.t1 - e.t0);
    }
    for (moved.edges.items) |e| {
        if (e.flags.tombstone or e.flags.degenerate) continue;
        for (0..EDGE_POINTS) |_| {
            const p = moved.geometry.curve(e.curve).eval(between(rnd, e.t0, e.t1));
            if (@abs(p[2] - z) > NEAR) continue;
            const way = between(rnd, 0, 2 * PI);
            const aside = sized(rnd, 1e-5, 0.03 * reach);
            try judge.point(.{ p[0] + aside * @cos(way), p[1] + aside * @sin(way) });
        }
    }
    return ended;
}

/// Solid `seed` of `kind`, built with its seams in each place and sliced; how many slices hold
/// anything.
fn oracle(kind: Kind, seed: u64) !usize {
    var prng = std.Random.DefaultPrng.init(seed *% 0x9E3779B97F4A7C15 +% 31 * @as(u64, @backingInt(kind)));
    const rnd = prng.random();
    const model = drawn(kind, rnd);
    errdefer {
        std.debug.print("{t} {d}: turned {d}, high {d}\n", .{ kind, seed, model.turn, model.high });
        for (model.shapes[0..model.n], model.joined[0..model.n]) |s, joined| std.debug.print("  {s} {s} at {d}, {d} of {d}, {d} turned {d}\n", .{ if (joined) "join" else "cut", if (s.disc) "disc" else "rectangle", s.c[0], s.c[1], s.s[0], s.s[1], s.t });
    }
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids: [PLACES]?Body = @splat(null);
    defer for (&solids) |*solid| if (solid.*) |*s| s.deinit();
    var volumes: [PLACES]f64 = @splat(0);
    for (&solids, &volumes, 0..) |*solid, *volume, i| {
        // To +x of the centres; a hair from the crowns, or from the farthest points; anywhere, which
        // puts the arcs' centres a hair of rounding off the axis
        const by = switch (i) {
            0 => @as(f64, 0),
            1 => sized(rnd, 1e-6, 1e-2) + @as(f64, if (model.turn == 0) PI / 2.0 else 0),
            else => between(rnd, -1.4, 1.4),
        };
        // A sheet with a feature too small is refused; every place is asked, no one's word taken
        solid.* = model.build(by, &diag) catch {
            try testing.expect(diag.first() != null);
            continue;
        };
        volume.* = (try mass.mass(&solid.*.?, .{}, &diag)).volume;
    }
    // A ball turned from a half disc of one arc is made short, its seam behind the axis (find mh):
    // no section's to answer for
    const most = std.mem.max(f64, &volumes);
    for (&solids, volumes) |*solid, volume| {
        if (solid.* == null or volume >= most * (1 - VOLUME_SLACK)) continue;
        solid.*.?.deinit();
        solid.* = null;
    }
    const first = for (&solids) |*solid| {
        if (solid.*) |*s| break s;
    } else return 0;
    var held: usize = 0;
    for (0..STANDS + FAR_STANDS) |stand| {
        const far = stand >= STANDS;
        const base = stood(kind, &model, if (far) FAR_LEAN else NEAR_LEAN, rnd);
        const z = z: {
            var placed = try transform.transform(talloc.allocator(), first, &base, .{}, &diag);
            defer placed.deinit();
            break :z try featureHeight(&placed, rnd) + tol.zone * pick(rnd, &BESIDE) * either(rnd);
        };
        errdefer std.debug.print("stand {d}, at {d}\n", .{ stand, z });
        var want: ?Ended = null;
        for (&solids, 0..) |*solid, i| {
            const s = if (solid.*) |*s| s else continue;
            errdefer std.debug.print("seams' place and frame {d}\n", .{i});
            const frame = switch (i) {
                0 => Affine.identity,
                1 => Affine.rotate(vec.Z3, 2.1),
                2 => Affine.mirror(vec.X3),
                else => Affine.translate(FAR).compose(&Affine.rotate(vec.Z3, 0.7)),
            };
            const ended = try judged(kind, &model, s, frame.compose(&base), z, far, rnd);
            if (ended.area > 0) held += 1;
            errdefer std.debug.print("ended {any}, with its seams in the first place {any}\n", .{ ended, want });
            // Leaning by the zone over one face and not another, how large they are is their seams' (find ms)
            if (far and ended.code == .not_implemented) continue;
            if (want) |w| try testing.expect(ended.like(w, model.size())) else want = ended;
        }
    }
    return held;
}

test "slice: random sheets of discs and rectangles, extruded or turned, are sliced as their own distance says, wherever their seams are, in every frame (the review of 2026-12-25)" {
    talloc.begin();
    defer talloc.end();
    for (std.enums.values(Kind)) |kind| {
        var held: usize = 0;
        for (0..SEEDS) |seed| held += try oracle(kind, seed);
        for (CAUGHT) |solid| {
            if (solid[0] == kind) held += try oracle(kind, solid[1]);
        }
        errdefer std.debug.print("{t}: every slice empty or refused\n", .{kind});
        try testing.expect(held > 0);
    }
}
