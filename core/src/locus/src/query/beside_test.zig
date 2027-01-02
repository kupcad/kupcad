//! What `beside.zig` says of a run beside a feature, against places along it told one by one: every
//! kind of run against every kind of feature, drawn at the sizes the overlap rules ask about, and the
//! runs of several features' joint hold.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const canonical = @import("../geometry/canonical.zig");
const incidence = @import("../geometry/incidence.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const talloc = @import("../test_alloc.zig");
const work = @import("../work.zig");
const test_bodies = @import("../construct/test_bodies.zig");
const test_moves = @import("../test_moves.zig");
const primitives = @import("../construct/primitives.zig");
const transform = @import("../construct/transform.zig");
const planar_faces = @import("../intersect/planar_faces.zig");
const beside = @import("beside.zig");
const Vec3 = vec.Vec3;

/// How many runs each pair of kinds is drawn, and how many places of each are told.
const DRAWS = 120;
const PLACES = 1500;
/// How far past the farthest of the places the answer may be, as a part of the run's length: the
/// places' step twice over, which a distance changes by less than.
const STEP: f64 = 2.0 / @as(f64, PLACES);
const ROUNDING = 1e-12;
const TURN = geometry.TWO_PI;

const RunKind = enum { segment, arc };
const FeatureKind = enum { point, segment, arc, whole, plane, cylinder, cone, sphere, torus, extrusion };

const Draw = struct {
    random: std.Random,

    fn between(self: Draw, lo: f64, hi: f64) f64 {
        return lo + (hi - lo) * self.random.float(f64);
    }

    /// A size over six decades.
    fn size(self: Draw) f64 {
        return std.math.pow(f64, 10, self.between(-4, 2));
    }

    fn point(self: Draw, wide: f64) Vec3 {
        return .{ self.between(-wide, wide), self.between(-wide, wide), self.between(-wide, wide) };
    }

    /// Some way, one of the axes now and then, so that runs and features are level and about one axis.
    fn way(self: Draw) Vec3 {
        if (self.random.uintLessThan(u32, 3) == 0) return vec.Z3;
        return vec.normalized(self.point(1)) orelse vec.Z3;
    }

    fn circle(self: Draw, wide: f64) curves.Circle {
        const c = if (self.random.uintLessThan(u32, 4) == 0) vec.ZERO3 else self.point(wide);
        return .inPlane(c, self.way(), wide * self.between(0.05, 2));
    }

    fn arc(self: Draw, wide: f64) @import("distance.zig").Arc {
        const from = self.between(-TURN, TURN);
        return .{ .circle = self.circle(wide), .from = from, .to = from + TURN * self.between(0.01, 1) };
    }

    fn run(self: Draw, kind: RunKind, wide: f64) beside.Run {
        return switch (kind) {
            .segment => .{ .segment = .{ self.point(wide), self.point(wide) } },
            .arc => .{ .arc = self.arc(wide) },
        };
    }

    fn feature(self: Draw, kind: FeatureKind, wide: f64) beside.Feature {
        const frame: geometry.Frame = .fromAxis(if (self.random.uintLessThan(u32, 3) == 0) vec.ZERO3 else self.point(wide), self.way());
        const r = wide * self.between(0.05, 2);
        const surface: surfaces.Surface = switch (kind) {
            .point => return .{ .point = .{ .p = self.point(wide) } },
            .segment => return .{ .segment = .{ self.point(wide), self.point(wide) } },
            .arc => return .{ .arc = self.arc(wide) },
            .whole => return .{ .arc = .{ .circle = self.circle(wide), .from = 0, .to = TURN } },
            .plane => return .{ .plane = .{ .n = frame.z, .d = vec.dot(frame.z, frame.origin) } },
            .cylinder => .{ .cylinder = .{ .frame = frame, .r = r } },
            .cone => .{ .cone = .{ .frame = frame, .r = r, .half_angle = self.between(0.05, 1.5) * @as(f64, if (self.random.boolean()) 1 else -1) } },
            .sphere => .{ .sphere = .{ .frame = frame, .r = r } },
            .torus => .{ .torus = .{ .frame = frame, .major = r, .minor = r * self.between(0.1, 1.5) } },
            .extrusion => .{ .extrusion = .{ .curve = .{ .circle = self.circle(wide) }, .d = self.way() } },
        };
        return .{ .surface = .{ .of = surface, .approx = 1e-9 * wide } };
    }
};

fn lengthOf(run: beside.Run) f64 {
    return switch (run) {
        .segment => |s| vec.distance(s[0], s[1]),
        .arc => |a| a.circle.r * (a.to - a.from),
    };
}

fn place(run: beside.Run, k: usize) f64 {
    const ends = run.range();
    return ends[0] + (ends[1] - ends[0]) * @as(f64, @floatFromInt(k)) / PLACES;
}

test "beside: the farthest a run gets from a feature is no nearer than any place of it and is at one, whatever the two are" {
    var prng: std.Random.DefaultPrng = .init(0xbe51de);
    const draw: Draw = .{ .random = prng.random() };
    for (std.enums.values(RunKind)) |by| for (std.enums.values(FeatureKind)) |to| for (0..DRAWS) |i| {
        if (to == .extrusion) continue;
        const wide = draw.size();
        const run = draw.run(by, wide);
        const feature = draw.feature(to, wide);
        errdefer std.debug.print("{t} {t} draw {d}: {any}\n{any}\n", .{ by, to, i, run, feature });
        const far = beside.farthest(run, feature).?;
        var told: f64 = 0;
        for (0..PLACES + 1) |k| told = @max(told, feature.from(run.at(place(run, k))));
        try testing.expect(far >= told - ROUNDING * wide);
        try testing.expect(far <= told + STEP * lengthOf(run));
    };
}

test "beside: an arc past another circle's axis is farthest from the circle beside it" {
    // The distance turns there in a crest as sharp as the miss is small, which the polynomials of the two
    // nearest lost: 5e-7 too near
    const run: beside.Run = .{ .arc = .{ .circle = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .r = 13693.878885307033 }, .from = -1.5380143303421954, .to = -1.538010055288407 } };
    const other: curves.Circle = .{ .c = .{ 439.05004350635625, -13721.203732414238, 39.795687616074126 }, .x = .{ 0.9832186777932008, -0.11986024756915842, 0.13753018829060765 }, .y = .{ 0.000000000000000013877787807814457, 0.7538755313456054, 0.6570172625117101 }, .r = 223.44807729083976 };
    const feature: beside.Feature = .{ .arc = .{ .circle = other, .from = -1.5380143303421954, .to = 0.5305910820588196 } };
    var k: usize = 0;
    for (1..PLACES + 1) |i| {
        if (feature.from(run.at(place(run, i))) > feature.from(run.at(place(run, k)))) k = i;
    }
    // One crest between the places beside the farthest of them
    var lo = place(run, k - 1);
    var hi = place(run, k + 1);
    for (0..40) |_| {
        const third = (hi - lo) / 3;
        if (feature.from(run.at(lo + third)) < feature.from(run.at(hi - third))) lo += third else hi -= third;
    }
    try testing.expect(beside.farthest(run, feature).? >= feature.from(run.at(lo)) - 1e-9);
}

