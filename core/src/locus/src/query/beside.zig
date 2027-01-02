//! How near a run, a straight piece or a circle's arc, keeps to a feature all along it: the one
//! owner of the question for the overlap rules (`query/overlap.zig`) and for the segments two planar
//! faces share (`intersect/planar_faces.zig`).
//!
//! The distance from a run's point to a point, a line, a circle, a plane, a cylinder, a cone, a
//! sphere or a torus turns at places with a closed form, or at the roots of a polynomial of degree 8
//! at most (`breaks`), and is monotone between them. So they say all there is to say of it: how far
//! it gets (`farthest`), whether it keeps within a limit (`keeps`), and whether, once past it, it
//! comes back (`course`). No place is taken for the others because it is an end, the middle or a
//! crest: read so, one slit was a wall or a corner by the frame it lay in, and a neck between two of
//! the places was none at all.
//!
//! Of several features at once, one holding one stretch and another the next, a run is halved until
//! one alone holds each part (`keeps`): only the parts with a place where the holder changes are
//! halved, each down to D27's band at most.

const std = @import("std");
const vec = @import("../math/vec.zig");
const trig = @import("../math/trig.zig");
const poly = @import("../math/poly.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const canonical = @import("../geometry/canonical.zig");
const incidence = @import("../geometry/incidence.zig");
const curve_surface = @import("../intersect/curve_surface.zig");
const types = @import("../topology/types.zig");
const Body = @import("../topology/body.zig").Body;
const traverse = @import("../topology/traverse.zig");
const diagnostics = @import("../diagnostics.zig");
const distance = @import("distance.zig");
const in_face = @import("in_face.zig");
const work = @import("../work.zig");
const beside = @This();
const Vec3 = vec.Vec3;
const Decider = incidence.Decider;
const Verdict = canonical.Verdict;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;
/// The polynomials of two circles' nearest points (`distance.Stationary`).
const octics = poly.UpTo(8);

/// The most places a distance along a run turns at, and its ends: an arc against another has the two
/// ends, eight places in each half of the turn, four by the other's axis, where the halves meet by both,
/// and eight more by the other's ends and centre.
const MAX_BREAKS = 40;

/// A straight piece, read from 0 at its first point to 1 at its second, or a circle's arc, read by
/// its angle.
pub const Run = union(enum) {
    segment: [2]Vec3,
    arc: distance.Arc,

    /// The run's two ends' parameters.
    pub fn range(self: Run) [2]f64 {
        return switch (self) {
            .segment => .{ 0, 1 },
            .arc => |a| .{ a.from, a.to },
        };
    }

    pub fn at(self: Run, t: f64) Vec3 {
        return switch (self) {
            .segment => |s| vec.lerp(s[0], s[1], t),
            .arc => |a| a.circle.eval(t),
        };
    }

    /// The run from `t0` to `t1`.
    fn part(self: Run, t0: f64, t1: f64) Run {
        return switch (self) {
            .segment => .{ .segment = .{ self.at(t0), self.at(t1) } },
            .arc => |a| .{ .arc = .{ .circle = a.circle, .from = t0, .to = t1 } },
        };
    }

    /// Adds to `cuts` where the run crosses `plane`.
    fn crossed(self: Run, allocator: std.mem.Allocator, plane: curve_surface.Plane, cuts: *std.ArrayList(f64)) Error!void {
        switch (self) {
            .segment => |s| {
                const at0 = plane.height(s[0]);
                const at1 = plane.height(s[1]);
                if ((at0 < 0) != (at1 < 0)) try cuts.append(allocator, at0 / (at0 - at1));
            },
            .arc => |a| {
                var out: Breaks = .{ .lo = a.from, .hi = a.to, .turns = true };
                crossings(&out, a.circle, plane);
                try cuts.appendSlice(allocator, out.slice());
            },
        }
    }

    /// Adds to `cuts` where the run passes over `ellipse`, seen along its normal, and a few more places.
    fn crossedRound(self: Run, allocator: std.mem.Allocator, ellipse: curves.Ellipse, cuts: *std.ArrayList(f64)) Error!void {
        const ways = [2]Vec3{ vec.scale(ellipse.x, 1 / ellipse.a), vec.scale(ellipse.y, 1 / ellipse.b) };
        switch (self) {
            .segment => |s| {
                const from = vec.sub(s[0], ellipse.c);
                const d = vec.sub(s[1], s[0]);
                var sum: octics.Polynomial = .of(&.{-1});
                for (ways) |way| {
                    const x: octics.Polynomial = .of(&.{ vec.dot(from, way), vec.dot(d, way) });
                    sum = sum.add(x.mul(x));
                }
                const zeros = octics.zeros(sum, 0, 1);
                try cuts.appendSlice(allocator, zeros.slice());
            },
            .arc => |a| {
                var out: Breaks = .{ .lo = a.from, .hi = a.to, .turns = true };
                const centre = vec.sub(a.circle.c, ellipse.c);
                for ([_]f64{ 0, std.math.pi }) |middle| {
                    const on, const way = turnedTo(a.circle, middle);
                    const weight: octics.Polynomial = .of(&.{ 1, 0, 1 });
                    var sum = weight.mul(weight).scale(-1);
                    for (ways) |along| {
                        const x = Wave.of(centre, on, way, along).poly();
                        sum = sum.add(x.mul(x));
                    }
                    const zeros = octics.zeros(sum, -1, 1);
                    for (zeros.slice()) |u| out.add(middle + 2 * trig.atan(u));
                    out.add(middle + std.math.pi / 2.0);
                }
                try cuts.appendSlice(allocator, out.slice());
            },
        }
    }

    /// How long the run is between `t0` and `t1`.
    fn length(self: Run, t0: f64, t1: f64) f64 {
        return (t1 - t0) * switch (self) {
            .segment => |s| vec.distance(s[0], s[1]),
            .arc => |a| a.circle.r,
        };
    }
};

/// What a run is measured from.
pub const Feature = union(enum) {
    /// A point, what lies within `gap` of it at no distance.
    point: struct { p: Vec3, gap: f64 = 0 },
    segment: [2]Vec3,
    arc: distance.Arc,
    /// An edge of a body by its curve over its range (`in_face.edgeDistance`).
    edge: struct { body: *const Body, e: types.EdgeIndex },
    plane: curve_surface.Plane,
    /// The whole of a surface, past the faces on it; of a cone the side of its apex it opens to. A
    /// swept one's nearest point is found to `approx`.
    surface: struct { of: surfaces.Surface, approx: f64 },

    /// How far `p` lies from it, below 0 on one side of a surface.
    fn signed(self: Feature, p: Vec3) f64 {
        return switch (self) {
            .point => |x| vec.distance(x.p, p) - x.gap,
            .segment => |s| incidence.segmentDistance(s[0], s[1], p),
            .arc => |a| vec.distance(a.nearest(p), p),
            .edge => |x| in_face.edgeDistance(x.body, x.e, p),
            .plane => |plane| plane.height(p),
            .surface => |surface| switch (surface.of) {
                .plane => |s| s.height(p),
                .cylinder => |s| Axis.of(s.frame).out(p) - s.r,
                .cone => |s| cone: {
                    const axis = Axis.of(s.frame);
                    const out = axis.out(p) - s.r;
                    const up = axis.up(p);
                    const sin = @sin(s.half_angle);
                    const cos = @cos(s.half_angle);
                    // Its foot past the apex, the apex is nearest
                    if (s.radiusAt(out * sin + up * cos) < 0) break :cone vec.distance(s.eval(0, s.apexV()), p);
                    break :cone out * cos - up * sin;
                },
                .sphere => |s| vec.distance(s.frame.origin, p) - s.r,
                .torus => |s| std.math.hypot(Axis.of(s.frame).out(p) - s.major, Axis.of(s.frame).up(p)) - s.minor,
                .extrusion, .revolution, .nurbs => vec.distance(self.foot(p), p),
            },
        };
    }

    /// How far `p` lies from it: below 0 within a point's gap alone.
    pub fn from(self: Feature, p: Vec3) f64 {
        const d = self.signed(p);
        return switch (self) {
            .plane, .surface => @abs(d),
            .point, .segment, .arc, .edge => d,
        };
    }

    /// The point of a free-form or an elliptic edge or surface nearest `p`.
    fn foot(self: Feature, p: Vec3) Vec3 {
        switch (self) {
            .edge => |x| return in_face.nearestOnEdge(x.body, x.e, p),
            .surface => |s| {
                const uv = s.of.project(p, s.approx, in_face.NEWTON_STEPS);
                return s.of.eval(uv[0], uv[1]);
            },
            .point, .segment, .arc, .plane => unreachable,
        }
    }

    /// A feature a run's distance from has a closed form, wholly on this one and through its point
    /// nearest `p`, so that what it holds this one does: the line a swept surface is swept along
    /// there, the circle a turned one is turned round, or the point.
    fn through(self: Feature, p: Vec3) Feature {
        const at = self.foot(p);
        if (self == .surface) switch (self.surface.of) {
            .extrusion => |s| if (vec.normalized(s.d)) |d| return .{ .surface = .{ .of = .{ .cylinder = .{ .frame = .fromAxis(at, d), .r = 0 } }, .approx = 0 } },
            .revolution => |s| {
                const axis = Axis.of(s.frame);
                const c = vec.addScaled(axis.o, axis.z, axis.up(at));
                return .{ .arc = .{ .circle = .{ .c = c, .x = s.frame.x, .y = s.frame.y, .r = vec.distance(at, c) }, .from = 0, .to = geometry.TWO_PI } };
            },
            .plane, .cylinder, .cone, .sphere, .torus, .nurbs => {},
        };
        return .{ .point = .{ .p = at } };
    }
};

/// A line distances are read from, by how far up it and how far out.
const Axis = struct {
    o: Vec3,
    z: Vec3,

    fn of(frame: geometry.Frame) Axis {
        return .{ .o = frame.origin, .z = frame.z };
    }

    fn up(self: Axis, p: Vec3) f64 {
        return vec.dot(vec.sub(p, self.o), self.z);
    }

    fn out(self: Axis, p: Vec3) f64 {
        return vec.length(vec.cross(vec.sub(p, self.o), self.z));
    }
};

/// A run's parameters, kept in order.
const Breaks = struct {
    t: [MAX_BREAKS]f64 = undefined,
    count: usize = 0,
    lo: f64,
    hi: f64,
    /// Whether the run is an arc, whose parameter says the same a whole turn on.
    turns: bool,

    fn add(self: *Breaks, given: f64) void {
        const t = if (self.turns) geometry.atOrAfter(given, self.lo) else given;
        if (!(t > self.lo and t < self.hi)) return;
        self.t[self.count] = t;
        self.count += 1;
    }

    fn slice(self: *const Breaks) []const f64 {
        return self.t[0..self.count];
    }
};

/// The places between `lo` and `hi` on `run` where its distance from `feature` turns, and those two,
/// in order: between two of them it only grows or only falls, but where a surface is crossed, its two
/// sides then apart. Some turn nothing. Null of a feature that has no closed form.
fn breaks(run: Run, lo: f64, hi: f64, feature: Feature) ?Breaks {
    var out: Breaks = .{ .lo = lo, .hi = hi, .turns = run == .arc };
    out.t[0] = lo;
    out.count = 1;
    if (!switch (run) {
        .segment => |s| ofSegment(&out, s[0], vec.sub(s[1], s[0]), feature),
        .arc => |a| ofArc(&out, a.circle, feature),
    }) return null;
    std.mem.sort(f64, out.t[1..out.count], {}, std.sort.asc(f64));
    out.t[out.count] = hi;
    out.count += 1;
    return out;
}

/// `breaks` of the line from `p` along `d`; false of a feature with no closed form.
fn ofSegment(out: *Breaks, p: Vec3, d: Vec3, feature: Feature) bool {
    const length2 = vec.dot(d, d);
    if (!(length2 > 0)) return true;
    const Line = struct {
        p: Vec3,
        d: Vec3,
        length2: f64,

        /// Where the line comes nearest `q`.
        fn foot(self: @This(), q: Vec3) f64 {
            return vec.dot(vec.sub(q, self.p), self.d) / self.length2;
        }
    };
    const line: Line = .{ .p = p, .d = d, .length2 = length2 };
    switch (feature) {
        .point => |x| out.add(line.foot(x.p)),
        .segment => |s| {
            for (s) |end| out.add(line.foot(end));
            out.add(nearestAxis(p, d, .{ .o = s[0], .z = vec.normalized(vec.sub(s[1], s[0])) orelse return true }));
        },
        .arc => |a| {
            circleAlong(out, p, d, a.circle);
            const ends = a.ends();
            for (ends) |end| out.add(line.foot(end));
            // From the one end to the other as the nearer
            const between = vec.sub(ends[1], ends[0]);
            const slope = vec.dot(d, between);
            if (slope != 0) out.add(vec.dot(vec.sub(vec.lerp(ends[0], ends[1], 0.5), p), between) / slope);
        },
        .edge => |x| return ofSegment(out, p, d, closedEdge(x.body, x.e) orelse return false),
        .plane => {},
        .surface => |surface| switch (surface.of) {
            .plane => {},
            .cylinder => |s| out.add(nearestAxis(p, d, .of(s.frame))),
            .cone => |s| {
                const axis = Axis.of(s.frame);
                const t = nearestAxis(p, d, axis);
                out.add(t);
                out.add(line.foot(s.eval(0, s.apexV())));
                // Out from the axis by `√(out² + across² w²)`, `w` from there, and up by `up w`: level with
                // the cone's side where the one grows by its slope of the other
                const up = vec.dot(d, axis.z);
                const across2 = vec.dot(vec.cross(d, axis.z), vec.cross(d, axis.z));
                const rise = up * @tan(s.half_angle);
                const beyond = across2 - rise * rise;
                if (beyond > 0 and across2 > 0) out.add(t + rise * axis.out(vec.addScaled(p, d, t)) / @sqrt(across2 * beyond));
            },
            .sphere => |s| out.add(line.foot(s.frame.origin)),
            .torus => |s| circleAlong(out, p, d, ringOf(s)),
            .extrusion, .revolution, .nurbs => return false,
        },
    }
    return true;
}

/// Where the line from `p` along `d` comes nearest `axis`, its middle when it runs along it.
fn nearestAxis(p: Vec3, d: Vec3, axis: Axis) f64 {
    const across = vec.addScaled(d, axis.z, -vec.dot(d, axis.z));
    const across2 = vec.dot(across, across);
    return if (across2 > 0) -vec.dot(vec.sub(p, axis.o), across) / across2 else 0.5;
}

/// Where the line from `p` along `d` turns toward `circle` or away: where its distance is
/// stationary, and where it passes the circle's axis.
fn circleAlong(out: *Breaks, p: Vec3, d: Vec3, circle: curves.Circle) void {
    const s = vec.dot(vec.sub(circle.c, p), d) / vec.dot(d, d);
    const at = distance.Stationary.ofSegment(circle, vec.addScaled(p, d, s), d).params(out.lo - s, out.hi - s);
    for (at.slice()) |u| out.add(s + u);
    out.add(s);
    out.add(nearestAxis(p, d, .{ .o = circle.c, .z = circle.normal() }));
}

/// The circle a torus's tube runs round.
fn ringOf(s: surfaces.Torus) curves.Circle {
    return .{ .c = s.frame.origin, .x = s.frame.x, .y = s.frame.y, .r = s.major };
}

/// An edge as a feature with a closed form: a line's or a circle's, null of any other's.
fn closedEdge(body: *const Body, e: types.EdgeIndex) ?Feature {
    const edge = body.edge(e);
    return switch (body.geometry.curve(edge.curve)) {
        .line => |line| .{ .segment = .{ line.eval(edge.t0), line.eval(edge.t1) } },
        .circle => |circle| .{ .arc = .{ .circle = circle, .from = edge.t0, .to = edge.t1 } },
        .ellipse, .nurbs => null,
    };
}

/// `breaks` of `circle`; false of a feature with no closed form.
fn ofArc(out: *Breaks, circle: curves.Circle, feature: Feature) bool {
    switch (feature) {
        .point => |x| bothWays(out, circle.project(x.p)),
        .segment => |s| {
            for (s) |end| bothWays(out, circle.project(end));
            axisAlong(out, circle, .{ .o = s[0], .z = vec.normalized(vec.sub(s[1], s[0])) orelse return true }, null);
        },
        .arc => |a| {
            circleRound(out, circle, a.circle);
            const ends = a.ends();
            for (ends) |end| bothWays(out, circle.project(end));
            const between = vec.sub(ends[1], ends[0]);
            if (vec.normalized(between)) |n| crossings(out, circle, .{ .n = n, .d = vec.dot(n, vec.lerp(ends[0], ends[1], 0.5)) });
        },
        .edge => |x| return ofArc(out, circle, closedEdge(x.body, x.e) orelse return false),
        .plane => |plane| bothWays(out, steepest(circle, plane.n)),
        .surface => |surface| switch (surface.of) {
            .plane => |s| bothWays(out, steepest(circle, s.frame.z)),
            .cylinder => |s| axisAlong(out, circle, .of(s.frame), null),
            .cone => |s| {
                axisAlong(out, circle, .of(s.frame), s.half_angle);
                bothWays(out, circle.project(s.eval(0, s.apexV())));
            },
            .sphere => |s| bothWays(out, circle.project(s.frame.origin)),
            .torus => |s| circleRound(out, circle, ringOf(s)),
            .extrusion, .revolution, .nurbs => return false,
        },
    }
    return true;
}

fn bothWays(out: *Breaks, t: f64) void {
    out.add(t);
    out.add(t + std.math.pi);
}

/// Where `circle` is farthest along `n`.
fn steepest(circle: curves.Circle, n: Vec3) f64 {
    return trig.atan2(vec.dot(n, circle.y), vec.dot(n, circle.x));
}

/// Where `circle` crosses `plane`.
fn crossings(out: *Breaks, circle: curves.Circle, plane: curve_surface.Plane) void {
    const m = circle.r * std.math.hypot(vec.dot(plane.n, circle.x), vec.dot(plane.n, circle.y));
    const b = plane.height(circle.c);
    if (!(m > 0 and @abs(b) <= m)) return;
    const top = steepest(circle, plane.n);
    const spread = std.math.acos(-b / m);
    out.add(top + spread);
    out.add(top - spread);
}

/// Where `circle` turns toward `other` or away, and where toward its axis.
fn circleRound(out: *Breaks, circle: curves.Circle, other: curves.Circle) void {
    const at = distance.Stationary.round(other, circle);
    for (at.slice()) |t| out.add(t);
    // Of two level ones on the line of their centres alone
    bothWays(out, circle.project(other.c));
    // As sharp a crest beside the other's axis as it passes near it, which the polynomials lose
    axisAlong(out, circle, .{ .o = other.c, .z = other.normal() }, null);
}

/// Where `circle` turns toward `axis` or away, or, given a cone's half angle, toward the side of a
/// cone about it.
fn axisAlong(out: *Breaks, circle: curves.Circle, axis: Axis, half_angle: ?f64) void {
    const e = vec.perpendicular(axis.z);
    const f = vec.cross(axis.z, e);
    const centre = vec.sub(circle.c, axis.o);
    for ([_]f64{ 0, std.math.pi }) |middle| {
        const on, const way = turnedTo(circle, middle);
        const x: Wave = .of(centre, on, way, e);
        const y: Wave = .of(centre, on, way, f);
        const z: Wave = .of(centre, on, way, axis.z);
        // Half of the slope of the distance's square from the axis, times `(1 + u²)²`
        const slope = x.poly().mul(x.turned().poly()).add(y.poly().mul(y.turned().poly()));
        const at = if (half_angle) |angle| cone: {
            const Lean = struct {
                slope: octics.Polynomial,
                across: octics.Polynomial,
                up: octics.Polynomial,
                cos: f64,
                sin: f64,

                fn value(q: *const @This(), u: f64) f64 {
                    return q.slope.eval(u) * q.cos - @sqrt(@max(q.across.eval(u), 0)) * q.up.eval(u) * q.sin;
                }
            };
            const lean: Lean = .{ .slope = slope, .across = x.poly().mul(x.poly()).add(y.poly().mul(y.poly())), .up = z.turned().poly(), .cos = @cos(angle), .sin = @sin(angle) };
            const squared = slope.mul(slope).scale(lean.cos * lean.cos).add(lean.across.mul(lean.up.mul(lean.up)).scale(-lean.sin * lean.sin));
            break :cone octics.changes(&lean, Lean.value, squared, -1, 1);
        } else octics.zeros(slope, -1, 1);
        for (at.slice()) |u| out.add(middle + 2 * trig.atan(u));
        // Where the halves meet, as `distance.Stationary.round`'s
        out.add(middle + std.math.pi / 2.0);
    }
}

/// From `circle`'s centre to its place at the angle `middle`, and to the one a quarter on.
fn turnedTo(circle: curves.Circle, middle: f64) [2]Vec3 {
    const c = @cos(middle);
    const s = @sin(middle);
    return .{
        vec.scale(vec.add(vec.scale(circle.x, c), vec.scale(circle.y, s)), circle.r),
        vec.scale(vec.sub(vec.scale(circle.y, c), vec.scale(circle.x, s)), circle.r),
    };
}

/// `c + cos·cos θ + sin·sin θ`, a circle's point along some way.
const Wave = struct {
    c: f64,
    cos: f64,
    sin: f64,

    fn of(centre: Vec3, on: Vec3, way: Vec3, along: Vec3) Wave {
        return .{ .c = vec.dot(centre, along), .cos = vec.dot(on, along), .sin = vec.dot(way, along) };
    }

    /// Its derivative in θ.
    fn turned(self: Wave) Wave {
        return .{ .c = 0, .cos = self.sin, .sin = -self.cos };
    }

    /// It times `1 + u²`, `u = tan θ/2`.
    fn poly(self: Wave) octics.Polynomial {
        return .of(&.{ self.c + self.cos, 2 * self.sin, self.c - self.cos });
    }
};

/// How far `run` gets from `feature` at most, between `lo` and `hi`; null of a feature with no
/// closed form.
fn farthestIn(run: Run, lo: f64, hi: f64, feature: Feature) ?f64 {
    var far = @max(feature.from(run.at(lo)), feature.from(run.at(hi)));
    switch (feature) {
        // Convex along a line
        .point, .segment, .plane => if (run == .segment) return far,
        .edge => |x| if (run == .segment and x.body.edge(x.e).curve.kind == .line) return far,
        .arc, .surface => {},
    }
    const turning = breaks(run, lo, hi, feature) orelse return null;
    for (turning.slice()) |t| far = @max(far, feature.from(run.at(t)));
    return far;
}

/// How far `run` gets from `feature` at most; null of a feature with no closed form.
pub fn farthest(run: Run, feature: Feature) ?f64 {
    const ends = run.range();
    return farthestIn(run, ends[0], ends[1], feature);
}

/// What a run does beside a feature that an end of it is near.
pub const Course = enum {
    /// It keeps within the limit.
    keeps,
    /// It leaves, and comes back no more.
    leaves,
    /// It leaves, and is near again about its other end alone.
    closes,
    /// It leaves and comes back in between: a neck.
    returns,
};

/// What `run` does beside `features` (`Few`, `Region`) from its first end on (`last` false) or from its
/// last, that end taken to be near; at the limit to rounding is near (D27: the caller asks the
/// distances it refuses by). Null where a feature has no closed form.
///
/// Wherever it comes nearest, the distance from one of the features turns or a surface is crossed
/// (`Turnings`), so no stretch near them is missed between two of those places; and between two of
/// them that are both near, whether it stays so is asked (`keeps`), so a place where the feature that
/// turns there is past the limit says nothing and is left out: a face has thousands of edges, a few near.
pub fn course(allocator: std.mem.Allocator, decide: Decider, run: Run, last: bool, features: anytype, limit: f64, diag: *Diagnostics) Error!?Course {
    const ends = run.range();
    var turnings: Turnings = .{ .allocator = allocator };
    defer turnings.deinit();
    var each = features.each();
    while (try each.next(diag)) |feature| if (!try turnings.of(run, feature, decide, limit)) return null;
    try turnings.t.append(allocator, if (last) ends[0] else ends[1]);
    std.mem.sort(f64, turnings.t.items, {}, std.sort.asc(f64));
    const places = turnings.t.items;
    var stretches: usize = 1;
    var near = true;
    var before = if (last) ends[1] else ends[0];
    for (0..places.len) |k| {
        const t = places[if (last) places.len - 1 - k else k];
        if (t == before) continue;
        const now = decide.within(try features.from(run.at(t), diag), limit) != .apart;
        if (now and !(near and try keeps(decide, run.part(@min(before, t), @max(before, t)), features, limit, diag) != .apart)) stretches += 1;
        near = now;
        before = t;
    }
    // Near at the end, its last stretch is that end's own
    if (stretches == 1) return if (near) .keeps else .leaves;
    return if (stretches == 2 and near) .closes else .returns;
}

/// Where the distances of a run from some features turn, and where it crosses them.
const Turnings = struct {
    allocator: std.mem.Allocator,
    t: std.ArrayList(f64) = .empty,

    fn deinit(self: *Turnings) void {
        self.t.deinit(self.allocator);
    }

    /// Adds those beside `feature` and within `limit` of it; false where it has no closed form.
    fn of(self: *Turnings, run: Run, feature: Feature, decide: Decider, limit: f64) Error!bool {
        const ends = run.range();
        const turning = breaks(run, ends[0], ends[1], feature) orelse return false;
        const places = turning.slice();
        for (places) |t| {
            if (decide.within(feature.from(run.at(t)), limit) != .apart) try self.t.append(self.allocator, t);
        }
        if (feature != .plane and feature != .surface) return true;
        for (places[0 .. places.len - 1], places[1..]) |lo, hi| {
            if ((feature.signed(run.at(lo)) < 0) == (feature.signed(run.at(hi)) < 0)) continue;
            // Monotone between the two: halved to the last bit
            var in = lo;
            var out = hi;
            const below = feature.signed(run.at(lo)) < 0;
            while (true) {
                const t = in + (out - in) / 2;
                if (t <= in or t >= out) break;
                if ((feature.signed(run.at(t)) < 0) == below) in = t else out = t;
            }
            try self.t.append(self.allocator, in);
        }
        return true;
    }
};

/// A few features at once, for `keeps`.
pub const Few = struct {
    items: []const Feature,

    pub fn from(self: Few, p: Vec3, _: *Diagnostics) Error!f64 {
        var least = std.math.inf(f64);
        for (self.items) |item| least = @min(least, item.from(p));
        return least;
    }

    pub fn each(self: Few) Each {
        return .{ .items = self.items };
    }

    const Each = struct {
        items: []const Feature,
        k: usize = 0,

        pub fn next(self: *Each, _: *Diagnostics) Error!?Feature {
            if (self.k == self.items.len) return null;
            self.k += 1;
            return self.items[self.k - 1];
        }
    };
};

/// Planar face `f`, its region, whose plane goes on past it, and `with`, others beside it.
pub const Region = struct {
    allocator: std.mem.Allocator,
    body: *const Body,
    f: types.FaceIndex,
    plane: curve_surface.Plane,
    with: []const Feature = &.{},

    pub fn from(self: Region, p: Vec3, diag: *Diagnostics) Error!f64 {
        return (Over{ .region = self, .where = .either }).from(p, diag);
    }

    /// Its plane, the parts of its boundary and what is beside it.
    pub fn each(self: Region) Over.Each {
        return (Over{ .region = self, .where = .either }).each();
    }

    /// Whether what lies over `p`'s foot lies over the face.
    fn holds(self: Region, p: Vec3, diag: *Diagnostics) Error!bool {
        const on = vec.addScaled(p, self.plane.n, -self.plane.height(p));
        return try in_face.classify(self.body, self.f, on, in_face.uvOf(self.body, self.f, on), 0, diag) != .outside;
    }

    /// `beside.keeps` of it: `run` is cut where it passes over the boundary (`over`), and each piece, over
    /// the face all along or past it all along, asked of the plane alone or of the boundary alone. Read
    /// whole, a run beside an edge, nearer the face than the limit and the edge farther than it, was halved
    /// down to how far beside it ran.
    fn keeps(self: Region, decide: Decider, run: Run, limit: f64, diag: *Diagnostics) Error!Verdict {
        const ends = run.range();
        var cuts: std.ArrayList(f64) = .empty;
        defer cuts.deinit(self.allocator);
        const closed = try self.over(run, &cuts, diag);
        try cuts.append(self.allocator, ends[1]);
        std.mem.sort(f64, cuts.items, {}, std.sort.asc(f64));
        var verdict: Verdict = .same;
        var t0 = ends[0];
        for (cuts.items) |t1| {
            if (!(t1 > t0)) continue;
            const where: Over.Where = if (!closed) .either else if (try self.holds(run.at((t0 + t1) / 2), diag)) .face else .past;
            verdict = canonical.both(verdict, try beside.keeps(decide, run.part(t0, t1), Over{ .region = self, .where = where }, limit, diag));
            if (verdict == .apart) return .apart;
            t0 = t1;
        }
        return verdict;
    }

    /// Adds to `cuts` the places `run` passes over the face's boundary at, over the whole of each edge's
    /// curve; false where an edge has no closed form.
    fn over(self: Region, run: Run, cuts: *std.ArrayList(f64), diag: *Diagnostics) Error!bool {
        const body = self.body;
        var closed = true;
        var it = (Over{ .region = self, .where = .past }).each();
        while (try it.next(diag)) |feature| {
            if (feature != .edge) continue;
            const edge = body.edge(feature.edge.e);
            // How far a place is from the curve's middle along two ways of the plane, each as a part of the
            // curve's own reach there: on it where the squares add to 1
            const ellipse: curves.Ellipse = switch (body.geometry.curve(edge.curve)) {
                .line => |line| {
                    const n = vec.normalized(vec.cross(self.plane.n, line.d)) orelse continue;
                    try run.crossed(self.allocator, .{ .n = n, .d = vec.dot(n, line.o) }, cuts);
                    continue;
                },
                .circle => |c| .{ .c = c.c, .x = c.x, .y = c.y, .a = c.r, .b = c.r },
                .ellipse => |x| x,
                .nurbs => {
                    closed = false;
                    continue;
                },
            };
            try run.crossedRound(self.allocator, ellipse, cuts);
        }
        return closed;
    }
};

/// A face as a stretch of a run is measured from it: over the face all along, past it, or not known.
const Over = struct {
    region: Region,
    where: Where,

    const Where = enum { face, past, either };

    pub fn from(self: Over, p: Vec3, diag: *Diagnostics) Error!f64 {
        const region = self.region;
        const d = if (self.where == .face or self.where == .either and try region.holds(p, diag))
            @abs(region.plane.height(p))
        else
            try in_face.boundaryDistance(region.body, region.f, p, diag);
        return @min(d, try (Few{ .items = region.with }).from(p, diag));
    }

    pub fn each(self: Over) Each {
        return .{ .over = self, .loops = .init(self.region.body, self.region.f), .with = (Few{ .items = self.region.with }).each(), .plane = self.where != .past };
    }

    /// Whether the plane holds what of a run lies within `around` of `p`: over the face all along, or so
    /// far from every edge with no closed form, the run cut at the others.
    fn planeHolds(self: Over, p: Vec3, around: f64, diag: *Diagnostics) Error!bool {
        if (self.where == .face) return true;
        const region = self.region;
        if (!try region.holds(p, diag)) return false;
        const on = vec.addScaled(p, region.plane.n, -region.plane.height(p));
        return try in_face.boundaryDistance(region.body, region.f, on, diag) >= around;
    }

    const Each = struct {
        over: Over,
        loops: traverse.Loops,
        coedges: ?traverse.Coedges = null,
        with: Few.Each,
        plane: bool,

        pub fn next(self: *Each, diag: *Diagnostics) Error!?Feature {
            if (self.plane) {
                self.plane = false;
                return .{ .plane = self.over.region.plane };
            }
            if (try self.with.next(diag)) |other| return other;
            if (self.over.where == .face) return null;
            const body = self.over.region.body;
            while (true) {
                if (self.coedges) |*it| {
                    if (it.next() catch return corrupt(diag)) |c| return .{ .edge = .{ .body = body, .e = body.coedge(c).edge } };
                    self.coedges = null;
                }
                const l = (self.loops.next() catch return corrupt(diag)) orelse return null;
                self.coedges = .init(body, l);
                if (body.loop(l).vertex != .none) return .{ .point = .{ .p = body.point(body.loop(l).vertex) } };
            }
        }
    };
};

/// Whether every point of `run` lies within `limit` of one of `features`, at it to rounding D27's:
/// `Few`, `Region`, or any other that says how far a point is from the nearest (`from`) and goes through them
/// (`each`).
///
/// The run is halved until each part is settled: within the limit where one feature holds all of it
/// (`farthestIn`), past it where one point is, which settles the run, and at it where the part's
/// farthest is held between two bounds both at it: an end at the limit and one feature holding the
/// rest there, or a part the band long. Only the parts holding a place where the nearest changes are
/// halved, each down to the band at most. Held by how fast a distance can change alone, a run at a
/// feature's limit all along was halved down to the band everywhere: a gap 1.03 long, 2e-5 from a
/// triangle's edge to 1.8e-13 against a band of 2.8e-11, 1e10 parts (the locus session on e2f02498,
/// hc); and while that was left to round edges, so was the axis beside a lens 2 zones high, flat at
/// its crest (the review of m5-hold5).
///
/// A feature with no closed form holds a part by more than how far the part gets from it, which comes
/// down to that as the part does (`held`): a crest at the limit is halved near it alone too.
pub fn keeps(decide: Decider, run: Run, features: anytype, limit: f64, diag: *Diagnostics) Error!Verdict {
    if (@TypeOf(features) == Region) return features.keeps(decide, run, limit, diag);
    const ends = run.range();
    const asked: Keeping(@TypeOf(features)) = .{ .decide = decide, .run = run, .features = features, .limit = limit, .diag = diag };
    var at: ?canonical.Comparison = null;
    if (try asked.beyond(ends[0], try asked.far(ends[0]), ends[1], try asked.far(ends[1]), &at)) return .apart;
    return if (at) |c| .{ .at_tolerance = c } else .same;
}

fn Keeping(comptime Features: type) type {
    return struct {
        decide: Decider,
        run: Run,
        features: Features,
        limit: f64,
        diag: *Diagnostics,

        const Self = @This();

        fn far(self: *const Self, t: f64) Error!f64 {
            return self.features.from(self.run.at(t), self.diag);
        }

        /// Whether a point between `t0` and `t1`, `d0` and `d1` from the nearest feature, lies beyond the
        /// limit; `at_limit` the comparison of a part whose farthest is at it to rounding.
        fn beyond(self: *const Self, t0: f64, d0: f64, t1: f64, d1: f64, at_limit: *?canonical.Comparison) Error!bool {
            work.add(.beside_parts, 1);
            var end_at_limit = false;
            for ([_]f64{ d0, d1 }) |d| switch (self.decide.within(d, self.limit)) {
                .same => {},
                .apart => return true,
                .at_tolerance => |c| {
                    end_at_limit = true;
                    if (at_limit.* == null) at_limit.* = c;
                },
            };
            // The part's farthest lies at least as far as its ends and at most as far as one feature holds
            // them: held within the limit, every point is; held at it to rounding with an end there, the
            // farthest is at it too, noted with that end
            switch (try self.held(t0, t1)) {
                .same => return false,
                .at_tolerance => if (end_at_limit) return false,
                .apart => {},
            }
            const long = self.run.length(t0, t1);
            // The farthest a point between can lie: each distance grows at most as the point moves
            const bound = canonical.Comparison.distance((d0 + d1 + long) / 2, self.limit, self.decide.scale);
            if (canonical.verdict(&.{bound}) == .same) return false;
            const t = (t0 + t1) / 2;
            if (long <= 2 * bound.band or t <= t0 or t >= t1) {
                if (at_limit.* == null) at_limit.* = bound;
                return false;
            }
            const d = try self.far(t);
            return try self.beyond(t0, d0, t, d, at_limit) or try self.beyond(t, d, t1, d1, at_limit);
        }

        /// How one feature holds every point between `t0` and `t1`, at best: within the limit (`same`), at
        /// it to rounding, or none does (`apart`).
        fn held(self: *const Self, t0: f64, t1: f64) Error!Verdict {
            var best: Verdict = .apart;
            var each = self.features.each();
            while (try each.next(self.diag)) |feature| {
                const ends = @max(feature.from(self.run.at(t0)), feature.from(self.run.at(t1)));
                if (self.decide.within(ends, self.limit) == .apart) continue;
                // Of a face its plane holds what lies over the face alone
                if (Features == Over and feature == .plane and !try self.features.planeHolds(self.run.at((t0 + t1) / 2), self.run.length(t0, t1) / 2, self.diag)) continue;
                const d = farthestIn(self.run, t0, t1, feature) orelse self.atMost(t0, t1, feature);
                best = canonical.either(best, self.decide.within(d, self.limit));
                if (best == .same) return best;
            }
            return best;
        }

        /// No less than how far the run gets from a feature with no closed form between `t0` and `t1`: how
        /// far from what of it is nearest the middle (`Feature.through`), which is by `h²/8d` more for a
        /// part `h` long and `d` off; and for an ellipse's edge how far from the circle that runs along with
        /// it there and how far that leaves it, a part of `h` as of the two radii's difference.
        fn atMost(self: *const Self, t0: f64, t1: f64, feature: Feature) f64 {
            const middle = self.run.at((t0 + t1) / 2);
            const by_middle = farthestIn(self.run, t0, t1, feature.through(middle)).?;
            const edge = switch (feature) {
                .edge => |x| x,
                else => return by_middle,
            };
            const ellipse = switch (edge.body.geometry.curve(edge.body.edge(edge.e).curve)) {
                .ellipse => |x| x,
                .line, .circle, .nurbs => return by_middle,
            };
            // At one place and one speed with the ellipse at `at`, and `|a − b| (1 − cos(t − at))` from it at
            // `t`: the two differ by what turns as they do about the one centre and not the other
            const at = in_face.nearestAlongEdge(edge.body, edge.e, middle).t;
            const cos = @cos(at);
            const sin = @sin(at);
            const wide = ellipse.a - ellipse.b;
            const centre = vec.addScaled(vec.addScaled(ellipse.c, ellipse.x, wide * cos), ellipse.y, -wide * sin);
            const r = std.math.hypot(ellipse.a * sin, ellipse.b * cos);
            const out = vec.add(vec.scale(ellipse.x, ellipse.b * cos / r), vec.scale(ellipse.y, ellipse.a * sin / r));
            const on = vec.add(vec.scale(ellipse.x, -ellipse.a * sin / r), vec.scale(ellipse.y, ellipse.b * cos / r));
            // Of the ellipse what is between its places nearest the part's two ends
            const a = in_face.nearestAlongEdge(edge.body, edge.e, self.run.at(t0)).t - at;
            const b = in_face.nearestAlongEdge(edge.body, edge.e, self.run.at(t1)).t - at;
            const half = @sin(@min(@max(@abs(a), @abs(b)), std.math.pi) / 2);
            const along: distance.Arc = .{ .circle = .{ .c = centre, .x = out, .y = on, .r = r }, .from = @min(a, b), .to = @max(a, b) };
            return @min(by_middle, farthestIn(self.run, t0, t1, .{ .arc = along }).? + @abs(wide) * 2 * half * half);
        }
    };
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
