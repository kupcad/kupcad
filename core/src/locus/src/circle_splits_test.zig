//! Where a circle is split decides nothing (D7), through everything that is made of a sketch: seven
//! ordinary profiles with arcs, each drawn whole, with its arcs cut near its corners or anywhere,
//! and turned so that a circle's own seam, the point to +x of its centre, falls a zone or so to
//! either side of a corner. Every one is made; its area, and its volume swept straight or round,
//! are the closed form's (by Green and Pappus, not the kernel's); its offsets, hull, slices, places
//! of points, hits of rays and mesh are those of the profile as first drawn. The audit of
//! circle splits of 2026-12-27 found each reader of a circle decided its split for itself.
//!
//! Beside them pairs of sheets with an arc of half a turn, less or more by nothing, a few of the
//! last digits or a few zones: one outcome in every frame, and the union and the intersection
//! together the two sheets' area (find oh).

const std = @import("std");
const testing = std.testing;
const talloc = @import("test_alloc.zig");
const vec = @import("math/vec.zig");
const Tolerance = @import("tolerance.zig").Tolerance;
const diagnostics = @import("diagnostics.zig");
const Body = @import("topology/body.zig").Body;
const check = @import("topology/check.zig");
const overlay = @import("sketch/overlay.zig");
const sketch_boolean = @import("sketch/boolean.zig");
const sketch_hull = @import("sketch/hull.zig");
const offset = @import("sketch/offset.zig");
const sweep = @import("construct/sweep.zig");
const section = @import("boolean/section.zig");
const mass = @import("measure/mass.zig");
const tessellate = @import("mesh/tessellate.zig");
const step_write = @import("io/step_write.zig");
const body_json = @import("io/body_json.zig");
const Smooth = @import("topology/smooth.zig").Smooth;
const FaceIndex = @import("query/index.zig").FaceIndex;
const point_in_body = @import("query/point_in_body.zig");
const raycast = @import("query/raycast.zig");
const Diagnostics = diagnostics.Diagnostics;
const InputEdge = overlay.InputEdge;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

/// The nightly's tier (`boolean/matrix_test.zig`).
const FULL: bool = @import("test_paths").edge_matrix_full;
const PI = std.math.pi;
const zone: f64 = 1e-5;
const tol = Tolerance.fromZone(zone);
/// The profiles' size, and how far their middle is from the axis they are turned about, in it.
const SIZES = [_]f64{ 100 * zone, 1, 300 };
const FROM_AXIS: f64 = 4;
/// How far past a corner a circle's seam, or a cut, is put, in zones.
const PAST = if (FULL) [_]f64{ -2, -1.1, -0.9, -0.5, -0.1, 0.1, 0.5, 0.9, 1.1, 2 } else [_]f64{ -0.9, 0.5, 1.1 };
/// The turns whose seams are nowhere near a corner; the last is mirrored.
const TURNS = [_]f64{ 0, 1.2345, 4.4 };
/// The arcs' cuts of one sheet at the most, two near its ends and these anywhere.
const CUTS: usize = 3;
const MOST_EDGES: usize = 4 * (CUTS + 3);
/// The angles a profile is turned through, and near half a turn how far off it, in zones.
const ANGLES = [_]f64{ PI / 2.0, PI, PI, PI, 4.2, 2 * PI };
const PAST_HALF = [_]f64{ 0, -2.3, 0.4, 2.3, 0, 0 };
/// How near a measure is the closed form's: this many zones over the outline or the skin.
const CLOSE: f64 = 0.02;
/// Points and rays asked of each body.
const PLACES: usize = if (FULL) 40 else 8;
/// Offsets, as shares of the size, and slices, as shares of what the body reaches.
const OFFSETS = [_]struct { by: f64, join: offset.Join }{ .{ .by = 0.1, .join = .round }, .{ .by = -0.1, .join = .round }, .{ .by = 0.1, .join = .miter }, .{ .by = 0.1, .join = .square }, .{ .by = 0.03, .join = .round }, .{ .by = 0.03, .join = .bevel }, .{ .by = -0.03, .join = .miter } };
const SLICES = [_]f64{ 0.13, 0.61 };
/// How many more triangles a mesh may take for where the circles are split.
const MORE_TRIANGLES: usize = 2;
const SEED: u64 = 20261229;

