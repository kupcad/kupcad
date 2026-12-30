//! The walls of a body kept in its mesh (`walls.zig`): thin walls of every kind (tubes, cones,
//! balls, rings, eccentric bores, crescents, lenses, bowed plates, offset arcs, a post in a
//! bore), a tenth and six tenths as thick as their chords bow at the default resolution, turned
//! whole, turned part of the way and extruded: every mesh closed, no two of its triangles
//! through each other (each two asked here, apart from the mesher's own rule), its volume the
//! body's within what the rule lets a wall lose; and ordinary bodies left the mesh they had.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const tolerance = @import("../tolerance.zig");
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const Body = @import("../topology/body.zig").Body;
const geometry = @import("../geometry/types.zig");
const bvh = @import("../spatial/bvh.zig");
const sweep = @import("../construct/sweep.zig");
const transform = @import("../construct/transform.zig");
const test_bodies = @import("../construct/test_bodies.zig");
const primitives = @import("../construct/primitives.zig");
const boolean = @import("../sketch/boolean.zig");
const overlay = @import("../sketch/overlay.zig");
const mass = @import("../measure/mass.zig");
const predicates = @import("../math/predicates.zig");
const edges = @import("edges.zig");
const tessellate = @import("tessellate.zig");
const validate = @import("validate.zig");
const walls = @import("walls.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Box3 = geometry.Box3;
const Bvh = bvh.Bvh;
const Mesh = tessellate.Mesh;

const tol = tolerance.Tolerance.fromZone(1e-5);
const PI = std.math.pi;
/// The walls' radius, and how thick they are as shares of what a chord of it bows at the default
/// resolution (`bowAt`).
const RADIUS: f64 = 4;
const THICKNESSES = [_]f64{ 0.1, 0.6 };
/// The profile's place from the axis it turns about, and how high it is drawn out.
const FAR: f64 = 6;
const HEIGHT: f64 = 3;
/// The resolutions the walls are meshed at: the default, and for those turned part of the way a
/// circle cut in 24 as well.
const RESOLUTIONS = [_]tolerance.Resolution{ .{}, .{ .segments = 24 } };
/// The most of its volume a wall may lose: the rule's share (`walls.SHARE`), and what an alike pair of polygons
/// of 24 or more lose.
const MOST_LOST: f64 = 0.13;

const Made = enum { whole, part, extruded };
const Profile = enum { tube, cone, ring, eccentric, crescent, lens, bowed, offset };

/// An arc about `c` from angle `from` through `turn`.
fn arc(c: Vec2, r: f64, from: f64, turn: f64) overlay.InputEdge {
    return .{ .a = on(c, r, from), .b = on(c, r, from + turn), .arc = .{ .c = c, .r = r, .ccw = turn > 0 } };
}

fn on(c: Vec2, r: f64, t: f64) Vec2 {
    return .{ c[0] + r * @cos(t), c[1] + r * @sin(t) };
}

/// The arc from `a` to `b` that bows `rise` to the right of the way there; a line for none.
fn bowed(a: Vec2, b: Vec2, rise: f64) overlay.InputEdge {
    if (rise == 0) return .{ .a = a, .b = b };
    const half = vec.distance2(a, b) / 2;
    const r = (half * half + rise * rise) / (2 * @abs(rise));
    const way = vec.scale2(vec.sub2(b, a), 0.5 / half);
    const right: Vec2 = .{ way[1], -way[0] };
    const c = vec.add2(vec.lerp2(a, b, 0.5), vec.scale2(right, rise - std.math.sign(rise) * r));
    return .{ .a = a, .b = b, .arc = .{ .c = c, .r = r, .ccw = rise > 0 } };
}

/// What a chord of the walls' radius bows at the default resolution.
fn bowAt() f64 {
    const segments: tolerance.Resolution = .{};
    return RADIUS * (1 - @cos(PI / @as(f64, @floatFromInt(segments.segmentsFor(RADIUS)))));
}

/// A wall's section, `thick` at its thickest.
fn sectionOf(profile: Profile, thick: f64, diag: *Diagnostics) !Body {
    var outline: [4]overlay.InputEdge = undefined;
    var hole: [2]overlay.InputEdge = undefined;
    var outlines: [2][]const overlay.InputEdge = .{ outline[0..0], hole[0..0] };
    const c: Vec2 = .{ FAR, 0 };
    // The ends of a bowed wall, its chord aslant
    const a: Vec2 = .{ FAR, -4 };
    const b: Vec2 = .{ FAR + 3, 5 };
    switch (profile) {
        .tube, .cone => {
            const lean: f64 = if (profile == .cone) 2 else 0;
            const p = [4]Vec2{ .{ RADIUS, 0 }, .{ RADIUS + lean, HEIGHT }, .{ RADIUS + lean - thick, HEIGHT }, .{ RADIUS - thick, 0 } };
            for (&outline, 0..) |*e, i| e.* = .{ .a = p[i], .b = p[(i + 1) % 4] };
            outlines[0] = &outline;
        },
        .ring, .eccentric => {
            outline[0] = arc(c, RADIUS, 0, PI);
            outline[1] = arc(c, RADIUS, PI, PI);
            outline[1].a = outline[0].b;
            outline[1].b = outline[0].a;
            const c2: Vec2 = if (profile == .ring) c else .{ FAR + 0.4 * thick, 0.3 * thick };
            hole[0] = arc(c2, RADIUS - thick, 0, PI);
            hole[1] = arc(c2, RADIUS - thick, PI, PI);
            hole[1].a = hole[0].b;
            hole[1].b = hole[0].a;
            outlines = .{ outline[0..2], &hole };
        },
        .crescent, .lens, .bowed => {
            const back: f64 = switch (profile) {
                .crescent => -0.5,
                .lens => 0.4 * thick,
                else => 0,
            };
            outline[0] = bowed(a, b, thick - back);
            outline[1] = bowed(b, a, back);
            outlines[0] = outline[0..2];
        },
        .offset => {
            outline[0] = arc(c, RADIUS, 0.4, 1.3);
            outline[2] = arc(c, RADIUS - thick, 1.7, -1.3);
            outline[1] = .{ .a = outline[0].b, .b = outline[2].a };
            outline[3] = .{ .a = outline[2].b, .b = outline[0].a };
            outlines[0] = &outline;
        },
    }
    return boolean.evenOddEdges(talloc.allocator(), tol, outlines[0..if (outlines[1].len > 0) 2 else 1], diag);
}

fn make(sheet: *const Body, made: Made, diag: *Diagnostics) !Body {
    return switch (made) {
        .whole => sweep.revolve(talloc.allocator(), sheet, .{ 0, 0, 0 }, .{ 0, 1, 0 }, 2 * PI, .{}, diag),
        .part => sweep.revolve(talloc.allocator(), sheet, .{ 0, 0, 0 }, .{ 0, 1, 0 }, 4, .{}, diag),
        .extruded => sweep.extrude(talloc.allocator(), sheet, .{ 0, 0, HEIGHT }, .{}, diag),
    };
}

fn meshOf(body: *const Body, resolution: tolerance.Resolution) !Mesh {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const mesh = try tessellate.tessellate(talloc.allocator(), body, resolution, .{}, &diag);
    errdefer @constCast(&mesh).deinit(talloc.allocator());
    try testing.expectEqual(@as(usize, 0), diag.findings.items.len);
    return mesh;
}

/// How many times a side of one triangle goes through another and out more than the zone past
/// it: every two whose boxes overlap.
const Crossings = struct {
    mesh: Mesh,
    n: usize = 0,

    fn count(mesh: Mesh) !usize {
        const boxes = try talloc.allocator().alloc(Box3, mesh.triangles.len);
        defer talloc.allocator().free(boxes);
        for (mesh.triangles, boxes) |t, *box| {
            box.* = .empty;
            for (t) |v| box.grow(mesh.positions[v]);
        }
        var tree = try Bvh.build(talloc.allocator(), boxes);
        defer tree.deinit(talloc.allocator());
        var self: Crossings = .{ .mesh = mesh };
        tree.selfPairs(&self, visit);
        return self.n;
    }

    fn visit(self: *Crossings, i: u32, j: u32) bool {
        self.n += self.through(i, j) + self.through(j, i);
        return true;
    }

    /// How many sides of triangle `i` go through triangle `j`.
    fn through(self: *const Crossings, i: u32, j: u32) usize {
        const s = self.mesh.triangles[i];
        const t = self.mesh.triangles[j];
        const at: [3]Vec3 = .{ self.mesh.positions[t[0]], self.mesh.positions[t[1]], self.mesh.positions[t[2]] };
        const normal = vec.normalized(vec.cross(vec.sub(at[1], at[0]), vec.sub(at[2], at[0]))) orelse return 0;
        var n: usize = 0;
        for (0..3) |k| {
            const p = self.mesh.positions[s[k]];
            const q = self.mesh.positions[s[(k + 1) % 3]];
            const over = vec.dot(vec.sub(p, at[0]), normal);
            const under = vec.dot(vec.sub(q, at[0]), normal);
            if (@min(over, under) >= -2 * tol.zone or @max(over, under) <= 2 * tol.zone) continue;
            const x = predicates.orient3d(p, q, at[0], at[1]);
            const y = predicates.orient3d(p, q, at[1], at[2]);
            const z = predicates.orient3d(p, q, at[2], at[0]);
            n += @intFromBool((x > 0 and y > 0 and z > 0) or (x < 0 and y < 0 and z < 0));
        }
        return n;
    }
};

fn volumeOf(mesh: Mesh) f64 {
    var six: f64 = 0;
    const o = mesh.positions[0];
    for (mesh.triangles) |t| six += vec.dot(vec.sub(mesh.positions[t[0]], o), vec.cross(vec.sub(mesh.positions[t[1]], o), vec.sub(mesh.positions[t[2]], o)));
    return six / 6;
}

/// `body` meshed at each of `resolutions`: closed, its walls kept, no triangle through another, its
/// volume the body's within `MOST_LOST`.
fn expectWallsKept(body: *const Body, resolutions: []const tolerance.Resolution) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const exact = (try mass.mass(body, .{}, &diag)).volume;
    for (resolutions) |resolution| {
        errdefer std.debug.print("at {d} segments\n", .{resolution.segments});
        var mesh = try meshOf(body, resolution);
        defer mesh.deinit(talloc.allocator());
        try testing.expect(mesh.walls_off == null);
        for (mesh.faces) |range| try testing.expect(range.status == .ok and !range.spikes_pruned);
        try testing.expect((try validate.grade(talloc.allocator(), mesh.triangles, mesh.positions.len)).isManifoldClosed());
        try testing.expectApproxEqRel(exact, volumeOf(mesh), MOST_LOST);
        try testing.expectEqual(@as(usize, 0), try Crossings.count(mesh));
    }
}

