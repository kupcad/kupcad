//! Where a curve meets a surface (docs/architecture.md §7.2). So far a curve against a
//! plane (`curvePlane`), which a plane section reads off a body's edges: the parameters
//! where an edge's range crosses or touches the plane, in closed form for lines, circles
//! and ellipses; an edge that lies in the plane over its whole range (within the caller's
//! reach) is
//! told apart, since all of it is on the section; and how far a curve's height turns from
//! the plane inside a range (`farthestTurn`), which tells a root in an end's contact with
//! the plane from another crossing. A NURBS edge waits for M5's subdivision and Newton.

const std = @import("std");
const vec = @import("../math/vec.zig");
const trig = @import("../math/trig.zig");
const curves = @import("../geometry/curves.zig");
const geometry = @import("../geometry/types.zig");
const diagnostics = @import("../diagnostics.zig");
const canonical = @import("../geometry/canonical.zig");
const Vec3 = vec.Vec3;
const Curve = curves.Curve;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;
const TWO_PI = geometry.TWO_PI;

/// The most crossings a line, circle or ellipse has with a plane over one range: two
/// roots, and the range's ends when they lie on the plane.
pub const MAX_CROSSINGS = 4;

/// The plane `n·p = d`, `n` unit.
pub const Plane = struct {
    n: Vec3,
    d: f64,

    /// The horizontal plane `z = at`.
    pub fn level(at: f64) Plane {
        return .{ .n = vec.Z3, .d = at };
    }

    /// How far `p` lies above the plane (along `n`).
    pub fn height(self: Plane, p: Vec3) f64 {
        return vec.dot(self.n, p) - self.d;
    }
};

/// Where a curve's range meets a plane: its parameters there in increasing order, or the
/// whole range when it lies in the plane.
pub const Crossings = struct {
    /// The range lies within reach of the plane from end to end.
    lies_in: bool = false,
    count: u8 = 0,
    t: [MAX_CROSSINGS]f64 = undefined,

    pub fn params(self: *const Crossings) []const f64 {
        return self.t[0..self.count];
    }

    /// Adds `t` unless a parameter within `same` of it is there already.
    fn add(self: *Crossings, t: f64, same: f64) void {
        for (self.t[0..self.count]) |u| if (@abs(u - t) <= same) return;
        if (self.count == MAX_CROSSINGS) return;
        self.t[self.count] = t;
        self.count += 1;
        std.mem.sort(f64, self.t[0..self.count], {}, std.sort.asc(f64));
    }
};

/// How a plane meets a round curve's or surface's crown (a circle's turn, a lying
/// cylinder's generator, a sphere's pole, a torus's tube), from `gap`, the plane's signed
/// distance past the crown (`|k| − m`: negative inside the reach `m`): within `reach` a
/// touch, beyond it outside a miss, inside a crossing; at `reach` to rounding (D27) refused
/// `at_tolerance`. One decision for the surface's trace (`surface_surface`) and its
/// boundary's crossings (`conicPlane`): decided apart, each without the band, a lying
/// cylinder 1e-5 less three roundings under its top was touched by its surface and crossed
/// by its end arcs 0.0126 apart, and the section was left open (the section-path audit of
/// 2026-12-05). A `reach` of 0 (exact crossings, `planar_faces`) compares exactly.
pub fn crown(gap: f64, reach: f64, scale: f64, diag: *Diagnostics) Error!Crown {
    return crownBeside(gap, reach, scale, .inside, diag);
}

/// What `crown` decides.
pub const Crown = enum { miss, touch, cross };

/// Where a crown's touch falls (`crownBeside`): clear of every vertex the caller decided,
/// or within the reach's step of an end whose vertex it decided on the plane or off it.
pub const End = enum { inside, on, off };