test "beside: a run that leaves a feature comes back to it or does not as its places say, from either end" {
    talloc.begin();
    defer talloc.end();
    var prng: std.Random.DefaultPrng = .init(0xc0175e);
    const draw: Draw = .{ .random = prng.random() };
    var seen: [4]usize = @splat(0);
    for (std.enums.values(RunKind)) |by| for (std.enums.values(FeatureKind)) |to| for (0..4 * DRAWS) |i| for ([_]bool{ false, true }) |last| {
        if (to == .extrusion) continue;
        const wide = draw.size();
        const run = draw.run(by, wide);
        const features = [_]beside.Feature{draw.feature(to, wide)};
        errdefer std.debug.print("{t} {t} draw {d}: {any}\n{any}\n", .{ by, to, i, run, features });
        seen[@backingInt(try expectCourse(draw, run, last, beside.Few{ .items = &features }, wide) orelse continue)] += 1;
    };
    for (seen) |n| try testing.expect(n > 100);
}

/// `beside.course` of `run` at a limit its end is near by, against its places; what it is, null where the
/// places do not say.
fn expectCourse(draw: Draw, run: beside.Run, last: bool, features: anytype, wide: f64) !?beside.Course {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const near = try features.from(run.at(place(run, if (last) PLACES else 0)), &diag);
    const limit = near * draw.between(1, 1.6) + 1e-3 * wide * draw.between(0.01, 1);
    errdefer std.debug.print("from the {s} end, within {d}\n", .{ if (last) "last" else "first", limit });
    const decide: incidence.Decider = .{ .tol = .fromZone(wide * 1e-6), .scale = wide };
    const said = (try beside.course(talloc.allocator(), decide, run, last, features, limit, &diag)).?;
    const slack = STEP * lengthOf(run);
    // Narrower than a step, a crossing falls between two places
    if (limit < 2 * slack) return null;
    var stretches: usize = 1;
    var is_near = true;
    var told: [2]f64 = @splat(near);
    for (0..PLACES + 1) |k| {
        const t = place(run, if (last) PLACES - k else k);
        const d = try features.from(run.at(t), &diag);
        // Nothing is said of a run that only just leaves or comes back, turning there, or at the corner
        // where the nearest of two features changes
        if (@abs(d - limit) < slack and (@abs(try slope(run, features, t, &diag)) < 0.2 or (told[0] < told[1]) != (told[1] < d))) return null;
        told = .{ told[1], d };
        const now = d <= limit;
        if (now and !is_near) stretches += 1;
        is_near = now;
    }
    const want: beside.Course = if (stretches == 1) (if (is_near) .keeps else .leaves) else if (stretches == 2 and is_near) .closes else .returns;
    errdefer std.debug.print("told {t}, said {t}\n", .{ want, said });
    try testing.expect(want == said);
    return said;
}