/// Pairs of sheets with an arc of about half a turn.
const HALF_PAIRS: usize = if (FULL) 400 else 24;
const HALF_SIZES = [_]f64{ 10 * zone, 1, 1e3 };
const HalfTurn = enum { exact, digits, zones };
/// How far their sums may be off the two sheets' areas: the welding moves an outline by a zone
/// or two; and one frame's from another's.
const SUM_CLOSE: f64 = 4;
const FRAME_CLOSE: f64 = 0.02;

const Profile = enum { segment, long_segment, slot, bent_slot, crescent, disc, half_disc };

/// A side of a profile: a line, or an arc of a circle from an angle by a turn, as drawn.
const Side = struct {
    a: Vec2,
    b: Vec2,
    arc: ?struct { c: Vec2, r: f64, from: f64, turn: f64 } = null,

    fn round(c: Vec2, r: f64, from: f64, turn: f64) Side {
        return .{ .a = on(c, r, from), .b = on(c, r, from + turn), .arc = .{ .c = c, .r = r, .from = from, .turn = turn } };
    }

    /// Its share of the outline's length, of twice its area, and of the area's moment about the y
    /// axis: `∮ds`, `∮(x dy − y dx)` and `∮x²/2 dy` along it.
    fn shares(self: Side) [3]f64 {
        const a = self.a;
        const b = self.b;
        const arc = self.arc orelse return .{ vec.distance2(a, b), a[0] * b[1] - a[1] * b[0], (b[1] - a[1]) * (a[0] * a[0] + a[0] * b[0] + b[0] * b[0]) / 6 };
        const c = arc.c;
        const r = arc.r;
        const s0 = @sin(arc.from);
        const s1 = @sin(arc.from + arc.turn);
        const c0 = @cos(arc.from);
        const c1 = @cos(arc.from + arc.turn);
        const squares = (arc.turn + s1 * c1 - s0 * c0) / 2;
        return .{
            r * @abs(arc.turn),
            r * r * arc.turn + r * (c[0] * (s1 - s0) - c[1] * (c1 - c0)),
            r / 2 * (c[0] * c[0] * (s1 - s0) + 2 * c[0] * r * squares + r * r * (s1 - s0 - (s1 * s1 * s1 - s0 * s0 * s0) / 3)),
        };
    }
};

fn on(c: Vec2, r: f64, angle: f64) Vec2 {
    return .{ c[0] + r * @cos(angle), c[1] + r * @sin(angle) };
}

fn between(a: Side, b: Side) Side {
    return .{ .a = a.b, .b = b.a };
}

/// `side` with its ends put on those beside it, which its own circle's points round otherwise.
fn joined(side: Side, a: Side, b: Side) Side {
    return .{ .a = a.b, .b = b.a, .arc = side.arc };
}

/// The profile of size `r`, counter-clockwise, `FROM_AXIS` sizes to +x of the y axis.
fn sidesOf(profile: Profile, r: f64, out: *[4]Side) []const Side {
    const at: Vec2 = .{ FROM_AXIS * r, r / 3 };
    switch (profile) {
        .segment => {
            const round = Side.round(at, r, -1.1, 2.2);
            out[0..2].* = .{ round, between(round, round) };
            return out[0..2];
        },
        .long_segment => {
            const round = Side.round(at, r, -1.9, 4.4);
            out[0..2].* = .{ round, between(round, round) };
            return out[0..2];
        },
        .slot => {
            const x = Side.round(at, r / 2, -PI / 2.0, PI);
            const y = Side.round(.{ at[0] - r, at[1] }, r / 2, PI / 2.0, PI);
            out.* = .{ x, between(x, y), y, between(y, x) };
            return out;
        },
        .bent_slot => {
            const wide = r / 5;
            const outer = Side.round(at, r + wide, 0.3, 2.4);
            const inner = Side.round(at, r - wide, 2.7, -2.4);
            const far = Side.round(on(at, r, 2.7), wide, 2.7, PI);
            const near = Side.round(on(at, r, 0.3), wide, 0.3 + PI, PI);
            out.* = .{ outer, joined(far, outer, inner), inner, joined(near, inner, outer) };
            return out;
        },
        .crescent => {
            // The inner arc of a circle twice as large through the outer one's ends
            const outer = Side.round(at, r, 0.5, 2.6);
            const half = std.math.asin(@sin(@as(f64, 1.3)) / 2);
            const c = on(at, r * @cos(1.3) - 2 * r * @cos(half), 1.8);
            const inner = Side.round(c, 2 * r, 1.8 + half, -2 * half);
            out[0..2].* = .{ outer, joined(inner, outer, outer) };
            return out[0..2];
        },
        .disc => {
            const x = Side.round(at, r, 0.7, PI);
            const y = Side.round(at, r, 0.7 + PI, PI);
            out[0..2].* = .{ x, joined(y, x, x) };
            return out[0..2];
        },
        .half_disc => {
            const round = Side.round(at, r, 0, PI);
            out[0..2].* = .{ round, between(round, round) };
            return out[0..2];
        },
    }
}