/// `crown` where the touch may fall at an end (`end`: the touch within the end's reach of
/// it, the reach's step along the curve or the surface): the end's vertex decides that
/// point (`curvePlane`), and the crown never overrules it. The one rule for a curve's crown
/// (`conicPlane`) and a lying cylinder's (`surface_surface.planeFace`).
///
/// Off the plane, the crown is read by its gap's sign alone, a crossing inside it and a
/// miss outside it. Taken as a touch, an arc leaving a corner at its crown, the corner
/// 3e-6 outside the circle and 1.1e-5 over the plane, touched the plane at the corner, and
/// the cylinder it swept was touched along its edge there, while the corner was off the
/// plane and its other edge crossed it 1.1e-5 from it: the outline was left open (the
/// audit of one question answered in two places, 2026-12-11; Leo: the vertex decides at an
/// end).
///
/// On it, a crown at the reach to rounding is a touch: the vertex settled that tie, at its
/// own magnitude. Asked again at the circle centre's (1), find lc's disc 2e-5 off the axis
/// turned a quarter, its vertex at its crown on the end cap's plane by its own (2e-5), was
/// refused `at_tolerance` in place and made far out (find le). A crown past the reach by
/// more is a crossing still: a vertex off its curve by up to the tolerance and the gaps
/// may lie on the plane while the curve passes it and crosses it `√(2·r·gap)` on.
pub fn crownBeside(gap: f64, reach: f64, scale: f64, end: End, diag: *Diagnostics) Error!Crown {
    const by_sign: Crown = if (gap < 0) .cross else .miss;
    if (end == .off) return by_sign;
    const verdict: canonical.Verdict = if (reach == 0)
        (if (gap == 0) .same else .apart)
    else
        canonical.verdict(&.{canonical.Comparison.distance(@abs(gap), reach, scale)});
    return switch (verdict) {
        .same => .touch,
        .apart => by_sign,
        .at_tolerance => |c| if (end == .on) .touch else diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "a plane the zone from a round face's crown to within rounding: a touch or a crossing, either could be computed", .measured = c.measured, .threshold = c.limit }),
    };
}

/// Whether angles `a` and `b` lie within `step` of each other, by whole turns.
pub fn withinTurn(a: f64, b: f64, step: f64) bool {
    return @abs(@mod(a - b + std.math.pi, TWO_PI) - std.math.pi) <= step;
}

/// Where `curve` over `[t0, t1]` meets `plane`: each end the caller puts on it (`ends`),
/// and each root of the curve's height above it inside the range (a root where the curve
/// only touches the plane is one crossing); or `lies_in` when every point of the range is
/// within `reach`. `reach` is the caller's "on the plane": the zone for a section, the
/// intersection tolerance and the ends' gaps for faces a boolean made, whose vertex lies
/// on a face that far off its plane (an end on it is the crossing: an edge meets a plane
/// once). An end is on the plane by its vertex, as the caller decided it (D27's band,
/// `boolean/section.zig`'s `sideOf`, `planar_faces.onPlaneOf`), never by the curve's own
/// end, which lies off the vertex by up to the tolerance and the gaps: a sheet's corner 6e-6
/// inside its arc's circle, extruded and stood up, sliced 1.4e-5 over the corner, was off
/// the plane while the arc's end on its circle was on it, the arc crossing at the corner
/// while the corner's other edge crossed 1.4e-5 from it, and the section's outline was left
/// open (the audit of one question answered in two places, 2026-12-11). A root just past
/// an end, within the reach's parameter step of it, is that end's crossing where the end
/// is on the plane, and no crossing of the range where it is not. A NURBS curve is
/// `NotImplemented` (M5).
pub fn curvePlane(curve: Curve, t0: f64, t1: f64, plane: Plane, reach: f64, ends: [2]bool, diag: *Diagnostics) Error!Crossings {
    return switch (curve) {
        .line => |line| linePlane(line, t0, t1, plane, ends),
        .circle => |circle| try conicPlane(curve, circle.c, vec.scale(circle.x, circle.r), vec.scale(circle.y, circle.r), circle.r, t0, t1, plane, reach, ends, diag),
        .ellipse => |ellipse| try conicPlane(curve, ellipse.c, vec.scale(ellipse.x, ellipse.a), vec.scale(ellipse.y, ellipse.b), @max(ellipse.a, ellipse.b), t0, t1, plane, reach, ends, diag),
        .nurbs => diagnostics.notImplemented(diag, "a plane's crossings with a free-form edge", 5),
    };
}