test "beside: two rims all but whole, one leaning in the other and joined to it at both ends, are near again half a turn on" {
    // A double cone in a ring whose inner edge leans, joined at one of the two places the two edges pass each
    // other: at the other one a neck is all that parts them. Of both joints, as the overlap rules ask it
    // (`Parted.parts`), where a rim that leaves the other and closes on it is a sound corner at either end
    talloc.begin();
    defer talloc.end();
    const limit: f64 = 2e-5;
    const short: f64 = 1e-3;
    const decide: incidence.Decider = .{ .tol = .fromZone(limit / 2), .scale = 2 };
    for ([_]f64{ 0.9, 3 }, [_]beside.Course{ .returns, .closes }) |far_gap, want| for ([_]bool{ false, true }) |last| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        // 0.9 of the limit apart where they are joined, `far_gap` at the other place
        const out = (0.9 + far_gap) / 2 * limit;
        const inner: curves.Circle = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .r = 1 };
        const outer: curves.Circle = .{ .c = .{ 0.9 * limit - out, 0, 0 }, .x = vec.X3, .y = .{ 0, @cos(0.01), @sin(0.01) }, .r = 1 + out };
        const rim: beside.Run = .{ .arc = .{ .circle = inner, .from = short, .to = TURN - short } };
        const features = [_]beside.Feature{
            .{ .arc = .{ .circle = outer, .from = short, .to = TURN - short } },
            .{ .segment = .{ inner.eval(short), outer.eval(short) } },
            .{ .segment = .{ inner.eval(TURN - short), outer.eval(TURN - short) } },
        };
        try testing.expectEqual(want, (try beside.course(talloc.allocator(), decide, rim, last, beside.Few{ .items = &features }, limit, &diag)).?);
    };
}