/// A turn about the origin, after a mirror in the x axis.
const Frame = struct {
    cos: f64 = 1,
    sin: f64 = 0,
    mirrored: bool = false,
    by: Vec2 = .{ 0, 0 },

    fn turned(angle: f64, mirrored: bool) Frame {
        return .{ .cos = @cos(angle), .sin = @sin(angle), .mirrored = mirrored };
    }

    fn at(self: Frame, p: Vec2) Vec2 {
        const y = if (self.mirrored) -p[1] else p[1];
        return .{ self.cos * p[0] - self.sin * y + self.by[0], self.sin * p[0] + self.cos * y + self.by[1] };
    }

    fn at3(self: Frame, p: Vec3) Vec3 {
        const q = self.at(.{ p[0], p[1] });
        return .{ q[0], q[1], p[2] };
    }

    fn edge(self: Frame, e: InputEdge) InputEdge {
        return .{ .a = self.at(e.a), .b = self.at(e.b), .arc = if (e.arc) |arc| .{ .c = self.at(arc.c), .r = arc.r, .ccw = arc.ccw != self.mirrored } else null };
    }
};

/// Where the arcs of a sheet are cut: nowhere, this many zones from each of their ends, or
/// anywhere.
const Cut = union(enum) { whole, past: f64, anywhere };

/// `side` as edges, cut as `cut` says, into `out`.
fn drawn(side: Side, cut: Cut, random: std.Random, out: *std.ArrayList(InputEdge)) void {
    const arc = side.arc orelse return out.appendAssumeCapacity(.{ .a = side.a, .b = side.b });
    const curve: overlay.Arc = .{ .c = arc.c, .r = arc.r, .ccw = arc.turn > 0 };
    var cuts: [CUTS]f64 = undefined;
    const n: usize = switch (cut) {
        .whole => 0,
        .past => |d| ends: {
            const near = @abs(d) * zone / arc.r / @abs(arc.turn);
            cuts[0..2].* = .{ near, 1 - near };
            break :ends 2;
        },
        .anywhere => all: {
            for (&cuts) |*x| x.* = 0.02 + 0.96 * random.float(f64);
            std.mem.sort(f64, &cuts, {}, std.sort.asc(f64));
            break :all CUTS;
        },
    };
    var from = side.a;
    for (cuts[0..n]) |x| {
        const p = on(arc.c, arc.r, arc.from + arc.turn * x);
        out.appendAssumeCapacity(.{ .a = from, .b = p, .arc = curve });
        from = p;
    }
    out.appendAssumeCapacity(.{ .a = from, .b = side.b, .arc = curve });
}

fn sheetOf(allocator: std.mem.Allocator, sides: []const Side, cut: Cut, random: std.Random, frame: Frame, diag: *Diagnostics) !Body {
    var buffer: [MOST_EDGES]InputEdge = undefined;
    var edges: std.ArrayList(InputEdge) = .initBuffer(&buffer);
    for (sides) |side| drawn(side, cut, random, &edges);
    for (edges.items) |*e| e.* = frame.edge(e.*);
    return sketch_boolean.evenOddEdges(allocator, tol, &.{edges.items}, diag);
}

fn areaOf(body: *const Body, diag: *Diagnostics) !f64 {
    if (body.isEmpty()) return 0;
    return (try mass.mass(body, .{}, diag)).area;
}

/// The vertices of `body` that decide something: all but a circle's seams (`Smooth.at`).
fn cornersOf(allocator: std.mem.Allocator, body: *const Body) !usize {
    var smooth = try Smooth.init(allocator, body);
    defer smooth.deinit(allocator);
    var count: usize = 0;
    for (body.vertices.items, 0..) |v, i| count += @intFromBool(!v.tombstone and !smooth.at(@fromBackingInt(@intCast(i))));
    return count;
}

/// What a profile's first drawing gives, for the others to give too.
const Seen = struct {
    offsets: [OFFSETS.len]f64 = @splat(0),
    hull: f64 = 0,
    /// The corners of the offsets, then of the hull.
    corners: [OFFSETS.len + 1]usize = @splat(0),
    drawn: usize = 0,
    solids: [1 + ANGLES.len]Solid = @splat(.{}),

    const Solid = struct {
        slices: [SLICES.len]?f64 = @splat(null),
        triangles: usize = 0,
        inside: [PLACES]point_in_body.Place = undefined,
        hits: [PLACES]usize = @splat(0),
    };
};