/// The farthest `curve` over `[t0, t1]` lies from `plane`: the larger of its least and
/// greatest heights there (`heights`). The one measure of a range lying in a plane
/// (`curvePlane`'s `lies_in`, within its reach) and of how near a curved edge running
/// between two corners of a planar face stays to it (`query/overlap.zig`'s `nearest`). A
/// NURBS curve is `NotImplemented` (M5): its heights are only bounded.
pub fn farthestHeight(curve: Curve, t0: f64, t1: f64, plane: Plane, diag: *Diagnostics) Error!f64 {
    if (curve == .nurbs) return diagnostics.notImplemented(diag, "a plane's crossings with a free-form edge", 5);
    const h = heights(curve, t0, t1, plane);
    return @max(-h.least, h.greatest);
}

/// The least and greatest height of a curve's range over a plane.
pub const Heights = struct { least: f64, greatest: f64 };

/// The least and greatest heights of `curve` over `[t0, t1]` above `plane`: a line's at its
/// ends (its height is linear), a circle's or an ellipse's at its ends and its turns inside
/// the range (`ConicHeight`), exact whatever the frame; a free-form curve's bounded by its
/// control points over the range (the convex hull property, P3.5; its own extremes are
/// M5's). The measure of how far an edge reaches along a direction, which a box's corners
/// only bound, and by an amount that turns with the frame: a revolve's profile measured by
/// its edges' boxes read an edge along an axis turned off the world's axes as crossing it,
/// and an arc's largest radius by its box's far corner (`construct/sweep.zig`).
pub fn heights(curve: Curve, t0: f64, t1: f64, plane: Plane) Heights {
    return switch (curve) {
        .line => |line| ends: {
            const h0 = plane.height(line.eval(t0));
            const h1 = plane.height(line.eval(t1));
            break :ends .{ .least = @min(h0, h1), .greatest = @max(h0, h1) };
        },
        .circle => |circle| ConicHeight.of(circle.c, vec.scale(circle.x, circle.r), vec.scale(circle.y, circle.r), plane).range(t0, t1),
        .ellipse => |ellipse| ConicHeight.of(ellipse.c, vec.scale(ellipse.x, ellipse.a), vec.scale(ellipse.y, ellipse.b), plane).range(t0, t1),
        .nurbs => |spline| hull: {
            const along = spline.extentAlong(t0, t1, plane.n);
            break :hull .{ .least = along[0] - plane.d, .greatest = along[1] - plane.d };
        },
    };
}

/// Whether `curve` over `[t0, t1]` lies in `plane` within `reach`: its farthest height
/// (`farthestHeight`) against the reach, at its reach to rounding of the curve's and the
/// plane's size `at_tolerance` (D27); a reach of 0 compares exactly, as `crown` does. The
/// one verdict of a range lying in a plane: `curvePlane`'s `lies_in`, and the overlap
/// rules' curved edge between two corners of a face (`query/overlap.zig`'s
/// `CurvedOnFace`), so the two never read one curve apart. By the plain comparison a
/// curve whose farthest point was the reach from the plane to rounding lay in it in one
/// frame and crossed it in another.
pub fn liesIn(curve: Curve, t0: f64, t1: f64, plane: Plane, reach: f64, diag: *Diagnostics) Error!canonical.Verdict {
    const far = try farthestHeight(curve, t0, t1, plane, diag);
    if (reach == 0) return if (far == 0) .same else .apart;
    return canonical.verdict(&.{canonical.Comparison.distance(far, reach, curveScale(curve, plane))});
}

/// The size a curve's heights over `plane` are rounded at: its centre's (a line's origin)
/// and the plane's offset, as `crown` reads a conic's.
fn curveScale(curve: Curve, plane: Plane) f64 {
    const at: Vec3 = switch (curve) {
        .line => |line| line.o,
        .circle => |circle| circle.c,
        .ellipse => |ellipse| ellipse.c,
        .nurbs => vec.ZERO3,
    };
    return canonical.magnitude(&.{ at, vec.scale(plane.n, plane.d) });
}

/// A line's height is linear in `t`: its ends decide, on the plane as the caller put them
/// (`ends`), else crossing it between them when their heights lie either side of it.
fn linePlane(line: curves.Line, t0: f64, t1: f64, plane: Plane, ends: [2]bool) Crossings {
    var out: Crossings = .{};
    if (ends[0] and ends[1]) return .{ .lies_in = true };
    if (ends[0]) out.add(t0, 0);
    if (ends[1]) out.add(t1, 0);
    if (ends[0] or ends[1]) return out;
    const h0 = plane.height(line.eval(t0));
    const h1 = plane.height(line.eval(t1));
    if ((h0 < 0) != (h1 < 0)) out.add(t0 + (t1 - t0) * h0 / (h0 - h1), 0);
    return out;
}