test "beside: a run over a face is as near as the face goes, not its plane" {
    // A plate with a round bite out of one side and a round hole, runs over it, past it and along its edges
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const arc = struct {
        fn of(a: [2]f64, b: [2]f64, c: [2]f64, ccw: bool) primitives.OutlineEdge {
            return .{ .a = a, .b = b, .arc = .{ .c = c, .r = std.math.hypot(a[0] - c[0], a[1] - c[1]), .ccw = ccw } };
        }
    }.of;
    const plate = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, 0 }, .b = .{ 4, 0 } }, .{ .a = .{ 4, 0 }, .b = .{ 4, 3 } },
        .{ .a = .{ 4, 3 }, .b = .{ 3, 3 } }, arc(.{ 3, 3 }, .{ 1, 3 }, .{ 2, 3 }, false),
        .{ .a = .{ 1, 3 }, .b = .{ 0, 3 } }, .{ .a = .{ 0, 3 }, .b = .{ 0, 0 } },
    };
    const hole = [_]primitives.OutlineEdge{ arc(.{ 1.4, 1 }, .{ 0.6, 1 }, .{ 1, 1 }, true), arc(.{ 0.6, 1 }, .{ 1.4, 1 }, .{ 1, 1 }, true) };
    var prng: std.Random.DefaultPrng = .init(0x4e910);
    const draw: Draw = .{ .random = prng.random() };
    var kept: [2]usize = @splat(0);
    var seen: [4]usize = @splat(0);
    for (test_moves.movesAt(.{ 30, -20, 10 })) |placed| {
        var drawn = try primitives.outlines(talloc.allocator(), .fromZone(1e-5), &.{ &plate, &hole }, &diag);
        defer drawn.deinit();
        var sheet = try transform.transform(talloc.allocator(), &drawn, &placed.affine, .{}, &diag);
        defer sheet.deinit();
        const region: beside.Region = .{ .allocator = talloc.allocator(), .body = &sheet, .f = .of(0), .plane = planar_faces.planeOf(planar_faces.frameOf(&sheet, .of(0)).?) };
        for (0..6 * DRAWS) |i| {
            // A few parallel to the face, a few along the line of an edge
            var ends = [2]Vec3{ aboutPlate(draw), aboutPlate(draw) };
            if (i % 3 == 0) ends[1][2] = ends[0][2];
            if (i % 5 == 0) for (&ends) |*p| {
                p[1] = 0;
            };
            const circle: curves.Circle = .inPlane(placed.affine.point(ends[0]), if (i % 2 == 0) region.plane.n else draw.way(), draw.between(0.3, 3));
            const from = draw.between(0, TURN);
            const run: beside.Run = if (i % 4 < 2) .{ .segment = .{ placed.affine.point(ends[0]), placed.affine.point(ends[1]) } } else .{ .arc = .{ .circle = circle, .from = from, .to = from + draw.between(0.1, TURN) } };
            errdefer std.debug.print("draw {d}, {d} parts: {any}\n", .{ i, work.read(.beside_parts), run });
            var told: f64 = 0;
            for (0..PLACES / 4 + 1) |k| told = @max(told, try region.from(run.at(place(run, 4 * k)), &diag));
            const decide: incidence.Decider = .{ .tol = .fromZone(1e-5), .scale = 40 };
            work.reset();
            if (i % 8 < 4) {
                try testing.expect(try beside.keeps(decide, run, region, told + 4 * STEP * lengthOf(run), &diag) == .same);
                kept[0] += 1;
            } else if (told > 1e-3) {
                try testing.expect(try beside.keeps(decide, run, region, told * 0.999, &diag) == .apart);
                kept[1] += 1;
            }
            try testing.expect(work.read(.beside_parts) < 1000);
            seen[@backingInt(try expectCourse(draw, run, i % 2 == 0, region, 1) orelse continue)] += 1;
        }
    }
    for (kept) |n| try testing.expect(n > 500);
    for (seen) |n| try testing.expect(n > 20);
}

