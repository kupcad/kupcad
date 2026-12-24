//! Where two surfaces meet (docs/architecture.md §7.2). So far a plane against each kind
//! (`planeSurface`), what a plane section needs, exact in closed form: a plane cuts a
//! plane in a line; a cylinder in a circle (its axis along the plane's normal), two lines
//! (its axis in the plane) or an ellipse; a cone along its axis in a circle; a sphere in a
//! circle; a torus along its axis in two circles. A plane that only touches a surface (a
//! sphere's pole, a cylinder's side, a torus's crown, a cone's apex) is `tangent`: no
//! crossing, so a section takes nothing from it. The other cases (a cone or a torus cut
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
const canonical = @import("../geometry/canonical.zig");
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
        /// The plane misses the surface.
        none,
        /// The surface is the plane.
        coincident,
        /// The plane touches the surface without crossing it.
        tangent,
        /// The plane crosses the surface along `curves`.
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
/// line's origin is put.
pub fn planeSurface(plane: Plane, surface: Surface, near: Vec3, extent: f64, tol: Tolerance, diag: *Diagnostics) Error!Trace {
    return planeFace(plane, surface, near, extent, Box2.empty, .{ .inside, .inside }, tol, diag);
}

/// `planeSurface` on a face whose UV box is `uv` (empty when it has none): a lying
/// cylinder's region along its axis is the box's, not `extent` about `near`. `u_ends`:
/// whether the face's vertices at each end of the box's u range lie on the plane or off it,
/// as the caller decided them (`boolean/section.zig`'s `sideOf`; `inside` where it has
/// none), which a lying cylinder's touch at that end is read by (`curve_surface.crownBeside`).
pub fn planeFace(plane: Plane, surface: Surface, near: Vec3, extent: f64, uv: Box2, u_ends: [2]curve_surface.End, tol: Tolerance, diag: *Diagnostics) Error!Trace {
    return switch (surface) {
        .plane => |p| planePlane(plane, p.frame.origin, p.frame.z, near, extent, tol),
        .cylinder => |c| try planeCylinder(plane, c, near, extent, uv, u_ends, tol, canonical.magnitude(&.{ near, c.frame.origin }), diag),
        .cone => |c| try planeCone(plane, c, extent, tol, canonical.magnitude(&.{ near, c.frame.origin }), diag),
        .sphere => |s| try planeSphere(plane, s, tol, canonical.magnitude(&.{ near, s.frame.origin }), diag),
        .torus => |t| try planeTorus(plane, t, extent, tol, canonical.magnitude(&.{ near, t.frame.origin }), diag),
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

fn planeCylinder(plane: Plane, cyl: surfaces.Cylinder, near: Vec3, extent: f64, uv: Box2, u_ends: [2]curve_surface.End, tol: Tolerance, scale: f64, diag: *Diagnostics) Error!Trace {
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
        // The region along the axis: the face's UV box's, else `extent` about `near`
        const mid = if (uv.isEmpty()) vec.dot(f.z, vec.sub(near, f.origin)) else (uv.min[1] + uv.max[1]) / 2;
        const length = if (uv.isEmpty()) extent else uv.max[1] - uv.min[1];
        // Within the zone of a generator a touch, decided as its end arcs' crossings are
        // (`curve_surface.crown`), at the region's two ends along the axis: tilted within
        // the zone over the region, the crown's gap changes along it by up to the zone,
        // and an end arc decides at its own height, which lies between the two (the gap
        // is linear along the axis). Decided at one point of the axis (the frame's
        // origin), a cylinder of radius 2 and length 10 tilted 8e-7 was touched there while
        // its far end arc, 1.2e-5 under its top, crossed, and the outline was left open (the
        // audit of 2026-12-06, C2). Crossed at one end and not the other, the plane
        // crosses the face along part of it, its trace not a generator's line: refused,
        // as a planar face crossing the plane parallel to it within the angle is
        // The touch at a generator the face ends at is read by its vertices there, on the
        // plane or off it (`curve_surface.crownBeside`): within the zone's step of that
        // end, and off either where the face has both ends there
        const phi = trig.atan2(ny, nx);
        var crowns: [2]curve_surface.Crown = undefined;
        for ([_]f64{ -0.5, 0.5 }, &crowns) |end, *c| {
            const k = -plane.height(vec.addScaled(f.origin, f.z, mid + end * length));
            const touched = if (k > 0) phi else phi + std.math.pi;
            var at: curve_surface.End = .inside;
            if (!uv.isEmpty()) for (u_ends, [_]f64{ uv.min[0], uv.max[0] }) |side, u| {
                if (at != .off and side != .inside and curve_surface.withinTurn(touched, u, tol.zone / cyl.r)) at = side;
            };
            c.* = try curve_surface.crownBeside(@abs(k) - m, tol.zone, scale, at, diag);
        }
        if ((crowns[0] == .cross) != (crowns[1] == .cross)) return diag.fail(error.Degenerate, .{ .code = .below_feature_size, .label = "a cylinder lying in the plane within the zone, crossing it past the zone of its crown along part of its length and not along the rest,", .measured = @abs(vec.dot(plane.n, f.z)) * length, .threshold = tol.zone });
        if (crowns[0] == .miss and crowns[1] == .miss) return .{ .kind = .none };
        if (crowns[0] != .cross) return .{ .kind = .tangent };
        const k = -plane.height(vec.addScaled(f.origin, f.z, mid));
        const spread = std.math.acos(k / m);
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

fn planeCone(plane: Plane, cone: surfaces.Cone, extent: f64, tol: Tolerance, scale: f64, diag: *Diagnostics) Error!Trace {
    const f = cone.frame;
    if (!alongNormal(plane, f.z, extent, tol)) return diagnostics.notImplemented(diag, "a plane's section of a cone across its axis (a conic)", SURFACE_INTERSECTIONS);
    // The apex on the plane a touch, decided by its height as a vertex there is
    // (`boolean/section.zig`'s `sideOf`, D27's band), not by the trace's radius: the two
    // differ by the half-angle's tangent, and a flat cone (radius 10 under an apex 1 up)
    // sliced 5e-6 under its apex had its apex vertex on the plane and its trace a circle
    // of radius 5e-5, the face's only marks the apex, and the section came out empty,
    // open or with arcs off their circle by the cone's turn about its axis (the audit of
    // 2026-12-06, C4). Off the plane, the circle, however small
    const apex = cone.eval(0, cone.apexV());
    switch (canonical.verdict(&.{canonical.Comparison.distance(@abs(plane.height(apex)), tol.zone, scale)})) {
        .same => return .{ .kind = .tangent },
        .apart => {},
        .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "a cone's apex the zone from the plane to within rounding: a touch or a crossing, either could be computed", .measured = c.measured, .threshold = c.limit }),
    }
    // The height along the axis is `v·cos α` at the generators' parameter `v`
    const t = axisCrossing(plane, f.origin, f.z);
    return Trace.of(&.{circleIn(plane, vec.addScaled(f.origin, f.z, t), @abs(cone.radiusAt(t / @cos(cone.half_angle))))});
}

fn planeSphere(plane: Plane, sphere: surfaces.Sphere, tol: Tolerance, scale: f64, diag: *Diagnostics) Error!Trace {
    const h = plane.height(sphere.frame.origin);
    switch (try curve_surface.crown(@abs(h) - sphere.r, tol.zone, scale, diag)) {
        .miss => return .{ .kind = .none },
        .touch => return .{ .kind = .tangent },
        .cross => {},
    }
    return Trace.of(&.{circleIn(plane, vec.addScaled(sphere.frame.origin, plane.n, -h), @sqrt(sphere.r * sphere.r - h * h))});
}

fn planeTorus(plane: Plane, torus: surfaces.Torus, extent: f64, tol: Tolerance, scale: f64, diag: *Diagnostics) Error!Trace {
    const f = torus.frame;
    if (!alongNormal(plane, f.z, extent, tol)) return diagnostics.notImplemented(diag, "a plane's section of a torus across its axis", SURFACE_INTERSECTIONS);
    // The tube's points at height `minor·sin v` along the axis lie at `major ± minor·cos v`
    const t = axisCrossing(plane, f.origin, f.z);
    switch (try curve_surface.crown(@abs(t) - torus.minor, tol.zone, scale, diag)) {
        .miss => return .{ .kind = .none },
        .touch => return .{ .kind = .tangent },
        .cross => {},
    }
    // Crossed, the tube's two circles, the inner however small: the tube's edges cross the
    // plane on it, and dropped within the zone (by its radius, without D27's band), a torus
    // of radius 1 + 9e-6 and tube 1 sliced 1e-3 off its middle gave its inner marks to the
    // outer circle and was left open (the audit of 2026-12-06, C10)
    const s = @sqrt(torus.minor * torus.minor - t * t);
    const centre = vec.addScaled(f.origin, f.z, t);
    return Trace.of(&.{ circleIn(plane, centre, torus.major + s), circleIn(plane, centre, @abs(torus.major - s)) });
}