test "walls: thin walls of every kind and thickness, turned whole, turned part way or extruded, are meshed closed, their two sides apart, near their exact volume (find qj)" {
    for (std.enums.values(Profile)) |profile| for (THICKNESSES) |share| for (std.enums.values(Made)) |made| {
        errdefer std.debug.print("{t}, {d} of the chords' bow, {t}\n", .{ profile, share, made });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = try sectionOf(profile, share * bowAt(), &diag);
        defer sheet.deinit();
        var body = try make(&sheet, made, &diag);
        defer body.deinit();
        try expectWallsKept(&body, RESOLUTIONS[0..if (made == .part) 2 else 1]);
    };
}

test "walls: a ball in a ball and a square post in a round bore, each a share of the chords' bow from its neighbour, are meshed apart" {
    for (THICKNESSES) |share| {
        errdefer std.debug.print("{d} of the chords' bow\n", .{share});
        const gap = share * bowAt();
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        {
            // Half a disc in half a disc, turned about their straight sides
            const top: Vec2 = .{ 0, RADIUS };
            const bottom: Vec2 = .{ 0, -RADIUS };
            const high: Vec2 = .{ 0, RADIUS - gap };
            const low: Vec2 = .{ 0, gap - RADIUS };
            const outer = [2]overlay.InputEdge{ .{ .a = bottom, .b = top, .arc = .{ .c = .{ 0, 0 }, .r = RADIUS, .ccw = true } }, .{ .a = top, .b = bottom } };
            const inner = [2]overlay.InputEdge{ .{ .a = low, .b = high, .arc = .{ .c = .{ 0, 0 }, .r = RADIUS - gap, .ccw = true } }, .{ .a = high, .b = low } };
            var sheet = try boolean.evenOddEdges(talloc.allocator(), tol, &.{ &outer, &inner }, &diag);
            defer sheet.deinit();
            var body = try make(&sheet, .whole, &diag);
            defer body.deinit();
            try expectWallsKept(&body, RESOLUTIONS[0..1]);
        }
        {
            var post: [4]overlay.InputEdge = undefined;
            for (&post, 0..) |*e, i| e.* = .{ .a = on(.{ 0, 0 }, RADIUS - gap, 0.3 + PI / 2.0 * @as(f64, @floatFromInt(i))), .b = on(.{ 0, 0 }, RADIUS - gap, 0.3 + PI / 2.0 * @as(f64, @floatFromInt((i + 1) % 4))) };
            var bore = [2]overlay.InputEdge{ arc(.{ 0, 0 }, RADIUS, 0, PI), arc(.{ 0, 0 }, RADIUS, PI, PI) };
            bore[1].a = bore[0].b;
            bore[1].b = bore[0].a;
            const w = 1.4 * RADIUS;
            const plate = [4]overlay.InputEdge{ .{ .a = .{ -w, -w }, .b = .{ w, -w } }, .{ .a = .{ w, -w }, .b = .{ w, w } }, .{ .a = .{ w, w }, .b = .{ -w, w } }, .{ .a = .{ -w, w }, .b = .{ -w, -w } } };
            var sheet = try boolean.evenOddEdges(talloc.allocator(), tol, &.{ &plate, &bore, &post }, &diag);
            defer sheet.deinit();
            var body = try make(&sheet, .extruded, &diag);
            defer body.deinit();
            try expectWallsKept(&body, RESOLUTIONS[0..1]);
        }
    }
}

