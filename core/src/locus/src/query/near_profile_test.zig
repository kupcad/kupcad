//! The nearest features of a solid (`overlap.nearest`) against its profile's own: a region bounded by
//! lines and circles' arcs, thin somewhere or everywhere, swept straight, leaning or about an axis.
//! Seen along the sweep a solid is its profile, so its features are as far apart as the profile's
//! corners and sides are there, which a search of the plane alone says: no edge, face or vertex of the
//! body is read for it.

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
const overlap = @import("overlap.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

/// What the solids are made at, and what their features are asked at: a hundred times coarser, so that
/// features nearer than a solid may have are there to be found.
const fine = Tolerance.fromZone(1e-7);
const coarse = Tolerance.fromZone(1e-5);
/// How near two features are found.
const REACH = 2 * coarse.xsect;
const PI = std.math.pi;
/// How many places of a side its least distance is looked for at first, and how many times the best
/// stretch is then narrowed.
const PLACES = 48;
const NARROWED = 60;
/// How far a distance may be from the profile's own: the rounding of a place ten units out, far under
/// the tolerance.
const ROUNDING = 1e-10;

/// How many solids each sweep is drawn for, and how many are asked whether they are refused in each.
const DRAWS = 250;
const VERDICTS = 160;

/// A side of a profile from corner `from` to corner `to`, straight or about `arc`; a whole circle has
/// no corner, whatever pieces it is drawn in.
const Side = struct { from: usize, to: usize, arc: ?primitives.OutlineArc = null, whole: bool = false, pieces: usize = 1 };

/// How the profile is swept: straight up, leaning, about an axis beside it, whole or in part, or whole
/// about a side of its own.
const Way = enum { up, leaning, round, part, spindle };

/// What is said of a solid swept straight: refused for two features too near each other, or by another rule.
const Straight = enum { made, parted, refused };

const Profile = struct {
    corners: [24]Vec2 = undefined,
    corner_count: usize = 0,
    sides: [24]Side = undefined,
    count: usize = 0,
    /// Where each loop's sides end.
    loops: [4]usize = undefined,
    loop_count: usize = 0,

    /// A loop through `points`, its side from each to the next bent by the angle's quarter's tangent.
    fn add(self: *Profile, points: []const Vec2, bends: []const f64) void {
        const first = self.corner_count;
        for (points) |p| {
            self.corners[self.corner_count] = p;
            self.corner_count += 1;
        }
        for (points, bends, 0..) |p, bend, i| {
            const q = points[(i + 1) % points.len];
            self.sides[self.count] = .{ .from = first + i, .to = first + (i + 1) % points.len, .arc = if (bend == 0) null else arcOf(p, q, bend) };
            self.count += 1;
        }
        self.end();
    }

    fn circle(self: *Profile, c: Vec2, r: f64, ccw: bool, pieces: usize) void {
        self.sides[self.count] = .{ .from = 0, .to = 0, .arc = .{ .c = c, .r = r, .ccw = ccw }, .whole = true, .pieces = pieces };
        self.count += 1;
        self.end();
    }

    fn end(self: *Profile) void {
        self.loops[self.loop_count] = self.count;
        self.loop_count += 1;
    }

    fn sheet(self: *const Profile, diag: *Diagnostics) !Body {
        var edges: [32]primitives.OutlineEdge = undefined;
        var outlines: [4][]const primitives.OutlineEdge = undefined;
        var n: usize = 0;
        var side: usize = 0;
        for (self.loops[0..self.loop_count], outlines[0..self.loop_count]) |to, *outline| {
            const first = n;
            while (side < to) : (side += 1) {
                const s = self.sides[side];
                if (s.whole) {
                    for (0..s.pieces) |k| {
                        edges[n] = .{ .a = self.split(s, k), .b = self.split(s, (k + 1) % s.pieces), .arc = s.arc };
                        n += 1;
                    }
                } else {
                    edges[n] = .{ .a = self.corners[s.from], .b = self.corners[s.to], .arc = s.arc };
                    n += 1;
                }
            }
            outline.* = edges[first..n];
        }
        return primitives.outlines(talloc.allocator(), fine, outlines[0..self.loop_count], diag);
    }

    /// Whether `drawn` is this profile, which a profile that crosses itself is not, or one two of
    /// whose sides come back to each other within the zone beside their corner: its corners are there,
    /// and every other vertex parts one round side.
    fn isThat(self: *const Profile, drawn: *const Body) bool {
        var corners: usize = 0;
        for (0..drawn.vertices.items.len) |v| {
            const p = drawn.point(.of(v));
            const at_corner = for (self.corners[0..self.corner_count]) |corner| {
                if (vec.distance2(corner, .{ p[0], p[1] }) < ROUNDING) break true;
            } else false;
            corners += @intFromBool(at_corner);
            if (at_corner) continue;
            var on: usize = 0;
            for (self.sides[0..self.count]) |side| on += @intFromBool(self.fromSide(.{}, side, .{ p[0], p[1] }) < fine.zone);
            if (on != 1) return false;
        }
        return corners == self.corner_count;
    }

    /// Where the whole circle `side` is split, each piece less than half of it or the half.
    fn split(self: *const Profile, side: Side, k: usize) Vec2 {
        return self.at(side, if (side.pieces == 3) ([_]f64{ 0, 0.4, 0.7 })[k] else @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(side.pieces)));
    }

    /// How far along `side`, from 0 to 1, is where.
    fn at(self: *const Profile, side: Side, t: f64) Vec2 {
        const arc = side.arc orelse return lerp(self.corners[side.from], self.corners[side.to], t);
        const way: f64 = if (arc.ccw) 1 else -1;
        const from: f64, const turn: f64 = if (side.whole) .{ 0, 2 * PI } else ends: {
            const a = angle(vec.sub2(self.corners[side.from], arc.c));
            const b = angle(vec.sub2(self.corners[side.to], arc.c));
            break :ends .{ a, @mod(way * (b - a), 2 * PI) };
        };
        const way_on = from + way * turn * t;
        return .{ arc.c[0] + arc.r * @cos(way_on), arc.c[1] + arc.r * @sin(way_on) };
    }

    /// The least distance between two of its features that do not meet, seen along the sweep: where
    /// `seen` takes its plane's places, and about the axis `x = axis`, when it is turned whole.
    fn nearest(self: *const Profile, seen: Seen, axis: ?f64) f64 {
        var least = std.math.inf(f64);
        for (self.corners[0..self.corner_count], 0..) |a, i| for (self.corners[0..i]) |b| {
            least = @min(least, vec.distance2(seen.of(a), seen.of(b)));
        };
        for (self.sides[0..self.count], 0..) |side, i| {
            // The side it is turned about bounds nothing
            if (self.lies(side, axis)) continue;
            for (self.corners[0..self.corner_count], 0..) |corner, k| {
                if (!side.whole and (k == side.from or k == side.to)) continue;
                least = @min(least, self.fromSide(seen, side, seen.of(corner)));
            }
            for (self.sides[i + 1 .. self.count]) |other| {
                if (self.lies(other, axis)) continue;
                const ends = @as(u32, @intFromBool(side.from == other.from or side.from == other.to)) + @intFromBool(side.to == other.from or side.to == other.to);
                if (side.whole or other.whole or ends == 0) {
                    least = @min(least, self.between(seen, side, other));
                } else if (ends == 2) {
                    // A lens, as wide as it is at its middle
                    const across = vec.sub2(seen.of(self.at(side, 0.5)), seen.of(self.at(other, 0.5)));
                    const chord = vec.sub2(seen.of(self.corners[side.to]), seen.of(self.corners[side.from]));
                    least = @min(least, @abs(vec.cross2(chord, across)) / vec.length2(chord));
                }
            }
            // A circle is its diameter wide, seen askew as much less as the sweep leans
            if (side.whole) least = @min(least, 2 * side.arc.?.r * seen.rise);
            if (axis) |x| {
                // As wide as a circle each corner is swept to, and as a hole between two; a side that
                // ends on the axis goes round no hole
                var on_axis = false;
                if (!side.whole) for ([_]usize{ side.from, side.to }) |k| {
                    if (self.corners[k][0] == x) on_axis = true else least = @min(least, 2 * (self.corners[k][0] - x));
                };
                // From the axis to the axis, as wide as it is at its middle
                if (on_axis and self.corner_count == 2) least = @min(least, 2 * (self.at(side, 0.5)[0] - x));
                if (on_axis) continue;
                if (side.arc) |arc| if (self.holds(side, .{ arc.c[0] - arc.r, arc.c[1] })) {
                    least = @min(least, 2 * (arc.c[0] - arc.r - x));
                };
            }
        }
        return least;
    }

    /// Whether `side` lies along `axis`.
    fn lies(self: *const Profile, side: Side, axis: ?f64) bool {
        return !side.whole and side.arc == null and self.corners[side.from][0] == axis and self.corners[side.to][0] == axis;
    }

    fn holds(self: *const Profile, side: Side, p: Vec2) bool {
        const arc = side.arc.?;
        if (side.whole) return true;
        const chord = vec.sub2(self.corners[side.to], self.corners[side.from]);
        return (vec.cross2(chord, vec.sub2(p, self.corners[side.from])) < 0) == arc.ccw;
    }

    /// How far `p`, as seen, is from `side`.
    fn fromSide(self: *const Profile, seen: Seen, side: Side, p: Vec2) f64 {
        const Of = struct {
            profile: *const Profile,
            seen: Seen,
            side: Side,
            p: Vec2,

            fn value(q: @This(), t: f64) f64 {
                return vec.distance2(q.seen.of(q.profile.at(q.side, t)), q.p);
            }
        };
        if (side.arc) |arc| if (seen.rise == 1) {
            const off = vec.sub2(p, arc.c);
            const r = vec.length2(off);
            const ends = if (side.whole) std.math.inf(f64) else @min(vec.distance2(p, self.corners[side.from]), vec.distance2(p, self.corners[side.to]));
            if (r == 0) return arc.r;
            return if (self.holds(side, .{ arc.c[0] + off[0] * arc.r / r, arc.c[1] + off[1] * arc.r / r })) @abs(r - arc.r) else ends;
        };
        if (side.arc == null) {
            const a = seen.of(self.corners[side.from]);
            const along = vec.sub2(seen.of(self.corners[side.to]), a);
            const t = std.math.clamp(vec.dot2(vec.sub2(p, a), along) / vec.dot2(along, along), 0, 1);
            return vec.distance2(p, .{ a[0] + t * along[0], a[1] + t * along[1] });
        }
        return leastOf(Of{ .profile = self, .seen = seen, .side = side, .p = p });
    }

    fn between(self: *const Profile, seen: Seen, side: Side, other: Side) f64 {
        const Of = struct {
            profile: *const Profile,
            seen: Seen,
            side: Side,
            other: Side,

            fn value(q: @This(), t: f64) f64 {
                return q.profile.fromSide(q.seen, q.other, q.seen.of(q.profile.at(q.side, t)));
            }
        };
        return leastOf(Of{ .profile = self, .seen = seen, .side = side, .other = other });
    }
};

