//! Each rule of `walls.zig` on a few triangles laid by hand: faces of a body that is no more than
//! its surfaces, each triangle's corners on its surface and moved off it by what the case says, as
//! chords would. The rules on whole bodies are `walls_test.zig`'s.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const tolerance = @import("../tolerance.zig");
const geometry = @import("../geometry/types.zig");
const surfaces = @import("../geometry/surfaces.zig");
const Body = @import("../topology/body.zig").Body;
const types = @import("../topology/types.zig");
const walls = @import("walls.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Frame = geometry.Frame;
const What = walls.Fault.What;

const tol = tolerance.Tolerance.fromZone(1e-5);
/// How far a sheet of the scenes may bow: ten times it from each of two, they are within reach.
const BOW: f64 = 0.3;

/// Faces, and the triangles that stand for them.
pub const Scene = struct {
    body: Body,
    positions: std.ArrayList(Vec3) = .empty,
    triangles: std.ArrayList([3]u32) = .empty,
    uv: std.ArrayList([3]Vec2) = .empty,
    sheets: std.ArrayList(walls.Sheet) = .empty,
    faults: std.ArrayList(walls.Fault) = .empty,

    pub fn init() Scene {
        return .{ .body = Body.init(talloc.allocator(), tol) };
    }

    pub fn deinit(self: *Scene) void {
        const a = talloc.allocator();
        self.positions.deinit(a);
        self.triangles.deinit(a);
        self.uv.deinit(a);
        self.sheets.deinit(a);
        self.faults.deinit(a);
        self.body.deinit();
    }

    /// A face on `ref`, its outward normal the surface's or its reverse, of no triangle yet.
    pub fn sheet(self: *Scene, ref: geometry.SurfaceRef, same_sense: bool) !*walls.Sheet {
        const face = try self.body.addFace(.{ .surface = ref, .same_sense = same_sense, .shell = .none });
        try self.sheets.append(talloc.allocator(), .{ .face = face, .first = @intCast(self.triangles.items.len), .count = 0, .bow = BOW, .round = 0, .keeps = 1, .exact = false });
        return &self.sheets.items[self.sheets.items.len - 1];
    }

    /// A triangle of the last sheet, its corner `k` moved by `by[k]` off the surface.
    pub fn triangle(self: *Scene, uv: [3]Vec2, by: [3]Vec3) !void {
        const a = talloc.allocator();
        const s = &self.sheets.items[self.sheets.items.len - 1];
        const surface = self.body.geometry.surface(self.body.face(s.face).surface);
        const first: u32 = @intCast(self.positions.items.len);
        for (uv, by) |c, d| try self.positions.append(a, vec.add(surface.eval(c[0], c[1]), d));
        try self.triangles.append(a, .{ first, first + 1, first + 2 });
        try self.uv.append(a, uv);
        s.count += 1;
    }

    /// The square from `lo` to `hi` of the last sheet's surface, moved by `by`.
    pub fn square(self: *Scene, lo: Vec2, hi: Vec2, by: Vec3) !void {
        try self.triangle(.{ lo, .{ hi[0], lo[1] }, hi }, @splat(by));
        try self.triangle(.{ lo, hi, .{ lo[0], hi[1] } }, @splat(by));
    }

    /// A plane face at `x`, facing along x or back, as a sheet of its own.
    fn layer(self: *Scene, x: f64, outward: f64) !*walls.Sheet {
        const ref = try self.body.geometry.addPlane(talloc.allocator(), .{ .frame = Frame.init(.{ x, 0, 0 }, vec.Y3, vec.X3) });
        return self.sheet(ref, outward > 0);
    }

    pub fn view(self: *const Scene) walls.View {
        return .{ .body = &self.body, .positions = self.positions.items, .seen = self.positions.items, .triangles = self.triangles.items, .uv = self.uv.items, .sheets = self.sheets.items };
    }

    pub fn find(self: *Scene) ![]const walls.Fault {
        self.faults.clearRetainingCapacity();
        try walls.find(talloc.allocator(), self.view(), &self.faults);
        return self.faults.items;
    }

    /// The faults are those of `expected`, in their order: the two sheets, what, and by how much.
    fn expect(self: *Scene, expected: []const Expected) !void {
        const found = try self.find();
        errdefer for (found) |f| std.debug.print("sheets {any} {t} off {d} allowed {d} refine {any}\n", .{ f.sheets, f.what, f.off, f.allowed, f.refine });
        try testing.expectEqual(expected.len, found.len);
        for (expected, found) |e, f| {
            try testing.expectEqual(e.sheets, f.sheets);
            try testing.expectEqual(e.what, f.what);
            if (e.off) |off| try testing.expectApproxEqRel(off, f.off, 1e-9);
        }
    }
};

const Expected = struct { sheets: [2]u32, what: What, off: ?f64 = null };

/// Two prongs 1 thick, 1 apart: faces at x 0, 1, 2 and 3, each moved along x by its `by`.
fn prongs(by: [4]f64) !Scene {
    var scene: Scene = .init();
    errdefer scene.deinit();
    for (by, 0..) |d, i| {
        _ = try scene.layer(@floatFromInt(i), if (i % 2 == 0) -1 else 1);
        // Each a little larger, no corner over another
        const e = 0.01 * @as(f64, @floatFromInt(i));
        try scene.square(.{ -e, -e }, .{ 6 + e, 6 + 2 * e }, .{ d, 0, 0 });
    }
    return scene;
}

test "walls: rules: what is between two faces is measured to the nearest that looks back, the wall or the gap, and named" {
    talloc.begin();
    defer talloc.end();
    const Case = struct { by: [4]f64, faults: []const Expected };
    const cases = [_]Case{
        .{ .by = .{ 0, 0, 0, 0 }, .faults = &.{} },
        .{ .by = .{ 0, 0.09, 0, 0 }, .faults = &.{} },
        .{ .by = .{ 0, 0, 0, 0.11 }, .faults = &.{.{ .sheets = .{ 2, 3 }, .what = .wall, .off = 0.11 }} },
        // A wall thicker and the gap beside it narrower
        .{ .by = .{ 0, 0.2, 0, 0 }, .faults = &.{ .{ .sheets = .{ 0, 1 }, .what = .wall, .off = 0.2 }, .{ .sheets = .{ 1, 2 }, .what = .gap, .off = 0.2 } } },
        // The first wall moved: the gap alone, where it is narrower, and nothing where it is wider
        .{ .by = .{ 0.2, 0.2, 0, 0 }, .faults = &.{.{ .sheets = .{ 1, 2 }, .what = .gap, .off = 0.2 }} },
        .{ .by = .{ -0.2, -0.2, 0, 0 }, .faults = &.{} },
        .{ .by = .{ -0.8, -0.8, 0, 0 }, .faults = &.{} },
        // The last face is 3 from the first, past another wall and a gap: no wall of theirs
        .{ .by = .{ 0, 0, 0, 0.4 }, .faults = &.{.{ .sheets = .{ 2, 3 }, .what = .wall, .off = 0.4 }} },
        // A wall gone, a gap closed: one mesh on the other
        .{ .by = .{ 0, -1, 0, 0 }, .faults = &.{.{ .sheets = .{ 0, 1 }, .what = .crossing, .off = 1 }} },
        .{ .by = .{ 0, 0, -1, 0 }, .faults = &.{ .{ .sheets = .{ 1, 2 }, .what = .crossing, .off = 1 }, .{ .sheets = .{ 2, 3 }, .what = .wall, .off = 1 } } },
    };
    for (cases) |case| {
        errdefer std.debug.print("moved by {any}\n", .{case.by});
        var scene = try prongs(case.by);
        defer scene.deinit();
        try scene.expect(case.faults);
    }
}

test "walls: rules: a mesh with several faults is told of by one of its material, wherever the gaps stand" {
    talloc.begin();
    defer talloc.end();
    // A gap and the wall after it, then a wall gone, the gap after that, and the wall after it
    for ([_][4]f64{ .{ 0, 0, -0.2, 0 }, .{ 0, -1, -1.2, 0 } }, [_]What{ .wall, .crossing }, [_]usize{ 2, 3 }) |by, what, faults| {
        var scene = try prongs(by);
        defer scene.deinit();
        const found = try scene.find();
        try testing.expectEqual(faults, found.len);
        try testing.expectEqual(what, walls.worst(found).what);
    }
}

test "walls: rules: the most two alike polygons lose of a wall is allowed besides the share" {
    talloc.begin();
    defer talloc.end();
    for ([_]f64{ 1, 0.8 }) |keeps| {
        var scene = try prongs(.{ 0, 0, 0, 0.25 });
        defer scene.deinit();
        for (scene.sheets.items) |*s| s.keeps = keeps;
        try scene.expect(if (keeps == 1) &.{.{ .sheets = .{ 2, 3 }, .what = .wall, .off = 0.25 }} else &.{});
    }
}

test "walls: rules: two meshes that pass through each other cross, by more than the zone, and not at a place they share" {
    talloc.begin();
    defer talloc.end();
    // One corner of the second face's triangle through the first face, or not quite
    for ([_]f64{ -1.5, -1 - 0.5 * tol.zone, -0.5 }) |deep| {
        errdefer std.debug.print("a corner moved {d}\n", .{deep});
        var scene: Scene = .init();
        defer scene.deinit();
        _ = try scene.layer(0, -1);
        try scene.square(.{ 0, 0 }, .{ 6, 6 }, vec.ZERO3);
        _ = try scene.layer(1, 1);
        try scene.triangle(.{ .{ 1, 1 }, .{ 5, 1 }, .{ 2, 5 } }, .{ .{ deep, 0, 0 }, vec.ZERO3, vec.ZERO3 });
        const found = try scene.find();
        try testing.expectEqual(@as(usize, 1), found.len);
        try testing.expectEqual(if (deep < -1.1) What.crossing else .wall, found[0].what);
    }
}

test "walls: rules: off by no more than the zone, a wall of a few zones is as thick as the body says" {
    talloc.begin();
    defer talloc.end();
    for ([_]f64{ 0.9, 1.1 }) |zones| {
        var scene: Scene = .init();
        defer scene.deinit();
        _ = try scene.layer(0, -1);
        try scene.square(.{ 0, 0 }, .{ 6, 6 }, vec.ZERO3);
        _ = try scene.layer(5 * tol.zone, 1);
        try scene.square(.{ 1, 1 }, .{ 5, 4 }, .{ zones * tol.zone, 0, 0 });
        const found = try scene.find();
        try testing.expectEqual(@as(usize, if (zones < 1) 0 else 1), found.len);
    }
}

test "walls: rules: a face is met on the side two of its triangles share" {
    talloc.begin();
    defer talloc.end();
    // Two kites across each other, the middles of each one's halves over the other's fold
    var scene: Scene = .init();
    defer scene.deinit();
    for ([_]f64{ 0, 1 }, [_]f64{ -1, 1 }) |x, outward| {
        _ = try scene.layer(x, outward);
        const by: Vec3 = .{ 0.2 * x, 0, 0 };
        for ([_]f64{ 3, -3 }) |tip| try scene.triangle(if (x == 0) .{ .{ -tip, 0 }, .{ tip, 0 }, .{ 0, tip } } else .{ .{ 0, tip }, .{ 0, -tip }, .{ tip, 0 } }, @splat(by));
    }
    try scene.expect(&.{.{ .sheets = .{ 0, 1 }, .what = .wall, .off = 0.2 }});
}

test "walls: rules: a triangle leaning up to 60° from its surface is read, a sliver standing across it is not" {
    talloc.begin();
    defer talloc.end();
    // A corner of three rises 0.6 over a triangle so wide: at 23°, and at 72°
    for ([_]f64{ 1.4, 0.2 }) |wide| {
        errdefer std.debug.print("{d} wide\n", .{wide});
        var scene: Scene = .init();
        defer scene.deinit();
        _ = try scene.layer(0, -1);
        try scene.square(.{ 0, 0 }, .{ 6, 6 }, vec.ZERO3);
        _ = try scene.layer(1, 1);
        // Over the middle of one of the first face's triangles, (4, 2)
        const lo: Vec2 = .{ 4 - 0.35 * wide, 2 - 0.35 * wide };
        try scene.triangle(.{ lo, .{ lo[0] + wide, lo[1] }, .{ lo[0], lo[1] + wide } }, .{ .{ 0.2, 0, 0 }, .{ 0.2, 0, 0 }, .{ 0.8, 0, 0 } });
        const found = try scene.find();
        try testing.expectEqual(@as(usize, if (wide > 1) 1 else 0), found.len);
    }
}

test "walls: rules: two faces within 45° of facing each other are a wall's sides, and a corner's are not" {
    talloc.begin();
    defer talloc.end();
    for ([_]f64{ 40, 50 }) |degrees| {
        errdefer std.debug.print("{d}° from facing\n", .{degrees});
        const a = degrees * std.math.pi / 180.0;
        var scene: Scene = .init();
        defer scene.deinit();
        _ = try scene.layer(0, -1);
        try scene.square(.{ -3, 0 }, .{ 6, 6 }, vec.ZERO3);
        const n: Vec3 = .{ @cos(a), @sin(a), 0 };
        _ = try scene.sheet(try scene.body.geometry.addPlane(talloc.allocator(), .{ .frame = Frame.init(.{ 1, 3, 3 }, vec.Z3, n) }), true);
        try scene.square(.{ -0.5, -0.2 }, .{ 0.5, 0.2 }, vec.scale(n, 0.4));
        const found = try scene.find();
        try testing.expectEqual(@as(usize, if (degrees < 45) 1 else 0), found.len);
    }
}

/// A patch of a cylinder's surface as one square of chords, `u` from `at` through `turn`.
fn patch(scene: *Scene, frame: Frame, r: f64, same_sense: bool, at: f64, turn: f64) !void {
    _ = try scene.sheet(try scene.body.geometry.addCylinder(talloc.allocator(), .{ .frame = frame, .r = r }), same_sense);
    try scene.square(.{ at, -0.4 }, .{ at + turn, 0.4 }, vec.ZERO3);
}

test "walls: rules: the far side of a bore is no gap of the near one" {
    talloc.begin();
    defer talloc.end();
    // The bore's own two sides, cut in six: 1 across, less a quarter of the chords
    var bore: Scene = .init();
    defer bore.deinit();
    for (0..2) |side| {
        const turn = @as(f64, @floatFromInt(side)) * std.math.pi;
        // Two surfaces, or the rule of one surface answers first
        try patch(&bore, Frame.init(.{ 0, 0, 1e-3 * turn }, vec.X3, vec.Z3), 0.5, false, turn, std.math.pi / 3.0);
    }
    try bore.expect(&.{});
}

test "walls: rules: each direction is refined where its chords err, and one that errs by a fourth of the most with it" {
    talloc.begin();
    defer talloc.end();
    // A wall between a torus' side and a plane aslant to its axis: how far it turns about the axis, and about
    // the tube, and what is to be refined
    const Case = struct { turns: [2]f64, refine: [2]bool };
    for ([_]Case{
        .{ .turns = .{ 0.2, 0.05 }, .refine = .{ true, false } },
        .{ .turns = .{ 0.2, 0.35 }, .refine = .{ true, true } },
        .{ .turns = .{ 0.02, 0.4 }, .refine = .{ false, true } },
    }) |case| {
        errdefer std.debug.print("turns {any}\n", .{case.turns});
        var scene: Scene = .init();
        defer scene.deinit();
        _ = try scene.layer(5.003, 1);
        try scene.square(.{ -6, -6 }, .{ 6, 6 }, vec.ZERO3);
        _ = try scene.sheet(try scene.body.geometry.addTorus(talloc.allocator(), .{ .frame = Frame.init(vec.ZERO3, vec.X3, vec.Z3), .major = 4, .minor = 1 }), false);
        const half: Vec2 = .{ case.turns[0] / 2, case.turns[1] / 2 };
        try scene.square(.{ -half[0], -half[1] }, half, vec.ZERO3);
        const found = try scene.find();
        try testing.expectEqual(@as(usize, 1), found.len);
        try testing.expectEqual([2]bool{ false, false }, found[0].refine[0]);
        try testing.expectEqual(case.refine, found[0].refine[1]);
    }
    // The wall between two bores crossing, alike to the last digit: neither's bow is made good by the other's
    var bars: Scene = .init();
    defer bars.deinit();
    try patch(&bars, Frame.init(vec.ZERO3, vec.X3, vec.Z3), 1, false, -0.4, 0.8);
    try patch(&bars, Frame.init(.{ 2.05, 0, 0 }, .{ -1, 0, 0 }, vec.Y3), 1, false, -0.4, 0.8);
    const found = try bars.find();
    try testing.expectEqual(@as(usize, 1), found.len);
    for (found[0].refine) |way| try testing.expectEqual([2]bool{ true, false }, way);
}

test "walls: rules: two faces that bow alike one way are refined for the other, and across each other each for its own" {
    talloc.begin();
    defer talloc.end();
    // The outside of a torus, 5 from its axis, and over it 0.05 off: another turned as far about an
    // axis beside its own and further about the tube, then a cylinder that lies across it
    for ([_]bool{ false, true }) |across| {
        errdefer std.debug.print("across: {}\n", .{across});
        var scene: Scene = .init();
        defer scene.deinit();
        const a = talloc.allocator();
        _ = try scene.sheet(try scene.body.geometry.addTorus(a, .{ .frame = Frame.init(vec.ZERO3, vec.X3, vec.Z3), .major = 4, .minor = 1 }), false);
        try scene.square(.{ -0.25, if (across) -0.32 else -0.1 }, .{ 0.25, if (across) 0.32 else 0.1 }, vec.ZERO3);
        if (across) {
            _ = try scene.sheet(try scene.body.geometry.addCylinder(a, .{ .frame = Frame.init(.{ 0.05, 0, 0 }, vec.X3, vec.Y3), .r = 5 }), true);
            try scene.square(.{ -0.2, -1.3 }, .{ 0.2, 1.3 }, vec.ZERO3);
        } else {
            _ = try scene.sheet(try scene.body.geometry.addTorus(a, .{ .frame = Frame.init(.{ 0, 0.01, 0 }, vec.X3, vec.Z3), .major = 4.05, .minor = 1 }), true);
            try scene.square(.{ -0.25, -0.32 }, .{ 0.25, 0.32 }, vec.ZERO3);
        }
        const found = try scene.find();
        try testing.expectEqual(@as(usize, 1), found.len);
        errdefer std.debug.print("{any}\n", .{found[0]});
        try testing.expectEqual([2][2]bool{ .{ across, false }, .{ across, !across } }, found[0].refine);
    }
}