test "walls: a lens far from the axis turned whole at few segments has both its faces refined, not the one time and again" {
    // The middle of a chord about the axis lies aside along the profile, 27 for a lens 1.8 thick at 6
    // segments; laid to the profile's own cut, it had the one face cut 382 times, the other never,
    // and the wall given up as too thin
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const a: Vec2 = .{ 114.7, -53.1 };
    const b: Vec2 = .{ 137.8, -63.8 };
    for ([_]f64{ 0.3, 0.45, 0.5 }) |share| for ([_]f64{ 1, 1.8, 3 }) |thick| for ([_]u32{ 6, 8, 12 }) |segments| {
        errdefer std.debug.print("{d} thick, {d} of it on one side, {d} segments\n", .{ thick, share, segments });
        var sheet = try boolean.evenOddEdges(talloc.allocator(), tol, &.{&.{ bowed(a, b, (1 - share) * thick), bowed(b, a, share * thick) }}, &diag);
        defer sheet.deinit();
        var body = try make(&sheet, .whole, &diag);
        defer body.deinit();
        var mesh = try meshOf(&body, .{ .segments = segments });
        defer mesh.deinit(talloc.allocator());
        try testing.expect(mesh.walls_off == null);
        try testing.expect((try validate.grade(talloc.allocator(), mesh.triangles, mesh.positions.len)).isManifoldClosed());
        try testing.expect(mesh.triangles.len < 1000);
    };
}