/// The farthest the height of `curve` above `plane` reaches at a turn strictly inside
/// `(ta, tb)`, 0 when it turns nowhere there: a line's height is linear, a conic's turns
/// half a turn apart (`ConicHeight`). From a point of the range to a root of its height,
/// the curve stays as near the plane as that point unless it turns farther between them:
/// within the reach, the root is that point's contact with the plane, not another
/// (`boolean/section.zig`'s `cutOf`, a curved edge from a vertex on the plane). A NURBS
/// curve is `NotImplemented` (M5).
pub fn farthestTurn(curve: Curve, ta: f64, tb: f64, plane: Plane, diag: *Diagnostics) Error!f64 {
    return switch (curve) {
        .line => 0,
        .circle => |circle| ConicHeight.of(circle.c, vec.scale(circle.x, circle.r), vec.scale(circle.y, circle.r), plane).farthestTurn(ta, tb),
        .ellipse => |ellipse| ConicHeight.of(ellipse.c, vec.scale(ellipse.x, ellipse.a), vec.scale(ellipse.y, ellipse.b), plane).farthestTurn(ta, tb),
        .nurbs => diagnostics.notImplemented(diag, "a plane's crossings with a free-form edge", 5),
    };
}

/// A circle's or an ellipse's height over a plane, `b + A·cos t + B·sin t` (its centre's
/// height and its axes' `x`, `y` scaled by their radii, projected on the normal), which
/// turns at `φ = atan2(B, A)` and half a turn on.
const ConicHeight = struct {
    b: f64,
    a_cos: f64,
    b_sin: f64,
    m: f64,
    phi: f64,

    fn of(c: Vec3, x: Vec3, y: Vec3, plane: Plane) ConicHeight {
        const a_cos = vec.dot(plane.n, x);
        const b_sin = vec.dot(plane.n, y);
        return .{ .b = plane.height(c), .a_cos = a_cos, .b_sin = b_sin, .m = @sqrt(a_cos * a_cos + b_sin * b_sin), .phi = trig.atan2(b_sin, a_cos) };
    }

    fn at(self: ConicHeight, t: f64) f64 {
        return self.b + self.a_cos * @cos(t) + self.b_sin * @sin(t);
    }

    /// The least and greatest height over `[ta, tb]`: at its ends or a turn between.
    fn range(self: ConicHeight, ta: f64, tb: f64) Heights {
        const a = self.at(ta);
        const b = self.at(tb);
        var out: Heights = .{ .least = @min(a, b), .greatest = @max(a, b) };
        for ([_]f64{ self.phi, self.phi + std.math.pi }) |turn| {
            const t = into(turn, ta);
            if (t > tb) continue;
            const h = self.at(t);
            out.least = @min(out.least, h);
            out.greatest = @max(out.greatest, h);
        }
        return out;
    }

    /// The farthest the height reaches at a turn strictly inside `(ta, tb)`, 0 when it
    /// turns nowhere there.
    fn farthestTurn(self: ConicHeight, ta: f64, tb: f64) f64 {
        var far: f64 = 0;
        for ([_]f64{ self.phi, self.phi + std.math.pi }) |turn| {
            const t = into(turn, ta);
            if (t > ta and t < tb) far = @max(far, @abs(self.at(t)));
        }
        return far;
    }
};

