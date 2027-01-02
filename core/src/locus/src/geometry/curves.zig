//! The curve kinds and their parametric contract (docs/architecture.md §5.1, STEP Part 42's
//! parameterizations): `domain`, `eval`, `d1`, `d2`, `project` (closed form here; Newton for
//! NURBS, in nurbs.zig), `bounds` over a parameter range, and `toNurbs`. `Curve` dispatches
//! over the kinds with one `switch` per function.

const std = @import("std");
const vec = @import("../math/vec.zig");
const trig = @import("../math/trig.zig");
const types = @import("types.zig");
const nurbs = @import("nurbs.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Domain = types.Domain;
const Box3 = types.Box3;
const TWO_PI = types.TWO_PI;

/// The sweep below which `segmentTerm` takes its series, and the terms past the first that
/// carry it to a double's last digit there.
const SEGMENT_SERIES_BELOW: f64 = 0.5;
const SEGMENT_TERMS: usize = 7;

/// The most halvings of the bracket of an ellipse's nearest point (`Ellipse.project`):
/// enough to reach any double's ulp from any start, the double's digits and exponents.
const MAX_BISECTIONS: usize = 1100;
/// How far a direction's share of an ellipse's axes may round, of one square to them.
const LEVEL_ULPS: f64 = 4;

/// A sample of a curve: the point and its first two derivatives.
pub const Sample = nurbs.Sample;

fn flat(p: Vec3) Vec2 {
    return .{ p[0], p[1] };
}

/// `o + t·d`, `d` unit, `t` in millimetres over all reals.
pub const Line = struct {
    o: Vec3,
    d: Vec3,
    /// Where along it the line is known (D28's lines by provenance; `simplify.Known`): the
    /// parameters of the two points it was drawn through (`centred`), its direction their
    /// difference, known to their rounding over that span alone and to it times the lever
    /// off it; null, everywhere, for a line given, a model's edge or a copy or a move of
    /// one, or the line between two such (`pipeline.Provenance.betweenLine`), its direction one
    /// rounding off. Carried with the record wherever it is copied
    /// or moved.
    known: ?[2]f64 = null,

    /// Through `a` and `b`, `t = 0` at `a` and `t = |b − a|` at `b`; null when they coincide.
    /// A model's edge between its given corners: known everywhere.
    pub fn through(a: Vec3, b: Vec3) ?Line {
        const d = vec.normalized(vec.sub(b, a)) orelse return null;
        return .{ .o = a, .d = d };
    }

    /// `through` the two points' middle, `t = 0` there: the same line whichever comes
    /// first, its direction negated exactly and `t` with it (the middle is one sum either
    /// way round), so a measure on it does not round by which end an edge starts at. A
    /// model's edge between its given corners (`primitives.Builder.straight`), known
    /// everywhere.
    pub fn throughMiddle(a: Vec3, b: Vec3) ?Line {
        const d = vec.normalized(vec.sub(b, a)) orelse return null;
        return .{ .o = vec.scale(vec.add(a, b), 0.5), .d = d };
    }

    /// `throughMiddle` for two points found, not given (a section's merged vertices, a
    /// run's ends, a common block's): known between them alone, over `[−h, h]`, `h` half
    /// their distance.
    pub fn centred(a: Vec3, b: Vec3) ?Line {
        var line = throughMiddle(a, b) orelse return null;
        const half = vec.distance(a, b) / 2;
        line.known = .{ -half, half };
        return line;
    }

    pub fn domain(_: Line) Domain {
        return Domain.unbounded;
    }

    pub fn eval(self: Line, t: f64) Vec3 {
        return vec.addScaled(self.o, self.d, t);
    }

    pub fn sample(self: Line, t: f64) Sample {
        return .{ .p = self.eval(t), .d1 = self.d, .d2 = vec.ZERO3 };
    }

    pub fn project(self: Line, p: Vec3) f64 {
        return vec.dot(vec.sub(p, self.o), self.d);
    }

    pub fn bounds(self: Line, t0: f64, t1: f64) Box3 {
        var box = Box3.ofPoint(self.eval(t0));
        box.grow(self.eval(t1));
        return box;
    }
};

/// `c + r(cos θ·x + sin θ·y)`, `θ ∈ [0, 2π)`, periodic; `x`, `y` unit and orthogonal, the
/// circle counter-clockwise about `x × y`.
pub const Circle = struct {
    c: Vec3,
    x: Vec3,
    y: Vec3,
    r: f64,

    /// In the plane with unit normal `n`, about `c`, the reference direction chosen
    /// deterministically from `n`.
    pub fn inPlane(c: Vec3, n: Vec3, r: f64) Circle {
        const x = vec.perpendicular(n);
        return .{ .c = c, .x = x, .y = vec.cross(n, x), .r = r };
    }

    pub fn normal(self: Circle) Vec3 {
        return vec.cross(self.x, self.y);
    }

    /// The most any coordinate of the circle's points comes to, as a vertex is read by its
    /// largest coordinate (`canonical.largestCoordinate`): along each axis its centre's and the
    /// radius times the share of the axis in the circle's plane, `√(xᵢ² + yᵢ²)`, nothing
    /// along its own axis (with the radius added there too, a cylinder of radius 2e5 and
    /// height 10 at z = 9.9e6 was refused where a box is made).
    /// What the scale guard reads (`too_large_for_tolerance`; the interner, a sketch's
    /// circle records and the checker): a shallow arc whose ends lie near the origin is
    /// computed at its centre and radius, and read at its vertices alone, a cap of radius
    /// 6e6 about (0, −6e6) passed the guard at 1e7 (find lh). By the centre's length
    /// (`lengthReach`), a disc of radius 1 at (8e6, 8e6) was refused where a unit square
    /// there is made: the guard is one rule on coordinates, whatever a body is made of.
    pub fn coordinateReach(self: Circle) f64 {
        return reachAlongAxes(self.c, vec.scale(self.x, self.r), vec.scale(self.y, self.r));
    }

    /// How far from the origin the circle's points lie: its centre's length and its radius,
    /// which a turn about the origin keeps to rounding, where `coordinateReach` grows by up
    /// to √3. The size of a band (D27) that is to read alike in every turn; never the scale
    /// guard's.
    pub fn lengthReach(self: Circle) f64 {
        return vec.length(self.c) + self.r;
    }

    /// Whether the circle, run its own way (`forward`, its parameter increasing) or
    /// against it, turns counter-clockwise seen from the side `up` points to: how an arc of
    /// it runs in the coordinates of a plane whose axes turn about `up` (`Frame.turn`, the
    /// plane's handedness; `Z3` for a sketch's).
    pub fn ccwAbout(self: Circle, up: Vec3, forward: bool) bool {
        return (vec.dot(self.normal(), up) > 0) == forward;
    }

    /// An arc of a plane, by its circle, the way it runs and the angle it turns through.
    pub const Seen = struct { c: Vec2, r: f64, ccw: bool, span: f64 };

    /// The arc the stretch `t` of the circle, half a turn or less, is seen as along z, by its
    /// first two coordinates, an ellipse's: the circle through its two ends and its middle; null
    /// where the ellipse may leave it by more than `off`, or is seen as a line.
    ///
    /// How far a point `q` of the ellipse lies from the circle is bounded over the whole
    /// stretch. With `f = |q - c|² - r²`, `f = |‖q - c‖ - r| · (‖q - c‖ + r)`, so `q` lies at
    /// most `|f| / r` off. Along the ellipse's own parameter, its half axes `x` and `y` from
    /// its centre and `c` at `o` from there, `f` is a constant and `(|x|² - |y|²)/2 · cos 2t +
    /// x·y sin 2t - 2 o·x cos t - 2 o·y sin t`, and is 0 at the two ends and the middle: as the
    /// remainder of a parabola through three points, `h` the half stretch, it is at most
    /// `h³ / 9√3` of its third derivative's largest, `8 |(|x|² - |y|²)/2, x·y| + 2 |o·x, o·y|`.
    pub fn seenArc(self: Circle, t: [2]f64, off: f64) ?Seen {
        const a = flat(self.eval(t[0]));
        const u = vec.sub2(flat(self.eval((t[0] + t[1]) / 2)), a);
        const v = vec.sub2(flat(self.eval(t[1])), a);
        const twice = 2 * vec.cross2(u, v);
        if (twice == 0) return null;
        const uu = vec.dot2(u, u);
        const vv = vec.dot2(v, v);
        const from = Vec2{ (v[1] * uu - u[1] * vv) / twice, (u[0] * vv - v[0] * uu) / twice };
        const r = vec.length2(from);
        const c = vec.add2(a, from);
        const x = vec.scale2(flat(self.x), self.r);
        const y = vec.scale2(flat(self.y), self.r);
        const o = vec.sub2(c, flat(self.c));
        const bend = 8 * std.math.hypot((vec.dot2(x, x) - vec.dot2(y, y)) / 2, vec.dot2(x, y)) + 2 * std.math.hypot(vec.dot2(o, x), vec.dot2(o, y));
        const h = (t[1] - t[0]) / 2;
        if (!(bend * h * h * h <= 9 * @sqrt(3.0) * r * off)) return null;
        // The angle at the centre from one end to the other, by the middle
        const ends = [2]Vec2{ vec.scale2(from, -1), vec.sub2(v, from) };
        const mid = vec.sub2(u, from);
        const span = @abs(trig.atan2(vec.cross2(ends[0], mid), vec.dot2(ends[0], mid))) + @abs(trig.atan2(vec.cross2(mid, ends[1]), vec.dot2(mid, ends[1])));
        return .{ .c = c, .r = r, .ccw = twice > 0, .span = span };
    }

    pub fn domain(_: Circle) Domain {
        return .{ .t0 = 0, .t1 = TWO_PI, .periodic = true };
    }

    pub fn eval(self: Circle, t: f64) Vec3 {
        return vec.add(self.c, vec.add(vec.scale(self.x, self.r * @cos(t)), vec.scale(self.y, self.r * @sin(t))));
    }

    pub fn sample(self: Circle, t: f64) Sample {
        const c = @cos(t);
        const s = @sin(t);
        const radial = vec.add(vec.scale(self.x, self.r * c), vec.scale(self.y, self.r * s));
        return .{
            .p = vec.add(self.c, radial),
            .d1 = vec.add(vec.scale(self.x, -self.r * s), vec.scale(self.y, self.r * c)),
            .d2 = vec.neg(radial),
        };
    }

    /// The angle of the point nearest `p`, in `[0, 2π)`; 0 for a point on the axis, where
    /// every angle is as near.
    pub fn project(self: Circle, p: Vec3) f64 {
        const d = vec.sub(p, self.c);
        return types.angleOf(vec.dot(d, self.x), vec.dot(d, self.y));
    }

    /// The box of the arc from `t0` to `t1` (`t0 < t1`, up to one turn): its ends and
    /// every extreme of an axis inside it.
    pub fn bounds(self: Circle, t0: f64, t1: f64) Box3 {
        var box = Box3.ofPoint(self.eval(t0));
        box.grow(self.eval(t1));
        for (0..3) |axis| {
            // The axis's component r(cos t·x[k] + sin t·y[k]) is extreme at atan2(y[k], x[k]) + nπ
            const base = trig.atan2(self.y[axis], self.x[axis]);
            var candidate = base - TWO_PI * 2.0;
            while (candidate <= t1) : (candidate += std.math.pi) {
                if (candidate >= t0) box.grow(self.eval(candidate));
            }
        }
        return box;
    }
};

/// The most any coordinate of `c + cos θ·u + sin θ·v` comes to over a turn: along axis
/// `i`, `|cᵢ| + √(uᵢ² + vᵢ²)`. A radius that is no number gives none, which the guard
/// refuses, never the largest of the rest.
fn reachAlongAxes(c: Vec3, u: Vec3, v: Vec3) f64 {
    var reach: f64 = 0;
    for (c, u, v) |ci, ui, vi| {
        const along = @abs(ci) + std.math.hypot(ui, vi);
        if (!(along <= reach)) reach = along;
    }
    return reach;
}

/// `θ − sin θ`, the one measure of what an arc swept by `θ` bows past its chord: twice the
/// area between the two over the radius squared (an ellipse's over its semi-axes'
/// product). Below `SEGMENT_SERIES_BELOW` by its series, each term smaller than the last:
/// the difference of `θ` and its sine loses the digits they share, all of them by an angle
/// of 1e-8, and an area taken from terms of the size `r²` lost them at larger ones: a cap
/// of radius 4.9e6 and half width 15.65 measured 1.089e-3 for 5.217e-4 (find ll).
pub fn segmentTerm(sweep: f64) f64 {
    if (@abs(sweep) >= SEGMENT_SERIES_BELOW) return sweep - @sin(sweep);
    const square = sweep * sweep;
    var rest: f64 = 1;
    var k: usize = SEGMENT_TERMS;
    while (k > 0) : (k -= 1) {
        const n: f64 = @floatFromInt(2 * k + 2);
        rest = 1 - square / (n * (n + 1)) * rest;
    }
    return sweep * square / 6 * rest;
}

/// `c + a cos θ·x + b sin θ·y`, periodic, `x`, `y` unit and orthogonal, `a` along `x`.
pub const Ellipse = struct {
    c: Vec3,
    x: Vec3,
    y: Vec3,
    a: f64,
    b: f64,

    pub fn normal(self: Ellipse) Vec3 {
        return vec.cross(self.x, self.y);
    }

    /// The most any coordinate of the ellipse's points comes to, along each axis its
    /// centre's and `√((a·xᵢ)² + (b·yᵢ)²)`: what the scale guard reads
    /// (`Circle.coordinateReach`).
    pub fn coordinateReach(self: Ellipse) f64 {
        return reachAlongAxes(self.c, vec.scale(self.x, self.a), vec.scale(self.y, self.b));
    }

    /// How far from the origin the ellipse's points lie, by its larger semi-axis: the size
    /// of a band (`Circle.lengthReach`).
    pub fn lengthReach(self: Ellipse) f64 {
        return vec.length(self.c) + @max(self.a, self.b);
    }

    pub fn domain(_: Ellipse) Domain {
        return .{ .t0 = 0, .t1 = TWO_PI, .periodic = true };
    }

    pub fn eval(self: Ellipse, t: f64) Vec3 {
        return vec.add(self.c, vec.add(vec.scale(self.x, self.a * @cos(t)), vec.scale(self.y, self.b * @sin(t))));
    }

    pub fn sample(self: Ellipse, t: f64) Sample {
        const c = @cos(t);
        const s = @sin(t);
        return .{
            .p = vec.add(self.c, vec.add(vec.scale(self.x, self.a * c), vec.scale(self.y, self.b * s))),
            .d1 = vec.add(vec.scale(self.x, -self.a * s), vec.scale(self.y, self.b * c)),
            .d2 = vec.add(vec.scale(self.x, -self.a * c), vec.scale(self.y, -self.b * s)),
        };
    }

    /// The parameter of the point of the ellipse nearest `p` (of the ellipse's plane, or
    /// over it: the nearest to its foot). Not Newton's from a seed, which stops where the
    /// tangent is square to the way to `p`, as at the farthest point or the nearer end of
    /// the major axis seen from inside: the point 1.25 along the major axis of an ellipse
    /// 2 by 1 got that end, 0.75 away, where the nearest is 0.69 (the audit of 2026-11-22,
    /// kind 7, site 8). Eberly's method ("Distance from a point to an ellipse, an
    /// ellipsoid, or a hyperellipsoid"; OCCT's `Extrema_ExtPElC` finds every extremum by
    /// its trigonometric roots): in the quadrant of `p`, the nearest point is
    /// `(a²u/(s + a²), b²v/(s + b²))` for the one root `s` of a function monotone on its
    /// bracket, found by halving it to the last bit; on an axis, closed form.
    pub fn project(self: Ellipse, p: Vec3) f64 {
        const seen = Seen.of(self, p);
        return seen.angleAt(if (seen.onAxis()) |at| at else seen.square(.near).?, 1);
    }

    /// The parameter of the other place of the ellipse no nearer `p` than any beside it, where
    /// there is one: across the major axis from the nearest (`project`), for a point between the
    /// ellipse's centres of curvature (its evolute), and farther than it, or as far on that
    /// axis. An edge that is part of an ellipse may have this one and not the nearest.
    pub fn projectOther(self: Ellipse, p: Vec3) ?f64 {
        const seen = Seen.of(self, p);
        // Inside the evolute, a point is nearer either axis than the evolute's corner on it
        if (!(seen.major < seen.wide and seen.minor < seen.wide)) return null;
        const at: [2]f64 = if (seen.minor == 0) seen.onAxis().? else if (seen.major == 0) .{ 0, 1 } else seen.square(.across) orelse return null;
        return seen.angleAt(at, -1);
    }

    /// An ellipse seen along a direction: laid on a plane square to it, an ellipse too, whose place at
    /// `t` is the ellipse's own at `t + turn`.
    pub const Laid = struct { ellipse: Ellipse, turn: f64 };

    /// The ellipse laid along the unit `d`, through its own centre; null where `d` is square to its
    /// plane to rounding, and it lies there as it is. `d` is not in its plane.
    pub fn laidAlong(self: Ellipse, d: Vec3) ?Laid {
        const leans = [2]f64{ vec.dot(self.x, d), vec.dot(self.y, d) };
        if (@max(@abs(leans[0]), @abs(leans[1])) <= LEVEL_ULPS * std.math.floatEps(f64)) return null;
        // Two half diameters, each along the tangent at the other's end, turned to the two square to
        // each other (Rytz)
        const p = vec.scale(vec.addScaled(self.x, d, -leans[0]), self.a);
        const q = vec.scale(vec.addScaled(self.y, d, -leans[1]), self.b);
        const turn = trig.atan2(2 * vec.dot(p, q), vec.dot(p, p) - vec.dot(q, q)) / 2;
        const long = vec.add(vec.scale(p, @cos(turn)), vec.scale(q, @sin(turn)));
        const a = vec.length(long);
        const x = vec.scale(long, 1 / a);
        // The other by the area the two span, whose digits their difference would lose where `d` is
        // near the ellipse's plane
        const rise = vec.dot(self.normal(), d);
        return .{ .turn = turn, .ellipse = .{
            .c = self.c,
            .x = x,
            .y = vec.scale(vec.cross(d, x), std.math.copysign(@as(f64, 1), rise)),
            .a = a,
            .b = self.a * (self.b / a) * @abs(rise),
        } };
    }

    /// A point as both readings take it: `u` and `v` along the ellipse's own axes, `swap` where the
    /// second is the major one; `wide` the square of the semi-axes' ratio less 1, without the digits
    /// the two lose; and how far the point is along either axis, positive, over the minor semi-axis,
    /// the major one's times the ratio.
    const Seen = struct {
        u: f64,
        v: f64,
        swap: bool,
        wide: f64,
        major: f64,
        minor: f64,

        fn of(self: Ellipse, p: Vec3) Seen {
            const d = vec.sub(p, self.c);
            const u = vec.dot(d, self.x);
            const v = vec.dot(d, self.y);
            const swap = self.b > self.a;
            const e0 = if (swap) self.b else self.a;
            const e1 = if (swap) self.a else self.b;
            return .{
                .u = u,
                .v = v,
                .swap = swap,
                .wide = (e0 - e1) / e1 * ((e0 + e1) / e1),
                .major = e0 / e1 * (@abs(if (swap) v else u) / e1),
                .minor = @abs(if (swap) u else v) / e1,
            };
        }

        /// The cosine and the sine, from the major axis, of the nearest place of a point on an
        /// axis; null for one on neither.
        fn onAxis(self: Seen) ?[2]f64 {
            if (self.minor == 0) {
                if (!(self.major < self.wide)) return .{ 1, 0 };
                const share = self.major / self.wide;
                return .{ share, @sqrt((1 - share) * (1 + share)) };
            }
            return if (self.major == 0) .{ 0, 1 } else null;
        }

        /// The cosine and the sine of the place whose way to the point is square to the ellipse,
        /// on the point's side of the major axis or across it (`Ellipse.projectOther`), where one is.
        ///
        /// Eberly's function, told from where its second term is infinite, `w = ±(s + 1)`: of a
        /// point beside the major axis `s + 1` is as small as the point is near, and lost its digits
        /// in `s` (1e-14 off it, the place was 3e-3 out). On the near side it falls. Across, its
        /// first term grows as the second falls: it is least at one place, closed form, and has two
        /// roots or none, the nearer to the minor axis the place, the other one the farthest of
        /// those beside it. Halved to the last bit.
        fn square(self: Seen, side: enum { near, across }) ?[2]f64 {
            const sign: f64 = if (side == .near) 1 else -1;
            // On the near side between the minor term alone and both at their largest
            var from: f64 = if (side == .near) self.minor else 0;
            var to = if (side == .near) std.math.hypot(self.major, self.minor) else least: {
                const major = std.math.cbrt(self.major) * std.math.cbrt(self.major);
                const minor = std.math.cbrt(self.minor) * std.math.cbrt(self.minor);
                // Two roots inside the evolute, whose closed form this is. Asked of the function at its
                // least place, a point 1e-25 beside the minor axis had that place at `wide` but for
                // rounding, where the first term is infinite, and no root
                if (!((major + minor) * @sqrt(major + minor) < self.wide)) return null;
                break :least self.wide * (minor / (major + minor));
            };
            var w = to;
            for (0..MAX_BISECTIONS) |_| {
                w = (from + to) / 2;
                if (w == from or w == to) {
                    w = from;
                    break;
                }
                const value = self.past(sign, w);
                if (value > 0) from = w else if (value < 0) to = w else break;
            }
            return .{ self.major / (self.wide + sign * w), self.minor / w };
        }

        fn past(self: Seen, sign: f64, w: f64) f64 {
            const cos = self.major / (self.wide + sign * w);
            const sin = self.minor / w;
            return cos * cos + sin * sin - 1;
        }

        /// The parameter at the cosine and sine `at` from the major axis, in the point's quadrant,
        /// or across the major axis from it for a `side` of −1.
        fn angleAt(self: Seen, at: [2]f64, side: f64) f64 {
            if (self.swap) return types.angleOf(std.math.copysign(at[1], side * self.u), std.math.copysign(at[0], self.v));
            return types.angleOf(std.math.copysign(at[0], self.u), std.math.copysign(at[1], side * self.v));
        }
    };

    pub fn bounds(self: Ellipse, t0: f64, t1: f64) Box3 {
        var box = Box3.ofPoint(self.eval(t0));
        box.grow(self.eval(t1));
        for (0..3) |axis| {
            // a cos t·x[k] + b sin t·y[k] is extreme at atan2(b·y[k], a·x[k]) + nπ
            const base = trig.atan2(self.b * self.y[axis], self.a * self.x[axis]);
            var candidate = base - TWO_PI * 2.0;
            while (candidate <= t1) : (candidate += std.math.pi) {
                if (candidate >= t0) box.grow(self.eval(candidate));
            }
        }
        return box;
    }
};

/// A curve of any kind, as a view: analytic kinds by value, a NURBS as slices into the
/// arena's pools (valid until the arena changes).
pub const Curve = union(types.CurveKind) {
    line: Line,
    circle: Circle,
    ellipse: Ellipse,
    nurbs: nurbs.Curve,

    pub fn domain(self: Curve) Domain {
        return switch (self) {
            .line => |c| c.domain(),
            .circle => |c| c.domain(),
            .ellipse => |c| c.domain(),
            .nurbs => |c| c.domain(),
        };
    }

    pub fn eval(self: Curve, t: f64) Vec3 {
        return switch (self) {
            .line => |c| c.eval(t),
            .circle => |c| c.eval(t),
            .ellipse => |c| c.eval(t),
            .nurbs => |c| c.eval(t),
        };
    }

    /// The point and its first two derivatives.
    pub fn sample(self: Curve, t: f64) Sample {
        return switch (self) {
            .line => |c| c.sample(t),
            .circle => |c| c.sample(t),
            .ellipse => |c| c.sample(t),
            .nurbs => |c| c.sample(t),
        };
    }

    /// The size of the largest numbers the curve's points are computed from
    /// (`Surface.computedAt`): a line's point, a circle's or an ellipse's reach, a free-form
    /// curve's control points.
    pub fn computedAt(self: Curve) f64 {
        return switch (self) {
            .line => |c| vec.length(c.o),
            .circle => |c| c.lengthReach(),
            .ellipse => |c| c.lengthReach(),
            .nurbs => |c| nurbs.largestPoint(c.points),
        };
    }

    pub fn d1(self: Curve, t: f64) Vec3 {
        return self.sample(t).d1;
    }

    /// How far the curve's axes are from orthonormal (`types.orthonormal`): a line's
    /// direction, a circle's or an ellipse's axes; 0 for a free-form curve, which has none.
    pub fn skew(self: Curve) f64 {
        return switch (self) {
            .line => |c| types.directionSkew(c.d),
            .circle => |c| types.axesSkew(c.x, c.y),
            .ellipse => |c| types.axesSkew(c.x, c.y),
            .nurbs => 0,
        };
    }

    pub fn d2(self: Curve, t: f64) Vec3 {
        return self.sample(t).d2;
    }

    /// The parameter of the point nearest `p`: closed form for lines and circles, Newton
    /// from a seed (`max_steps` at most, `eps` the point tolerance) for the rest. The
    /// result lies in the domain.
    pub fn project(self: Curve, p: Vec3, eps: f64, max_steps: u32) f64 {
        return switch (self) {
            .line => |c| c.project(p),
            .circle => |c| c.project(p),
            .ellipse => |c| c.project(p),
            .nurbs => |c| c.project(p, eps, max_steps),
        };
    }

    /// The parameter of the point nearest `p` between `from` and `to`, a periodic curve's taken
    /// whole periods over into them: the whole curve's nearest (`project`) where it is there;
    /// else the nearer end, or a place between them no nearer `p` than any beside it. A circle
    /// has none (past its nearest point the distance grows to the farthest), an ellipse one at
    /// most (`Ellipse.projectOther`), a free-form curve is searched there alone. The ends alone
    /// taken, a point was 0.85 from a part of an ellipse it is 0.47 from (the review of
    /// m5-crown, 2027-01-01).
    pub fn projectWithin(self: Curve, p: Vec3, from: f64, to: f64, eps: f64, max_steps: u32) f64 {
        if (self.turnedInto(self.project(p, eps, max_steps), from, to)) |t| return t;
        const ends = [2]f64{ vec.distance(self.eval(from), p), vec.distance(self.eval(to), p) };
        const end = if (ends[0] <= ends[1]) from else to;
        const between = switch (self) {
            .line, .circle => null,
            .ellipse => |c| if (c.projectOther(p)) |t| self.turnedInto(t, from, to) else null,
            .nurbs => |c| c.projectWithin(p, from, to, eps, max_steps),
        } orelse return end;
        return if (vec.distance(self.eval(between), p) < @min(ends[0], ends[1])) between else end;
    }

    /// `t`, taken whole periods over where that brings it between `from` and `to`; null where it
    /// is not there.
    pub fn turnedInto(self: Curve, t: f64, from: f64, to: f64) ?f64 {
        const over = self.domain();
        for (if (over.periodic) &[_]f64{ 0, -1, 1, 2 } else &[_]f64{0}) |k| {
            const turned = if (k == 0) t else t + k * over.span();
            if (turned >= from and turned <= to) return turned;
        }
        return null;
    }

    /// A box around the curve between `t0` and `t1` (`t0 < t1`, within the domain).
    pub fn bounds(self: Curve, t0: f64, t1: f64) Box3 {
        return switch (self) {
            .line => |c| c.bounds(t0, t1),
            .circle => |c| c.bounds(t0, t1),
            .ellipse => |c| c.bounds(t0, t1),
            .nurbs => |c| c.bounds(t0, t1),
        };
    }

    /// The piece over `[t0, t1]` as a NURBS (exact: a line is degree 1, a circle or ellipse
    /// arc a rational quadratic by A7.1, a NURBS its own segment), for STEP's fallback and
    /// for parity tests. The NURBS form's parameter runs over `[t0, t1]` but is the curve's
    /// own only at the pieces' ends and middles of an arc.
    pub fn toNurbs(self: Curve, allocator: std.mem.Allocator, t0: f64, t1: f64) nurbs.Error!nurbs.CurveData {
        return switch (self) {
            .line => |c| nurbs.lineSegment(allocator, c.eval(t0), c.eval(t1), t0, t1),
            .circle => |c| nurbs.circleArc(allocator, c.c, c.x, c.y, c.r, t0, t1),
            .ellipse => |c| nurbs.ellipseArc(allocator, c.c, c.x, c.y, c.a, c.b, t0, t1),
            .nurbs => |c| blk: {
                var whole = try c.toOwned(allocator);
                defer whole.deinit(allocator);
                break :blk whole.segment(allocator, t0, t1);
            },
        };
    }

    /// A point of the curve, finite for every kind (a line's origin; the start of the
    /// others' domains): a reference where the domain's start would be ±inf.
    pub fn anyPoint(self: Curve) Vec3 {
        return switch (self) {
            .line => |c| c.o,
            .circle, .ellipse, .nurbs => self.eval(self.domain().t0),
        };
    }
};