/// A plate 30,000 wide with a notch between two arcs of radius 10,000 and 9,999 that leave one point
/// alike, and the line between their other ends: `from` and `turn` of the one, `back` of the other.
fn notchedPlate(from: f64, turn: f64, back: f64, diag: *Diagnostics) !Body {
    const c: Vec2 = .{ 30000, 0 };
    const near = on(.{ 0, 0 }, 1, from);
    const inner = arc(vec.add2(c, near), 9999, from, back);
    const outer = arc(c, 10000, from, turn);
    const notch = [_]overlay.InputEdge{ outer, .{ .a = outer.b, .b = inner.b }, .{ .a = inner.b, .b = outer.a, .arc = .{ .c = inner.arc.?.c, .r = 9999, .ccw = back < 0 } } };
    const p = [4]Vec2{ .{ 15000, -15000 }, .{ 45000, -15000 }, .{ 45000, 15000 }, .{ 15000, 15000 } };
    var plate: [4]overlay.InputEdge = undefined;
    for (&plate, 0..) |*e, i| e.* = .{ .a = p[i], .b = p[(i + 1) % 4] };
    return boolean.evenOddEdges(talloc.allocator(), tol, &.{ &plate, &notch }, diag);
}

test "walls: a notch that begins in a cusp is meshed in a few thousand triangles, turned or extruded aslant, no sliver beside its edge taken for a crossing" {
    // Turned part of the way, a sliver of the plate's cap along the arc, its plane its rounding's, was
    // said to cover the notch's side: refined eight times over, 157,210 triangles, and refused.
    // Extruded, each doubling asked a quarter of what a chord may bow, not half: 1,378,056
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_][3]f64{ .{ 0.1 * PI, 0.4178342675140685, 0.14720331210286508 }, .{ 0.7544, 0.9, 0.3 }, .{ 1.9988, -1.348334335614389, -1.348334335614389 } }) |cut| for ([_]bool{ false, true }) |turned| for ([_]u32{ 7, 100 }) |segments| {
        errdefer std.debug.print("from {d}, turned {}, {d} segments\n", .{ cut[0], turned, segments });
        var sheet = try notchedPlate(cut[0], cut[1], cut[2], &diag);
        defer sheet.deinit();
        var body = if (turned) try sweep.revolve(talloc.allocator(), &sheet, .{ 0, 0, 0 }, .{ 0, 1, 0 }, 0.7, .{}, &diag) else try sweep.extrude(talloc.allocator(), &sheet, .{ 1000, 0, 2000 }, .{}, &diag);
        defer body.deinit();
        var mesh = try meshOf(&body, .{ .segments = segments });
        defer mesh.deinit(talloc.allocator());
        try testing.expect(mesh.walls_off == null);
        try testing.expect((try validate.grade(talloc.allocator(), mesh.triangles, mesh.positions.len)).isManifoldClosed());
        errdefer std.debug.print("{d} triangles\n", .{mesh.triangles.len});
        try testing.expect(mesh.triangles.len < 8000);
    };
}