/// How the profile's plane looks along the sweep: the sweep's lean flattens it that way by `rise`.
const Seen = struct {
    lean: Vec2 = .{ 1, 0 },
    rise: f64 = 1,

    fn of(self: Seen, p: Vec2) Vec2 {
        const along = vec.dot2(p, self.lean);
        const across = vec.cross2(self.lean, p);
        return .{ self.rise * along, across };
    }
};

/// A profile swept, and how its features look from there.
const Swept = struct {
    body: Body,
    seen: Seen = .{},
    axis: ?f64 = null,

    fn of(draw: Draw, profile: *const Profile, sheet: *const Body, way: Way, near_axis: bool, diag: *Diagnostics) !Swept {
        const a = talloc.allocator();
        switch (way) {
            .up => return .{ .body = try sweep.extrude(a, sheet, .{ 0, 0, 1 }, .{}, diag) },
            .leaning => {
                const turn = draw.between(0, 2 * PI);
                const slope = draw.between(0.2, 2);
                // Low, its two ends are near each other as well, by no less than it is high
                const height: f64 = if (draw.below(2) == 0) 1 else 3 * REACH;
                const lean = Vec2{ @cos(turn), @sin(turn) };
                return .{
                    .body = try sweep.extrude(a, sheet, .{ height * slope * lean[0], height * slope * lean[1], height }, .{}, diag),
                    .seen = .{ .lean = lean, .rise = 1 / std.math.hypot(1, slope) },
                };
            },
            .spindle => return .{ .body = try sweep.revolve(a, sheet, vec.ZERO3, vec.Y3, 2 * PI, .{}, diag), .axis = 0 },
            .round, .part => {
                var least = std.math.inf(f64);
                for (profile.sides[0..profile.count]) |side| for (0..PLACES) |i| {
                    least = @min(least, profile.at(side, @as(f64, @floatFromInt(i)) / PLACES)[0]);
                };
                const x = least - if (near_axis) REACH * draw.between(0.1, 2) else 1;
                return .{
                    .body = try sweep.revolve(a, sheet, .{ x, 0, 0 }, vec.Y3, if (way == .round) 2 * PI else 2, .{}, diag),
                    .axis = if (way == .round) x else null,
                };
            },
        }
    }
};