/// A circle's or an ellipse's height (`ConicHeight`): `lies_in` when no point of the
/// range is further than `reach`, else the ends on the plane (`ends`, the caller's) and
/// the roots `t = φ ± acos(−b/m)` (`m = √(A² + B²)`) taken into the range, a root within
/// `reach` of touching being one. `radius` turns `reach` into a parameter step.
fn conicPlane(curve: Curve, c: Vec3, x: Vec3, y: Vec3, radius: f64, t0: f64, t1: f64, plane: Plane, reach: f64, ends: [2]bool, diag: *Diagnostics) Error!Crossings {
    var out: Crossings = .{};
    const height = ConicHeight.of(c, x, y, plane);
    const m = height.m;
    const phi = height.phi;
    // The range's extreme heights, its ends and the turns inside it, within the reach
    switch (try liesIn(curve, t0, t1, plane, reach, diag)) {
        .same => return .{ .lies_in = true },
        .apart => {},
        .at_tolerance => |cmp| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "a curve whose farthest point from a plane is the reach from it to within rounding: lying in it or crossing it, either could be computed", .measured = cmp.measured, .threshold = cmp.limit }),
    }
    const same = reach / radius;
    // A whole turn ends where it starts: its end is its start's crossing
    const whole = t1 - t0 >= TWO_PI - same;
    const last = if (whole) t1 - same else t1;
    const end_on = if (whole) ends[0] else ends[1];
    if (ends[0]) out.add(t0, same);
    if (!whole and end_on) out.add(t1, same);
    if (m == 0) return out;
    const k = -height.b / m;
    // The turn within the reach of the plane, on either side of it: a touch, one crossing
    // at the turn, as a surface the plane comes within the zone of is touched
    // (`surface_surface`, a lying cylinder's generator, a sphere's pole) and a vertex
    // within it lies on the plane (`section.sideOf`), by one decision (`crown`). Taken as
    // its two roots, `√(2·r·reach)` apart along the curve, a lying cylinder's end arcs
    // crossed the plane 9.5e-3 apart 5.65e-6 inside its lowest generator while the cylinder
    // between them was touched, and the section was left open (the locus session's find
    // ho on 44d304b3). Beyond the extreme by more than the reach: no root
    // At an end, on the plane or off it, the touch is the vertex's (`crownBeside`). Within
    // the step of both ends of a short arc, off either is off: the end on the plane is a
    // crossing already, and off only adds the roots the arc has past it. A turn past the
    // step of either end is no point of the range (`into` takes one before the start past
    // the end): nothing there to touch, the range has the roots it holds. Read as the far
    // end's, or as a touch, an arc from 5e-4 past the crown round to its far root lost its
    // root by the start, and the same arc run the other way kept it (le's review,
    // 2026-12-24). A whole turn ends a step before its start: its seam's window is the step
    // either side of it
    const turn = into(if (k > 0) phi else phi + std.math.pi, t0 - same);
    const near_start = turn <= t0 + same;
    const near_end = !whole and turn >= last - same and turn <= last + same;
    const beyond = !whole and turn > last + same;
    const end: End = if (beyond or (near_start and !ends[0]) or (near_end and !end_on)) .off else if (near_start or near_end) .on else .inside;
    switch (try crownBeside(@abs(height.b) - m, reach, canonical.magnitude(&.{ c, vec.scale(plane.n, plane.d) }), end, diag)) {
        .miss => return out,
        .touch => {
            if (inRange(turn, t0, last, same, .{ ends[0], end_on })) out.add(std.math.clamp(turn, t0, last), same);
            return out;
        },
        .cross => {},
    }
    // cos(t − φ) = k: a touch at the turn itself when k reaches 1, half a turn from it
    // when k reaches −1
    const spread = if (k >= 1) 0 else if (k <= -1) std.math.pi else std.math.acos(k);
    for ([_]f64{ phi - spread, phi + spread }) |root| {
        const t = into(root, t0 - same);
        if (inRange(t, t0, last, same, .{ ends[0], end_on })) out.add(std.math.clamp(t, t0, last), same);
    }
    return out;
}

/// Whether root `t` (taken into the range from `same` before `t0`) is a crossing of the
/// range `[t0, last]`: inside it, or within `same` past an end on the plane (`ends`), where
/// it is that end's crossing. Past an end off the plane it is none: the end's vertex
/// decided that the edge does not meet the plane there (`curvePlane`).
fn inRange(t: f64, t0: f64, last: f64, same: f64, ends: [2]bool) bool {
    if (t < t0) return ends[0];
    if (t > last) return ends[1] and t <= last + same;
    return true;
}

/// `t` moved by whole turns to the first value at or after `from`.
fn into(t: f64, from: f64) f64 {
    return t + TWO_PI * @ceil((from - t) / TWO_PI);
}