test "walls: a wall that asks for more triangles than the budget is given up and said, the mesh no larger than a round past it" {
    // Each round was allowed four times the last one's, so nothing ended it but the doublings:
    // a crescent's cusp beside a seam came to 1.7 million in 58 s
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try sectionOf(.crescent, 0.02 * bowAt(), &diag);
    defer sheet.deinit();
    var body = try make(&sheet, .whole, &diag);
    defer body.deinit();
    var whole = try meshOf(&body, .{ .segments = 8 });
    defer whole.deinit(talloc.allocator());
    var budget = tessellate.Budget.unbounded;
    budget.triangles_for_walls = 0;
    var told = Diagnostics.init(talloc.allocator());
    defer told.deinit();
    var mesh = try tessellate.tessellateWithin(talloc.allocator(), &body, .{ .segments = 8 }, budget, .{}, &told);
    defer mesh.deinit(talloc.allocator());
    try testing.expect(whole.walls_off == null and mesh.walls_off != null);
    try testing.expectEqual(@as(usize, 1), told.warnings());
    try testing.expect(mesh.triangles.len < whole.triangles.len);
}

test "walls: a slight arc beside a wall is cut at last, however large its circle, and its doublings counted from there" {
    const resolution: tolerance.Resolution = .{};
    for ([_]f64{ 5, 4900, 1e6, 1e9 }) |r| for ([_]f64{ 1, 1e-3, 1e-6, 1e-12 }) |turn| {
        const own = resolution.segmentsFor(r);
        try testing.expectEqual(@as(u64, own), edges.segmentsOf(resolution, r, turn, 0, 0));
        var last: u64 = own;
        for (1..edges.MAX_DOUBLINGS + 1) |k| {
            const n = edges.segmentsOf(resolution, r, turn, 0, @intCast(k));
            try testing.expect(n % own == 0 and n >= 2 * last);
            if (k > 1) try testing.expectEqual(2 * last, n);
            last = n;
        }
        // One that bows within the zone keeps to its circle's grid
        try testing.expectEqual(2 * @as(u64, own), edges.segmentsOf(resolution, r, turn, r * turn * turn, 1));
        // The first cuts it, unless it is slighter than any count has room for
        if (turn > 1e-9) try testing.expect(2 * PI / @as(f64, @floatFromInt(edges.segmentsOf(resolution, r, turn, 0, 1))) < turn);
    };
}

test "walls: an arc and a line between two vertices, each one chord at the resolution, are not one side of four triangles" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try boolean.evenOddEdges(talloc.allocator(), tol, &.{&.{ bowed(.{ 8.6, -4.9 }, .{ 12.7, -4.1 }, 0.4), .{ .a = .{ 12.7, -4.1 }, .b = .{ 8.6, -4.9 } } }}, &diag);
    defer sheet.deinit();
    for ([_]f64{ 4, 5 }) |angle| {
        var body = try sweep.revolve(talloc.allocator(), &sheet, .{ 0, 0, 0 }, .{ 0, 1, 0 }, angle, .{}, &diag);
        defer body.deinit();
        for ([_]u32{ 6, 7, 12 }) |segments| {
            var mesh = try meshOf(&body, .{ .segments = segments });
            defer mesh.deinit(talloc.allocator());
            errdefer std.debug.print("{d} rad, {d} segments\n", .{ angle, segments });
            try testing.expect((try validate.grade(talloc.allocator(), mesh.triangles, mesh.positions.len)).isManifoldClosed());
        }
    }
}

test "walls: a wall thicker than its chords can tell, alike circles about one axis and an ordinary body keep the resolution's own mesh" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const resolution: tolerance.Resolution = .{};
    // A tube of any thickness is a polygon in a polygon alike: 2 quads a side and 2 a rim
    for ([_]f64{ 0.1 * bowAt(), 1 }) |thick| {
        var sheet = try sectionOf(.tube, thick, &diag);
        defer sheet.deinit();
        var body = try make(&sheet, .whole, &diag);
        defer body.deinit();
        var mesh = try meshOf(&body, resolution);
        defer mesh.deinit(talloc.allocator());
        try testing.expectEqual(4 * @as(usize, resolution.segmentsFor(RADIUS) + resolution.segmentsFor(RADIUS - thick)), mesh.triangles.len);
    }
    for ([_]Profile{ .ring, .eccentric, .crescent, .bowed, .offset }) |profile| {
        errdefer std.debug.print("{t}\n", .{profile});
        var sheet = try sectionOf(profile, 2, &diag);
        defer sheet.deinit();
        var body = try make(&sheet, .extruded, &diag);
        defer body.deinit();
        var mesh = try meshOf(&body, resolution);
        defer mesh.deinit(talloc.allocator());
        // Every curved edge on the resolution's own grid
        var points = try edges.discretize(talloc.allocator(), &body, resolution, &diag);
        defer points.deinit(talloc.allocator());
        for (mesh.edges) |range| try testing.expectEqual(points.of(range.edge).len, range.count);
    }
}