/// As drawn, mirrored, and turned some way a few units out.
fn framesAsked() [3]mat.Affine {
    return .{ .identity, .scaleBy(.{ -1, 1, 1 }), mat.Affine.translate(.{ 3, -2, 1 }).compose(&mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 2.1)) };
}

fn leastOf(f: anytype) f64 {
    var values: [PLACES + 1]f64 = undefined;
    var least = std.math.inf(f64);
    for (&values, 0..) |*v, i| {
        v.* = f.value(@as(f64, @floatFromInt(i)) / PLACES);
        least = @min(least, v.*);
    }
    for (values, 0..) |v, i| {
        if ((i > 0 and values[i - 1] < v) or (i < PLACES and values[i + 1] < v)) continue;
        var lo = (@as(f64, @floatFromInt(i)) - 1) / PLACES;
        var hi = (@as(f64, @floatFromInt(i)) + 1) / PLACES;
        lo = @max(lo, 0);
        hi = @min(hi, 1);
        for (0..NARROWED) |_| {
            const a = lo + (hi - lo) * 0.45;
            const b = lo + (hi - lo) * 0.55;
            if (f.value(a) <= f.value(b)) hi = b else lo = a;
        }
        least = @min(least, f.value((lo + hi) / 2));
    }
    return least;
}