/// Zones of `measured` off `want`, spread over `over`.
fn zonesOff(measured: f64, want: f64, over: f64) f64 {
    return @abs(measured - want) / (over * zone);
}

fn expectClose(what: []const u8, measured: f64, want: f64, over: f64) !void {
    const off = zonesOff(measured, want, over);
    errdefer std.debug.print("{s}: {d} for {d}, {d} zones off\n", .{ what, measured, want, off });
    try testing.expect(off <= CLOSE);
}

/// A drawing of `profile`, size `r`, through every maker and measure; the first of its kind into
/// `seen`, the others as it was.
fn expectSame(allocator: std.mem.Allocator, sides: []const Side, r: f64, cut: Cut, frame: Frame, random: std.Random, seen: *Seen, first: bool) !void {
    var diag = Diagnostics.init(allocator);
    errdefer for (diag.findings.items) |f| std.debug.print("  {t} [{s}] measured {d} threshold {d}\n", .{ f.code, f.label, f.measured, f.threshold });
    var length: f64 = 0;
    var area: f64 = 0;
    var moment: f64 = 0;
    for (sides) |side| {
        const s = side.shares();
        length += s[0];
        area += s[1] / 2;
        moment += s[2];
    }
    const sheet = try sheetOf(allocator, sides, cut, random, frame, &diag);
    try expectClose("area", try areaOf(&sheet, &diag), area, length);
    var corners: [OFFSETS.len + 1]usize = undefined;
    for (OFFSETS, &seen.offsets, corners[0..OFFSETS.len]) |how, *was, *count| {
        const grown = try offset.offset(allocator, &sheet, how.by * r, how.join, 4, .{}, &diag);
        count.* = try cornersOf(allocator, &grown);
        const x = try areaOf(&grown, &diag);
        if (first) was.* = x else try expectClose("an offset", x, was.*, length);
    }
    const hulled = try sketch_hull.hull(allocator, &.{&sheet}, .{}, &diag);
    corners[OFFSETS.len] = try cornersOf(allocator, &hulled);
    if (first) seen.corners = corners else try testing.expectEqual(seen.corners, corners);
    const around = try areaOf(&hulled, &diag);
    if (first) seen.hull = around else try expectClose("the hull", around, seen.hull, length);
    seen.drawn += 1;
    for (0..1 + ANGLES.len) |how| {
        // Every way of the first drawing, and of the others a third each in the fast tier
        if (!FULL and !first and (how + seen.drawn) % 3 != 0) continue;
        errdefer std.debug.print("  swept way {d}\n", .{how});
        const angle = if (how == 0) 0 else ANGLES[how - 1] + PAST_HALF[how - 1] * zone / r;
        // A mirror turns the axis round
        const up = frame.at(.{ 0, if (frame.mirrored) -1 else 1 });
        const solid = if (how == 0) try sweep.extrude(allocator, &sheet, .{ 0, 0, r }, .{}, &diag) else try sweep.revolve(allocator, &sheet, vec.ZERO3, .{ up[0], up[1], 0 }, angle, .{}, &diag);
        const report = try check.run(allocator, &solid, .global);
        try testing.expect(report.first() == null);
        const measured = try mass.mass(&solid, .{}, &diag);
        try expectClose("a volume", measured.volume, if (how == 0) area * r else moment * angle, measured.area);
        try expectSolid(allocator, &solid, r, how, frame, &seen.solids[how], first, &diag);
    }
}