test "walls: a thin wall turned, mirrored and far from the origin has as many triangles, and as good" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try sectionOf(.crescent, 0.3 * bowAt(), &diag);
    defer sheet.deinit();
    var body = try make(&sheet, .part, &diag);
    defer body.deinit();
    var first = try meshOf(&body, .{});
    defer first.deinit(talloc.allocator());
    const mirror = mat.Affine.mirror(.{ 0.6, 0, 0.8 });
    const moves = [_]mat.Affine{ mat.Affine.rotate(.{ 2.0 / 3.0, 1.0 / 3.0, 2.0 / 3.0 }, 1), mirror, mat.Affine.translate(.{ 4e3, -7e3, 9e3 }) };
    for (moves) |by| {
        var moved = try transform.transform(talloc.allocator(), &body, &by, .{}, &diag);
        defer moved.deinit();
        try expectWallsKept(&moved, RESOLUTIONS[0..1]);
        var mesh = try meshOf(&moved, .{});
        defer mesh.deinit(talloc.allocator());
        // Triangulated again, so a tie may fall the other way: the points are the same many
        try testing.expectEqual(first.positions.len, mesh.positions.len);
    }
}

test "walls: walls between free-form faces keep their thickness: an ellipse as thin as a wall, extruded and turned, and a twisted plate" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]f64{ 0.002, 0.02 }) |thick| {
        errdefer std.debug.print("{d} thick\n", .{thick});
        // Both its sides are one surface, that comes near itself
        var sheet = try test_bodies.ellipseDisc(talloc.allocator(), tol, vec.X3, vec.Y3, 4, thick / 2, 0.3, PI, &diag);
        defer sheet.deinit();
        var bar = try make(&sheet, .extruded, &diag);
        defer bar.deinit();
        try expectWallsKept(&bar, RESOLUTIONS[0..1]);
        var beside = try transform.transform(talloc.allocator(), &sheet, &mat.Affine.translate(.{ FAR, 0, 0 }), .{}, &diag);
        defer beside.deinit();
        var ring = try make(&beside, .part, &diag);
        defer ring.deinit();
        try expectWallsKept(&ring, RESOLUTIONS[0..1]);
        var plate = try test_bodies.saddlePlate(talloc.allocator(), tol, thick, 2, &diag);
        defer plate.deinit();
        try expectWallsKept(&plate, RESOLUTIONS[0..1]);
        // Flat beneath, five times as thick at one corner
        var wedge = try test_bodies.patchBox(talloc.allocator(), tol, 5 * thick, 0, 25 * thick, &diag);
        defer wedge.deinit();
        try expectWallsKept(&wedge, RESOLUTIONS[0..1]);
    }
}

test "walls: a tube of rings beside a plate square to its axis keeps the resolution's cut about it" {
    // The polygon and the plate lose nothing to each other about the axis: measured where the
    // polygon's sides lie nearer it, each doubling of the profile found the wall off as before
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]Made{ .whole, .part }) |made| for ([_]f64{ 0.05, 0.5 }) |share| {
        errdefer std.debug.print("{t}, {d} of the chords' bow\n", .{ made, share });
        const gap = share * bowAt();
        const r = 0.4 * RADIUS;
        const w = RADIUS;
        var bore = [2]overlay.InputEdge{ arc(.{ 3 * w, w - r - gap }, r, 0.2, PI), arc(.{ 3 * w, w - r - gap }, r, 0.2 + PI, PI) };
        bore[1].a = bore[0].b;
        bore[1].b = bore[0].a;
        const plate = [4]overlay.InputEdge{ .{ .a = .{ 2 * w, -w }, .b = .{ 4 * w, -w } }, .{ .a = .{ 4 * w, -w }, .b = .{ 4 * w, w } }, .{ .a = .{ 4 * w, w }, .b = .{ 2 * w, w } }, .{ .a = .{ 2 * w, w }, .b = .{ 2 * w, -w } } };
        var sheet = try boolean.evenOddEdges(talloc.allocator(), tol, &.{ &plate, &bore }, &diag);
        defer sheet.deinit();
        var body = try make(&sheet, made, &diag);
        defer body.deinit();
        try expectWallsKept(&body, RESOLUTIONS[0..1]);
        var mesh = try meshOf(&body, .{});
        defer mesh.deinit(talloc.allocator());
        // The rims of the plate, which the bore's faces share no edge with
        var points = try edges.discretize(talloc.allocator(), &body, .{}, &diag);
        defer points.deinit(talloc.allocator());
        var turned: usize = 0;
        for (mesh.edges) |range| if (body.geometry.curve(body.edge(range.edge).curve) == .circle) {
            const circle = body.geometry.curve(body.edge(range.edge).curve).circle;
            if (@abs(circle.normal()[1]) < 0.9) continue;
            turned += 1;
            try testing.expectEqual(points.of(range.edge).len, range.count);
        };
        try testing.expect(turned >= 4);
    };
}