fn lerp(a: Vec2, b: Vec2, t: f64) Vec2 {
    return .{ a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1]) };
}

fn angle(v: Vec2) f64 {
    return std.math.atan2(v[1], v[0]);
}

/// The arc from `p` to `q` whose quarter angle's tangent is `bend`, over 0 counter-clockwise.
fn arcOf(p: Vec2, q: Vec2, bend: f64) primitives.OutlineArc {
    const chord = vec.sub2(q, p);
    const length = vec.length2(chord);
    const r = length * (1 + bend * bend) / (4 * @abs(bend));
    const off = length * (1 - bend * bend) / (4 * bend);
    const middle = lerp(p, q, 0.5);
    return .{ .c = .{ middle[0] - chord[1] / length * off, middle[1] + chord[0] / length * off }, .r = r, .ccw = bend > 0 };
}

const Draw = struct {
    random: std.Random,

    fn below(self: Draw, n: u64) u64 {
        return self.random.uintLessThan(u64, n);
    }

    fn between(self: Draw, lo: f64, hi: f64) f64 {
        return lo + (hi - lo) * self.random.float(f64);
    }

    /// A size about the reach or far past it.
    fn size(self: Draw) f64 {
        return ([_]f64{ 0.5, 0.5, 1, 2, 30, 1e4 })[@intCast(self.below(6))] * REACH;
    }

    fn bend(self: Draw) f64 {
        return if (self.below(2) == 0) 0 else self.between(0.1, 1.3) * @as(f64, if (self.below(2) == 0) 1 else -1);
    }

    /// Corners about a middle one way round, as wide one way as the other or not.
    fn star(self: Draw, out: *Profile, c: Vec2, wide: Vec2, ccw: bool) void {
        const n: usize = @intCast(2 + self.below(4));
        var points: [6]Vec2 = undefined;
        var bends: [6]f64 = undefined;
        const turn = self.between(0, 2 * PI);
        for (0..n) |i| {
            const k: f64 = @floatFromInt(if (ccw) i else n - 1 - i);
            const way = turn + 2 * PI * (k + self.between(0, 0.8)) / @as(f64, @floatFromInt(n));
            const r = self.between(0.3, 1);
            points[i] = .{ c[0] + wide[0] * r * @cos(way), c[1] + wide[1] * r * @sin(way) };
            bends[i] = self.bend();
        }
        out.add(points[0..n], bends[0..n]);
    }

    /// Corners up one side of the axis from one end of it to the other.
    fn spindle(self: Draw) Profile {
        const n: usize = @intCast(2 + self.below(4));
        const wide = self.size();
        const high = self.size();
        var points: [6]Vec2 = undefined;
        var bends: [6]f64 = undefined;
        for (points[0..n], bends[0..n], 0..) |*p, *bent, i| {
            const y = high * (@as(f64, @floatFromInt(i)) + self.between(0, 0.8)) / @as(f64, @floatFromInt(n));
            p.* = .{ if (i == 0 or i == n - 1) 0 else wide * self.between(0.2, 1), y };
            bent.* = self.bend();
        }
        // A ball's cap at either end, square to the axis there
        if (self.below(3) == 0) bends[0] = capBend(points[0], points[1]);
        if (self.below(3) == 0) bends[n - 2] = capBend(points[n - 1], points[n - 2]);
        // The last along the axis, and the only one of two bent, out from it
        bends[n - 1] = 0;
        if (n == 2) bends[0] = if (self.below(3) == 0) 1 else self.between(0.1, 1.3);
        var out: Profile = .{};
        out.add(points[0..n], bends[0..n]);
        return out;
    }

    /// The bend of a side from `pole` on the axis to `rim` that leaves the axis square, outward.
    fn capBend(pole: Vec2, rim: Vec2) f64 {
        return @tan(std.math.atan2(@abs(rim[1] - pole[1]), rim[0]) / 2);
    }

    fn profile(self: Draw) Profile {
        var out: Profile = .{};
        if (self.below(3) == 0) {
            self.star(&out, .{ 0, 0 }, .{ self.size(), self.size() }, true);
            return out;
        }
        // Small holes in a large plate, near one another and near its side
        out.add(&.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }, &.{ 0, if (self.below(2) == 0) 0.2 else 0, 0, 0 });
        var x = REACH * self.between(0.3, 4);
        for (0..@intCast(1 + self.below(2))) |_| {
            const r = REACH * self.between(0.2, 2);
            const c = Vec2{ x + r, 0.5 };
            if (self.below(2) == 0) out.circle(c, r, false, @intCast(2 + self.below(4))) else self.star(&out, c, .{ r, r }, false);
            x += 2 * r + REACH * self.between(0.2, 2);
        }
        return out;
    }
};