fn expectSolid(allocator: std.mem.Allocator, solid: *const Body, r: f64, how: usize, frame: Frame, seen: *Seen.Solid, first: bool, diag: *Diagnostics) !void {
    const reach = (FROM_AXIS + 1.3) * r;
    const low: Vec3 = if (how == 0) .{ 2 * r, -r, -0.1 * r } else .{ -reach, -r, -reach };
    const high: Vec3 = if (how == 0) .{ reach, 1.6 * r, 1.1 * r } else .{ reach, 1.6 * r, reach };
    for (SLICES, &seen.slices) |share, *was| {
        const height = if (how == 0) share * r else (share - 0.5) * 2 * FROM_AXIS * r;
        // A plane beside a torus's axis is not cut yet: of no drawing then
        const x = if (section.slice(allocator, solid, height, .{}, diag)) |cut| try areaOf(&cut, diag) else |err| switch (err) {
            error.NotImplemented => null,
            else => return err,
        };
        if (first) was.* = x;
        try testing.expectEqual(was.* == null, x == null);
        if (x) |area| try expectClose("a slice", area, was.*.?, 10 * r);
    }
    const mesh = try tessellate.tessellate(allocator, solid, .{ .segments = 48 }, .{}, diag);
    for (mesh.faces) |f| try testing.expect(f.status != .failed);
    if (first) seen.triangles = mesh.triangles.len else if (mesh.triangles.len > MORE_TRIANGLES * seen.triangles) {
        std.debug.print("{d} triangles for {d}\n", .{ mesh.triangles.len, seen.triangles });
        return error.TestExpectedEqual;
    }
    const index = try FaceIndex.build(allocator, solid, diag);
    // The same places of every drawing
    var prng = std.Random.DefaultPrng.init(SEED);
    const random = prng.random();
    for (&seen.inside, &seen.hits) |*place, *hits| {
        var ends: [2]Vec3 = undefined;
        for (&ends) |*p| for (p, low, high) |*x, lo, hi| {
            x.* = lo + (hi - lo) * random.float(f64);
        };
        const p = frame.at3(ends[0]);
        const q = frame.at3(ends[1]);
        const is = try point_in_body.classify(allocator, solid, &index, p, .{}, diag);
        const meets = (try raycast.cast(allocator, solid, &index, p, q, .{}, diag)).len;
        if (first) place.* = is else try testing.expectEqual(place.*, is);
        if (first) hits.* = meets else try testing.expectEqual(hits.*, meets);
    }
    _ = try step_write.write(allocator, &.{solid});
    const again = try body_json.load(allocator, try body_json.dump(allocator, solid));
    try testing.expectEqual((try mass.mass(solid, .{}, diag)).volume, (try mass.mass(&again, .{}, diag)).volume);
}

test "edge matrix, circle splits: a profile with its circles split elsewhere is made, measured, cut and meshed as the profile it is" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(SEED);
    const random = prng.random();
    for (std.enums.values(Profile)) |profile| for (SIZES) |r| {
        var buffer: [4]Side = undefined;
        const sides = sidesOf(profile, r, &buffer);
        var seen: Seen = .{};
        var asked: usize = 0;
        for (TURNS, 0..) |angle, k| for ([_]Cut{ .whole, .anywhere, .{ .past = 0.5 }, .{ .past = 1.5 } }) |cut| {
            errdefer std.debug.print("{t}, size {d}, turned {d}, cut {any}\n", .{ profile, r, angle, cut });
            try inArena(sides, r, cut, .turned(angle, k + 1 == TURNS.len), random, &seen, asked == 0);
            asked += 1;
        };
        for (sides) |side| {
            const arc = side.arc orelse continue;
            for ([_]f64{ arc.from, arc.from + arc.turn }) |corner| for (PAST) |past| {
                errdefer std.debug.print("{t}, size {d}, a corner {d} zones past the seam\n", .{ profile, r, past });
                try inArena(sides, r, if (asked % 3 == 0) .anywhere else .whole, .turned(past * zone / arc.r - corner, false), random, &seen, false);
                asked += 1;
            };
        }
    };
}

fn inArena(sides: []const Side, r: f64, cut: Cut, frame: Frame, random: std.Random, seen: *Seen, first: bool) !void {
    var arena = std.heap.ArenaAllocator.init(talloc.allocator());
    defer arena.deinit();
    try expectSame(arena.allocator(), sides, r, cut, frame, random, seen, first);
}

/// A cap of about half a turn on its chord, or with `long` a bar with the arc at its end.
fn capped(c: Vec2, r: f64, from: f64, turn: f64, long: f64, out: *[4]Side) []const Side {
    const round = Side.round(c, r, from, turn);
    if (long == 0) {
        out[0..2].* = .{ round, between(round, round) };
        return out[0..2];
    }
    const back = vec.scale2(.{ @cos(from + turn / 2), @sin(from + turn / 2) }, -long);
    const p = vec.add2(round.b, back);
    const q = vec.add2(round.a, back);
    out.* = .{ round, .{ .a = round.b, .b = p }, .{ .a = p, .b = q }, .{ .a = q, .b = round.a } };
    return out;
}