test "walls: a ball's void beside the side of a cone, whose apex has every angle, keeps the wall between them" {
    // The ring gives the apex the angle of an end of its line: a place on the cone between the
    // corners of a triangle was read up to half a turn round from it, the wall 2.5 times off its
    // thickness at every doubling, and the part refused
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const r = 3.4545;
    const h = 4.963;
    const middle = r * h / (r + @sqrt(r * r + h * h));
    for ([_]f64{ 0.022, 0.005 }) |thick| {
        errdefer std.debug.print("{d} thick\n", .{thick});
        const side = [3]overlay.InputEdge{ .{ .a = .{ 0, h }, .b = .{ 0, 0 } }, .{ .a = .{ 0, 0 }, .b = .{ r, 0 } }, .{ .a = .{ r, 0 }, .b = .{ 0, h } } };
        const ball = middle - thick;
        const low: Vec2 = .{ 0, middle - ball };
        const high: Vec2 = .{ 0, middle + ball };
        const void_ = [2]overlay.InputEdge{ .{ .a = low, .b = high, .arc = .{ .c = .{ 0, middle }, .r = ball, .ccw = true } }, .{ .a = high, .b = low } };
        var sheet = try boolean.evenOddEdges(talloc.allocator(), tol, &.{ &side, &void_ }, &diag);
        defer sheet.deinit();
        for ([_]Made{ .whole, .part }) |made| {
            var body = try make(&sheet, made, &diag);
            defer body.deinit();
            try expectWallsKept(&body, &RESOLUTIONS);
            var mesh = try meshOf(&body, .{});
            defer mesh.deinit(talloc.allocator());
            try testing.expect(mesh.triangles.len < 5000);
        }
    }
}

/// A disc whose rim is `off` from the axis its plane's Z runs along, its seam turned by `seam`
/// radians, turned `angle` radians about it.
fn discBesideAxis(r: f64, off: f64, seam: f64, angle: f64, diag: *Diagnostics) !Body {
    var disc = try primitives.circle(talloc.allocator(), tol, r, diag);
    defer disc.deinit();
    const place = mat.Affine.rotate(vec.X3, PI / 2.0).compose(&mat.Affine.translate(.{ r + off, 0, 0 }).compose(&mat.Affine.rotate(vec.Z3, seam)));
    var stood = try transform.transform(talloc.allocator(), &disc, &place, .{}, diag);
    defer stood.deinit();
    return sweep.revolve(talloc.allocator(), &stood, .{ 0, 0, 0 }, vec.Z3, angle, .{}, diag);
}

test "walls: a ring turned part of the way about an axis close to its rim keeps the resolution's own mesh" {
    // What is between two faces that run to the axis is as thin there as they are near it: read as
    // a wall, or across the bore about the axis as a gap, it was off however fine the mesh, and the
    // first was refused after eight doublings
    const Case = struct { r: f64, off: f64, seam: f64, angle: f64, min_angle: f64, triangles: usize };
    for ([_]Case{
        .{ .r = 81.1, .off = 0.069, .seam = 33, .angle = 263.85, .min_angle = 30, .triangles = 458 },
        .{ .r = 80, .off = 0.01, .seam = 7.3, .angle = 270, .min_angle = 12, .triangles = 2986 },
    }) |c| {
        errdefer std.debug.print("{any}\n", .{c});
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const degree = PI / 180.0;
        var body = try discBesideAxis(c.r, c.off, c.seam * degree, c.angle * degree, &diag);
        defer body.deinit();
        var mesh = try meshOf(&body, .{ .min_angle = c.min_angle });
        defer mesh.deinit(talloc.allocator());
        try testing.expect(mesh.walls_off == null);
        try testing.expectEqual(c.triangles, mesh.triangles.len);
        try testing.expectEqual(@as(usize, 0), try Crossings.count(mesh));
    }
}