test "nearest: a swept solid's nearest features are its profile's nearest corners and sides, as far apart as they are seen along the sweep" {
    talloc.begin();
    defer talloc.end();
    const frames = framesAsked();
    var found: [5][2]usize = @splat(.{ 0, 0 });
    for (std.enums.values(Way)) |way| for (0..DRAWS) |k| {
        var prng = std.Random.DefaultPrng.init(0x5eed + 1000 * @as(u64, @backingInt(way)) + k);
        const draw: Draw = .{ .random = prng.random() };
        const profile = if (way == .spindle) draw.spindle() else draw.profile();
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = profile.sheet(&diag) catch continue;
        defer sheet.deinit();
        if (!profile.isThat(&sheet) or profile.nearest(.{}, null) < fine.xsect) continue;
        var swept = Swept.of(draw, &profile, &sheet, way, way == .round and draw.below(2) == 0, &diag) catch continue;
        defer swept.body.deinit();
        const expected = profile.nearest(swept.seen, swept.axis);
        // A side square to the axis within the zone is turned into a plane, and an arc centred on the
        // axis within it into a ball, two zones wider or narrower
        const off = switch (way) {
            .up, .leaning => ROUNDING,
            .round, .part => fine.zone,
            .spindle => 2 * fine.zone,
        };
        const gap = if (draw.below(2) == 0) 0 else draw.between(0.1, 1) * coarse.zone;
        const limit = REACH + 2 * gap;
        for (frames, 0..) |frame, m| {
            var body = try transform.transform(talloc.allocator(), &swept.body, &frame, .{}, &diag);
            defer body.deinit();
            // Each vertex off its edges' curves by as much as its gap says, two features' reaches with it
            for (body.vertices.items) |*v| v.gap = gap;
            var index = try FaceIndex.build(talloc.allocator(), &body, &diag);
            defer index.deinit(talloc.allocator());
            const near = try overlap.nearest(talloc.allocator(), &body, &index, coarse, 0, &diag);
            errdefer std.debug.print("{t}, draw {d}, frame {d}, gap {d}: {any}, its profile's {d}, {any} {any}\n", .{ way, k, m, gap, near, expected, profile.corners[0..profile.corner_count], profile.sides[0..profile.count] });
            found[@backingInt(way)][@intFromBool(near != null)] += 1;
            if (near) |n| {
                // Of pairs of other limits the one farthest inside its own
                try testing.expect(expected < limit + off and n.distance > expected - off and n.limit <= limit + off);
                try testing.expect(n.limit - n.distance > REACH - expected - off);
                if (gap == 0) try testing.expectApproxEqAbs(expected, n.distance, off);
            } else try testing.expect(expected > REACH - off);
        }
    };
    for (found) |each| try testing.expect(each[0] > DRAWS / 4 and each[1] > DRAWS / 4);
}

