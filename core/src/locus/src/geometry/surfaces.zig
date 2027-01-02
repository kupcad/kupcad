//! The surface kinds and their parametric contract (docs/architecture.md §5.1, STEP Part
//! 42's parameterizations): `domainU/V`, `eval`, `sample` (first and second derivatives),
//! `normal` (closed form per kind, so poles and apices have one), `project` (closed form
//! for the analytic kinds, Newton from a seed for the swept and NURBS kinds), `bounds` over
//! a UV box, and `toNurbs`. `Surface` dispatches over the kinds with one `switch` per
//! function. Every analytic surface sits in a `Frame`: its origin, `x` reference direction
//! and `z` axis.

const std = @import("std");
const vec = @import("../math/vec.zig");
const trig = @import("../math/trig.zig");
const types = @import("types.zig");
const curves = @import("curves.zig");
const nurbs = @import("nurbs.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Domain = types.Domain;
const Frame = types.Frame;
const Box2 = types.Box2;
const Box3 = types.Box3;
const Curve = curves.Curve;
const Circle = curves.Circle;
const Ellipse = curves.Ellipse;
const Line = curves.Line;
const TWO_PI = types.TWO_PI;
const HALF_PI: f64 = std.math.pi / 2.0;
/// How far along the generator a degenerate point's normal is taken from, as a fraction of
/// its domain.
const NORMAL_NUDGE: f64 = 1e-6;

/// A sample of a surface: the point and its derivatives to second order.
pub const Sample = struct { p: Vec3, du: Vec3, dv: Vec3, duu: Vec3, duv: Vec3, dvv: Vec3 };

const periodic_turn: Domain = .{ .t0 = 0, .t1 = TWO_PI, .periodic = true };

/// `o + u·x + v·y`; normal `z`.
pub const Plane = struct {
    frame: Frame,

    pub fn domainU(_: Plane) Domain {
        return Domain.unbounded;
    }
    pub fn domainV(_: Plane) Domain {
        return Domain.unbounded;
    }

    pub fn eval(self: Plane, u: f64, v: f64) Vec3 {
        return self.frame.toWorld(.{ u, v, 0 });
    }

    pub fn sample(self: Plane, u: f64, v: f64) Sample {
        return .{ .p = self.eval(u, v), .du = self.frame.x, .dv = self.frame.y, .duu = vec.ZERO3, .duv = vec.ZERO3, .dvv = vec.ZERO3 };
    }

    pub fn normal(self: Plane, _: f64, _: f64) Vec3 {
        return self.frame.turn();
    }

    /// The outward normal of a face on the plane taken with sense `same_sense`: the
    /// plane's normal (`Frame.turn`, its handedness applied) or its reverse; the face's
    /// loops run counter-clockwise about it.
    pub fn outward(self: Plane, same_sense: bool) Vec3 {
        const n = self.frame.turn();
        return if (same_sense) n else vec.neg(n);
    }

    pub fn project(self: Plane, p: Vec3) Vec2 {
        const l = self.frame.toLocal(p);
        return .{ l[0], l[1] };
    }

    /// The signed distance of `p` above the plane.
    pub fn height(self: Plane, p: Vec3) f64 {
        return vec.dot(vec.sub(p, self.frame.origin), self.frame.z);
    }

    pub fn bounds(self: Plane, box: Box2) Box3 {
        var out = Box3.ofPoint(self.eval(box.min[0], box.min[1]));
        out.grow(self.eval(box.max[0], box.min[1]));
        out.grow(self.eval(box.min[0], box.max[1]));
        out.grow(self.eval(box.max[0], box.max[1]));
        return out;
    }
};

/// `o + r(cos u·x + sin u·y) + v·z`, `u` periodic; normal outward.
pub const Cylinder = struct {
    frame: Frame,
    r: f64,

    pub fn domainU(_: Cylinder) Domain {
        return periodic_turn;
    }
    pub fn domainV(_: Cylinder) Domain {
        return Domain.unbounded;
    }

    pub fn eval(self: Cylinder, u: f64, v: f64) Vec3 {
        return self.frame.toWorld(.{ self.r * @cos(u), self.r * @sin(u), v });
    }

    pub fn sample(self: Cylinder, u: f64, v: f64) Sample {
        const c = @cos(u);
        const s = @sin(u);
        const radial = self.frame.toWorldDir(.{ c, s, 0 });
        return .{
            .p = self.eval(u, v),
            .du = self.frame.toWorldDir(.{ -self.r * s, self.r * c, 0 }),
            .dv = self.frame.z,
            .duu = vec.scale(radial, -self.r),
            .duv = vec.ZERO3,
            .dvv = vec.ZERO3,
        };
    }

    pub fn normal(self: Cylinder, u: f64, _: f64) Vec3 {
        return vec.scale(self.frame.toWorldDir(.{ @cos(u), @sin(u), 0 }), self.frame.sign());
    }

    pub fn project(self: Cylinder, p: Vec3) Vec2 {
        const l = self.frame.toLocal(p);
        return .{ types.angleOf(l[0], l[1]), l[2] };
    }

    /// The circle at height `v`.
    pub fn circleAt(self: Cylinder, v: f64) Circle {
        return .{ .c = vec.addScaled(self.frame.origin, self.frame.z, v), .x = self.frame.x, .y = self.frame.y, .r = self.r };
    }

    pub fn bounds(self: Cylinder, box: Box2) Box3 {
        return Box3.merge(self.circleAt(box.min[1]).bounds(box.min[0], box.max[0]), self.circleAt(box.max[1]).bounds(box.min[0], box.max[0]));
    }
};

/// `o + (r + v sin α)(cos u·x + sin u·y) + v cos α·z`: radius `r` at `v = 0`, half-angle
/// `α` in `(0, π/2)`, the apex at `v = −r / sin α`; normal outward.
pub const Cone = struct {
    frame: Frame,
    r: f64,
    half_angle: f64,

    pub fn domainU(_: Cone) Domain {
        return periodic_turn;
    }
    pub fn domainV(_: Cone) Domain {
        return Domain.unbounded;
    }

    pub fn radiusAt(self: Cone, v: f64) f64 {
        return self.r + v * @sin(self.half_angle);
    }

    pub fn apexV(self: Cone) f64 {
        return -self.r / @sin(self.half_angle);
    }

    pub fn eval(self: Cone, u: f64, v: f64) Vec3 {
        const rad = self.radiusAt(v);
        return self.frame.toWorld(.{ rad * @cos(u), rad * @sin(u), v * @cos(self.half_angle) });
    }

    pub fn sample(self: Cone, u: f64, v: f64) Sample {
        const c = @cos(u);
        const s = @sin(u);
        const sa = @sin(self.half_angle);
        const ca = @cos(self.half_angle);
        const rad = self.radiusAt(v);
        return .{
            .p = self.eval(u, v),
            .du = self.frame.toWorldDir(.{ -rad * s, rad * c, 0 }),
            .dv = self.frame.toWorldDir(.{ sa * c, sa * s, ca }),
            .duu = self.frame.toWorldDir(.{ -rad * c, -rad * s, 0 }),
            .duv = self.frame.toWorldDir(.{ -sa * s, sa * c, 0 }),
            .dvv = vec.ZERO3,
        };
    }

    pub fn normal(self: Cone, u: f64, _: f64) Vec3 {
        const sa = @sin(self.half_angle);
        const ca = @cos(self.half_angle);
        return vec.scale(self.frame.toWorldDir(.{ ca * @cos(u), ca * @sin(u), -sa }), self.frame.sign());
    }

    /// The nearest point's parameters: the angle about the axis, and the position along the
    /// generator line in the meridian plane.
    pub fn project(self: Cone, p: Vec3) Vec2 {
        const l = self.frame.toLocal(p);
        const rho = @sqrt(l[0] * l[0] + l[1] * l[1]);
        const v = (rho - self.r) * @sin(self.half_angle) + l[2] * @cos(self.half_angle);
        return .{ types.angleOf(l[0], l[1]), v };
    }

    pub fn circleAt(self: Cone, v: f64) Circle {
        return .{ .c = vec.addScaled(self.frame.origin, self.frame.z, v * @cos(self.half_angle)), .x = self.frame.x, .y = self.frame.y, .r = self.radiusAt(v) };
    }

    pub fn bounds(self: Cone, box: Box2) Box3 {
        return Box3.merge(self.circleAt(box.min[1]).bounds(box.min[0], box.max[0]), self.circleAt(box.max[1]).bounds(box.min[0], box.max[0]));
    }
};

/// `c + r(cos v cos u·x + cos v sin u·y + sin v·z)`, `u` periodic, `v ∈ [−π/2, π/2]` with
/// the poles at its ends; normal outward.
pub const Sphere = struct {
    frame: Frame,
    r: f64,

    pub fn domainU(_: Sphere) Domain {
        return periodic_turn;
    }
    pub fn domainV(_: Sphere) Domain {
        return .{ .t0 = -HALF_PI, .t1 = HALF_PI };
    }

    pub fn eval(self: Sphere, u: f64, v: f64) Vec3 {
        const cv = @cos(v);
        return self.frame.toWorld(.{ self.r * cv * @cos(u), self.r * cv * @sin(u), self.r * @sin(v) });
    }

    pub fn sample(self: Sphere, u: f64, v: f64) Sample {
        const cu = @cos(u);
        const su = @sin(u);
        const cv = @cos(v);
        const sv = @sin(v);
        const r = self.r;
        return .{
            .p = self.eval(u, v),
            .du = self.frame.toWorldDir(.{ -r * cv * su, r * cv * cu, 0 }),
            .dv = self.frame.toWorldDir(.{ -r * sv * cu, -r * sv * su, r * cv }),
            .duu = self.frame.toWorldDir(.{ -r * cv * cu, -r * cv * su, 0 }),
            .duv = self.frame.toWorldDir(.{ r * sv * su, -r * sv * cu, 0 }),
            .dvv = self.frame.toWorldDir(.{ -r * cv * cu, -r * cv * su, -r * sv }),
        };
    }

    pub fn normal(self: Sphere, u: f64, v: f64) Vec3 {
        const cv = @cos(v);
        return vec.scale(self.frame.toWorldDir(.{ cv * @cos(u), cv * @sin(u), @sin(v) }), self.frame.sign());
    }

    pub fn project(self: Sphere, p: Vec3) Vec2 {
        const l = self.frame.toLocal(p);
        const rho = @sqrt(l[0] * l[0] + l[1] * l[1]);
        return .{ types.angleOf(l[0], l[1]), trig.atan2(l[2], rho) };
    }

    /// The meridian at angle `u`: a circle through both poles, parameterized by `v`.
    pub fn meridian(self: Sphere, u: f64) Circle {
        return .{ .c = self.frame.origin, .x = self.frame.toWorldDir(.{ @cos(u), @sin(u), 0 }), .y = self.frame.z, .r = self.r };
    }

    /// The parallel at latitude `v`, parameterized by `u`.
    pub fn parallel(self: Sphere, v: f64) Circle {
        return .{ .c = vec.addScaled(self.frame.origin, self.frame.z, self.r * @sin(v)), .x = self.frame.x, .y = self.frame.y, .r = self.r * @cos(v) };
    }

    pub fn bounds(self: Sphere, box: Box2) Box3 {
        var out = Box3.merge(self.meridian(box.min[0]).bounds(box.min[1], box.max[1]), self.meridian(box.max[0]).bounds(box.min[1], box.max[1]));
        out = Box3.merge(out, self.parallel(box.min[1]).bounds(box.min[0], box.max[0]));
        out = Box3.merge(out, self.parallel(box.max[1]).bounds(box.min[0], box.max[0]));
        // The extremes of each world axis over the whole sphere, when inside the patch
        for ([_]Vec3{ vec.X3, vec.Y3, vec.Z3 }) |axis| {
            for ([_]f64{ 1, -1 }) |sign| {
                const d = self.frame.toLocalDir(vec.scale(axis, sign));
                const uv = Vec2{ types.atOrAfter(types.angleOf(d[0], d[1]), box.min[0]), trig.atan2(d[2], @sqrt(d[0] * d[0] + d[1] * d[1])) };
                if (box.contains(uv)) out.grow(self.eval(uv[0], uv[1]));
            }
        }
        return out;
    }
};

/// `c + (R + r cos v)(cos u·x + sin u·y) + r sin v·z`, both periodic; normal outward.
pub const Torus = struct {
    frame: Frame,
    major: f64,
    minor: f64,

    pub fn domainU(_: Torus) Domain {
        return periodic_turn;
    }
    pub fn domainV(_: Torus) Domain {
        return periodic_turn;
    }

    pub fn eval(self: Torus, u: f64, v: f64) Vec3 {
        const rad = self.major + self.minor * @cos(v);
        return self.frame.toWorld(.{ rad * @cos(u), rad * @sin(u), self.minor * @sin(v) });
    }

    pub fn sample(self: Torus, u: f64, v: f64) Sample {
        const cu = @cos(u);
        const su = @sin(u);
        const cv = @cos(v);
        const sv = @sin(v);
        const r = self.minor;
        const rad = self.major + r * cv;
        return .{
            .p = self.eval(u, v),
            .du = self.frame.toWorldDir(.{ -rad * su, rad * cu, 0 }),
            .dv = self.frame.toWorldDir(.{ -r * sv * cu, -r * sv * su, r * cv }),
            .duu = self.frame.toWorldDir(.{ -rad * cu, -rad * su, 0 }),
            .duv = self.frame.toWorldDir(.{ r * sv * su, -r * sv * cu, 0 }),
            .dvv = self.frame.toWorldDir(.{ -r * cv * cu, -r * cv * su, -r * sv }),
        };
    }

    pub fn normal(self: Torus, u: f64, v: f64) Vec3 {
        const cv = @cos(v);
        return vec.scale(self.frame.toWorldDir(.{ cv * @cos(u), cv * @sin(u), @sin(v) }), self.frame.sign());
    }

    pub fn project(self: Torus, p: Vec3) Vec2 {
        const l = self.frame.toLocal(p);
        const rho = @sqrt(l[0] * l[0] + l[1] * l[1]);
        return .{ types.angleOf(l[0], l[1]), types.angleOf(rho - self.major, l[2]) };
    }

    /// The tube's circle at angle `u`, parameterized by `v`.
    pub fn tube(self: Torus, u: f64) Circle {
        const radial = self.frame.toWorldDir(.{ @cos(u), @sin(u), 0 });
        return .{ .c = vec.addScaled(self.frame.origin, radial, self.major), .x = radial, .y = self.frame.z, .r = self.minor };
    }

    /// The ring at tube angle `v`, parameterized by `u`.
    pub fn ring(self: Torus, v: f64) Circle {
        return .{ .c = vec.addScaled(self.frame.origin, self.frame.z, self.minor * @sin(v)), .x = self.frame.x, .y = self.frame.y, .r = self.major + self.minor * @cos(v) };
    }

    pub fn bounds(self: Torus, box: Box2) Box3 {
        var out = Box3.merge(self.tube(box.min[0]).bounds(box.min[1], box.max[1]), self.tube(box.max[0]).bounds(box.min[1], box.max[1]));
        out = Box3.merge(out, self.ring(box.min[1]).bounds(box.min[0], box.max[0]));
        out = Box3.merge(out, self.ring(box.max[1]).bounds(box.min[0], box.max[0]));
        // The interior extremes of each world axis: where the normal is along it
        for ([_]Vec3{ vec.X3, vec.Y3, vec.Z3 }) |axis| {
            for ([_]f64{ 1, -1 }) |sign| {
                const d = self.frame.toLocalDir(vec.scale(axis, sign));
                const u = types.angleOf(d[0], d[1]);
                const rho = d[0] * @cos(u) + d[1] * @sin(u);
                const v = types.angleOf(rho, d[2]);
                // In the turn the box has them in: a box may start anywhere (`atOrAfter`)
                if (box.contains(.{ types.atOrAfter(u, box.min[0]), types.atOrAfter(v, box.min[1]) })) out.grow(self.eval(u, v));
            }
        }
        return out;
    }
};

/// `C(u) + v·d`: the generator curve swept along the unit direction `d`.
pub const Extrusion = struct {
    curve: Curve,
    d: Vec3,

    pub fn domainU(self: Extrusion) Domain {
        return self.curve.domain();
    }
    pub fn domainV(_: Extrusion) Domain {
        return Domain.unbounded;
    }

    pub fn eval(self: Extrusion, u: f64, v: f64) Vec3 {
        return vec.addScaled(self.curve.eval(u), self.d, v);
    }

    pub fn sample(self: Extrusion, u: f64, v: f64) Sample {
        const c = self.curve.sample(u);
        return .{ .p = vec.addScaled(c.p, self.d, v), .du = c.d1, .dv = self.d, .duu = c.d2, .duv = vec.ZERO3, .dvv = vec.ZERO3 };
    }

    pub fn normal(self: Extrusion, u: f64, _: f64) Vec3 {
        return vec.normalized(vec.cross(self.curve.d1(u), self.d)) orelse vec.ZERO3;
    }

    /// Seed and refine: `u` from the curve's nearest point as seen along `d`, by which a place of the
    /// surface is as far from `p` as its generator is from the line through `p`: a circle's or an
    /// ellipse's closed form (`curves.Ellipse.laidAlong`), a spline's found (`nurbs.Curve.projectAlong`),
    /// which need not lie in one plane. `v` the height there. By the distance in the curve's own
    /// plane, which `d` need not be square to, a point of a cubic stretched 3 times found another 4.7 off,
    /// and a point off a half disc swept askew the far side, its nearest 0.5 and not 0.3 away (the review
    /// of m5-far, 2027-01-02). Moved square to `d` alone, a point of a disc
    /// swept along (1, 0, 1) landed off the circle's plane and the refinement settled on
    /// the circle's far side: the sweep's own check found its side 3.02 off its bottom edge
    /// (the audit of the later phases, 2026-11-27; OCCT's `Extrema_ExtPExtS` projects the
    /// curve with the point, along the direction, which for a planar curve is this).
    pub fn project(self: Extrusion, p: Vec3, eps: f64, max_steps: u32) Vec2 {
        return self.projectWithin(p, .{ self.domainU(), self.domainV() }, eps, max_steps).?;
    }

    /// `project` on the part whose generator runs between the ends of the first of `within`, and `d`
    /// between those of the second: null where no such place is under `p`, and the part's nearest is on
    /// an edge it ends at. Swept askew, the generator's nearest place may be under `p` past the part's
    /// end, and another one not.
    fn projectWithin(self: Extrusion, p: Vec3, within: [2]Domain, eps: f64, max_steps: u32) ?Vec2 {
        const range, const heights = within;
        const along = switch (self.curve) {
            .nurbs => |n| if (heights.span() == std.math.inf(f64)) n.projectAlong(p, self.d, range, eps, max_steps) else n.projectBetween(p, self.d, range, heights, eps, max_steps) orelse return null,
            .line => self.curve.projectWithin(vec.addScaled(p, self.d, -self.heightOver(p, self.curve.anyPoint())), range.t0, range.t1, eps, max_steps),
            .circle => |c| self.conicWithin(.{ .c = c.c, .x = c.x, .y = c.y, .a = c.r, .b = c.r }, p, range, heights, eps, max_steps) orelse return null,
            .ellipse => |e| self.conicWithin(e, p, range, heights, eps, max_steps) orelse return null,
        };
        const height = self.heightOver(p, self.curve.eval(along));
        if (!(height >= heights.t0 and height <= heights.t1)) return null;
        return nurbs.refineWithin(self, within, p, .{ along, height }, eps, max_steps);
    }

    fn heightOver(self: Extrusion, p: Vec3, from: Vec3) f64 {
        return vec.dot(vec.sub(p, from), self.d);
    }

    /// The generator's parameter for `projectWithin`, `conic` the circle or the ellipse it is.
    fn conicWithin(self: Extrusion, conic: Ellipse, p: Vec3, range: Domain, heights: Domain, eps: f64, max_steps: u32) ?f64 {
        // Square to its plane every place has one height, and is asked as it is
        const laid = conic.laidAlong(self.d) orelse return self.curve.projectWithin(vec.addScaled(p, self.d, -self.heightOver(p, conic.c)), range.t0, range.t1, eps, max_steps);
        const q = vec.addScaled(p, self.d, -self.heightOver(p, conic.c));
        var best: ?f64 = null;
        var best_d = std.math.inf(f64);
        const nearest = laid.ellipse.project(q) + laid.turn;
        const other = if (laid.ellipse.projectOther(q)) |t| t + laid.turn else nearest;
        for ([_]?f64{ self.curve.turnedInto(nearest, range.t0, range.t1), self.curve.turnedInto(other, range.t0, range.t1), range.t0, range.t1 }) |place| {
            const t = place orelse continue;
            const height = self.heightOver(p, self.curve.eval(t));
            if (!(height >= heights.t0 and height <= heights.t1)) continue;
            const distance = vec.distance(laid.ellipse.eval(t - laid.turn), q);
            if (distance < best_d) {
                best = t;
                best_d = distance;
            }
        }
        return best;
    }

    pub fn bounds(self: Extrusion, box: Box2) Box3 {
        var sweep = Box3.ofPoint(vec.scale(self.d, box.min[1]));
        sweep.grow(vec.scale(self.d, box.max[1]));
        return Box3.sum(self.curve.bounds(box.min[0], box.max[0]), sweep);
    }
};

/// `rotate(C(v), axis, u)`: the generator turned about the axis `frame.z` through `frame.origin`
/// by `u`, counter-clockwise seen from the axis's tip; `u` periodic. The generator lies in the
/// plane through the axis and `frame.x`, and what the faces on the surface use of it on `x`'s side
/// of the axis: what `project` finds a place by. The curve alone can't say: an ellipse about a
/// centre on the axis is drawn on both sides of it, each a half turn of the other.
pub const Revolution = struct {
    curve: Curve,
    frame: Frame,

    pub fn domainU(_: Revolution) Domain {
        return periodic_turn;
    }
    pub fn domainV(self: Revolution) Domain {
        return self.curve.domain();
    }

    fn turn(self: Revolution, l: Vec3, u: f64) Vec3 {
        const c = @cos(u);
        const s = @sin(u);
        return self.frame.toWorldDir(.{ l[0] * c - l[1] * s, l[0] * s + l[1] * c, l[2] });
    }

    fn turnDerivative(self: Revolution, l: Vec3, u: f64) Vec3 {
        const c = @cos(u);
        const s = @sin(u);
        return self.frame.toWorldDir(.{ -l[0] * s - l[1] * c, l[0] * c - l[1] * s, 0 });
    }

    pub fn eval(self: Revolution, u: f64, v: f64) Vec3 {
        const l = self.frame.toLocal(self.curve.eval(v));
        return vec.add(self.frame.origin, self.turn(l, u));
    }

    pub fn sample(self: Revolution, u: f64, v: f64) Sample {
        const c = self.curve.sample(v);
        const l = self.frame.toLocal(c.p);
        const l1 = self.frame.toLocalDir(c.d1);
        const l2 = self.frame.toLocalDir(c.d2);
        return .{
            .p = vec.add(self.frame.origin, self.turn(l, u)),
            .du = self.turnDerivative(l, u),
            .dv = self.turn(l1, u),
            .duu = self.turn(.{ -l[0], -l[1], 0 }, u),
            .duv = self.turnDerivative(l1, u),
            .dvv = self.turn(l2, u),
        };
    }

    /// `du × dv`, unit; on the axis (a degenerate point) the limit from a little way along
    /// the generator.
    pub fn normal(self: Revolution, u: f64, v: f64) Vec3 {
        const s = self.sample(u, v);
        if (vec.normalized(vec.cross(s.du, s.dv))) |n| return n;
        const dom = self.curve.domain();
        const step = dom.span() * NORMAL_NUDGE;
        const nudged = if (v + step <= dom.t1) v + step else v - step;
        const t = self.sample(u, nudged);
        return vec.normalized(vec.cross(t.du, t.dv)) orelse vec.ZERO3;
    }

    /// Seed and refine: `u` the angle of `p` about the axis, `v` the generator's nearest
    /// point to `p` turned back into the generator's half-plane, the frame's: a sweep makes it
    /// so, and a file whose frame names another is refused (`body_json.load`). Read off the
    /// generator's first point, the half-plane was any at all, by the rounding, where that
    /// point is on the axis: an ellipse turned about its own long axis partway was refused
    /// `edge_off_surface` in most frames (find pa).
    pub fn project(self: Revolution, p: Vec3, eps: f64, max_steps: u32) Vec2 {
        return self.projectWithin(p, self.domainV(), eps, max_steps);
    }

    /// `project` on the part whose generator runs between the ends of `range`.
    fn projectWithin(self: Revolution, p: Vec3, range: Domain, eps: f64, max_steps: u32) Vec2 {
        const l = self.frame.toLocal(p);
        const back = self.frame.toWorld(.{ std.math.hypot(l[0], l[1]), 0, l[2] });
        const v0 = self.curve.projectWithin(back, range.t0, range.t1, eps, max_steps);
        return nurbs.refineWithin(self, .{ self.domainU(), range }, p, .{ types.angleOf(l[0], l[1]), v0 }, eps, max_steps);
    }

    /// The most the generator between `v0` and `v1` lies off the half-plane its frame names, x
    /// about z: out of their plane, or past the axis. A line's and a conic's exact, a conic's
    /// range taken as its first turn; a NURBS one's bounded by its control points over the range.
    pub fn offHalfPlane(self: Revolution, v0: f64, v1: f64) f64 {
        const f = self.frame;
        const box = switch (self.curve) {
            .line => |c| (Line{ .o = f.toLocal(c.o), .d = f.toLocalDir(c.d) }).bounds(v0, v1),
            .circle => |c| (Circle{ .c = f.toLocal(c.c), .x = f.toLocalDir(c.x), .y = f.toLocalDir(c.y), .r = c.r }).bounds(@mod(v0, TWO_PI), @mod(v0, TWO_PI) + @min(v1 - v0, TWO_PI)),
            .ellipse => |c| (Ellipse{ .c = f.toLocal(c.c), .x = f.toLocalDir(c.x), .y = f.toLocalDir(c.y), .a = c.a, .b = c.b }).bounds(@mod(v0, TWO_PI), @mod(v0, TWO_PI) + @min(v1 - v0, TWO_PI)),
            .nurbs => |c| {
                const past = vec.dot(f.origin, f.x) - c.extentAlong(v0, v1, f.x)[0];
                const off = c.extentAlong(v0, v1, f.y);
                const at = vec.dot(f.origin, f.y);
                return @max(past, at - off[0], off[1] - at);
            },
        };
        return @max(-box.min[0], -box.min[1], box.max[1]);
    }

    /// The generator's box over the `v` range, each corner swept over the `u` range.
    pub fn bounds(self: Revolution, box: Box2) Box3 {
        const gen = self.curve.bounds(box.min[1], box.max[1]);
        var out = Box3.empty;
        for ([_]f64{ gen.min[0], gen.max[0] }) |x| {
            for ([_]f64{ gen.min[1], gen.max[1] }) |y| {
                for ([_]f64{ gen.min[2], gen.max[2] }) |z| {
                    const l = self.frame.toLocal(.{ x, y, z });
                    const rho = @sqrt(l[0] * l[0] + l[1] * l[1]);
                    const phase = types.angleOf(l[0], l[1]);
                    const circle = Circle{ .c = vec.addScaled(self.frame.origin, self.frame.z, l[2]), .x = self.frame.x, .y = self.frame.y, .r = rho };
                    out = Box3.merge(out, circle.bounds(box.min[0] + phase, box.max[0] + phase));
                }
            }
        }
        return out;
    }
};

/// The largest of `|major + minor cos v|` for `v` from `v0` to `v1`: at an end, or where the
/// tube turns between them, at a multiple of π (`Surface.widest`).
fn widestTube(major: f64, minor: f64, v0: f64, v1: f64) f64 {
    var most = @max(@abs(major + minor * @cos(v0)), @abs(major + minor * @cos(v1)));
    const first = @ceil(v0 / std.math.pi);
    // Two turns beside each other are the tube's both
    for ([_]f64{ first, first + 1 }) |k| {
        if (k * std.math.pi > v1) break;
        most = @max(most, @abs(major + if (@mod(k, 2) == 0) minor else -minor));
    }
    return most;
}

/// A surface of any kind, as a view.
pub const Surface = union(types.SurfaceKind) {
    plane: Plane,
    cylinder: Cylinder,
    cone: Cone,
    sphere: Sphere,
    torus: Torus,
    extrusion: Extrusion,
    revolution: Revolution,
    nurbs: nurbs.Surface,

    pub fn domainU(self: Surface) Domain {
        return switch (self) {
            inline else => |s| s.domainU(),
        };
    }

    /// How far the surface's frame is from orthonormal (`types.orthonormal`), an
    /// extrusion's direction and a swept surface's generator with it; 0 for a free-form
    /// surface, which has none.
    pub fn skew(self: Surface) f64 {
        return switch (self) {
            .plane => |s| s.frame.skew(),
            .cylinder => |s| s.frame.skew(),
            .cone => |s| s.frame.skew(),
            .sphere => |s| s.frame.skew(),
            .torus => |s| s.frame.skew(),
            .extrusion => |s| @max(types.directionSkew(s.d), s.curve.skew()),
            .revolution => |s| @max(s.frame.skew(), s.curve.skew()),
            .nurbs => 0,
        };
    }

    pub fn domainV(self: Surface) Domain {
        return switch (self) {
            inline else => |s| s.domainV(),
        };
    }

    pub fn eval(self: Surface, u: f64, v: f64) Vec3 {
        return switch (self) {
            inline else => |s| s.eval(u, v),
        };
    }

    /// The size of the largest numbers the surface's points are computed from, which they
    /// round at however near the origin they lie (`Circle.lengthReach`: a length, the same in
    /// every turn): where it stands and how large it is, a swept one's curve's, a NURBS
    /// one's control points'. How far along a line or a plane's or a cylinder's length a
    /// point is, its own size says.
    pub fn computedAt(self: Surface) f64 {
        return switch (self) {
            .plane => |s| vec.length(s.frame.origin),
            inline .cylinder, .cone, .sphere => |s| vec.length(s.frame.origin) + s.r,
            .torus => |s| vec.length(s.frame.origin) + @abs(s.major) + s.minor,
            .extrusion => |s| s.curve.computedAt(),
            .revolution => |s| vec.length(s.frame.origin) + s.curve.computedAt(),
            .nurbs => |s| nurbs.largestPoint(s.points),
        };
    }

    /// The largest radius about its axis the surface has between `v0` and `v1`, the most `du`
    /// is long there: a cone's at an end, a sphere's and a torus's at an end or at a turn of
    /// its tube between them. In closed form, so null for the kinds without one (a surface of
    /// revolution's hangs on its generator) and those without an axis.
    pub fn widest(self: Surface, v0: f64, v1: f64) ?f64 {
        return switch (self) {
            .cylinder => |s| s.r,
            .cone => |s| @max(@abs(s.radiusAt(v0)), @abs(s.radiusAt(v1))),
            .sphere => |s| widestTube(0, s.r, v0, v1),
            .torus => |s| widestTube(s.major, s.minor, v0, v1),
            .plane, .extrusion, .revolution, .nurbs => null,
        };
    }

    /// The point and its derivatives to second order.
    pub fn sample(self: Surface, u: f64, v: f64) Sample {
        return switch (self) {
            .nurbs => |s| blk: {
                const r = s.sample(u, v);
                break :blk .{ .p = r.p, .du = r.du, .dv = r.dv, .duu = r.duu, .duv = r.duv, .dvv = r.dvv };
            },
            inline else => |s| s.sample(u, v),
        };
    }

    /// The unit normal of the surface (before any face's `same_sense`): `du × dv` made unit,
    /// which is outward for the closed analytic kinds in a right-handed frame and inward
    /// in a left-handed one (a mirrored body's faces flip `same_sense` to stay outward).
    pub fn normal(self: Surface, u: f64, v: f64) Vec3 {
        return switch (self) {
            .nurbs => |s| blk: {
                const r = s.sample(u, v);
                break :blk vec.normalized(vec.cross(r.du, r.dv)) orelse vec.ZERO3;
            },
            inline else => |s| s.normal(u, v),
        };
    }

    /// The parameters of the point nearest `p`, in the domain: closed form for the analytic
    /// kinds; Newton from a seed for the swept and NURBS kinds, `eps` the point tolerance
    /// and `max_steps` its bound.
    pub fn project(self: Surface, p: Vec3, eps: f64, max_steps: u32) Vec2 {
        return switch (self) {
            .plane => |s| s.project(p),
            .cylinder => |s| s.project(p),
            .cone => |s| s.project(p),
            .sphere => |s| s.project(p),
            .torus => |s| s.project(p),
            .extrusion => |s| s.project(p, eps, max_steps),
            .revolution => |s| s.project(p, eps, max_steps),
            .nurbs => |s| s.project(p, eps, max_steps),
        };
    }

    /// The parameters of the point nearest `p` on the part of a swept surface whose generator runs
    /// as far as `box`, an extrusion's as high too, which the whole's nearest (`project`) may be off: an
    /// ellipse or a spline has several places no farther than those beside them
    /// (`curves.Curve.projectWithin`). Null for an extrusion with no such place under `p`, its part's
    /// nearest on an edge; for the analytic kinds, which have one on either side of their axis or their tube, and for a
    /// NURBS surface, which has no search of a part.
    pub fn projectWithin(self: Surface, p: Vec3, box: Box2, eps: f64, max_steps: u32) ?Vec2 {
        return switch (self) {
            .extrusion => |s| s.projectWithin(p, .{ .{ .t0 = box.min[0], .t1 = box.max[0] }, .{ .t0 = box.min[1], .t1 = box.max[1] } }, eps, max_steps),
            .revolution => |s| s.projectWithin(p, .{ .t0 = box.min[1], .t1 = box.max[1] }, eps, max_steps),
            .plane, .cylinder, .cone, .sphere, .torus, .nurbs => null,
        };
    }

    /// A box around the patch over the UV box (inside both domains, no wrap).
    pub fn bounds(self: Surface, box: Box2) Box3 {
        return switch (self) {
            inline else => |s| s.bounds(box),
        };
    }

    /// The patch over `box` as a NURBS (exact: a plane is bilinear, a cylinder or cone is
    /// ruled between two circle arcs, a sphere or torus the revolution of an arc, the swept
    /// kinds their generator's NURBS swept, a NURBS its own segment), for STEP's fallback
    /// and for parity tests. The parameters run over the box; an arc's is the angle at its
    /// pieces' ends and middles only.
    pub fn toNurbs(self: Surface, allocator: std.mem.Allocator, box: Box2) nurbs.Error!nurbs.SurfaceData {
        const u_lo = box.min[0];
        const u_hi = box.max[0];
        const v_lo = box.min[1];
        const v_hi = box.max[1];
        switch (self) {
            .plane => |s| return nurbs.bilinear(allocator, s.eval(u_lo, v_lo), s.eval(u_hi, v_lo), s.eval(u_lo, v_hi), s.eval(u_hi, v_hi), .{ u_lo, u_hi }, .{ v_lo, v_hi }),
            .cylinder, .cone => {
                var bottom = try (Curve{ .circle = if (self == .cylinder) self.cylinder.circleAt(v_lo) else self.cone.circleAt(v_lo) }).toNurbs(allocator, u_lo, u_hi);
                defer bottom.deinit(allocator);
                var top = try (Curve{ .circle = if (self == .cylinder) self.cylinder.circleAt(v_hi) else self.cone.circleAt(v_hi) }).toNurbs(allocator, u_lo, u_hi);
                defer top.deinit(allocator);
                return nurbs.ruled(allocator, bottom.view(), top.view(), v_lo, v_hi);
            },
            .sphere => |s| {
                var meridian = try (Curve{ .circle = s.meridian(0) }).toNurbs(allocator, v_lo, v_hi);
                defer meridian.deinit(allocator);
                return nurbs.revolution(allocator, meridian.view(), s.frame.origin, s.frame.z, u_lo, u_hi);
            },
            .torus => |s| {
                var tube = try (Curve{ .circle = s.tube(0) }).toNurbs(allocator, v_lo, v_hi);
                defer tube.deinit(allocator);
                return nurbs.revolution(allocator, tube.view(), s.frame.origin, s.frame.z, u_lo, u_hi);
            },
            .extrusion => |s| {
                var generator = try s.curve.toNurbs(allocator, u_lo, u_hi);
                defer generator.deinit(allocator);
                return nurbs.extrusion(allocator, generator.view(), s.d, v_lo, v_hi);
            },
            .revolution => |s| {
                var generator = try s.curve.toNurbs(allocator, v_lo, v_hi);
                defer generator.deinit(allocator);
                return nurbs.revolution(allocator, generator.view(), s.frame.origin, s.frame.z, u_lo, u_hi);
            },
            .nurbs => |s| {
                var whole = try s.toOwned(allocator);
                defer whole.deinit(allocator);
                return whole.segment(allocator, box);
            },
        }
    }

    pub fn isPeriodicU(self: Surface) bool {
        return self.domainU().periodic;
    }

    pub fn isPeriodicV(self: Surface) bool {
        return self.domainV().periodic;
    }
};