fn aboutPlate(draw: Draw) Vec3 {
    return .{ draw.between(-1, 5), draw.between(-1, 4), draw.between(-0.2, 1) };
}

/// How fast the distance changes along `run` at `t`, a part of how fast the place moves.
fn slope(run: beside.Run, features: anytype, t: f64, diag: *Diagnostics) !f64 {
    const ends = run.range();
    const h = (ends[1] - ends[0]) * 1e-5;
    const a = run.at(t - h);
    const b = run.at(t + h);
    return (try features.from(b, diag) - try features.from(a, diag)) / vec.distance(a, b);
}

test "beside: a run a little inside a face's edge, nearer the face than the limit and the edge farther, is asked in a few parts" {
    // Over a disc and over a square, along the rim: halved down to how far beside the edge it runs, 1e5
    // parts and more
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const tol = Tolerance.fromZone(1e-5);
    const circle = struct {
        fn of(a: [2]f64, b: [2]f64) primitives.OutlineEdge {
            return .{ .a = a, .b = b, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } };
        }
    }.of;
    const disc = [_]primitives.OutlineEdge{ circle(.{ 1, 0 }, .{ -1, 0 }), circle(.{ -1, 0 }, .{ 1, 0 }) };
    const square = [_]primitives.OutlineEdge{ .{ .a = .{ -1, -1 }, .b = .{ 1, -1 } }, .{ .a = .{ 1, -1 }, .b = .{ 1, 1 } }, .{ .a = .{ 1, 1 }, .b = .{ -1, 1 } }, .{ .a = .{ -1, 1 }, .b = .{ -1, -1 } } };
    for ([_][]const primitives.OutlineEdge{ &disc, &square }, 0..) |outline, k| for (test_moves.movesAt(.{ 1e3, -2e3, 5e2 })) |placed| {
        var drawn = try primitives.outlines(talloc.allocator(), tol, &.{outline}, &diag);
        defer drawn.deinit();
        var sheet = try transform.transform(talloc.allocator(), &drawn, &placed.affine, .{}, &diag);
        defer sheet.deinit();
        const region: beside.Region = .{ .allocator = talloc.allocator(), .body = &sheet, .f = .of(0), .plane = planar_faces.planeOf(planar_faces.frameOf(&sheet, .of(0)).?) };
        for ([_]f64{ 1e-3, 1e-1, 0.7, -0.7, -1e-3 }) |in| for ([_]f64{ 0.01, 1, 1.9, 1.999999, 2, 2.1 }) |over| {
            const high = over * tol.zone;
            const r = 1 - in * tol.zone;
            const run: beside.Run = if (k == 0)
                .{ .arc = .{ .circle = .inPlane(placed.affine.point(.{ 0, 0, high }), placed.affine.vector(vec.Z3), r), .from = 0.3, .to = 4 } }
            else
                .{ .segment = .{ placed.affine.point(.{ r, -0.9, high }), placed.affine.point(.{ r, 0.8, high }) } };
            errdefer std.debug.print("{s} {d} zones in, {d} over, {d} parts\n", .{ placed.name, in, over, work.read(.beside_parts) });
            work.reset();
            const said = try beside.keeps(.{ .tol = tol, .scale = 3e3 }, run, region, 2 * tol.zone, &diag);
            const far = if (in >= 0) over else std.math.hypot(over, in);
            if (@abs(far - 2) > 1e-3) try testing.expect((said == .same) == (far < 2));
            try testing.expect(work.read(.beside_parts) < 200);
        };
    };
}