test "overlap: a solid is refused for its profile's thin places alike swept straight up, turned whole and turned in part, in every frame, and for none when its profile's features are the tolerance apart" {
    talloc.begin();
    defer talloc.end();
    var found: [2]usize = .{ 0, 0 };
    for (0..VERDICTS) |k| {
        var prng = std.Random.DefaultPrng.init(0xc0de + k);
        const draw: Draw = .{ .random = prng.random() };
        const profile = draw.profile();
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = profile.sheet(&diag) catch continue;
        defer sheet.deinit();
        const apart = profile.nearest(.{}, null);
        // Within the zone of each other two features are at one place, which no sheet holds at the
        // tolerance asked
        if (!profile.isThat(&sheet) or apart < coarse.zone * (1 + 1e-6)) continue;
        var first: ?bool = null;
        var least: ?f64 = null;
        for (std.enums.values(Way)) |way| {
            if (way == .spindle) continue;
            var swept = Swept.of(draw, &profile, &sheet, way, false, &diag) catch continue;
            defer swept.body.deinit();
            for (framesAsked(), 0..) |frame, m| {
                var body = try transform.transform(talloc.allocator(), &swept.body, &frame, .{}, &diag);
                defer body.deinit();
                var said = Diagnostics.init(talloc.allocator());
                defer said.deinit();
                const refused = if (overlap.check(talloc.allocator(), &body, .{ .tolerance = coarse }, &said)) false else |_| true;
                errdefer std.debug.print("draw {d}, {t}, frame {d}: {}, {d} apart, {f}\n", .{ k, way, m, refused, apart, said });
                found[@intFromBool(refused)] += 1;
                if (profile.nearest(swept.seen, swept.axis) > coarse.xsect + fine.zone) try testing.expect(!refused);
                // A flat face's own rule refuses a corner past the tolerance off it where the corner's
                // foot is on its edge, as it always is at a straight sweep's ends
                if (way == .leaning or (refused and said.first().?.code == .below_feature_size)) continue;
                try testing.expectEqual(first orelse refused, refused);
                first = refused;
                // Of its pairs too near the nearest is told, whichever is found first
                if (!refused or !std.mem.eql(u8, said.first().?.label, overlap.PARTED_LABEL)) continue;
                const told = said.first().?.measured;
                try testing.expect(told > apart - fine.zone);
                try testing.expectApproxEqAbs(least orelse told, told, fine.zone);
                least = told;
            }
        }
    }
    for (found) |n| try testing.expect(n > VERDICTS / 2);
}

