//! Where two surfaces meet (docs/architecture.md §7.2). So far a plane against each kind
//! (`planeSurface`), what a plane section needs, exact in closed form: a plane cuts a
//! plane in a line; a cylinder in a circle (its axis along the plane's normal), two lines
//! (its axis in the plane) or an ellipse; a cone along its axis in a circle; a sphere in a
//! circle; a torus along its axis in two circles. Whether the plane crosses a face, or only
//! touches it at its crown or misses it, is the caller's to say, from the face's own vertices
//! and edges (`boolean/section.zig`). The other cases (a cone or a torus cut
//! across its axis, the swept and NURBS kinds) wait for M5's surface intersections.
//!
//! "Along" and "across" are decided at the size of what is cut (`extent`): an axis is the
//! normal when tilting it by its angle moves no point of the region by more than the zone,
//! so a solid turned a right angle by rounded sines and cosines is cut as the exact one.

const std = @import("std");
const vec = @import("../math/vec.zig");
const trig = @import("../math/trig.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const diagnostics = @import("../diagnostics.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const curve_surface = @import("curve_surface.zig");
const geometry = @import("../geometry/types.zig");
const Vec3 = vec.Vec3;
const Box2 = geometry.Box2;
const Curve = curves.Curve;
const Surface = surfaces.Surface;
const Plane = curve_surface.Plane;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// The milestone of the surface intersections the closed forms here do not cover.
const SURFACE_INTERSECTIONS = 5;

/// What a plane cuts from a surface.
pub const Trace = struct {
    kind: Kind,
    count: u8 = 0,
    /// The curves, in the plane: lines (the point nearest the region given), circles and
    /// ellipses turning counter-clockwise about the plane's normal.
    curves: [2]Curve = undefined,

    pub const Kind = enum {
        /// A plane parallel to this one and apart from it.
        none,
        /// The surface is the plane.
        coincident,
        /// The plane meets the surface along `curves`.
        curves,
    };

    pub fn slice(self: *const Trace) []const Curve {
        return self.curves[0..self.count];
    }

    fn of(list: []const Curve) Trace {
        var out: Trace = .{ .kind = .curves, .count = @intCast(list.len) };
        @memcpy(out.curves[0..list.len], list);
        return out;
    }
};

/// The trace of `plane` on `surface` about the region of size `extent` around `near`
/// (a face's box: its diagonal and centre), which decides what is parallel and where a
/// line's origin is put. Whether the plane crosses a round face, touches it at its crown or
/// misses it is the caller's, who has the face's vertices and edges to read it by
/// (`boolean/section.zig`): asked again here, by the crown alone and at the surface's own
/// scale, the face and its edges could answer apart, and a section was left open or filled
/// (find lk). At the crown or past it the trace is the crown's own: a lying cylinder's
/// generator twice, a sphere's pole, a torus's circle twice.
pub fn planeSurface(plane: Plane, surface: Surface, near: Vec3, extent: f64, tol: Tolerance, diag: *Diagnostics) Error!Trace {
    return switch (surface) {
        .plane => |p| planePlane(plane, p.frame.origin, p.frame.z, near, extent, tol),
        .cylinder => |c| planeCylinder(plane, c, near, extent, tol),
        .cone => |c| try planeCone(plane, c, extent, tol, diag),
        .sphere => |s| planeSphere(plane, s),
        .torus => |t| try planeTorus(plane, t, extent, tol, diag),
        .extrusion, .revolution, .nurbs => diagnostics.notImplemented(diag, "a plane's section of a swept or free-form surface", SURFACE_INTERSECTIONS),
    };
}

/// The size of a face of `surface` whose UV box is `uv`, the diagonal of its box in the
/// surface's own frame: the region the judgements of what is parallel take (`alongNormal`,
/// `inPlane`), the same however the body is turned. The face's box in the world's axes
/// grows as the body is turned about them: a lying cylinder tilted 8e-7 over its length
/// of 10 lay in the plane in place and, turned 0.3 about z, was refused as an ellipse
/// (the audit of 2026-12-06, batch 4's open item). Null for a face with no UV box, a
/// plane (whose UV box is a rectangle about a face of any outline, `topology/bbox.zig`)
/// or a surface with no frame.
pub fn ownExtent(surface: Surface, uv: Box2) ?f64 {
    if (uv.isEmpty()) return null;
    var own = surface;
    switch (own) {
        inline .cylinder, .cone, .sphere, .torus => |*s| s.frame = geometry.Frame.world,
        .plane, .extrusion, .revolution, .nurbs => return null,
    }
    const box = own.bounds(uv);
    return vec.distance(box.min, box.max);
}

/// Whether tilting `axis` onto the plane's normal moves no point of a region of size
/// `extent` by more than the zone.
fn alongNormal(plane: Plane, axis: Vec3, extent: f64, tol: Tolerance) bool {
    return vec.length(vec.cross(plane.n, axis)) * extent <= tol.zone;
}

/// Whether tilting `axis` into the plane moves no point of the region by more than the
/// zone.
fn inPlane(plane: Plane, axis: Vec3, extent: f64, tol: Tolerance) bool {
    return @abs(vec.dot(plane.n, axis)) * extent <= tol.zone;
}

/// Two planes: parallel (coincident within the zone, measured at the point of the
/// surface's plane nearest `near`) or a line through the point nearest `near`.
fn planePlane(plane: Plane, origin: Vec3, normal: Vec3, near: Vec3, extent: f64, tol: Tolerance) Trace {
    if (alongNormal(plane, normal, extent, tol)) {
        const foot = vec.addScaled(near, normal, -vec.dot(normal, vec.sub(near, origin)));
        return .{ .kind = if (@abs(plane.height(foot)) <= tol.zone) .coincident else .none };
    }
    // The line of `n1·x = d1`, `n2·x = d2`: `(d1 (n2 × u) + d2 (u × n1)) / |u|²`, `u = n1 × n2`
    const u = vec.cross(plane.n, normal);
    const d2 = vec.dot(normal, origin);
    const through = vec.scale(vec.add(vec.scale(vec.cross(normal, u), plane.d), vec.scale(vec.cross(u, plane.n), d2)), 1 / vec.lengthSq(u));
    const d = vec.normalized(u).?;
    const o = vec.addScaled(through, d, vec.dot(d, vec.sub(near, through)));
    return Trace.of(&.{.{ .line = .{ .o = o, .d = d } }});
}

/// Where the surface's axis (through `origin` along unit `axis`) crosses the plane, as a
/// distance along it.
fn axisCrossing(plane: Plane, origin: Vec3, axis: Vec3) f64 {
    return -plane.height(origin) / vec.dot(plane.n, axis);
}

/// The circle of radius `r` about `c` in the plane, counter-clockwise about its normal.
fn circleIn(plane: Plane, c: Vec3, r: f64) Curve {
    return .{ .circle = curves.Circle.inPlane(c, plane.n, r) };
}

fn planeCylinder(plane: Plane, cyl: surfaces.Cylinder, near: Vec3, extent: f64, tol: Tolerance) Trace {
    const f = cyl.frame;
    if (alongNormal(plane, f.z, extent, tol)) {
        return Trace.of(&.{circleIn(plane, vec.addScaled(f.origin, f.z, axisCrossing(plane, f.origin, f.z)), cyl.r)});
    }
    if (inPlane(plane, f.z, extent, tol)) {
        // `height(o) + r (cos u·(n·x) + sin u·(n·y)) = 0` for the generators at angle `u`,
        // `o` the axis's point at `v`
        const nx = vec.dot(plane.n, f.x);
        const ny = vec.dot(plane.n, f.y);
        const m = cyl.r * @sqrt(nx * nx + ny * ny);
        const mid = vec.dot(f.z, vec.sub(near, f.origin));
        const k = -plane.height(vec.addScaled(f.origin, f.z, mid));
        const phi = trig.atan2(ny, nx);
        const spread = std.math.acos(std.math.clamp(k / m, -1, 1));
        var lines: [2]Curve = undefined;
        for ([_]f64{ phi - spread, phi + spread }, &lines) |u, *line| {
            const on = cyl.eval(u, mid);
            line.* = .{ .line = .{ .o = vec.addScaled(on, f.z, vec.dot(f.z, vec.sub(near, on))), .d = f.z } };
        }
        return Trace.of(&lines);
    }
    // An ellipse about the axis's crossing: the semi-minor axis the radius, across the
    // axis in the plane; the semi-major the radius over the cosine of the tilt
    const ca = vec.dot(plane.n, f.z);
    const centre = vec.addScaled(f.origin, f.z, axisCrossing(plane, f.origin, f.z));
    const across = vec.normalized(vec.cross(f.z, plane.n)).?;
    const major = vec.cross(plane.n, across);
    return Trace.of(&.{.{ .ellipse = .{ .c = centre, .x = major, .y = vec.neg(across), .a = cyl.r / @abs(ca), .b = cyl.r } }});
}

fn planeCone(plane: Plane, cone: surfaces.Cone, extent: f64, tol: Tolerance, diag: *Diagnostics) Error!Trace {
    const f = cone.frame;
    if (!alongNormal(plane, f.z, extent, tol)) return diagnostics.notImplemented(diag, "a plane's section of a cone across its axis (a conic)", SURFACE_INTERSECTIONS);
    // The height along the axis is `v·cos α` at the generators' parameter `v`
    const t = axisCrossing(plane, f.origin, f.z);
    return Trace.of(&.{circleIn(plane, vec.addScaled(f.origin, f.z, t), @abs(cone.radiusAt(t / @cos(cone.half_angle))))});
}

fn planeSphere(plane: Plane, sphere: surfaces.Sphere) Trace {
    const h = plane.height(sphere.frame.origin);
    return Trace.of(&.{circleIn(plane, vec.addScaled(sphere.frame.origin, plane.n, -h), halfChord(sphere.r, h))});
}

fn planeTorus(plane: Plane, torus: surfaces.Torus, extent: f64, tol: Tolerance, diag: *Diagnostics) Error!Trace {
    const f = torus.frame;
    if (!alongNormal(plane, f.z, extent, tol)) return diagnostics.notImplemented(diag, "a plane's section of a torus across its axis", SURFACE_INTERSECTIONS);
    // The tube's points at height `minor·sin v` along the axis lie at `major ± minor·cos v`:
    // the outer circle, then the inner, however small it is: the tube's edges cross the
    // plane on it, and dropped within the zone, a torus of radius 1 + 9e-6 and tube 1 sliced
    // 1e-3 off its middle was left open (the audit of 2026-12-06, C10)
    const t = axisCrossing(plane, f.origin, f.z);
    const s = halfChord(torus.minor, t);
    const centre = vec.addScaled(f.origin, f.z, t);
    return Trace.of(&.{ circleIn(plane, centre, torus.major + s), circleIn(plane, centre, @abs(torus.major - s)) });
}

/// Half the chord of a circle of radius `r` at `h` from its centre, 0 past it: by the
/// product, which keeps the digits beside the crown the difference of squares loses.
fn halfChord(r: f64, h: f64) f64 {
    return @sqrt(@max((r - @abs(h)) * (r + @abs(h)), 0));
}
