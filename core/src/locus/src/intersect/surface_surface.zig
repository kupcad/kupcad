//! Where two surfaces meet (docs/architecture.md §7.2). So far a plane against each kind
//! but a plane (`planeSurface`), what a plane section needs, exact in closed form: a plane cuts
//! a cylinder in a circle (its axis along the plane's normal), two lines
//! (its axis in the plane) or an ellipse; a cone along its axis in a circle; a sphere in a
//! circle; a torus along its axis in two circles. Whether the plane crosses a face, or only
//! touches it at its crown or misses it, is the caller's to say, from the face's own vertices
//! and edges (`boolean/section.zig`). The other cases (a cone or a torus cut
//! across its axis, the swept and NURBS kinds) wait for M5's surface intersections.
//!
//! "Along" and "across" are decided at the size of what is cut (`extent`): an axis is the
//! normal when tilting it by its angle moves no point of the region by more than the zone
//! (in the plane, a cylinder's, over its length alone: `Region.along`),
//! so a solid turned a right angle by rounded sines and cosines is cut as the exact one, and
//! one the zone to rounding is refused, `at_tolerance` (D27). The circle a cone or a torus is
//! cut in then is the leaning surface's own (`Lean`).

const std = @import("std");
const vec = @import("../math/vec.zig");
const trig = @import("../math/trig.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const diagnostics = @import("../diagnostics.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const curve_surface = @import("curve_surface.zig");
const geometry = @import("../geometry/types.zig");
const canonical = @import("../geometry/canonical.zig");
const meeting = @import("../geometry/meeting.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Box2 = geometry.Box2;
const Curve = curves.Curve;
const Surface = surfaces.Surface;
const Plane = curve_surface.Plane;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// The milestone of the surface intersections the closed forms here do not cover.
const SURFACE_INTERSECTIONS = 5;
/// How far a leaning cone's trace lies from its circle at the most, over what `Lean.circle`
/// measures: an ellipse is farthest from it at its axes, where that is measured.
const CONE_BEND: f64 = 1;
/// The same of a torus's. Half its chord is `√(r² - h²)`, the height `h` over the tube's centre
/// running evenly with the cosine of the angle round the axis: a circle's arc over its chord,
/// the ends the two ways of the lean. Its trace stands off the even run between them by at
/// most the arc's height at the place it is highest, which is no more than `(1 + √2)/2` times
/// its height over the chord's middle, measured across the lean: most beside the crown, where
/// the arc is a parabola's and one end on the crown (`(√2 - 1)` of its rise there, for `1/2`
/// of it). The circle takes half the middle's off: `(1 + √2) - 1` of that half is left.
const TORUS_BEND: f64 = @sqrt(2.0);

/// What a plane cuts from a surface.
pub const Trace = struct {
    count: u8 = 0,
    /// The curves, in the plane: lines (the point nearest the region given), circles and
    /// ellipses turning counter-clockwise about the plane's normal. The circles of a surface
    /// leaning within the zone are its own or about its axis (`Lean.trace`).
    curves: [2]Curve = undefined,
    /// How far the surface's trace lies from each of `curves` at the most: 0 but where a cone
    /// or a torus leans, its trace no circle (`CONE_BEND`, `TORUS_BEND`).
    aside: [2]f64 = .{ 0, 0 },

    pub fn slice(self: *const Trace) []const Curve {
        return self.curves[0..self.count];
    }

    fn of(list: []const Curve) Trace {
        var out: Trace = .{ .count = @intCast(list.len) };
        @memcpy(out.curves[0..list.len], list);
        return out;
    }
};

/// What a surface is cut over: a face's box, its centre `near` and its diagonal `extent`, which
/// decide where a line's origin is put and what is parallel, and the size `scale` of the solid
/// it is on, which its axis's directions and its points are rounded at (D27). `along`: how far a
/// cylinder's face goes along its axis (`ownLength`), which decides whether it lies in the plane.
/// `round`: the angles about its axis a face of a surface of revolution goes from and to, null
/// where it goes all the way.
pub const Region = struct { near: Vec3, extent: f64, scale: f64, along: ?f64 = null, round: ?[2]f64 = null };

/// The trace of `plane` on `surface` about `region`. Whether the plane crosses a round face,
/// touches it at its crown or misses it is the caller's, who has the face's vertices and
/// edges to read it by (`boolean/section.zig`): asked again here, by the crown alone and at
/// the surface's own scale, the face and its edges could answer apart, and a section was left
/// open or filled (find lk). At the crown or past it the trace is the crown's own: a lying
/// cylinder's generator twice, a sphere's pole, a torus's circle twice. Not asked of a planar
/// face, whose section runs through its edges' crossings.
pub fn planeSurface(plane: Plane, surface: Surface, region: Region, tol: Tolerance, diag: *Diagnostics) Error!Trace {
    return switch (surface) {
        .plane => unreachable,
        .cylinder => |c| try planeCylinder(plane, c, region, tol, diag),
        .cone => |c| try planeCone(plane, c, region, tol, diag),
        .sphere => |s| planeSphere(plane, s),
        .torus => |t| try planeTorus(plane, t, region, tol, diag),
        .extrusion, .revolution, .nurbs => diagnostics.notImplemented(diag, "a plane's section of a swept or free-form surface", SURFACE_INTERSECTIONS),
    };
}

/// The size of a patch of `surface` whose UV box is `uv`: no less than how far apart two points of it
/// are (up to 1.42 times that on a sphere or a torus, 1.32 on a cone), the region the judgements of what is parallel take (`alongNormal`; `inPlane` a cylinder's length, `ownLength`), the same
/// however the body is turned and at whatever angle the patch starts. The diagonal of its box
/// is neither: in the world's axes it grows as the body is turned about them (a lying cylinder
/// tilted 8e-7 over its length of 10 lay in the plane in place and, turned 0.3 about z, was
/// refused as an ellipse: the audit of 2026-12-06, batch 4's open item), and in the surface's own
/// by where its seams are (find ms). Null for a patch with no UV box, a plane (whose UV box is a
/// rectangle about a face of any outline, `topology/bbox.zig`) or a surface with no frame.
pub fn ownExtent(surface: Surface, uv: Box2) ?f64 {
    if (uv.isEmpty()) return null;
    var own = surface;
    switch (own) {
        inline .cylinder, .cone, .sphere, .torus => |*s| s.frame = geometry.Frame.world,
        .plane, .extrusion, .revolution, .nurbs => return null,
    }
    // What is turned about the axis, in the half plane it starts from: from `in` to `out` off it
    const turned = own.bounds(.{ .min = .{ 0, uv.min[1] }, .max = .{ 0, uv.max[1] } });
    const in = turned.min[0];
    const out = turned.max[0];
    // The farthest apart across the axis are the turn's two ends, or, of more than half a turn,
    // points across from each other; both on the outer circle, or one of a thin turn on the inner
    const angle = @min(uv.max[0] - uv.min[0], std.math.pi);
    const across = @max(2 * out * @sin(angle / 2), @sqrt(@max(0, out * out + in * in - 2 * out * in * @cos(angle))));
    return std.math.hypot(across, turned.max[2] - turned.min[2]);
}

/// How far a patch of `surface`, a cylinder, whose UV box is `uv`, goes along its axis; null for
/// any other surface, which moved along its axis is not itself (`inPlane`).
pub fn ownLength(surface: Surface, uv: Box2) ?f64 {
    return if (surface == .cylinder and !uv.isEmpty()) uv.max[1] - uv.min[1] else null;
}

/// Whether tilting `axis` onto the plane's normal moves no point of the region by more than
/// the zone (`tiltWithin`).
fn alongNormal(plane: Plane, axis: Vec3, region: Region, tol: Tolerance, diag: *Diagnostics) Error!bool {
    return tiltWithin(vec.length(vec.cross(plane.n, axis)), region.extent, region, tol, diag);
}

/// Whether tilting a cylinder's `axis` into the plane moves its surface nowhere by more than the
/// zone (`tiltWithin`): over its length, not its extent. A point `v` along the axis goes the tilt
/// times `v` off the plane, one `w` over the axis the tilt times `w` along it, where the surface is
/// itself. Read over the extent, a wheel 78 in radius and 36 long whose ends were 0.25 zones apart
/// in height was refused as an ellipse (m5-sec's third review).
fn inPlane(plane: Plane, axis: Vec3, region: Region, tol: Tolerance, diag: *Diagnostics) Error!bool {
    return tiltWithin(@abs(vec.dot(plane.n, axis)), region.along orelse region.extent, region, tol, diag);
}

/// Whether a tilt by an angle of sine `sin` moves no point of `size` by more than the
/// zone; refused where it moves one by the zone to rounding at the solid's size (D27): a
/// circle or a line one way and an ellipse the other, by how the frame rounds (find lq).
fn tiltWithin(sin: f64, size: f64, region: Region, tol: Tolerance, diag: *Diagnostics) Error!bool {
    return switch (canonical.verdict(&.{.distance(sin * size, tol.zone, @max(region.scale, region.extent))})) {
        .same => true,
        .apart => false,
        .at_tolerance => |c| diag.fail(error.Degenerate, .{ .code = .at_tolerance, .measured = c.measured, .threshold = c.limit, .label = "a face's axis tilted from the slicing plane or its normal by the zone over the face to within rounding: cut along it or across, either could be computed" }),
    };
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

fn planeCylinder(plane: Plane, cyl: surfaces.Cylinder, region: Region, tol: Tolerance, diag: *Diagnostics) Error!Trace {
    const f = cyl.frame;
    if (try alongNormal(plane, f.z, region, tol, diag)) {
        return Trace.of(&.{circleIn(plane, vec.addScaled(f.origin, f.z, axisCrossing(plane, f.origin, f.z)), cyl.r)});
    }
    if (try inPlane(plane, f.z, region, tol, diag)) {
        // `height(o) + r (cos u·(n·x) + sin u·(n·y)) = 0` for the generators at angle `u`,
        // `o` the axis's point at `v`
        const nx = vec.dot(plane.n, f.x);
        const ny = vec.dot(plane.n, f.y);
        const m = cyl.r * @sqrt(nx * nx + ny * ny);
        const mid = vec.dot(f.z, vec.sub(region.near, f.origin));
        const k = -plane.height(vec.addScaled(f.origin, f.z, mid));
        const phi = trig.atan2(ny, nx);
        const spread = std.math.acos(std.math.clamp(k / m, -1, 1));
        var lines: [2]Curve = undefined;
        for ([_]f64{ phi - spread, phi + spread }, &lines) |u, *line| {
            const on = cyl.eval(u, mid);
            line.* = .{ .line = .{ .o = vec.addScaled(on, f.z, vec.dot(f.z, vec.sub(region.near, on))), .d = f.z } };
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

fn planeCone(plane: Plane, cone: surfaces.Cone, region: Region, tol: Tolerance, diag: *Diagnostics) Error!Trace {
    const f = cone.frame;
    if (!try alongNormal(plane, f.z, region, tol, diag)) return diagnostics.notImplemented(diag, "a plane's section of a cone across its axis (a conic)", SURFACE_INTERSECTIONS);
    var lean = Lean.of(plane, f, region.round);
    const slope = @tan(cone.half_angle);
    // Leaning as steeply as the cone, the plane cuts an open conic: no face the zone lets
    // lean so reaches over the plane and under it, and the axis's circle bounds nothing
    if (@abs(slope) * lean.sin >= @abs(lean.cos)) lean.sin = 0;
    var ends: [3]Vec2 = undefined;
    for (lean.ways, &ends) |way, *end| {
        // The generator `r + w tan α` from the axis at `w` along it
        const w = (lean.d - cone.r * way * lean.sin) / (lean.cos + slope * way * lean.sin);
        end.* = .{ cone.radiusAt(w / @cos(cone.half_angle)), w };
    }
    return lean.trace(plane, f, &.{ends}, CONE_BEND, tol);
}

fn planeSphere(plane: Plane, sphere: surfaces.Sphere) Trace {
    const h = plane.height(sphere.frame.origin);
    return Trace.of(&.{circleIn(plane, vec.addScaled(sphere.frame.origin, plane.n, -h), meeting.halfChord(sphere.r, h))});
}

fn planeTorus(plane: Plane, torus: surfaces.Torus, region: Region, tol: Tolerance, diag: *Diagnostics) Error!Trace {
    const f = torus.frame;
    if (!try alongNormal(plane, f.z, region, tol, diag)) return diagnostics.notImplemented(diag, "a plane's section of a torus across its axis", SURFACE_INTERSECTIONS);
    // The tube's circle in each half plane of the axis, cut by the plane's line there: the
    // outer circle, then the inner, however small it is: the tube's edges cross the
    // plane on it, and dropped within the zone, a torus of radius 1 + 9e-6 and tube 1 sliced
    // 1e-3 off its middle was left open (the audit of 2026-12-06, C10)
    const lean = Lean.of(plane, f, region.round);
    var outer: [3]Vec2 = undefined;
    var inner: [3]Vec2 = undefined;
    for (lean.ways, &outer, &inner) |way, *far, *near| {
        // The line's normal, the tube's centre's height over it, and half the chord along it
        const long = std.math.hypot(way * lean.sin, lean.cos);
        const n = Vec2{ way * lean.sin / long, lean.cos / long };
        const h = torus.major * n[0] - lean.d / long;
        const s = meeting.halfChord(torus.minor, h);
        const foot = Vec2{ torus.major - h * n[0], -h * n[1] };
        const along = vec.scale2(.{ @abs(n[1]), -n[0] * std.math.sign(n[1]) }, s);
        far.* = vec.add2(foot, along);
        near.* = vec.sub2(foot, along);
    }
    return lean.trace(plane, f, &.{ outer, inner }, TORUS_BEND, tol);
}

/// How a plane leans over a surface of revolution's axis, within the zone over the face
/// (`alongNormal`): the circle it cuts is not about the axis but moved the way the plane
/// leans, by the lean over the surface's slope there times the circle's radius. No point of
/// a cone 0.01 steep tilted 2e-6 rad is moved by the zone, and its circle lies 4e-4 off the
/// one about its axis, as far from where its own edges cross the plane: refused
/// `vertex_off_curve` (find lo).
const Lean = struct {
    /// The plane's normal over the axis, and off it, towards `e`.
    cos: f64,
    sin: f64,
    e: Vec3,
    /// The plane in the axis's frame: `w cos + ρ c sin = d` for a point `w` along the axis and
    /// `ρ` from it, `c` the cosine of its angle from `e`.
    d: f64,
    /// That cosine where the face is highest towards the lean, where lowest, and half way: 1, -1
    /// and 0 on a face going all the way round. A face may lean by the zone over its own extent,
    /// and its surface, gone on round, by many times that: a ring's sector 6 wide at a radius of
    /// 91 leant 17 zones over the ring, whose other side was over its crown there, and its circle
    /// lay 4.8e-3 from its trace for 1.1e-3 said (the audit of 2026-12-25).
    ways: [3]f64,

    fn of(plane: Plane, f: geometry.Frame, round: ?[2]f64) Lean {
        const cos = vec.dot(plane.n, f.z);
        const off = vec.addScaled(plane.n, f.z, -cos);
        const sin = vec.length(off);
        var ways = [3]f64{ 1, -1, 0 };
        if (round) |u| {
            const at = trig.atan2(vec.dot(off, f.y), vec.dot(off, f.x));
            const from = [2]f64{ @cos(u[0] - at), @cos(u[1] - at) };
            if (!holds(u, at)) ways[0] = @max(from[0], from[1]);
            if (!holds(u, at + std.math.pi)) ways[1] = @min(from[0], from[1]);
            ways[2] = (ways[0] + ways[1]) / 2;
        }
        return .{ .cos = cos, .sin = sin, .e = if (sin > 0) vec.scale(off, 1 / sin) else f.x, .d = -plane.height(f.origin), .ways = ways };
    }

    /// Whether the angles from `round[0]` to `round[1]` hold `at`.
    fn holds(round: [2]f64, at: f64) bool {
        return at + @ceil((round[0] - at) / geometry.TWO_PI) * geometry.TWO_PI <= round[1];
    }

    /// The trace of circles through `list`'s points: each the leaning surface's own, or the
    /// one about the axis where its centre is the axis's within the zone, one point to a sketch.
    /// Decided here alone, by the surfaces and the plane and not by where a face's edges
    /// cross, so faces about one axis cut at one height share a centre as far as they can:
    /// each lean moves its circle by its own slope, and centres in a row within the zone of
    /// each other are neither one centre to the overlay nor several (`below_feature_size`).
    /// No band about the zone there: either circle is right, the trace within `aside` of
    /// both, so a centre the zone off to rounding is refused for nothing. `bend` is how far the
    /// surface's trace may lie from its own circle, over what `circle` measures.
    fn trace(self: Lean, plane: Plane, f: geometry.Frame, list: []const [3]Vec2, bend: f64, tol: Tolerance) Trace {
        var out: Trace = .{ .count = @intCast(list.len) };
        for (list, out.curves[0..list.len], out.aside[0..list.len]) |at, *curve, *aside| {
            const own, const apart = self.circle(plane, f, at, tol);
            const unround = bend * apart;
            const axial = circleIn(plane, vec.addScaled(f.origin, f.z, self.d / self.cos), @abs(at[2][0]));
            const shift = vec.distance(own.circle.c, axial.circle.c);
            const one = shift <= tol.zone;
            curve.* = if (one) axial else own;
            aside.* = if (one) shift + @abs(own.circle.r - axial.circle.r) + unround else unround;
        }
        return out;
    }

    /// The circle through the trace's points in the half planes of the axis `ways`, each its
    /// distance from the axis and its place along it: as far from the first two, its centre on
    /// the lean's line through the axis, and of the middle of its radii there and at the third. A
    /// cone's trace is an ellipse, its axes apart by half the square of its eccentricity (the lean
    /// over the slope): in height over the cone, less than the tilt moves the face by. With
    /// it half what its radii are apart by, how far the trace lies from the circle in those
    /// half planes.
    fn circle(self: Lean, plane: Plane, f: geometry.Frame, at: [3]Vec2, tol: Tolerance) struct { Curve, f64 } {
        // In the plane, from the axis's origin's foot: along the lean, and the square across it
        var along: [3]f64 = undefined;
        var across: [3]f64 = undefined;
        for (at, self.ways, &along, &across) |p, way, *x, *y| {
            x.* = p[0] * way * self.cos - p[1] * self.sin;
            y.* = p[0] * p[0] * (1 - way) * (1 + way);
        }
        // Two points as one, a sector's too narrow to tell a centre from or an apex's: about the axis
        const step = along[0] - along[1];
        const x = if (canonical.tieToRounding(tol, along[0], along[1])) 0 else (step * (along[0] + along[1]) + across[0] - across[1]) / (2 * step);
        var radii: [3]f64 = undefined;
        for (along, across, &radii) |a, y, *r| r.* = @sqrt((a - x) * (a - x) + y);
        const ends = (radii[0] + radii[1]) / 2;
        const lean = vec.addScaled(vec.scale(self.e, self.cos), f.z, -self.sin);
        const c = vec.addScaled(vec.addScaled(f.origin, plane.n, self.d), lean, x);
        return .{ circleIn(plane, c, (ends + radii[2]) / 2), @abs(ends - radii[2]) / 2 };
    }
};