test "overlap: a solid turned about a side of its own is refused alike in every frame and where its profile swept straight is, and never when its features are the tolerance apart" {
    talloc.begin();
    defer talloc.end();
    var found: [2]usize = .{ 0, 0 };
    for (0..2 * DRAWS) |k| {
        var prng = std.Random.DefaultPrng.init(0xc0de + k);
        const draw: Draw = .{ .random = prng.random() };
        const profile = draw.spindle();
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = profile.sheet(&diag) catch continue;
        defer sheet.deinit();
        if (!profile.isThat(&sheet) or profile.nearest(.{}, null) < coarse.zone * (1 + 1e-6)) continue;
        var swept = Swept.of(draw, &profile, &sheet, .spindle, false, &diag) catch continue;
        defer swept.body.deinit();
        const apart = profile.nearest(swept.seen, swept.axis);
        // Swept straight its side on the axis is a face, which a corner is as far from as the axis, half
        // as far as it is turned to
        var out = std.math.inf(f64);
        for (profile.corners[0..profile.corner_count]) |corner| {
            if (corner[0] != swept.axis.?) out = @min(out, corner[0]);
        }
        const straight: ?Straight = if (profile.corner_count > 2 and out > 1.01 * coarse.xsect) straight: {
            var up = Swept.of(draw, &profile, &sheet, .up, false, &diag) catch continue;
            defer up.body.deinit();
            var said = Diagnostics.init(talloc.allocator());
            defer said.deinit();
            overlap.check(talloc.allocator(), &up.body, .{ .tolerance = coarse }, &said) catch
                break :straight if (std.mem.eql(u8, said.first().?.label, overlap.PARTED_LABEL)) .parted else .refused;
            break :straight .made;
        } else null;
        var first: ?bool = null;
        for (framesAsked(), 0..) |frame, m| {
            var body = try transform.transform(talloc.allocator(), &swept.body, &frame, .{}, &diag);
            defer body.deinit();
            var said = Diagnostics.init(talloc.allocator());
            defer said.deinit();
            const refused = if (overlap.check(talloc.allocator(), &body, .{ .tolerance = coarse }, &said)) false else |_| true;
            errdefer std.debug.print("draw {d}, frame {d}: {}, {d} apart, straight {any}, {f}\n", .{ k, m, refused, apart, straight, said });
            found[@intFromBool(refused)] += 1;
            if (apart > coarse.xsect + 2 * fine.zone) try testing.expect(!refused);
            if (straight) |said_so| switch (said_so) {
                .made => try testing.expect(!refused),
                .parted => try testing.expect(refused),
                // By a flat face's own rules, which no round face has
                .refused => {},
            };
            // An arc from the axis to the axis has no corner to let a near place off
            if (profile.corner_count == 2 and apart < coarse.xsect - 2 * fine.zone) try testing.expect(refused);
            try testing.expectEqual(first orelse refused, refused);
            first = refused;
        }
    }
    for (found) |n| try testing.expect(n > DRAWS / 4);
}

test "overlap: two cones base to base are refused where either tip is nearer the other's flank than the tolerance, though the tips are not, as their profile swept straight is, and made past it" {
    talloc.begin();
    defer talloc.end();
    for ([_]f64{ 1.5, 1.9, 2.02, 2.1, 2.3, 2.6 }) |tips| for ([_]f64{ 1.05, 1.3, 2, 40 }) |wide| {
        const w = tips * coarse.zone;
        const out = wide * coarse.xsect;
        const to_flank = w * out / std.math.hypot(out, w / 2);
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var profile: Profile = .{};
        profile.add(&.{ .{ 0, 0 }, .{ out, w / 2 }, .{ 0, w } }, &.{ 0, 0, 0 });
        var sheet = try profile.sheet(&diag);
        defer sheet.deinit();
        var straight = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 1 }, .{}, &diag);
        defer straight.deinit();
        for (framesAsked()) |frame| {
            var turned = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, 2 * PI, .{}, &diag);
            defer turned.deinit();
            for ([_]*const Body{ &straight, &turned }, 0..) |solid, way| {
                var body = try transform.transform(talloc.allocator(), solid, &frame, .{}, &diag);
                defer body.deinit();
                errdefer std.debug.print("tips {d} zones apart, rim {d} out, way {d}: {f}\n", .{ tips, wide, way, diag });
                diag.clear();
                if (overlap.check(talloc.allocator(), &body, .{ .tolerance = coarse }, &diag)) try testing.expect(to_flank > coarse.xsect) else |_| {
                    try testing.expect(to_flank < coarse.xsect);
                    try testing.expectEqual(.pinched, diag.first().?.code);
                }
            }
        }
    };
}