/// The frames a pair is asked in: about the origin and away from it, mirrored or not.
const PAIR_FRAMES = [_]Frame{
    .{},
    .{ .cos = 0, .sin = 1 },
    .{ .mirrored = true },
    .turned(0.7, false),
    .{ .cos = @cos(2.1), .sin = @sin(2.1), .mirrored = true, .by = .{ -11.7, 5.9 } },
    .{ .cos = @cos(4.4), .sin = @sin(4.4), .by = .{ 3.3, -7.1 } },
};

test "edge matrix, circle splits: two sheets with an arc of about half a turn are joined, cut and met alike in every frame, and their union and intersection are the two (find oh)" {
    talloc.begin();
    defer talloc.end();
    var made: usize = 0;
    for (HALF_SIZES) |r| for (std.enums.values(HalfTurn)) |how| {
        var prng = std.Random.DefaultPrng.init(SEED);
        const random = prng.random();
        for (0..HALF_PAIRS) |case| {
            errdefer std.debug.print("size {d}, {t}, pair {d}\n", .{ r, how, case });
            var turns: [2]f64 = @splat(PI);
            for (&turns) |*x| switch (how) {
                .exact => {},
                .digits => x.* += 4e-16 * @as(f64, @floatFromInt(random.intRangeAtMost(i32, -4, 4))),
                .zones => x.* += 6 * (random.float(f64) - 0.5) * zone / r,
            };
            const from: f64 = if (random.boolean()) 0 else std.math.tau * random.float(f64);
            // Beside each other, or one past the other along the arcs' middle, or over one chord
            var off: Vec2 = if (random.boolean()) .{ 3 * (random.float(f64) - 0.5) * zone, 3 * (random.float(f64) - 0.5) * zone } else on(.{ 0, 0 }, 4 * (random.float(f64) - 0.5) * zone, from + PI / 2.0);
            var other = r + 3 * (random.float(f64) - 0.5) * zone;
            const long: [2]f64 = .{ if (random.boolean()) 0 else 2 * r, if (random.boolean()) 0 else 3 * r };
            var buffers: [2][4]Side = undefined;
            var second = from;
            if (case % 3 == 0) {
                // Its circle through the first's ends, its centre up to three zones along the middle
                turns[0] = PI;
                const past = 6 * (random.float(f64) - 0.5) * zone;
                off = on(.{ 0, 0 }, past, from + PI / 2.0);
                other = std.math.hypot(r, past);
                turns[1] = PI + 2 * std.math.atan2(past, r);
                second = from - std.math.atan2(past, r);
            }
            const sheets = [2][]const Side{ capped(.{ 0, 0 }, r, from, turns[0], long[0], &buffers[0]), capped(off, other, second, turns[1], long[1], &buffers[1]) };
            var areas: [PAIR_FRAMES.len][3]?f64 = undefined;
            for (PAIR_FRAMES, &areas) |frame, *all| {
                var arena = std.heap.ArenaAllocator.init(talloc.allocator());
                defer arena.deinit();
                const allocator = arena.allocator();
                var diag = Diagnostics.init(allocator);
                errdefer {
                    std.debug.print("{any}\n{any}\n", .{ frame, sheets });
                    for (diag.findings.items) |g| std.debug.print("  {t} [{s}] measured {d} threshold {d}\n", .{ g.code, g.label, g.measured, g.threshold });
                }
                const x = try sheetOf(allocator, sheets[0], .whole, random, frame, &diag);
                const y = try sheetOf(allocator, sheets[1], .whole, random, frame, &diag);
                for (all, [_]sketch_boolean.Op{ .@"union", .difference, .intersection }) |*area, op| {
                    area.* = null;
                    const result = sketch_boolean.boolean(allocator, &.{ &x, &y }, op, .{}, &diag) catch continue;
                    area.* = try areaOf(&result, &diag);
                    made += 1;
                }
            }
            var own: f64 = 0;
            for (sheets) |sheet| for (sheet) |side| {
                own += side.shares()[1] / 2;
            };
            for (areas, 0..) |all, f| {
                errdefer std.debug.print("frame {d}: {any}, first {any}, the two {d}\n", .{ f, all, areas[0], own });
                for (all, areas[0]) |x, was| {
                    try testing.expectEqual(was == null, x == null);
                    if (x) |area| try testing.expect(zonesOff(area, was.?, r) <= FRAME_CLOSE);
                }
                if (all[0] != null and all[2] != null) try testing.expect(zonesOff(all[0].? + all[2].?, own, (long[0] + long[1]) + 4 * PI * r) <= SUM_CLOSE);
            }
        }
    };
    try testing.expect(made > 0);
}