/// A disc with a hole in it, a regular polygon whose corners come within `gap` of its rim, turned
/// whole about an axis beside it: no flat face, whose outline would tell of the two too.
fn holedRing(comptime corners: usize, gap: f64, diag: *Diagnostics) !Body {
    const c: Vec2 = .{ 3 * RADIUS, 0 };
    var rim = [2]overlay.InputEdge{ arc(c, RADIUS, 0, PI), arc(c, RADIUS, PI, PI) };
    rim[1].a = rim[0].b;
    rim[1].b = rim[0].a;
    var hole: [corners]overlay.InputEdge = undefined;
    const step = 2 * PI / @as(f64, @floatFromInt(corners));
    for (&hole, 0..) |*e, i| e.* = .{ .a = on(c, RADIUS - gap, 0.2 + step * @as(f64, @floatFromInt(i))), .b = on(c, RADIUS - gap, 0.2 + step * @as(f64, @floatFromInt((i + 1) % corners))) };
    var sheet = try boolean.evenOddEdges(talloc.allocator(), tol, &.{ &rim, &hole }, diag);
    defer sheet.deinit();
    return make(&sheet, .whole, diag);
}

test "walls: a budget's mesh is refined for no wall, and says what it does not keep though the whole mesh keeps it" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var square = try holedRing(4, 0.02, &diag);
    defer square.deinit();
    // At 512 the resolution's own chords would bow too little to be asked of the wall
    var round = try holedRing(24, 0.16, &diag);
    defer round.deinit();
    var whole = try meshOf(&square, .{ .segments = 64 });
    defer whole.deinit(talloc.allocator());
    try testing.expect(whole.walls_off == null and !whole.provisional);
    var budget = tessellate.Budget.unbounded;
    budget.points_per_edge = 8;
    for ([_]*const Body{ &square, &round }, [_]u32{ 64, 512 }, [_]walls.Fault.What{ .crossing, .wall }) |body, segments, what| {
        errdefer std.debug.print("{d} segments\n", .{segments});
        var told = Diagnostics.init(talloc.allocator());
        defer told.deinit();
        var mesh = try tessellate.tessellateWithin(talloc.allocator(), body, .{ .segments = segments }, budget, .{}, &told);
        defer mesh.deinit(talloc.allocator());
        try testing.expect(mesh.provisional);
        try testing.expectEqual(@as(?walls.Fault.What, what), if (mesh.walls_off) |off| off.what else null);
        // Told as the first mesh had it
        try testing.expectEqual(@as(usize, 1), told.findings.items.len);
        if (what == .crossing) try testing.expectEqual(@as(f64, 0), told.findings.items[0].measured);
    }
}

test "walls: a slit through a disc turned part of the way, that asks for one direction after the other, is kept past eight rounds" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const r: f64 = 0.2;
    const c: Vec2 = .{ 4 * r, 0 };
    var rim = [2]overlay.InputEdge{ arc(c, r, 0, PI), arc(c, r, PI, PI) };
    rim[1].a = rim[0].b;
    rim[1].b = rim[0].a;
    // A hundredth of what a chord of eight bows wide, and about as near the rim at its ends
    const wide = 0.01 * r * (1 - @cos(PI / 8.0));
    const y = 0.325 * r;
    const x = @sqrt(r * r - y * y) - 1.2 * wide - 2 * r * wide / (r + 1);
    const p = [4]Vec2{ .{ c[0] - x, y - wide / 2 }, .{ c[0] + x, y - wide / 2 }, .{ c[0] + x, y + wide / 2 }, .{ c[0] - x, y + wide / 2 } };
    var slit: [4]overlay.InputEdge = undefined;
    for (&slit, 0..) |*e, i| e.* = .{ .a = p[i], .b = p[(i + 1) % 4] };
    var sheet = try boolean.evenOddEdges(talloc.allocator(), tol, &.{ &rim, &slit }, &diag);
    defer sheet.deinit();
    var body = try sweep.revolve(talloc.allocator(), &sheet, .{ 0, 0, 0 }, .{ 0, 1, 0 }, 1.5, .{}, &diag);
    defer body.deinit();
    var mesh = try meshOf(&body, .{ .segments = 8 });
    defer mesh.deinit(talloc.allocator());
    try testing.expect(mesh.walls_off == null);
    try testing.expect((try validate.grade(talloc.allocator(), mesh.triangles, mesh.positions.len)).isManifoldClosed());
}