test "beside: a run is held by several features where its places are, one for one stretch and another for the next" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var prng: std.Random.DefaultPrng = .init(0x5e7e7a1);
    const draw: Draw = .{ .random = prng.random() };
    var seen: [2]usize = @splat(0);
    for (std.enums.values(RunKind)) |by| for (0..30 * DRAWS) |i| {
        const wide = draw.size();
        const run = draw.run(by, wide);
        var features: [3]beside.Feature = undefined;
        for (&features) |*f| f.* = draw.feature(draw.random.enumValue(FeatureKind), wide);
        const few: beside.Few = .{ .items = &features };
        var told: f64 = 0;
        for (0..PLACES / 4 + 1) |k| told = @max(told, try few.from(run.at(place(run, 4 * k)), &diag));
        const decide: incidence.Decider = .{ .tol = .fromZone(wide * 1e-6), .scale = wide };
        errdefer std.debug.print("{t} draw {d}, {d} by its places: {any}\n{any}\n", .{ by, i, told, run, features });
        if (draw.random.boolean()) {
            try testing.expect(try beside.keeps(decide, run, few, told + 4 * STEP * lengthOf(run), &diag) == .same);
            seen[0] += 1;
        } else {
            // One lying in a feature has no farthest place
            if (told < 1e-3 * wide) continue;
            try testing.expect(try beside.keeps(decide, run, few, told * 0.999, &diag) == .apart);
            seen[1] += 1;
        }
    };
    for (seen) |n| try testing.expect(n > 1000);
}

test "beside: a run past the crest of an edge with no closed form, the limit off it, is asked in a few parts" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const tol = Tolerance.fromZone(1e-5);
    for ([_]f64{ 1, 1e-2 }) |r| {
        var disc = try test_bodies.ellipseDisc(talloc.allocator(), tol, vec.X3, vec.Y3, r, r / 2, 0.7, std.math.pi, &diag);
        defer disc.deinit();
        // Under the crest and somewhat to its sides, farthest from it there and held by nothing else
        const wide = @sqrt(tol.zone * r);
        for ([_]f64{ 1.5, 1.999999, 2, 2.000001 }) |over| {
            const y = r / 2 - over * tol.zone;
            const run: beside.Run = .{ .segment = .{ .{ -wide, y, 0 }, .{ wide * 0.7, y, 0 } } };
            const around: beside.Run = .{ .arc = .{ .circle = .{ .c = .{ 0, y - 10 * r, 0 }, .x = vec.X3, .y = vec.Y3, .r = 10 * r }, .from = std.math.pi / 2.0 - wide / r / 20, .to = std.math.pi / 2.0 + wide / r / 15 } };
            for ([_]beside.Run{ run, around }) |asked| {
                errdefer std.debug.print("an ellipse {d} wide, {d} zones under it, {t}\n", .{ r, over, asked });
                const far = over * tol.zone;
                var features: [4]beside.Feature = undefined;
                for (0..disc.edges.items.len) |e| features[e] = .{ .edge = .{ .body = &disc, .e = .of(e) } };
                const few: beside.Few = .{ .items = features[0..disc.edges.items.len] };
                const decide: incidence.Decider = .{ .tol = tol, .scale = r };
                work.reset();
                const said = try beside.keeps(decide, asked, few, far, &diag);
                try testing.expect(said != .apart);
                try testing.expect(try beside.keeps(decide, asked, few, far * 0.9999, &diag) == .apart);
                const parts = work.read(.beside_parts);
                errdefer std.debug.print("{d} parts\n", .{parts});
                try testing.expect(parts > 0 and parts < 1000);
            }
        }
    }
}

