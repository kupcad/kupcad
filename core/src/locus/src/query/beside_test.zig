//! What `beside.zig` says of a run beside a feature, against places along it told one by one: every
//! kind of run against every kind of feature, drawn at the sizes the overlap rules ask about, and the
//! runs of several features' joint hold.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const incidence = @import("../geometry/incidence.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const talloc = @import("../test_alloc.zig");
const work = @import("../work.zig");
const test_bodies = @import("../construct/test_bodies.zig");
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