test "beside: an arc the limit off an all but round edge with no closed form all along is asked in a few parts" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const tol = Tolerance.fromZone(1e-5);
    for ([_]f64{ 1e-5, 1e-6, 1e-8, 1e-10, 1e-11, 1e-12, 1e-13, 0 }) |flat| for ([_]f64{ -1e-9, -1e-12, 0, 1e-12, 1e-9 }, [_]?canonical.Verdict{ .apart, null, null, null, .same }) |nearer, want| {
        var disc = try test_bodies.ellipseDisc(talloc.allocator(), tol, vec.X3, vec.Y3, 1, 1 - flat, 0.7, std.math.pi, &diag);
        defer disc.deinit();
        // The limit under the farther of its two radii, over a place at either
        const run: beside.Run = .{ .arc = .{ .circle = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .r = 1 - tol.xsect + nearer }, .from = -0.5, .to = 2 } };
        errdefer std.debug.print("{d} flatter, {d} nearer, {d} parts\n", .{ flat, nearer, work.read(.beside_parts) });
        var features: [4]beside.Feature = undefined;
        for (0..disc.edges.items.len) |e| features[e] = .{ .edge = .{ .body = &disc, .e = .of(e) } };
        work.reset();
        const said = try beside.keeps(.{ .tol = tol, .scale = 1 }, run, beside.Few{ .items = features[0..disc.edges.items.len] }, tol.xsect, &diag);
        if (want) |w| try testing.expectEqual(std.meta.activeTag(w), std.meta.activeTag(said));
        try testing.expect(work.read(.beside_parts) < 200);
    };
}

test "beside: a run is held by edges with no closed form as far as its places say and no nearer" {
    talloc.begin();
    defer talloc.end();
    var prng: std.Random.DefaultPrng = .init(0xe111b5e);
    const draw: Draw = .{ .random = prng.random() };
    for (0..DRAWS) |i| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const tol = Tolerance.fromZone(1e-5);
        // The whole of an ellipse in two edges, so that what of it is nearest a place is on one
        const b = draw.between(0.2, 1.5);
        var disc = try test_bodies.ellipseDisc(talloc.allocator(), tol, vec.X3, vec.Y3, 1, b, draw.between(0, TURN), draw.between(1, 5), &diag);
        defer disc.deinit();
        var edges: [2]beside.Feature = undefined;
        for (&edges, 0..) |*edge, e| edge.* = .{ .edge = .{ .body = &disc, .e = .of(e) } };
        const few: beside.Few = .{ .items = &edges };
        // Beside it, by less than it bends at: of two places as near the one a point is given may be the other
        const at = draw.between(0, TURN);
        const wide = draw.between(0.01, 0.2) * @min(b * b, 1 / b);
        const on: Vec3 = .{ @cos(at), b * @sin(at), 0 };
        const way = vec.normalized(Vec3{ -@sin(at), b * @cos(at), draw.between(-0.3, 0.3) }).?;
        const off = vec.normalized(vec.cross(way, vec.Z3)).?;
        const from = vec.addScaled(on, off, draw.between(-0.2, 0.2) * wide);
        const run: beside.Run = if (i % 2 == 0) .{ .segment = .{ from, vec.addScaled(from, way, wide) } } else arc: {
            const r = draw.between(0.3, 3);
            break :arc .{ .arc = .{ .circle = .{ .c = vec.addScaled(from, off, -r), .x = off, .y = way, .r = r }, .from = 0, .to = wide / r } };
        };
        // The farthest of its places, and beside the farthest of them
        var k: usize = 0;
        for (1..PLACES + 1) |j| {
            if (try few.from(run.at(place(run, j)), &diag) > try few.from(run.at(place(run, k)), &diag)) k = j;
        }
        var lo = place(run, k -| 1);
        var hi = place(run, @min(k + 1, PLACES));
        for (0..60) |_| {
            const third = (hi - lo) / 3;
            if (try few.from(run.at(lo + third), &diag) < try few.from(run.at(hi - third), &diag)) lo += third else hi -= third;
        }
        const far = @max(try few.from(run.at(lo), &diag), try few.from(run.at(place(run, k)), &diag));
        errdefer std.debug.print("draw {d}, {d} off: {any}\n", .{ i, far, run });
        const decide: incidence.Decider = .{ .tol = tol, .scale = 2 };
        work.reset();
        try testing.expect(try beside.keeps(decide, run, few, far * (1 + 1e-7), &diag) == .same);
        try testing.expect(try beside.keeps(decide, run, few, far * (1 - 1e-7), &diag) == .apart);
        try testing.expect(work.read(.beside_parts) < 300);
    }
}
