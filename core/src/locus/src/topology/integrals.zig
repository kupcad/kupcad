//! The integrals over a body's faces by the divergence theorem (docs/architecture.md
//! §7.6): each face's area, and the flux through it of a field whose divergence is 1, summed
//! over a closed shell the volume it encloses. The one measure of what a shell encloses: mass
//! properties (`measure/mass.zig`), a shell found inside out made a void
//! (`construct/primitives.zig`'s `markVoids`) and the checker's rule that a closed shell is
//! wound outward (`check.zig`) all take it, and the faces by their way (`query/faces.zig`) its
//! `bulge`. Independent of any tessellation.
//!
//! **The promise.** A volume is off by no more than `SLACK` of the body's zone all over its
//! faces and the rounding of its coordinates over them, an area by a relative `AGREEMENT` and
//! the rounding of its coordinates along its edges; `volume_error` and `area_error` say how
//! much; and a measure that did not come so near, or is no number, is refused
//! (`limit_exceeded`), never returned (`shell`). Whether a shell is wound outward asks only
//! that its volume is past its error, and where it is neither that nor as near as promised the
//! answer is that nobody knows (`shellSense`), which every reader must say in its turn.
//!
//! **What the error is.** An estimate made to err high, not a proven bound. What the closed forms
//! and the coordinates round by is counted in ulps of the largest number they are computed from.
//! What the quadrature leaves out is judged by its own rules (`math/quadrature.zig`), and no rule
//! sees a peak between the places it asks at. So the places the integrands along a curve are sharp
//! at are cut at beforehand (`Pieces`): the narrow ends of a conic seen edge on (`Narrow`), where a
//! spline's weights hand over (`nurbs.weightChanges`), and every place it turns round or all but
//! stands still at, a cusp: its stretches are halved until each is shown to run on by its
//! derivative's own coefficients (`nurbs.Curve.runsOn`), or is too small to matter (`SMALLEST`).
//! Two are left to the rules: a corner in the last such piece, and a NURBS surface's own cusps and
//! folds, a place in its net where it stands still, of which only its weights' changes are cut at.
//!
//! **Along the shell's thinnest direction.** The field is `h(p) d`: the height over a middle
//! plane of the shell along one direction `d`, the one it is thinnest in (`Field.of`). A face
//! ends on its edges to rounding only, so what rounding leaves open along an edge is an ulp of
//! the coordinates wide, and counts by the field there. By `(p − c)/3`, whatever the centre
//! `c`, the field at the rim of a ring is the ring's radius, though its walls are a thousandth
//! thick: at a radius of 1e6 and 0.001 wide, tilted, a ring measured 7 times its volume (find
//! pk). By the thinnest direction it is the ring's thickness, and what is open counts no more
//! than an ulp all over the faces.
//!
//! **On the boundary.** Every face's two integrals are taken along its loops (Green's
//! theorem), in one variable:
//! * A planar face: the triangles from one of its corners to its edges' ends, and between a
//!   curved edge and its chord closed forms for a circle and an ellipse, quadrature for a
//!   free-form edge (`bulge`).
//! * A cylinder, a cone, a sphere, a torus or a revolution: across the turn in closed form
//!   (`Turned.strip`), along the generator by quadrature, or exactly where it is a line's.
//! * An extrusion: along its direction in closed form, along its generator by quadrature.
//! * A NURBS surface: by quadrature both ways.
//! Quadrature is cut at every knot, at every quarter turn and where the integrand is sharp, and
//! halved until its rules agree, each place told from the knot it is near (`Stretch`): a weight a
//! trillion times its neighbour's takes a span within a trillionth of its end. A face has one
//! budget of rules, the inner integrals of a NURBS surface's in it, and past it is refused within
//! a second or two. Over whole faces in the parameter plane, cut nowhere, a wall
//! swept from a spline of 40 spans measured 0.1 % off after seconds, its kinks inside the
//! triangles, and one of 250 spans 3 % (find pf).
//!
//! **Closed at every edge.** A planar face is its plane's region with ribbons down to it from
//! its loops, a curved one its UV region with ribbons out from the region's rim to its edges:
//! a boolean's result keeps its sources' planes and lines (D28), so an edge may lie off its
//! face, or two edges end apart at a vertex, by up to the tolerance. The shell's faces close
//! so but for the gaps squared, and its volume is the same along any direction to that. Left
//! open, about a centre 50 units off, a union of a plate and a hull whose corner lay 1.95e-4
//! off the plate's side measured 0.0084 over the two (the 10K fuzz session, 2026-11-14), and a
//! ring 0.01 thick at a radius of 4e4, its rim 1.4e-8 off its cylinder, 3 % (find oz).

const std = @import("std");
const trig = @import("../math/trig.zig");
const vec = @import("../math/vec.zig");
const solve = @import("../math/solve.zig");
const quadrature = @import("../math/quadrature.zig");
const Compensated = @import("../math/area.zig").Compensated;
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const nurbs = @import("../geometry/nurbs.zig");
const pcurves = @import("../geometry/pcurves.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("types.zig");
const body_mod = @import("body.zig");
const traverse = @import("traverse.zig");
const Body = body_mod.Body;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// How far the quadrature may put a face off its place for the volume, as a share of the
/// body's zone: far within what the geometry itself is known to.
const SLACK: f64 = 1e-6;
/// The part of `SLACK` each rule is held to: the sides of a face add up.
const SHARE: f64 = 0.25;
/// How closely the quadrature's rules must agree on an area, relative to it.
const AGREEMENT: f64 = 1e-12;
/// The rounding of a point's coordinates, in ulps of the largest number they are computed
/// from: what every measure is off by besides, all over the faces for a volume and along the
/// edges for an area.
const ROUNDING_ULPS: f64 = 4;
/// The same where a measure is refused: past any rounding the rules leave in what is halved no
/// further (up to 52 along the edges of a spline of 250 spans 3e5 out).
const REFUSED_ULPS: f64 = 256;
/// How far apart two evaluations of one point may lie, in the same ulps: a rim that lies on its
/// edge to this is on it.
const SAME_ULPS: f64 = 8;
/// Halvings of an interval, and applications of the rule over a whole face, before a measure is
/// refused: a corner of an integrand takes about 20 halvings to be nothing, and a face so many
/// rules in about a second. A face of many spans has more, by each.
const MAX_HALVINGS: u32 = 60;
const FACE_RULES: u32 = 1 << 18;
const SPAN_RULES: u32 = 64;
const NET_RULES: u32 = 512;
const MOST_NET_RULES: u32 = 1 << 19;
/// The widest piece of a turn one rule is laid over.
const QUARTER: f64 = std.math.pi / 2.0;
/// How much of a quarter more a turn may be and still be one piece: its angles are rounded.
const QUARTER_SLIP: f64 = 1e-3;
/// A conic seen edge on turns round within this much of its narrow ends, in half turns of its
/// angle: it is cut there (`Narrow`), each piece this many times the one before from the end.
const NARROW: f64 = 0.25;
const NARROW_STEP: f64 = 16;
/// Past where a weight hands over to the next the curve's speed falls as the square of the way:
/// the stretch is cut at so many times the last, until nothing of it is left.
const FALLING_STEP: f64 = 64;
const FALLEN: f64 = 1e16;
/// Changes of weight this many times apart or less in their way from a span's end are cut at
/// once; and the most places kept near one end: all a curve's, and as many of a net's, which is
/// refused where its rows' together are more.
const SAME_PLACE: f64 = 2;
const MAX_PLACES = nurbs.MAX_CHANGES;
/// How many times a curve's stretch is halved for where it turns round or stands still: the
/// piece it does so in is a millionth of the stretch, and what a rule misses there as little.
const SMALLEST = 20;
/// No conic is taken as narrower than this: past it the ends are corners to rounding.
const NARROWEST: f64 = 1e-9;
/// The places along an edge without an image that say which turn of a periodic surface it is on.
const GUIDES = 16;
/// How many times a projection's own nearness guides may lie off one line and be on it.
const SAME_LINE: f64 = 4;
/// How many times thinner than along any axis a shell must be along another direction for that
/// one to be taken (in squares): an axis rounds nothing.
const MUCH_THINNER: f64 = 100;
/// Under this share of the points' whole spread, theirs along a direction is rounding.
const SPREAD_ROUNDING: f64 = 64 * std.math.floatEps(f64);
/// Over a turn's half angle below this `segmentMoment` takes its series.
const MOMENT_SERIES_BELOW: f64 = 0.7;
const MOMENT_TERMS = 9;

/// One shell's integrals: the volume it encloses (signed by its faces' outward sense:
/// negative for a void's), its area, and how far each may be off (the module's estimate): what
/// the quadrature's rules still differed by and the coordinates' rounding.
pub const Integrals = struct {
    volume: f64 = 0,
    area: f64 = 0,
    volume_error: f64 = 0,
    area_error: f64 = 0,
};

/// Shell `s` of `body`'s integrals. `error.LimitExceeded`, the face that ran out of halvings or
/// the shell named, where they are not as near as the module promises.
pub fn shell(body: *const Body, s: types.ShellIndex, options: diagnostics.Options, diag: *Diagnostics) Error!Integrals {
    const total = try sums(body, s, options, diag);
    if (total.miss(body, s)) |f| return diag.fail(error.LimitExceeded, f);
    return total.integrals();
}

/// Which way round a closed shell is wound, by the volume it encloses, signed by its faces'
/// outward sense: `inward` for a void's, a cavity's faces facing into it.
pub const Sense = union(enum) {
    outward: f64,
    inward: f64,
    /// Measured as near as the module promises, and nothing to its own error. Its area, 0 where
    /// that is nothing to its error too: a lamina has some, a shell of spurs none.
    none: f64,
    /// Nothing to an error past the promise: which way round, the measure cannot say, and whoever
    /// asks must. The finding names what was not measured.
    unmeasured: diagnostics.Finding,
};

/// The sense of shell `s` of `body`: what tells a closed shell a void (`markVoids`) and one
/// wound inward (the checker). A volume past its error has a sign, however large the error.
pub fn shellSense(body: *const Body, s: types.ShellIndex, options: diagnostics.Options, diag: *Diagnostics) Error!Sense {
    const total = try sums(body, s, options, diag);
    const measured = total.integrals();
    if (@abs(measured.volume) > measured.volume_error) return if (measured.volume > 0) .{ .outward = measured.volume } else .{ .inward = measured.volume };
    if (total.miss(body, s)) |f| return .{ .unmeasured = f };
    return .{ .none = if (measured.area > measured.area_error) measured.area else 0 };
}

fn sums(body: *const Body, s: types.ShellIndex, options: diagnostics.Options, diag: *Diagnostics) Error!Totals {
    try options.checkCancel();
    const field = try Field.of(body, s, diag);
    var total: Totals = .{
        .field = field,
        .slack = SHARE * SLACK * body.tol.zone + SAME_ULPS * std.math.floatEps(f64) * field.reach,
        .budget = .{ .left = 0, .depth = @min(MAX_HALVINGS, options.limits.subdivision_depth) },
        .options = &options,
    };
    var scratch: Scratch = .{};
    defer scratch.deinit(body.allocator);
    var faces = traverse.Faces.init(body, s);
    while (faces.next() catch return corrupt(diag)) |f| {
        try options.checkCancel();
        total.begin(body, f);
        if (body.face(f).surface.kind == .plane) try planarFace(body, f, &total, diag) else try curvedFace(body, f, &total, &scratch, diag);
        // Set while a face was measured, which stopped there
        try options.checkCancel();
    }
    return total;
}

/// The running sums over a shell's faces.
const Totals = struct {
    field: Field,
    volume: Compensated = .{},
    area: Compensated = .{},
    volume_off: f64 = 0,
    area_off: f64 = 0,
    /// The length the coordinates' rounding changes the area along: the edges', each once a
    /// face it bounds, and the folds' of free-form faces (`foldLength`).
    length: f64 = 0,
    /// The folds' part of it, times the field: what that rounding changes the volume by.
    folded: f64 = 0,
    /// The length the quadrature may put a face off its place by: its share of the zone, and
    /// what the coordinates round by, which no rule sees through.
    slack: f64,
    /// What the rules of the face being measured may still work.
    budget: quadrature.Budget,
    options: ?*const diagnostics.Options = null,
    /// The face being measured, and how many rules it was given.
    face: types.FaceIndex = .none,
    given: u32 = 0,
    /// The first face that could not be measured, and by what: its rules did not agree within
    /// their budget, or met what is no number, or a turn could not be told.
    spent: ?diagnostics.Finding = null,

    fn integrals(self: *const Totals) Integrals {
        const ulp = std.math.floatEps(f64) * self.field.reach;
        const area = self.area.value();
        return .{
            .volume = self.volume.value(),
            .area = area,
            .volume_error = self.volume_off + ROUNDING_ULPS * ulp * @abs(area),
            .area_error = self.area_off + ROUNDING_ULPS * (ulp * self.length + std.math.floatEps(f64) * @abs(area)),
        };
    }

    /// Starts on face `f`, with a budget of its own.
    fn begin(self: *Totals, body: *const Body, f: types.FaceIndex) void {
        self.face = f;
        self.given = FACE_RULES +| rulesOf(body.geometry.surface(body.face(f).surface));
        self.budget = .{ .left = self.given, .depth = self.budget.depth };
    }

    /// The face being measured cannot be, by `measured` against `limit` of what `label` says.
    fn lose(self: *Totals, label: []const u8, measured: f64, limit: f64) void {
        if (self.spent == null) self.spent = .{ .code = .limit_exceeded, .entity = .of(.face, @backingInt(self.face)), .label = label, .measured = measured, .threshold = limit };
    }

    /// Counts folds of free-form geometry `long` together (`foldLength`).
    fn fold(self: *Totals, long: f64) void {
        self.length += long;
        self.folded += long * self.field.most;
    }

    /// What a free-form edge's spans add to the face's budget.
    fn allow(self: *Totals, curve: curves.Curve) void {
        if (curve != .nurbs) return;
        const more = SPAN_RULES *| std.math.lossyCast(u32, curve.nurbs.points.len);
        self.given +|= more;
        self.budget.left +|= more;
    }

    /// Where the measure is not as near as the module promises: the face whose rules ran out, or
    /// the shell, by how much it is off and what is promised. Not a number is not near.
    fn miss(self: *const Totals, body: *const Body, s: types.ShellIndex) ?diagnostics.Finding {
        if (self.spent) |f| return f;
        const ulp = std.math.floatEps(f64) * self.field.reach;
        const area = @abs(self.area.value());
        const promised = [2]f64{ (SLACK * body.tol.zone + REFUSED_ULPS * ulp) * area + REFUSED_ULPS * ulp * self.folded, AGREEMENT * area + REFUSED_ULPS * ulp * self.length };
        for ([2]f64{ self.volume_off, self.area_off }, promised) |off, most| {
            if (!(off <= most)) return .{ .code = .limit_exceeded, .entity = .of(.shell, @backingInt(s)), .label = "how near a measure comes", .measured = off, .threshold = most };
        }
        return null;
    }

    /// Whether the host has asked to stop, asked between all that takes long: nothing is left of
    /// the budget then, and `sums` says so when the face is given up.
    fn stopped(self: *Totals) bool {
        const options = self.options orelse return false;
        options.checkCancel() catch {
            self.budget.left = 0;
            return true;
        };
        return false;
    }

    /// The integral of `of` from `a` to `b` within what is left of the face's budget
    /// (`quadrature.integrate`): with nothing left, or stopped by the host, nothing is known.
    fn integrate(self: *Totals, comptime n: usize, of: anytype, a: f64, b: f64) quadrature.Result(n) {
        const out: quadrature.Result(n) = if (self.stopped() or self.budget.left == 0) .{ .off = @splat(std.math.inf(f64)) } else quadrature.integrate(n, of, a, b, &self.budget);
        if (!self.budget.spent and self.budget.left > 0) return out;
        for (out.off) |off| if (!std.math.isFinite(off) and self.budget.left > 1) {
            self.lose("the largest number in a face's measure", off, std.math.floatMax(f64));
            return out;
        };
        // One rule left is none: an interval's halves take two
        if (self.budget.left < 2) {
            self.lose("the rules of a face's measure", @floatFromInt(self.given), @floatFromInt(self.given));
        } else self.lose("the halvings of a face's measure", @floatFromInt(self.budget.depth), @floatFromInt(self.budget.depth));
        return out;
    }
};

/// What a face's budget is for its surface's knot spans.
fn rulesOf(surface: surfaces.Surface) u32 {
    const generator = switch (surface) {
        .extrusion => |e| e.curve,
        .revolution => |r| r.curve,
        .nurbs => |n| return @min(NET_RULES *| std.math.lossyCast(u32, n.points.len), MOST_NET_RULES),
        .plane, .cylinder, .cone, .sphere, .torus => return 0,
    };
    return if (generator == .nurbs) SPAN_RULES *| std.math.lossyCast(u32, generator.nurbs.points.len) else 0;
}

/// The field a shell's volume is the flux of, `height(p) · along`.
const Field = struct {
    centre: Vec3,
    /// The direction the shell is thinnest in, unit.
    along: Vec3,
    /// The size of the largest numbers its points are computed from.
    reach: f64,
    /// At least the field's largest value at the points it was taken from.
    most: f64,

    /// By the spread of the shell's corners and of points inside its curved edges: the axis of
    /// coordinates they spread least along, or the direction they do, where that is many times
    /// less. Any direction measures the same volume; the thinnest loses least to rounding.
    fn of(body: *const Body, s: types.ShellIndex, diag: *Diagnostics) Error!Field {
        var points: Spread = .{};
        const reach = try eachPoint(body, s, &points, diag);
        const along = points.thinnest();
        var out: Field = .{ .centre = points.middle(), .along = along, .reach = reach, .most = 0 };
        for (AXES) |axis| if (std.meta.eql(axis, along)) {
            out.most = points.across(along);
            return out;
        };
        // Askew, the box says nothing of how thin the shell is
        var highest: Highest = .{ .field = out };
        _ = try eachPoint(body, s, &highest, diag);
        out.most = highest.most;
        return out;
    }

    const Highest = struct {
        field: Field,
        most: f64 = 0,

        fn add(self: *Highest, p: Vec3) void {
            self.most = @max(self.most, @abs(self.field.height(p)));
        }
    };

    /// Adds the shell's corners and points inside its curved edges to `sink`; the size of the
    /// largest numbers its points are computed from.
    fn eachPoint(body: *const Body, s: types.ShellIndex, sink: anytype, diag: *Diagnostics) Error!f64 {
        var reach: f64 = 0;
        var faces = traverse.Faces.init(body, s);
        while (faces.next() catch return corrupt(diag)) |f| {
            const surface = body.face(f).surface;
            if (surface.kind != .plane) reach = @max(reach, body.geometry.surface(surface).computedAt());
            var loops = traverse.Loops.init(body, f);
            while (loops.next() catch return corrupt(diag)) |l| {
                var it = traverse.Coedges.init(body, l);
                while (it.next() catch return corrupt(diag)) |c| {
                    const p = body.point(body.coedgeStart(c));
                    reach = @max(reach, vec.length(p));
                    sink.add(p);
                    const e = body.edge(body.coedge(c).edge);
                    if (e.curve.kind == .line or e.flags.degenerate) continue;
                    const curve = body.geometry.curve(e.curve);
                    reach = @max(reach, curve.computedAt());
                    const inside: usize = if (curve == .nurbs) 3 else 1;
                    for (1..inside + 1) |k| sink.add(curve.eval(e.t0 + (e.t1 - e.t0) * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(inside + 1))));
                }
            }
        }
        return reach;
    }

    fn height(self: Field, p: Vec3) f64 {
        return vec.dot(vec.sub(p, self.centre), self.along);
    }
};

/// Points' first and second moments about the first of them.
const Spread = struct {
    first: Vec3 = vec.ZERO3,
    count: f64 = 0,
    sum: Vec3 = vec.ZERO3,
    /// `xx, yy, zz, xy, xz, yz`.
    squares: [6]f64 = @splat(0),
    box: geometry.Box3 = .empty,

    fn add(self: *Spread, p: Vec3) void {
        if (self.count == 0) self.first = p;
        self.count += 1;
        self.box.grow(p);
        const q = vec.sub(p, self.first);
        self.sum = vec.add(self.sum, q);
        for (&self.squares, [6]f64{ q[0] * q[0], q[1] * q[1], q[2] * q[2], q[0] * q[1], q[0] * q[2], q[1] * q[2] }) |*a, b| a.* += b;
    }

    fn middle(self: *const Spread) Vec3 {
        if (self.count == 0) return vec.ZERO3;
        return vec.addScaled(self.first, self.sum, 1 / self.count);
    }

    /// At least how far apart along `d` two of the points lie.
    fn across(self: *const Spread, d: Vec3) f64 {
        if (self.count == 0) return 0;
        const size = vec.sub(self.box.max, self.box.min);
        return @abs(size[0] * d[0]) + @abs(size[1] * d[1]) + @abs(size[2] * d[2]);
    }

    fn thinnest(self: *const Spread) Vec3 {
        if (self.count == 0) return vec.Z3;
        const m = vec.scale(self.sum, 1 / self.count);
        var c = self.squares;
        for (&c, [6]f64{ m[0] * m[0], m[1] * m[1], m[2] * m[2], m[0] * m[1], m[0] * m[2], m[1] * m[2] }) |*a, b| a.* = a.* / self.count - b;
        // The last of equals, so a cube is measured along z
        var axis: usize = 2;
        for ([_]usize{ 1, 0 }) |k| if (c[k] < c[axis]) {
            axis = k;
        };
        const least = c[axis];
        const whole = c[0] + c[1] + c[2];
        // As thin as the numbers show, or thin only where the moments mix (Gershgorin)
        const mixed = @abs(c[3]) + @abs(c[4]) + @abs(c[5]);
        if (least <= SPREAD_ROUNDING * whole or least - mixed > least / MUCH_THINNER) return AXES[axis];
        const own = solve.jacobiSymmetric3(&.{ c[0], c[3], c[4], c[3], c[1], c[5], c[4], c[5], c[2] }, std.math.floatEps(f64), 32);
        if (!(own.values[0] < least / MUCH_THINNER)) return AXES[axis];
        return vec.normalized(own.vectors[0]) orelse AXES[axis];
    }
};

const AXES = [3]Vec3{ vec.X3, vec.Y3, vec.Z3 };

/// A stretch of a parameter one rule is laid over, told by how far past `base` it lies: a knot
/// of the span `span` where the parameter is a spline's, so a place near a knot is known to a
/// share of its way from it (`nurbs.NearKnot`); 0 and no span for any other.
const Stretch = struct {
    base: f64 = 0,
    span: ?usize = null,
    from: f64,
    to: f64,

    fn near(self: Stretch, past: f64) ?nurbs.NearKnot {
        return .{ .span = self.span orelse return null, .base = self.base, .past = past };
    }
};

/// Where a conic seen along a direction turns round: `at` and every half turn from it, within
/// about `width` in angle. Seen edge on, or flat of its own, it is nearly a line run to and fro,
/// and its speed a corner there rounded off no wider than that.
const Narrow = struct {
    at: f64,
    width: f64,

    /// Of the conic whose derivative by its angle is `y cos − x sin`; null where it is wide. The
    /// speed's square is a constant and a cosine of twice the angle, and the product of its
    /// least and its most the square of `x × y`.
    fn of(x: Vec3, y: Vec3) ?Narrow {
        const xx = vec.dot(x, x);
        const yy = vec.dot(y, y);
        const mixed = vec.dot(x, y);
        const swing = std.math.hypot((yy - xx) / 2, mixed);
        const most = (xx + yy) / 2 + swing;
        if (!(most > 0)) return null;
        const width = vec.length(vec.cross(x, y)) / most;
        if (width >= NARROW) return null;
        return .{ .at = (std.math.pi - trig.atan2(mixed, (yy - xx) / 2)) / 2, .width = @max(width, NARROWEST) };
    }

    /// `of` for `curve`, seen along the unit `along` where one is given; null for no conic.
    fn seen(curve: curves.Curve, along: ?Vec3) ?Narrow {
        const x, const y = switch (curve) {
            .line, .nurbs => return null,
            .circle => |c| .{ vec.scale(c.x, c.r), vec.scale(c.y, c.r) },
            .ellipse => |e| .{ vec.scale(e.x, e.a), vec.scale(e.y, e.b) },
        };
        const d = along orelse return of(x, y);
        return of(vec.addScaled(x, d, -vec.dot(x, d)), vec.addScaled(y, d, -vec.dot(y, d)));
    }
};

/// The stretches a parameter is integrated over, ascending from `at` to `to`: smooth inside,
/// and cut where they are known to be sharp, since no rule sees a peak between its nodes. Each is
/// worked out as it is asked for: how many a span is cut into has no bound to keep them in.
const Pieces = struct {
    kind: Kind,
    at: f64,
    to: f64,
    /// A spline's next span.
    span: usize = 0,
    /// The part of the parameter being cut at its known places, and its other half where a span
    /// is told from both its ends.
    part: ?Part = null,
    other: ?Part = null,
    /// A curve's stretch between two of those places being halved until it runs on.
    halved: ?Halved = null,
    /// More places than one end keeps (`Places`): some were not cut at.
    crowded: bool = false,

    const Kind = union(enum) {
        /// Smooth all along: a line's.
        whole,
        /// An angle's: at most a quarter turn each.
        turn: ?Narrow,
        /// A spline's, seen along a unit direction where one is given.
        curve: struct { of: nurbs.Curve, along: ?Vec3 = null },
        /// A NURBS surface's `v`, over the control points along `u` from `first` to `last`.
        net: struct { of: nurbs.Surface, first: usize, last: usize, even: bool },
        /// A NURBS surface's `u` along one row, or whatever row where none is given.
        row: struct { of: nurbs.Surface, at: ?*const nurbs.Row, even: bool },
    };

    /// `curve`'s own parameter, its length or what lies on a side of it asked.
    fn of(curve: curves.Curve, from: f64, to: f64) Pieces {
        const kind: Kind = switch (curve) {
            .line => .whole,
            .circle, .ellipse => .{ .turn = Narrow.seen(curve, null) },
            .nurbs => |n| .{ .curve = .{ .of = n } },
        };
        return .{ .kind = kind, .at = @min(from, to), .to = @max(from, to) };
    }

    fn next(self: *Pieces) ?Stretch {
        while (true) {
            if (self.halved) |*h| {
                if (h.next(self.kind.curve.of, self.kind.curve.along)) |stretch| return stretch;
                self.halved = null;
            }
            if (self.part) |*part| {
                if (part.next()) |stretch| {
                    if (self.kind != .curve) return stretch;
                    self.halved = .{ .whole = stretch };
                    continue;
                }
                self.part = self.other;
                self.other = null;
                continue;
            }
            if (!(self.at < self.to)) return null;
            switch (self.kind) {
                .whole => {
                    self.part = .{ .rest = .{ .from = self.at, .to = self.to } };
                    self.at = self.to;
                },
                .turn => |narrow| self.quarter(narrow),
                .curve => |c| self.knotted(c.of.knots),
                .net => |s| self.knotted(s.of.knots_v),
                .row => |r| self.knotted(r.of.knots_u),
            }
        }
    }

    /// The next quarter turn at most, cut about the narrow ends inside it and near it.
    fn quarter(self: *Pieces, narrow: ?Narrow) void {
        const from = self.at;
        const left = quarters(from, self.to);
        const to = if (left == 1) self.to else from + (self.to - from) / @as(f64, @floatFromInt(left));
        self.at = to;
        self.part = .{ .rest = .{ .from = from, .to = to } };
        const n = narrow orelse return;
        // The end nearest the piece's middle: the next is a half turn on
        const middle = from + (to - from) / 2;
        self.part.?.cuts = .{ .about = .{ .at = n.at + std.math.pi * @round((middle - n.at) / std.math.pi), .width = n.width } };
    }

    /// The next knot span, cut where its weights change over, each half of such a one told from
    /// its own end.
    fn knotted(self: *Pieces, knots: []const f64) void {
        while (self.span + 1 < knots.len and !(knots[self.span + 1] > self.at)) self.span += 1;
        // Past the last knot by rounding there is nothing
        if (self.span + 1 >= knots.len) {
            self.at = self.to;
            return;
        }
        const low = knots[self.span];
        const high = knots[self.span + 1];
        const from = @max(self.at, low);
        const to = @min(self.to, high);
        self.at = to;
        var ends: [2]Places = .{ .{}, .{} };
        var some: [nurbs.MAX_CHANGES]nurbs.WeightChange = undefined;
        switch (self.kind) {
            .curve => |c| self.keep(&ends, some[0..c.of.weightChangesIn(self.span, &some)]),
            .net => |s| if (!s.even) for (s.first..s.last + 1) |i| {
                self.keep(&ends, some[0..s.of.weightChangesAt(i, self.span, &some)]);
            },
            .row => |r| if (!r.even) if (r.at) |row| {
                self.keep(&ends, some[0..row.weightChangesIn(self.span, &some)]);
            },
            .whole, .turn => unreachable,
        }
        if (ends[0].count + ends[1].count == 0) {
            self.part = .{ .rest = .{ .base = low, .span = self.span, .from = from - low, .to = to - low } };
            return;
        }
        const half = (high - low) / 2;
        ends[0].lay(high - low);
        ends[1].lay(high - low);
        self.part = .{ .rest = .{ .base = low, .span = self.span, .from = from - low, .to = @min(to - low, half) }, .cuts = .{ .past = ends[0] } };
        self.other = .{ .rest = .{ .base = high, .span = self.span, .from = @max(from - high, -half), .to = to - high }, .cuts = .{ .before = ends[1] } };
    }

    /// Adds `changes` to the places of a span's two `ends`.
    fn keep(self: *Pieces, ends: *[2]Places, changes: []const nurbs.WeightChange) void {
        for (changes) |c| if (!ends[@intFromBool(c.from_end)].keep(c.share)) {
            self.crowded = true;
        };
    }
};

/// A part of a parameter handed over from cut to cut.
const Part = struct {
    /// What is left of it.
    rest: Stretch,
    cuts: Cuts = .none,

    const Cuts = union(enum) {
        none,
        /// About a narrow end of a conic, and each `NARROW_STEP` times as far on either side.
        about: Narrow,
        /// Past a span's start, or before its end, at the places there and on from each.
        past: Places,
        before: Places,
    };

    fn next(self: *Part) ?Stretch {
        var out = self.rest;
        if (!(out.from < out.to)) return null;
        const cut = switch (self.cuts) {
            .none => out.to,
            .about => |n| about(n, out.from),
            .past => |places| places.after(out.from),
            .before => |places| -places.under(-out.from),
        };
        out.to = @min(out.to, cut);
        self.rest.from = out.to;
        return out;
    }

    /// The first cut about `n` past `from`.
    fn about(n: Narrow, from: f64) f64 {
        var out = if (n.at > from) n.at else std.math.inf(f64);
        var width = n.width;
        while (width < QUARTER / 2) : (width *= NARROW_STEP) {
            for ([2]f64{ n.at - width, n.at + width }) |cut| if (cut > from) {
                out = @min(out, cut);
            };
        }
        return out;
    }
};

/// A curve's stretch halved wherever a half of it does not run on (`nurbs.Curve.runsOn`), so that
/// each piece lies as far from where the curve turns round or stands still, in it or past its
/// ends, as it is long; down to `SMALLEST` of the whole, which holds the square of that share of
/// its length where the curve stands still in it, whatever a rule makes of it.
const Halved = struct {
    whole: Stretch,
    /// The next piece: the `index`th of the `2^level` parts.
    level: u6 = 0,
    index: u64 = 0,

    fn next(self: *Halved, curve: nurbs.Curve, along: ?Vec3) ?Stretch {
        if (self.index >> self.level != 0) return null;
        var out = self.piece();
        while (self.level < SMALLEST and !curve.runsOn(out.near(out.from).?, out.near(out.to).?, along)) {
            self.level += 1;
            self.index *= 2;
            out = self.piece();
        }
        self.index += 1;
        while (self.level > 0 and self.index % 2 == 0) {
            self.level -= 1;
            self.index /= 2;
        }
        return out;
    }

    fn piece(self: *const Halved) Stretch {
        var out = self.whole;
        out.from = self.place(self.index);
        out.to = self.place(self.index + 1);
        return out;
    }

    fn place(self: *const Halved, index: u64) f64 {
        if (index >> self.level != 0) return self.whole.to;
        return self.whole.from + (self.whole.to - self.whole.from) * std.math.ldexp(@as(f64, @floatFromInt(index)), -@as(i32, self.level));
    }
};

/// Where weights change over (`nurbs.WeightChange`) near one end of a span, as shares of it:
/// those of many rows of a surface together, one for all that lie within `SAME_PLACE` times.
const Places = struct {
    at: [MAX_PLACES]f64 = undefined,
    count: usize = 0,

    /// Adds `share`; false where there is no room for it.
    fn keep(self: *Places, share: f64) bool {
        for (self.at[0..self.count]) |s| if (@max(s, share) <= SAME_PLACE * @min(s, share)) return true;
        if (self.count == MAX_PLACES) return false;
        self.at[self.count] = share;
        self.count += 1;
        return true;
    }

    /// The shares made lengths from the end of a span `run` long, the nearest first.
    fn lay(self: *Places, run: f64) void {
        const all = self.at[0..self.count];
        for (all) |*s| s.* *= run;
        std.mem.sort(f64, all, {}, std.sort.asc(f64));
    }

    /// The first cut farther from the end than `from`: a place, or one of `FALLING_STEP` times a
    /// place's own way on from it, up to the next.
    fn after(self: *const Places, from: f64) f64 {
        for (self.at[0..self.count], 0..) |place, i| {
            const end = if (i + 1 < self.count) self.at[i + 1] else std.math.inf(f64);
            if (!(end > from)) continue;
            var cut = place;
            while (cut < end and cut <= place * FALLEN) : (cut *= FALLING_STEP) if (cut > from) return cut;
            return end;
        }
        return std.math.inf(f64);
    }

    /// The last cut nearer the end than `from`; 0, the end, where none is.
    fn under(self: *const Places, from: f64) f64 {
        var out: f64 = 0;
        while (true) {
            const cut = self.after(out);
            if (!(cut < from)) return out;
            out = cut;
        }
    }
};

/// A curve read along its parameter, and what one rounding changes of what is read.
const Reader = struct {
    curve: curves.Curve,
    /// One rounding of a point, and of a derivative by an angle.
    point_off: f64,
    turn_off: f64,

    const Reading = struct { p: Vec3, d1: Vec3, p_off: f64, d1_off: f64 };

    fn init(curve: curves.Curve) Reader {
        const size: f64 = switch (curve) {
            .line => 1,
            .circle => |c| c.r,
            .ellipse => |e| @max(e.a, e.b),
            .nurbs => 0,
        };
        return .{ .curve = curve, .point_off = std.math.floatEps(f64) * curve.computedAt(), .turn_off = std.math.floatEps(f64) * size };
    }

    /// At `past` in `stretch` of the curve's own parameter.
    fn at(self: *const Reader, stretch: Stretch, past: f64) Reading {
        return if (stretch.near(past)) |place| self.read(place) else self.on(stretch.base + past);
    }

    /// At the parameter `t`.
    fn on(self: *const Reader, t: f64) Reading {
        if (self.curve == .nurbs) {
            const n = self.curve.nurbs;
            const inside = std.math.clamp(t, n.domain().t0, n.domain().t1);
            return self.read(.{ .span = nurbs.findSpan(n.points.len - 1, n.degree, inside, n.knots), .base = inside, .past = 0 });
        }
        const s = self.curve.sample(t);
        return .{ .p = s.p, .d1 = s.d1, .p_off = self.point_off + std.math.floatEps(f64) * @abs(t) * @as(f64, if (self.curve == .line) 1 else 0), .d1_off = self.turn_off };
    }

    fn read(self: *const Reader, place: nurbs.NearKnot) Reading {
        const s = self.curve.nurbs.sampleNear(place);
        return .{ .p = s.p, .d1 = s.d1, .p_off = self.point_off, .d1_off = 2 * s.swing * self.point_off };
    }
};

// ---------------------------------------------------------------------------------------
// Planar faces

/// A planar face: the region of its plane its loops bound (their projection), with the
/// ribbons from each piece of a loop down to that projection. A boolean's result is
/// geometry by provenance (D28): each face on its source's plane, each edge on its
/// source's line, its ends at a merged vertex's foot on that line. So a loop's consecutive
/// curves may end a little apart at a vertex with a gap (the step from one's end to the
/// next one's start is part of the loop), and an edge of one operand lying on a face of the
/// other within the tolerance is that edge's line, off the face's plane by its distance.
/// The region and the ribbons together meet the next face's along every edge. Where every
/// edge lies in the plane (any face built, not merged), the ribbons are nothing.
fn planarFace(body: *const Body, f: types.FaceIndex, total: *Totals, diag: *Diagnostics) Error!void {
    const face = body.face(f);
    const plane = body.geometry.planes.items[face.surface.index];
    var walk: ?PlaneWalk = null;
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        // Where the loop's first curve starts and the last one so far ended, the coedges' way
        var first: ?Vec3 = null;
        var last: Vec3 = undefined;
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            const coedge = body.coedge(c);
            const e = body.edge(coedge.edge);
            const curve = body.geometry.curve(e.curve);
            const from: f64 = if (coedge.same_sense) e.t0 else e.t1;
            const to: f64 = if (coedge.same_sense) e.t1 else e.t0;
            const a = curve.eval(from);
            const b = curve.eval(to);
            if (walk == null) walk = PlaneWalk.init(plane.frame.origin, plane.outward(face.same_sense), a, total);
            const on = &walk.?;
            if (first == null) first = a else on.straight(last, a);
            if (curve == .line) on.straight(a, b) else on.curved(curve, from, to, a, b);
            last = b;
        }
        if (first) |p| walk.?.straight(last, p);
    }
    if (walk) |*w| {
        if (w.lifted > 0) try curvedRibbons(body, f, w, diag);
        w.finish();
    }
}

/// The ribbons down from the curved edges of planar face `f` that lie off its plane, once
/// `walk` has the face's area: what their rules may leave is one share of it for them all.
fn curvedRibbons(body: *const Body, f: types.FaceIndex, walk: *PlaneWalk, diag: *Diagnostics) Error!void {
    const allowed = walk.total.slack * @abs(walk.area.value()) / @as(f64, @floatFromInt(walk.lifted));
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            const coedge = body.coedge(c);
            const e = body.edge(coedge.edge);
            if (e.curve.kind == .line) continue;
            const curve = body.geometry.curve(e.curve);
            if (walk.isLifted(curve)) walk.ribbon(curve, if (coedge.same_sense) e.t0 else e.t1, if (coedge.same_sense) e.t1 else e.t0, allowed);
        }
    }
}

/// The sums round one planar face.
const PlaneWalk = struct {
    total: *Totals,
    outward: Vec3,
    /// A point of the loops the triangles are taken from, and how far over the plane it lies.
    /// Every other height is taken from this one: the plane's own origin may be anywhere on it, and
    /// by an origin 4e6 off a circle's height over its cap was steps of 1e-10, no curve. A
    /// rounding in this one height is another plane, the face's and its ribbons' alike.
    corner: Vec3,
    lift: f64,
    /// How much of the field's direction is the face's normal, and what is left of it.
    up: f64,
    slope: Vec3,
    area: Compensated = .{},
    /// The area's moment about `corner` along `slope`.
    tilt: Compensated = .{},
    ribbons: f64 = 0,
    /// The curved edges off the plane by more than rounding, whose ribbons `curvedRibbons` adds.
    lifted: usize = 0,
    area_off: f64 = 0,
    volume_off: f64 = 0,

    fn init(origin: Vec3, outward: Vec3, corner: Vec3, total: *Totals) PlaneWalk {
        const up = vec.dot(total.field.along, outward);
        return .{ .total = total, .outward = outward, .corner = corner, .lift = vec.dot(vec.sub(corner, origin), outward), .up = up, .slope = vec.addScaled(total.field.along, outward, -up) };
    }

    /// How far `p` lies over the plane.
    fn over(self: *const PlaneWalk, p: Vec3) f64 {
        return vec.dot(vec.sub(p, self.corner), self.outward) + self.lift;
    }

    fn triangle(self: *PlaneWalk, a: Vec3, b: Vec3) void {
        const u = vec.sub(a, self.corner);
        const v = vec.sub(b, self.corner);
        const area = vec.dot(vec.cross(u, v), self.outward) / 2;
        self.area.add(area);
        self.tilt.add(area * vec.dot(vec.add(u, v), self.slope) / 3);
    }

    /// A straight piece from `a` to `b`: its triangle, and the ribbon down from it. Along it
    /// the height over the plane and the field are linear.
    fn straight(self: *PlaneWalk, a: Vec3, b: Vec3) void {
        self.triangle(a, b);
        self.total.length += vec.distance(a, b);
        const ha = self.over(a);
        const hb = self.over(b);
        if (ha == 0 and hb == 0) return;
        const fa = self.total.field.height(a) - ha * self.up / 2;
        const fb = self.total.field.height(b) - hb * self.up / 2;
        self.ribbons += vec.dot(self.total.field.along, vec.cross(self.outward, vec.sub(b, a))) * ((ha * fa + hb * fb) / 3 + (ha * fb + hb * fa) / 6);
    }

    /// A curved piece from `a` to `b`: its chord's triangle and what lies between the two.
    fn curved(self: *PlaneWalk, curve: curves.Curve, from: f64, to: f64, a: Vec3, b: Vec3) void {
        self.total.allow(curve);
        self.triangle(a, b);
        const part = bulgeWithin(curve, from, to, self.outward, self.total);
        self.area.add(part.area);
        self.tilt.add(vec.dot(part.moment, self.slope) + part.area * vec.dot(vec.sub(a, self.corner), self.slope));
        self.area_off += part.area_off;
        self.volume_off += @abs(self.up) * (part.moment_off * vec.length(self.slope) + part.area_off * @abs(vec.dot(vec.sub(a, self.corner), self.slope)));
        self.total.length += part.length;
        self.total.fold(part.folds);
        if (self.isLifted(curve)) self.lifted += 1;
    }

    /// Whether `curve` leaves the plane by more than rounding, and its ribbon is something.
    fn isLifted(self: *const PlaneWalk, curve: curves.Curve) bool {
        return self.off(curve) > SAME_ULPS * std.math.floatEps(f64) * self.total.field.reach;
    }

    /// The ribbon down from `curve` between two parameters, its rules held to `allowed` in all.
    fn ribbon(self: *PlaneWalk, curve: curves.Curve, from: f64, to: f64, allowed: f64) void {
        const reader: Reader = .init(curve);
        var pieces: Pieces = .of(curve, from, to);
        while (pieces.next()) |piece| {
            const r = self.total.integrate(1, PlaneRibbon{ .walk = self, .reader = &reader, .stretch = piece, .allowed_off = allowed * (piece.to - piece.from) / @abs(to - from) }, piece.from, piece.to);
            self.ribbons += if (from < to) r.value[0] else -r.value[0];
            self.volume_off += r.off[0];
        }
    }

    /// A bound on how far `curve` leaves the plane.
    fn off(self: *const PlaneWalk, curve: curves.Curve) f64 {
        return switch (curve) {
            .line => 0,
            .circle => |c| @abs(self.over(c.c)) + c.r * (@abs(vec.dot(c.x, self.outward)) + @abs(vec.dot(c.y, self.outward))),
            .ellipse => |e| @abs(self.over(e.c)) + e.a * @abs(vec.dot(e.x, self.outward)) + e.b * @abs(vec.dot(e.y, self.outward)),
            .nurbs => |n| worst: {
                var most: f64 = 0;
                for (n.points) |q| most = @max(most, @abs(self.over(vec.project4(q))));
                break :worst most;
            },
        };
    }

    fn finish(self: *PlaneWalk) void {
        const total = self.total;
        const area = self.area.value();
        // On the plane under the corner
        const level = total.field.height(self.corner) - self.over(self.corner) * self.up;
        total.area.add(area);
        total.volume.add(self.up * level * area);
        total.volume.add(self.up * self.tilt.value());
        total.volume.add(self.ribbons);
        total.area_off += self.area_off;
        total.volume_off += self.volume_off + @abs(self.up * level) * self.area_off;
    }
};

/// The flux through the ribbon from a curve down to its foot on a face's plane, by the
/// curve's parameter: the height over the plane times the field at its middle.
const PlaneRibbon = struct {
    walk: *const PlaneWalk,
    reader: *const Reader,
    stretch: Stretch,
    allowed_off: f64,

    pub fn at(self: PlaneRibbon, past: f64) quadrature.Value(1) {
        const field = self.walk.total.field;
        const s = self.reader.at(self.stretch, past);
        const over = self.walk.over(s.p);
        const middle = field.height(s.p) - over * self.walk.up / 2;
        const across = vec.dot(field.along, vec.cross(self.walk.outward, s.d1));
        return .{
            .value = .{over * middle * across},
            .rough = .{(@abs(over) + @abs(middle)) * s.p_off * @abs(across) + @abs(over * middle) * s.d1_off},
        };
    }
    pub fn allowed(self: PlaneRibbon, _: [1]f64) [1]f64 {
        return .{self.allowed_off};
    }
};

/// What lies between a curved edge and its chord, in the plane with a given normal.
pub const Bulge = struct {
    /// Positive on the right of the way from the edge's start to its end, seen from the normal's
    /// end: what the edge adds to the region on its left.
    area: f64 = 0,
    /// The area's moment about the edge's start.
    moment: Vec3 = vec.ZERO3,
    /// What the quadrature left (`quadrature.Result.off`), 0 for a closed form.
    area_off: f64 = 0,
    moment_off: f64 = 0,
    /// At least the edge's length, which only a bound is made of (`arcLength` measures it).
    length: f64 = 0,
    /// The length the rounding of a free-form edge's control points changes the area along
    /// (`foldLength`).
    folds: f64 = 0,
};

/// The bulge of `curve` run from `from` to `to` about the unit normal `n`, off by no more than
/// `slack` over its area for its moment. `error.LimitExceeded` as `shell`.
pub fn bulge(curve: curves.Curve, from: f64, to: f64, n: Vec3, slack: f64, diag: *Diagnostics) Error!Bulge {
    return bulgeOf(curve, from, to, n, slack) orelse diagnostics.limitExceeded(diag, "the halvings of an edge's measure", MAX_HALVINGS, MAX_HALVINGS);
}

/// `bulge`, null where it is refused.
pub fn bulgeOf(curve: curves.Curve, from: f64, to: f64, n: Vec3, slack: f64) ?Bulge {
    var total = alone(slack);
    const out = bulgeWithin(curve, from, to, n, &total);
    return if (total.spent != null) null else out;
}

/// The length of `curve` between `from` and `to`, to a relative `AGREEMENT`: closed for a line
/// and a circle, by quadrature for the others. Null where it is refused, as `bulge`.
pub fn arcLength(curve: curves.Curve, from: f64, to: f64) ?f64 {
    switch (curve) {
        .line => return @abs(to - from),
        .circle => |c| return c.r * @abs(to - from),
        .ellipse, .nurbs => {},
    }
    var total = alone(0);
    var sum: quadrature.Sum(1) = .{};
    const reader: Reader = .init(curve);
    var pieces: Pieces = .of(curve, from, to);
    while (pieces.next()) |piece| sum.add(total.integrate(1, Speed{ .reader = &reader, .stretch = piece }, piece.from, piece.to));
    return if (total.spent != null) null else sum.result().value[0];
}

/// The sums of an edge measured by itself.
fn alone(slack: f64) Totals {
    return .{ .field = .{ .centre = vec.ZERO3, .along = vec.Z3, .reach = 0, .most = 0 }, .slack = slack, .budget = .{ .left = std.math.maxInt(u32), .depth = MAX_HALVINGS } };
}

const Speed = struct {
    reader: *const Reader,
    stretch: Stretch,

    pub fn at(self: Speed, past: f64) quadrature.Value(1) {
        const s = self.reader.at(self.stretch, past);
        return .{ .value = .{vec.length(s.d1)}, .rough = .{s.d1_off} };
    }
    pub fn allowed(_: Speed, size: [1]f64) [1]f64 {
        return .{SHARE * AGREEMENT * size[0]};
    }
};

/// `bulge`, a limit reached noted in `total`: closed for a circle's and an ellipse's arc, twice
/// the area `ab(φ − sin φ)` (`curves.segmentTerm`) and its moment about the chord's middle
/// `ab·segmentMoment(φ/2)` along the arc's middle. By the arc's centre the terms are of the
/// radius squared and cancel down to a shallow arc's cube: a cap of radius 4.9e6 and height
/// 2.5e-5 measured 1.089e-3 for 5.217e-4 (find ll). By quadrature for a free-form curve,
/// `½∮ q × dq` and `⅓∮ q (q × dq)`, `q` from the edge's start, about which a chord adds
/// nothing.
fn bulgeWithin(curve: curves.Curve, from: f64, to: f64, n: Vec3, total: *Totals) Bulge {
    const conic: curves.Ellipse = switch (curve) {
        .line => return .{},
        .circle => |c| .{ .c = c.c, .x = c.x, .y = c.y, .a = c.r, .b = c.r },
        .ellipse => |e| e,
        .nurbs => return freeBulge(curve, from, to, n, total),
    };
    const sweep = to - from;
    const square = vec.dot(conic.normal(), n) * conic.a * conic.b;
    const middle = from + sweep / 2;
    const out = vec.addScaled(vec.scale(conic.x, conic.a * @cos(middle)), conic.y, conic.b * @sin(middle));
    const start = conic.eval(from);
    const half_chord = vec.scale(vec.sub(conic.eval(to), start), 0.5);
    const area = square * curves.segmentTerm(sweep) / 2;
    return .{
        .area = area,
        .moment = vec.addScaled(vec.scale(half_chord, area), out, square * segmentMoment(sweep / 2)),
        .length = @max(conic.a, conic.b) * @abs(sweep),
    };
}

fn freeBulge(curve: curves.Curve, from: f64, to: f64, n: Vec3, total: *Totals) Bulge {
    const way: f64 = if (from < to) 1 else -1;
    var sum: quadrature.Sum(5) = .{};
    const reader: Reader = .init(curve);
    const start = reader.on(from).p;
    var pieces: Pieces = .of(curve, from, to);
    while (pieces.next()) |piece| sum.add(total.integrate(5, Swept{ .reader = &reader, .stretch = piece, .start = start, .n = n, .slack = total.slack }, piece.from, piece.to));
    const r = sum.result();
    var far: f64 = 0;
    for (curve.nurbs.points) |q| far = @max(far, vec.distance(vec.project4(q), start));
    return .{
        .area = way * r.value[0],
        .moment = vec.scale(r.value[1..4].*, way),
        .area_off = r.off[0],
        .moment_off = vec.length(r.off[1..4].*),
        .length = r.value[4],
        .folds = far * @as(f64, @floatFromInt(curve.nurbs.points.len)),
    };
}

/// What a point running along a curve sweeps seen from `start`: the area, its moment, and the
/// curve's length, which only a bound is made of.
const Swept = struct {
    reader: *const Reader,
    stretch: Stretch,
    start: Vec3,
    n: Vec3,
    slack: f64,

    pub fn at(self: Swept, past: f64) quadrature.Value(5) {
        const s = self.reader.at(self.stretch, past);
        const q = vec.sub(s.p, self.start);
        const twice = vec.dot(vec.cross(q, s.d1), self.n);
        const speed = vec.length(s.d1);
        const far = vec.length(q);
        const rough = s.p_off * speed + far * s.d1_off;
        const moment = (far * rough + s.p_off * @abs(twice)) / 3;
        return .{
            .value = .{ twice / 2, q[0] * twice / 3, q[1] * twice / 3, q[2] * twice / 3, speed },
            .rough = .{ rough / 2, moment, moment, moment, s.d1_off },
        };
    }
    pub fn allowed(self: Swept, size: [5]f64) [5]f64 {
        const moment = self.slack * size[0];
        return .{ SHARE * AGREEMENT * size[0], moment, moment, moment, std.math.inf(f64) };
    }
};

/// The moment of a unit circle's segment about its chord's middle, `x` half its sweep:
/// `sin x − sin³x/3 − x cos x`, by its series where the terms cancel down to `2x⁵/15`.
pub fn segmentMoment(x: f64) f64 {
    if (@abs(x) >= MOMENT_SERIES_BELOW) {
        const s = @sin(x);
        return s - s * s * s / 3 - x * @cos(x);
    }
    var sum: f64 = 0;
    var k: usize = MOMENT_TERMS;
    while (k > 0) {
        k -= 1;
        sum = sum * x * x + MOMENT_SERIES[k];
    }
    return x * x * x * x * x * sum;
}

/// The coefficients of `x⁵, x⁷, …` of `¾ sin x + sin 3x / 12 − x cos x`, the same function.
const MOMENT_SERIES: [MOMENT_TERMS]f64 = blk: {
    var out: [MOMENT_TERMS]f64 = undefined;
    for (&out, 0..) |*c, i| {
        const n: comptime_int = 2 * i + 5;
        var factorial: comptime_float = 1;
        var power: comptime_float = 1;
        for (1..n + 1) |k| {
            factorial *= k;
            power *= 3;
        }
        const sign: comptime_float = if (i % 2 == 0) 1 else -1;
        c.* = sign * (0.75 + power / 12.0 - @as(comptime_float, n)) / factorial;
    }
    break :blk out;
};

// ---------------------------------------------------------------------------------------
// Curved faces

/// Memory a curved face's walk uses again and again.
const Scratch = struct {
    sides: std.ArrayList(Side) = .empty,
    cuts: std.ArrayList(f64) = .empty,
    /// A NURBS surface's row at the place its strip is measured at.
    row: std.ArrayList([2]vec.Vec4) = .empty,

    fn deinit(self: *Scratch, allocator: std.mem.Allocator) void {
        self.sides.deinit(allocator);
        self.cuts.deinit(allocator);
        self.row.deinit(allocator);
    }

    /// The places of `[0, 1]` to cut at, in order, from 0 to 1.
    fn ordered(self: *Scratch, allocator: std.mem.Allocator) Error![]const f64 {
        try self.cuts.append(allocator, 0);
        try self.cuts.append(allocator, 1);
        std.mem.sort(f64, self.cuts.items, {}, std.sort.asc(f64));
        return self.cuts.items;
    }

    /// `n` equal parts.
    fn even(self: *Scratch, allocator: std.mem.Allocator, n: usize) Error!void {
        for (1..@max(n, 1)) |k| try self.cuts.append(allocator, @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n)));
    }

    /// Where a parameter running from `from` to `to` passes `knots`.
    fn knots(self: *Scratch, allocator: std.mem.Allocator, all: []const f64, from: f64, to: f64) Error!void {
        for (all, 0..) |k, i| {
            if (i > 0 and k == all[i - 1]) continue;
            if (k > @min(from, to) and k < @max(from, to)) try self.cuts.append(allocator, (k - from) / (to - from));
        }
    }

    /// Where a parameter of `curve` running from `from` to `to` passes from one smooth piece
    /// to the next.
    fn pieces(self: *Scratch, allocator: std.mem.Allocator, curve: curves.Curve, from: f64, to: f64) Error!void {
        switch (curve) {
            .line => {},
            .circle, .ellipse => try self.even(allocator, quarters(from, to)),
            .nurbs => |n| try self.knots(allocator, n.knots, from, to),
        }
    }
};

/// How many pieces of at most a quarter turn an angle running from `from` to `to` is.
fn quarters(from: f64, to: f64) usize {
    return @max(1, std.math.lossyCast(usize, @ceil(@abs(to - from) / QUARTER - QUARTER_SLIP)));
}

/// A curved face: its area and its flux by the strips its UV region's boundary bounds
/// (Green's theorem), each side of the boundary adding what lies between the line of
/// constant `u` (an extrusion's `v`) through the first corner and itself. The loops run
/// counter-clockwise in UV when the face's outward normal is the surface's, so the strips'
/// sign is the flux's sign already, and the area's sign to undo. With the ribbons from the
/// region's rim on the surface out to the loop's edges (`Rim`), as a planar face's
/// (`planarFace`), so the shell's faces close whatever gap an edge has to its face.
fn curvedFace(body: *const Body, f: types.FaceIndex, total: *Totals, scratch: *Scratch, diag: *Diagnostics) Error!void {
    const face = body.face(f);
    const surface = body.geometry.surface(face.surface);
    var origin: ?Vec2 = null;
    var sum: quadrature.Sum(2) = .{};
    scratch.sides.clearRetainingCapacity();
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        const first = scratch.sides.items.len;
        try loopSides(body, l, surface, total.field.reach, &scratch.sides, diag);
        const sides = scratch.sides.items[first..];
        if (joinTurns(surface, sides, total)) |apart| return total.lose("how far round an edge without an image steps or ends", apart, QUARTER);
        if (total.stopped()) return;
        for (sides, 0..) |*side, i| side.b = sides[(i + 1) % sides.len].a;
        for (sides) |*side| {
            if (origin == null) origin = side.a;
            const along = side.forStrips(surface);
            sum.add(try stripsOf(body.allocator, surface, &along, origin.?, total, scratch));
        }
    }
    const strips = sum.result();
    const way: f64 = if (face.same_sense) 1 else -1;
    total.area.add(way * strips.value[0]);
    total.area_off += strips.off[0];
    total.volume.add(strips.value[1]);
    total.volume_off += strips.off[1];
    // One share of the face for all its ribbons
    const allowed = total.slack * @abs(strips.value[0]) / @as(f64, @floatFromInt(@max(scratch.sides.items.len, 1)));
    total.fold(foldLength(surface, @abs(strips.value[0])));
    for (scratch.sides.items) |*side| {
        if (side.edge.flags.degenerate) continue;
        total.length += side.length();
        if (onRim(surface, side, total.field.reach)) continue;
        try rimRibbon(body.allocator, surface, side, allowed, total, scratch);
    }
}

/// A side of a curved face's UV region: the loop's edge over its range, the way the loop runs,
/// and its image, the straight line from `a` to the next side's `a` where `straight`.
const Side = struct {
    edge: *const types.Edge,
    curve: curves.Curve,
    from: f64,
    to: f64,
    a: Vec2,
    b: Vec2,
    /// The image where it is no straight line; null for an edge that has none, projected.
    image: ?pcurves.PCurve,
    straight: bool,
    /// How near a projection is asked for: a rounding of the coordinates.
    near: f64,
    /// Where an edge without an image runs on a periodic surface, at even steps from its start
    /// to its end, no step half a period: which turn a point projected between two is on.
    guides: [GUIDES + 1]Vec2 = undefined,

    /// A place on the side, how it moves with the parameter asked by, and one rounding of both.
    const Place = struct {
        p: Vec2,
        d1: Vec2,
        p_off: Vec2,
        d1_off: Vec2 = vec.ZERO2,
        /// Where the surface's own parameter along the strips' ends is, by a knot.
        near: ?nurbs.NearKnot = null,
    };

    /// At `past` in `stretch`, of the surface's coordinate `own` for a straight side (which moves
    /// in it), of the share of the way along for any other.
    fn place(self: *const Side, surface: surfaces.Surface, own: usize, stretch: Stretch, past: f64) Place {
        const eps = std.math.floatEps(f64);
        if (!self.straight) return self.at(surface, stretch.base + past);
        const run = self.b[own] - self.a[own];
        const s = ((stretch.base - self.a[own]) + past) / run;
        const d = vec.sub2(self.b, self.a);
        var p = vec.add2(self.a, vec.scale2(d, s));
        p[own] = stretch.base + past;
        const other = 1 - own;
        var off: Vec2 = undefined;
        off[own] = eps * @abs(p[own]);
        off[other] = eps * @max(@abs(self.a[other]), @abs(self.b[other]));
        return .{ .p = p, .d1 = .{ d[0] / @abs(run), d[1] / @abs(run) }, .p_off = off, .near = stretch.near(past) };
    }

    /// Where the side is `s` of the way along, and how it moves with `s`.
    fn at(self: *const Side, surface: surfaces.Surface, s: f64) Place {
        const eps = std.math.floatEps(f64);
        if (self.straight) {
            const d = vec.sub2(self.b, self.a);
            return .{ .p = vec.add2(self.a, vec.scale2(d, s)), .d1 = d, .p_off = .{ eps * @max(@abs(self.a[0]), @abs(self.b[0])), eps * @max(@abs(self.a[1]), @abs(self.b[1])) } };
        }
        const run = self.to - self.from;
        const t = self.from + s * run;
        if (self.image) |image| {
            const p = image.sample(t);
            // A spline image's derivative is so many times its points' differences
            const rate: f64 = switch (image) {
                .line2, .circle2 => 1,
                .nurbs2 => |n| @floatFromInt(n.points.len * n.degree),
            };
            const off: Vec2 = .{ eps * @abs(p.p[0]), eps * @abs(p.p[1]) };
            return .{ .p = p.p, .d1 = vec.scale2(p.d1, run), .p_off = off, .d1_off = vec.scale2(off, rate) };
        }
        const e = self.curve.sample(t);
        const uv = self.foot(surface, e.p, s);
        const on = surface.sample(uv[0], uv[1]);
        // The edge's direction in the surface's own, by least squares
        const uu = vec.dot(on.du, on.du);
        const vv = vec.dot(on.dv, on.dv);
        const mixed = vec.dot(on.du, on.dv);
        const det = uu * vv - mixed * mixed;
        if (!(det > 0)) return .{ .p = uv, .d1 = vec.ZERO2, .p_off = vec.ZERO2 };
        const du = vec.dot(e.d1, on.du);
        const dv = vec.dot(e.d1, on.dv);
        const d1: Vec2 = .{ run * (du * vv - dv * mixed) / det, run * (dv * uu - du * mixed) / det };
        // A rounding of the coordinates across the surface's own lengths, and the edge's direction
        // turned by as much as the surface turns over that
        const wide: Vec2 = .{ @sqrt(vv / det), @sqrt(uu / det) };
        const off = vec.scale2(wide, self.near);
        const turn = SAME_ULPS * eps + (if (surface.isPeriodicU()) off[0] else 0) + (if (surface.isPeriodicV()) off[1] else 0);
        return .{ .p = uv, .d1 = d1, .p_off = off, .d1_off = vec.scale2(wide, turn * @abs(run) * vec.length(e.d1)) };
    }

    /// The place on the surface under the edge's point `p`, `s` of the way along: by the guides
    /// either side, on the turn they are on, and over a control net from between them, where a
    /// search of the whole net for every point asked took seconds.
    fn foot(self: *const Side, surface: surfaces.Surface, p: Vec3, s: f64) Vec2 {
        if (!isGuided(surface)) return surface.project(p, self.near, geometry.PROJECT_STEPS);
        const step = s * GUIDES;
        const k: usize = @min(GUIDES - 1, std.math.lossyCast(usize, @floor(step)));
        const from = self.guides[k];
        const between = vec.add2(from, vec.scale2(vec.sub2(self.guides[k + 1], from), step - @as(f64, @floatFromInt(k))));
        if (surface == .nurbs) return nurbs.refineSurfaceProjection(surface.nurbs, p, between, self.near, geometry.PROJECT_STEPS);
        return nearestTurn(surface, surface.project(p, self.near, geometry.PROJECT_STEPS), between);
    }

    /// The side for its strips: an edge without an image whose guides lie on one line of constant
    /// `u` or `v` to rounding is that line, whatever pace it runs at. Point by point its way is
    /// known no better than its places are, turned by the surface's own turning there: a torus's
    /// walls came out up to 15 times the promise off, and were refused.
    fn forStrips(self: *const Side, surface: surfaces.Surface) Side {
        var out = self.*;
        if (!self.guided() or !isGuided(surface)) return out;
        for (0..2) |k| {
            const level = self.guides[0][k];
            const on = for (self.guides) |uv| {
                const s = surface.sample(uv[0], uv[1]);
                if (!(@abs(uv[k] - level) * vec.length(if (k == 0) s.du else s.dv) <= SAME_LINE * self.near)) break false;
            } else true;
            if (!on) continue;
            out.straight = true;
            out.a = self.guides[0];
            out.b = self.guides[GUIDES];
            out.b[k] = level;
        }
        return out;
    }

    /// The edge's length: a straight one's, or at most a conic's or a spline's control polygon's.
    fn length(self: *const Side) f64 {
        return switch (self.curve) {
            .line => @abs(self.to - self.from),
            .circle => |c| c.r * @abs(self.to - self.from),
            .ellipse => |e| @max(e.a, e.b) * @abs(self.to - self.from),
            .nurbs => |n| polygonLength(n),
        };
    }

    /// Whether the image was worked out: from the edge's points, on a surface it is told a
    /// turn off.
    fn guided(self: *const Side) bool {
        return !self.straight and self.image == null;
    }
};

/// Whether an edge without an image needs its guides on `surface`: to know which turn it is on,
/// or to be found again without a search.
fn isGuided(surface: surfaces.Surface) bool {
    return surface.isPeriodicU() or surface.isPeriodicV() or surface == .nurbs;
}

/// `uv` moved by whole turns of a periodic surface to where it is nearest `to`.
fn nearestTurn(surface: surfaces.Surface, uv: Vec2, to: Vec2) Vec2 {
    var out = uv;
    if (surface.isPeriodicU()) out[0] -= geometry.TWO_PI * @round((uv[0] - to[0]) / geometry.TWO_PI);
    if (surface.isPeriodicV()) out[1] -= geometry.TWO_PI * @round((uv[1] - to[1]) / geometry.TWO_PI);
    return out;
}

/// Whether all of a turn of `surface` lies within `near` of `uv`: a sphere's pole, a cone's apex.
fn atPole(surface: surfaces.Surface, uv: Vec2, near: f64) bool {
    return surface.isPeriodicU() and vec.length(surface.sample(uv[0], uv[1]).du) <= SAME_LINE * near;
}

/// How far round `surface` two places lie apart where that is more than a quarter turn, so that
/// which turn the one is on does not say which the other is; null where they lie nearer.
fn turnsApart(surface: surfaces.Surface, a: Vec2, b: Vec2) ?f64 {
    const u = if (surface.isPeriodicU()) @abs(a[0] - b[0]) else 0;
    const v = if (surface.isPeriodicV()) @abs(a[1] - b[1]) else 0;
    return if (@max(u, v) <= QUARTER) null else @max(u, v);
}

/// Puts the edges of a loop that have no image on the turns of a periodic surface they run on:
/// each from the end of the one before, about the loop from one that has an image, and along
/// itself by steps. By the place an edge starts at alone, a half circle about a cylinder flipped
/// a turn between its middle and its end as a move rounded, and the face measured up to 1.6
/// times its area. Null, or how far apart two places lie where the turns cannot be told: a step
/// over a quarter turn, as past a pole, or a loop that does not come back to where it began.
fn joinTurns(surface: surfaces.Surface, sides: []Side, total: *Totals) ?f64 {
    if (!isGuided(surface)) return null;
    var guided = false;
    var first: ?usize = null;
    for (sides, 0..) |*side, i| {
        if (side.guided()) {
            guided = true;
            for (&side.guides, 0..) |*uv, k| {
                if (total.stopped()) return null;
                const t = side.from + (side.to - side.from) * @as(f64, @floatFromInt(k)) / GUIDES;
                uv.* = surface.project(side.curve.eval(t), side.near, geometry.PROJECT_STEPS);
            }
            // At a pole every `u` is one place: an end there is where the edge comes from
            if (atPole(surface, side.guides[0], side.near)) side.guides[0][0] = side.guides[1][0];
            if (atPole(surface, side.guides[GUIDES], side.near)) side.guides[GUIDES][0] = side.guides[GUIDES - 1][0];
            for (side.guides[1..], 1..) |*uv, k| {
                uv.* = nearestTurn(surface, uv.*, side.guides[k - 1]);
                if (turnsApart(surface, uv.*, side.guides[k - 1])) |apart| return apart;
            }
        } else if (first == null) first = i;
    }
    if (!guided or surface == .nurbs) return null;
    const start = first orelse 0;
    var end: Vec2 = undefined;
    for (0..sides.len + 1) |i| {
        const side = &sides[(start + i) % sides.len];
        if (side.guided()) {
            if (i > 0) {
                const began = nearestTurn(surface, side.guides[0], end);
                if (turnsApart(surface, began, end)) |apart| return apart;
                const move = vec.sub2(began, side.guides[0]);
                if (i == sides.len) return if (move[0] == 0 and move[1] == 0) null else @max(@abs(move[0]), @abs(move[1]));
                for (&side.guides) |*uv| uv.* = vec.add2(uv.*, move);
            }
            side.a = side.guides[0];
            end = side.guides[GUIDES];
        } else {
            // Its image says where it is
            if (i > 0 and sides[(start + i - 1) % sides.len].guided()) if (turnsApart(surface, side.a, end)) |apart| return apart;
            end = if (side.image) |image| image.eval(side.to) else side.b;
        }
    }
    return null;
}

/// The length of a spline's control polygon, at least the spline's own.
fn polygonLength(n: nurbs.Curve) f64 {
    var sum: f64 = 0;
    for (n.points[0 .. n.points.len - 1], n.points[1..]) |p, q| sum += vec.distance(vec.project4(p), vec.project4(q));
    return sum;
}

/// The length over which the rounding of a free-form surface's control points changes its area
/// `area`: each puts a fold of its own into it, across the whole sweep for a swept spline's,
/// across its own share for a NURBS surface's. 0 for a surface without control points.
fn foldLength(surface: surfaces.Surface, area: f64) f64 {
    const generator = switch (surface) {
        .extrusion => |e| e.curve,
        .revolution => |r| r.curve,
        .nurbs => |n| return @sqrt(area * @as(f64, @floatFromInt(n.points.len))),
        .plane, .cylinder, .cone, .sphere, .torus => return 0,
    };
    if (generator != .nurbs) return 0;
    const long = polygonLength(generator.nurbs);
    return if (long > 0) area / long * @as(f64, @floatFromInt(generator.nurbs.points.len)) else 0;
}

/// The sides of loop `l`, their ends (`b`) left for the caller.
fn loopSides(body: *const Body, l: types.LoopIndex, surface: surfaces.Surface, reach: f64, sides: *std.ArrayList(Side), diag: *Diagnostics) Error!void {
    const near = SAME_ULPS * std.math.floatEps(f64) * reach;
    var it = traverse.Coedges.init(body, l);
    while (it.next() catch return corrupt(diag)) |c| {
        const coedge = body.coedge(c);
        const e = body.edge(coedge.edge);
        const image: ?pcurves.PCurve = if (coedge.pcurve.isNone()) null else body.geometry.pcurve(coedge.pcurve);
        const from: f64 = if (coedge.same_sense) e.t0 else e.t1;
        const curve = body.geometry.curve(e.curve);
        const a = if (image) |i| i.eval(from) else surface.project(curve.eval(from), near, geometry.PROJECT_STEPS);
        try sides.append(body.allocator, .{
            .edge = e,
            .curve = curve,
            .from = from,
            .to = if (coedge.same_sense) e.t1 else e.t0,
            .a = a,
            .b = a,
            .image = image,
            .straight = if (image) |i| i == .line2 else false,
            .near = near,
        });
    }
}

/// The surface's coordinate a side's strips are summed along: an extrusion's `u`, any other's `v`.
fn ownOf(surface: surfaces.Surface) usize {
    return if (surface == .extrusion) 0 else 1;
}

/// The area and the flux between `side` and the line of constant `u` (an extrusion's `v`)
/// through `origin`, by the surface's own kind.
fn stripsOf(allocator: std.mem.Allocator, surface: surfaces.Surface, side: *const Side, origin: Vec2, total: *Totals, scratch: *Scratch) Error!quadrature.Result(2) {
    // Nothing where the side runs along the strips, or on the line they are taken from
    const own = ownOf(surface);
    if (side.straight and side.a[own] == side.b[own]) return .{};
    if (side.straight and side.a[1 - own] == origin[1 - own] and side.b[1 - own] == origin[1 - own]) return .{};
    if (!side.straight) total.allow(side.curve);
    switch (surface) {
        .plane => return .{},
        .extrusion => |e| {
            const strips: ExtrudedStrips = .{ .side = side, .surface = surface, .extrusion = e, .reader = .init(e.curve), .v_from = origin[1], .rise = vec.dot(e.d, total.field.along), .field = total.field, .slack = total.slack };
            return sumOver(2, allocator, strips, total, scratch);
        },
        .nurbs => |n| {
            try scratch.row.resize(allocator, n.count_u);
            var strips: FreeStrips = .{ .side = side, .surface = surface, .free = n, .u_from = origin[0], .u_to = null, .row = scratch.row.items, .even = n.evenWeights(), .off = std.math.floatEps(f64) * nurbs.largestPoint(n.points), .slack = total.slack, .total = total };
            var sum: quadrature.Sum(4) = .{};
            // Up to where the side comes nearest the line they are taken from the strips are one
            // knot span's after another, each halved only as it needs
            if (side.straight) {
                const from = origin[0];
                const ends = [2]f64{ side.a[0], side.b[0] };
                const near = if (@min(ends[0], ends[1]) >= from) @min(ends[0], ends[1]) else if (@max(ends[0], ends[1]) <= from) @max(ends[0], ends[1]) else from;
                var columns = strips.along(from, near, null);
                while (columns.next()) |column| {
                    const low = column.base + column.from;
                    const high = column.base + column.to;
                    strips.u_from = if (near > from) low else high;
                    strips.u_to = if (near > from) high else low;
                    strips.column = column.span.?;
                    sum.add(try sumOver(4, allocator, strips, total, scratch));
                }
                strips.u_from = near;
                strips.u_to = null;
                strips.column = null;
            }
            if (!side.straight or side.a[0] != side.b[0]) sum.add(try sumOver(4, allocator, strips, total, scratch));
            const r = sum.result();
            return .{ .value = r.value[0..2].*, .off = .{ r.off[0] + r.size[2], r.off[1] + r.size[3] }, .size = r.size[0..2].* };
        },
        .cylinder, .cone, .sphere, .torus, .revolution => {
            const strips: TurnedStrips = .{ .side = side, .surface = surface, .u_from = origin[0], .turned = .of(surface, total.field), .slack = total.slack };
            // Up a line at one angle both are polynomials of the third degree at most
            if ((surface == .cylinder or surface == .cone) and side.straight and side.a[0] == side.b[0]) {
                const whole: Stretch = .{ .from = @min(side.a[1], side.b[1]), .to = @max(side.a[1], side.b[1]) };
                const run = whole.to - whole.from;
                const ends = [2][2]f64{ strips.at(whole, whole.from).value, strips.at(whole, whole.to).value };
                const middle = strips.at(whole, whole.from + run / 2).value;
                var out: quadrature.Result(2) = .{};
                for (&out.value, ends[0], middle, ends[1]) |*x, a, m, b| x.* = run * (a + 4 * m + b) / 6;
                return out;
            }
            return sumOver(2, allocator, strips, total, scratch);
        },
    }
}

/// Strips over one stretch of their side.
fn Over(comptime Strips: type, comptime n: usize) type {
    return struct {
        strips: *const Strips,
        stretch: Stretch,

        pub fn at(self: @This(), past: f64) quadrature.Value(n) {
            return self.strips.at(self.stretch, past);
        }
        pub fn allowed(self: @This(), size: [n]f64) [n]f64 {
            return self.strips.allowed(size);
        }
    };
}

/// The strips summed along their side: a straight one's by the surface's own parameter, cut
/// where its generator is sharp and at quarter turns of the other; any other by the way along.
fn sumOver(comptime n: usize, allocator: std.mem.Allocator, strips: anytype, total: *Totals, scratch: *Scratch) Error!quadrature.Result(n) {
    const Strips = @TypeOf(strips);
    var sum: quadrature.Sum(n) = .{};
    const side: *const Side = strips.side;
    if (!side.straight) {
        const cuts = try sideCuts(allocator, strips.surface, side, scratch);
        for (cuts[0 .. cuts.len - 1], cuts[1..]) |a, b| if (a < b) sum.add(total.integrate(n, Over(Strips, n){ .strips = &strips, .stretch = .{ .from = a, .to = b } }, a, b));
        return sum.result();
    }
    const own = ownOf(strips.surface);
    const turned = @abs(side.b[1 - own] - side.a[1 - own]);
    const whole = @abs(side.b[own] - side.a[own]);
    var kind = ownKind(strips.surface);
    if (Strips == FreeStrips) if (strips.column) |span| {
        kind.net.first = span - strips.free.degree_u;
        kind.net.last = span;
    };
    var pieces: Pieces = .{ .kind = kind, .at = @min(side.a[own], side.b[own]), .to = @max(side.a[own], side.b[own]) };
    while (pieces.next()) |stretch| {
        if (pieces.crowded) {
            total.lose("the places the weights of a face's surface change over at", MAX_PLACES + 1, MAX_PLACES);
            break;
        }
        const run = stretch.to - stretch.from;
        const parts: usize = if (own == 1 and strips.surface.isPeriodicU()) quarters(0, turned * (run / whole)) else 1;
        for (0..parts) |k| {
            const a = stretch.from + run * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(parts));
            const b = if (k + 1 == parts) stretch.to else stretch.from + run * @as(f64, @floatFromInt(k + 1)) / @as(f64, @floatFromInt(parts));
            sum.add(total.integrate(n, Over(Strips, n){ .strips = &strips, .stretch = stretch }, a, b));
        }
    }
    return sum.result();
}

/// How the surface's own parameter is cut (`ownOf`): as its generator is seen, square to an
/// extrusion's direction, and whole about an axis.
fn ownKind(surface: surfaces.Surface) Pieces.Kind {
    const generator, const along: ?Vec3 = switch (surface) {
        .plane, .cylinder, .cone => return .whole,
        .sphere, .torus => return .{ .turn = null },
        .revolution => |r| .{ r.curve, null },
        .extrusion => |e| .{ e.curve, vec.normalized(e.d) },
        .nurbs => |n| return .{ .net = .{ .of = n, .first = 0, .last = n.count_u - 1, .even = n.evenWeights() } },
    };
    return switch (generator) {
        .line => .whole,
        .circle, .ellipse => .{ .turn = Narrow.seen(generator, along) },
        .nurbs => |n| .{ .curve = .{ .of = n, .along = along } },
    };
}

/// Where a side is cut by the share of the way along it: at its own knots and quarter turns, a
/// straight one at the surface's.
fn sideCuts(allocator: std.mem.Allocator, surface: surfaces.Surface, side: *const Side, scratch: *Scratch) Error![]const f64 {
    scratch.cuts.clearRetainingCapacity();
    if (!side.straight) {
        // The surface's knots fall where halving finds them
        if (side.image) |image| switch (image) {
            .line2 => {},
            .circle2 => try scratch.even(allocator, quarters(side.from, side.to)),
            .nurbs2 => |n| try scratch.knots(allocator, n.knots, side.from, side.to),
        } else try scratch.pieces(allocator, side.curve, side.from, side.to);
        return scratch.ordered(allocator);
    }
    const a = side.a;
    const b = side.b;
    switch (surface) {
        .plane => {},
        .cylinder, .cone => try scratch.even(allocator, quarters(a[0], b[0])),
        .sphere, .torus => {
            try scratch.even(allocator, quarters(a[0], b[0]));
            try scratch.even(allocator, quarters(a[1], b[1]));
        },
        .revolution => |r| {
            try scratch.even(allocator, quarters(a[0], b[0]));
            try scratch.pieces(allocator, r.curve, a[1], b[1]);
        },
        .extrusion => |e| try scratch.pieces(allocator, e.curve, a[0], b[0]),
        .nurbs => |n| {
            try scratch.knots(allocator, n.knots_u, a[0], b[0]);
            try scratch.knots(allocator, n.knots_v, a[1], b[1]);
        },
    }
    return scratch.ordered(allocator);
}

/// What the rules may differ by on a piece of a face, `size` its area and its flux.
fn allowedOn(slack: f64, size: [2]f64) [2]f64 {
    return .{ SHARE * AGREEMENT * size[0], slack * size[0] };
}

/// A surface of revolution under the field: a cylinder, a cone, a sphere, a torus, or a
/// generator turned about an axis.
const Turned = struct {
    surface: surfaces.Surface,
    /// The field's direction in the surface's frame, and the field at the frame's origin.
    along: Vec3,
    base: f64,
    /// A revolution's generator, and one rounding of a point and of a derivative of any other.
    reader: ?Reader,
    off: f64,
    /// Whether `du × dv` in the frame's coordinates is the world's (−1 in a mirrored frame).
    handed: f64,

    /// One rounding of the field's height.
    reach: f64,

    fn of(surface: surfaces.Surface, field: Field) Turned {
        const frame = switch (surface) {
            inline .cylinder, .cone, .sphere, .torus, .revolution => |s| s.frame,
            .plane, .extrusion, .nurbs => unreachable,
        };
        return .{
            .surface = surface,
            .along = frame.toLocalDir(field.along),
            .base = field.height(frame.origin),
            .handed = frame.sign(),
            .reader = if (surface == .revolution) .init(surface.revolution.curve) else null,
            .off = std.math.floatEps(f64) * switch (surface) {
                .cylinder => |s| s.r,
                .cone => |s| s.r,
                .sphere => |s| s.r,
                // A lens's centre lies past the axis, its major radius below 0
                .torus => |s| @abs(s.major) + s.minor,
                .revolution => 0,
                .plane, .extrusion, .nurbs => unreachable,
            },
            .reach = std.math.floatEps(f64) * field.reach,
        };
    }

    /// The generator at `v`, before any turn, and its derivative, in the frame's coordinates.
    fn generator(self: *const Turned, at: Side.Place) Reader.Reading {
        const p, const d = self.analytic(at.p[1]) orelse {
            const reader = &self.reader.?;
            const c = if (at.near) |near| reader.read(near) else reader.on(at.p[1]);
            const frame = self.surface.revolution.frame;
            return .{ .p = frame.toLocal(c.p), .d1 = frame.toLocalDir(c.d1), .p_off = c.p_off, .d1_off = c.d1_off };
        };
        const along = std.math.floatEps(f64) * @abs(at.p[1]) * vec.length(d);
        return .{ .p = p, .d1 = d, .p_off = self.off + along, .d1_off = std.math.floatEps(f64) * vec.length(d) };
    }

    /// `generator` where it is the surface's own circle or line.
    fn analytic(self: *const Turned, v: f64) ?[2]Vec3 {
        switch (self.surface) {
            .cylinder => |s| return .{ .{ s.r, 0, v }, vec.Z3 },
            .cone => |s| {
                const sa = @sin(s.half_angle);
                const ca = @cos(s.half_angle);
                return .{ .{ s.radiusAt(v), 0, v * ca }, .{ sa, 0, ca } };
            },
            .sphere => |s| {
                const x = s.r * @cos(v);
                const z = s.r * @sin(v);
                return .{ .{ x, 0, z }, .{ -z, 0, x } };
            },
            .torus => |s| {
                const x = s.minor * @cos(v);
                const z = s.minor * @sin(v);
                return .{ .{ s.major + x, 0, z }, .{ -z, 0, x } };
            },
            .revolution => return null,
            .plane, .extrusion, .nurbs => unreachable,
        }
    }

    /// `∫ |N| du` and `∫ h (d · N) du` over the turn from `u_from` to `u` at `v`. The normal's
    /// share off the axis lies along the point's own, so with `s` the field's share off the
    /// axis at the middle angle and `h = s + rise`, the field times the normal is
    /// `(s + rise)(z' s + flat)`, a constant, a cosine and its double. Its value at the middle
    /// angle times the turn, and what the cosines bow from that, in terms of the turn cubed:
    /// so a narrow strip far from the axis is not the difference of two large ones.
    fn strip(self: *const Turned, u_from: f64, at: Side.Place) quadrature.Value(2) {
        const read = self.generator(at);
        const p = read.p;
        const d = read.d1;
        const u = at.p[0];
        const turn = u - u_from;
        const c = @cos(u_from + turn / 2);
        const s = @sin(u_from + turn / 2);
        const square = p[0] * p[0] + p[1] * p[1];
        const flat = -(p[0] * d[0] + p[1] * d[1]);
        const across = self.along[0] * (p[0] * c - p[1] * s) + self.along[1] * (p[0] * s + p[1] * c);
        const rise = self.base + self.along[2] * p[2];
        const level = flat * self.along[2];
        const most = square * (self.along[0] * self.along[0] + self.along[1] * self.along[1]);
        const middle = (across + rise) * (d[2] * across + level);
        const flux = turn * middle + curves.segmentTerm(turn) * d[2] * (most / 2 - across * across) - 2 * curves.segmentTerm(turn / 2) * (level + d[2] * rise) * across;
        const wide = @sqrt(d[2] * d[2] * square + flat * flat);
        // At most this over the turn: far from the axis its parts are large and cancel
        const field = @abs(across + rise) + @sqrt(most) * @min(@abs(turn) / 2, 2);
        const area_off = @abs(turn) * (@sqrt(square) * read.d1_off + vec.length(d) * read.p_off) + (at.p_off[0] + std.math.floatEps(f64) * @abs(u_from)) * wide;
        return .{
            .value = .{ turn * wide, self.handed * flux },
            .rough = .{ area_off, area_off * field + @abs(turn) * wide * (self.reach + read.p_off) },
        };
    }
};

const TurnedStrips = struct {
    side: *const Side,
    surface: surfaces.Surface,
    u_from: f64,
    turned: Turned,
    slack: f64,

    fn at(self: *const TurnedStrips, stretch: Stretch, past: f64) quadrature.Value(2) {
        const uv = self.side.place(self.surface, 1, stretch, past);
        const strip = self.turned.strip(self.u_from, uv);
        const run = uv.d1[1];
        return .{
            .value = .{ strip.value[0] * run, strip.value[1] * run },
            .rough = .{ strip.rough[0] * @abs(run) + @abs(strip.value[0]) * uv.d1_off[1], strip.rough[1] * @abs(run) + @abs(strip.value[1]) * uv.d1_off[1] },
        };
    }
    fn allowed(self: *const TurnedStrips, size: [2]f64) [2]f64 {
        return allowedOn(self.slack, size);
    }
};

/// An extrusion's strips along its direction: over a point of the generator the normal is one
/// and the field linear.
const ExtrudedStrips = struct {
    side: *const Side,
    surface: surfaces.Surface,
    extrusion: surfaces.Extrusion,
    reader: Reader,
    v_from: f64,
    /// How much the field grows along the direction.
    rise: f64,
    field: Field,
    slack: f64,

    fn at(self: *const ExtrudedStrips, stretch: Stretch, past: f64) quadrature.Value(2) {
        const uv = self.side.place(self.surface, 0, stretch, past);
        const g = if (uv.near) |near| self.reader.read(near) else self.reader.on(uv.p[0]);
        const n = vec.cross(g.d1, self.extrusion.d);
        const wide = vec.length(n);
        const long = uv.p[1] - self.v_from;
        const field = self.field.height(g.p) + self.rise * (uv.p[1] + self.v_from) / 2;
        const run = -long * uv.d1[0];
        const area_off = @abs(uv.d1[0]) * ((uv.p_off[1] + std.math.floatEps(f64) * @abs(self.v_from)) * wide + @abs(long) * vec.length(self.extrusion.d) * g.d1_off) + @abs(long) * wide * uv.d1_off[0];
        return .{
            .value = .{ run * wide, run * field * vec.dot(n, self.field.along) },
            .rough = .{ area_off, area_off * @abs(field) + @abs(run) * wide * (g.p_off + std.math.floatEps(f64) * self.field.reach) },
        };
    }
    fn allowed(self: *const ExtrudedStrips, size: [2]f64) [2]f64 {
        return allowedOn(self.slack, size);
    }
};

/// A NURBS surface's strips across `u`, themselves by quadrature along one row of it (`nurbs.Row`):
/// the area, the flux, and what their rules were off by.
const FreeStrips = struct {
    side: *const Side,
    surface: surfaces.Surface,
    free: nurbs.Surface,
    u_from: f64,
    /// Where the strips end, one knot span's `column`; null where they end on the side.
    u_to: ?f64,
    column: ?usize = null,
    row: [][2]vec.Vec4,
    even: bool,
    /// One rounding of a control point.
    off: f64,
    slack: f64,
    total: *Totals,

    /// The pieces of the surface's `u` between two places, along `row` where one is given.
    fn along(self: *const FreeStrips, from: f64, to: f64, row: ?*const nurbs.Row) Pieces {
        return .{ .kind = .{ .row = .{ .of = self.free, .at = row, .even = self.even } }, .at = @min(from, to), .to = @max(from, to) };
    }

    fn at(self: *const FreeStrips, stretch: Stretch, past: f64) quadrature.Value(4) {
        // Out of budget or stopped, there is no use for the rest
        if (self.total.budget.left == 0) return .{ .value = .{ 0, 0, std.math.inf(f64), std.math.inf(f64) } };
        const uv = self.side.place(self.surface, 1, stretch, past);
        const u = self.u_to orelse uv.p[0];
        const at_v = uv.near orelse place: {
            const n = self.free;
            const inside = std.math.clamp(uv.p[1], n.domainV().t0, n.domainV().t1);
            break :place nurbs.NearKnot{ .span = nurbs.findSpan(n.count_v - 1, n.degree_v, inside, n.knots_v), .base = inside, .past = 0 };
        };
        const p: usize = self.free.degree_u;
        const first = if (self.column) |span| span - p else 0;
        const row = self.free.row(at_v, first, if (self.column != null) self.row[0 .. p + 1] else self.row);
        var line: FreeLine = .{ .row = row, .stretch = undefined, .field = self.total.field, .slack = self.total.slack, .off = self.off };
        var sum: quadrature.Sum(2) = .{};
        var pieces = self.along(self.u_from, u, &row);
        while (pieces.next()) |piece| {
            line.stretch = piece;
            sum.add(self.total.integrate(2, line, piece.from, piece.to));
        }
        const strip = sum.result();
        const run = if (self.u_from < u) uv.d1[1] else -uv.d1[1];
        const off = [2]f64{ @abs(run) * strip.off[0], @abs(run) * strip.off[1] };
        return .{ .value = .{ run * strip.value[0], run * strip.value[1], off[0], off[1] }, .rough = .{ off[0], off[1], 0, 0 } };
    }
    fn allowed(self: *const FreeStrips, size: [4]f64) [4]f64 {
        const face = allowedOn(self.slack, size[0..2].*);
        return .{ face[0], face[1], std.math.inf(f64), std.math.inf(f64) };
    }
};

const FreeLine = struct {
    row: nurbs.Row,
    stretch: Stretch,
    field: Field,
    slack: f64,
    off: f64,

    pub fn at(self: FreeLine, past: f64) quadrature.Value(2) {
        const on = self.row.sample(self.stretch.near(past).?);
        const n = vec.cross(on.du, on.dv);
        const wide = vec.length(n);
        const height = self.field.height(on.p);
        const area_off = 2 * self.off * (on.swing_u * vec.length(on.dv) + on.swing_v * vec.length(on.du));
        return .{
            .value = .{ wide, height * vec.dot(n, self.field.along) },
            .rough = .{ area_off, area_off * @abs(height) + wide * (self.off + std.math.floatEps(f64) * self.field.reach) },
        };
    }
    pub fn allowed(self: FreeLine, size: [2]f64) [2]f64 {
        return allowedOn(self.slack, size);
    }
};

/// Whether `side`'s edge runs along its image on the surface to rounding. A line's, a
/// circle's and an ellipse's gap to it is a constant and one turn of its parameter where the
/// image is a line of constant `u` or `v` run at the edge's own speed, as every maker's is:
/// none anywhere when none at three places. A spline's is none when it is its generator's copy,
/// control point for control point.
fn onRim(surface: surfaces.Surface, side: *const Side, reach: f64) bool {
    if (!side.straight or (side.a[0] != side.b[0] and side.a[1] != side.b[1])) return false;
    const same = SAME_ULPS * std.math.floatEps(f64) * reach;
    if (side.curve == .nurbs) return copyOnRim(surface, side, same);
    if (surface == .nurbs) return false;
    for ([_]f64{ 0, 0.5, 1 }) |s| {
        const uv = side.at(surface, s).p;
        const e = side.curve.eval(side.from + s * (side.to - side.from));
        if (vec.distance(e, surface.eval(uv[0], uv[1])) > same) return false;
    }
    return true;
}

/// `onRim` for a spline edge: whether it is the surface's generator moved or turned to the
/// side's place, at the generator's own parameter.
fn copyOnRim(surface: surfaces.Surface, side: *const Side, same: f64) bool {
    const generator, const own: usize = switch (surface) {
        .extrusion => |e| .{ e.curve, 0 },
        .revolution => |r| .{ r.curve, 1 },
        .plane, .cylinder, .cone, .sphere, .torus, .nurbs => return false,
    };
    if (generator != .nurbs) return false;
    const g = generator.nurbs;
    const e = side.curve.nurbs;
    if (g.degree != e.degree or !std.mem.eql(f64, g.knots, e.knots) or g.points.len != e.points.len) return false;
    // The image at the edge's own parameter, to the parameter's rounding
    const rounding = SAME_ULPS * std.math.floatEps(f64) * @max(@abs(side.from), @abs(side.to));
    if (@abs(side.a[own] - side.from) > rounding or @abs(side.b[own] - side.to) > rounding) return false;
    const place = side.a[1 - own];
    const c = @cos(place);
    const s = @sin(place);
    for (g.points, e.points) |p, q| {
        if (p[3] != q[3]) return false;
        const from = vec.project4(p);
        const moved = switch (surface) {
            .extrusion => |x| vec.addScaled(from, x.d, place),
            .revolution => |r| turned: {
                const l = r.frame.toLocal(from);
                break :turned r.frame.toWorld(.{ l[0] * c - l[1] * s, l[0] * s + l[1] * c, l[2] });
            },
            .plane, .cylinder, .cone, .sphere, .torus, .nurbs => unreachable,
        };
        if (vec.distance(moved, vec.project4(q)) > same) return false;
    }
    return true;
}

/// The flux through the ribbon from `side`'s image, lifted onto `surface`, out to its edge over
/// the same stretch, its rules held to `allowed` in all. The step between two edges' ends at a
/// vertex with a gap is left out, the gap squared.
fn rimRibbon(allocator: std.mem.Allocator, surface: surfaces.Surface, side: *const Side, allowed: f64, total: *Totals, scratch: *Scratch) Error!void {
    _ = try sideCuts(allocator, surface, side, scratch);
    if (side.straight) try scratch.pieces(allocator, side.curve, side.from, side.to);
    const cuts = try scratch.ordered(allocator);
    var rim: Rim = .{ .surface = surface, .side = side, .reader = .init(side.curve), .field = total.field, .allowed_off = undefined };
    var sum: quadrature.Sum(1) = .{};
    for (cuts[0 .. cuts.len - 1], cuts[1..]) |a, b| if (a < b) {
        rim.allowed_off = allowed * (b - a);
        sum.add(total.integrate(1, &rim, a, b));
    };
    const r = sum.result();
    total.volume.add(r.value[0]);
    total.volume_off += r.off[0];
}

/// The ribbon's flux by the way along the side: the field at the middle between the surface's
/// point and the edge's, across the way from the one to the other.
const Rim = struct {
    surface: surfaces.Surface,
    side: *const Side,
    reader: Reader,
    field: Field,
    allowed_off: f64,

    pub fn at(self: *const Rim, s: f64) quadrature.Value(1) {
        const run = self.side.to - self.side.from;
        const uv = self.side.at(self.surface, s);
        const on = self.surface.sample(uv.p[0], uv.p[1]);
        const e = self.reader.on(self.side.from + s * run);
        const twice = vec.addScaled(vec.addScaled(vec.scale(on.du, uv.d1[0]), on.dv, uv.d1[1]), e.d1, run);
        const middle = self.field.height(vec.scale(vec.add(on.p, e.p), 0.5));
        const gap = vec.sub(e.p, on.p);
        const eps = std.math.floatEps(f64);
        const long = vec.length(twice);
        return .{
            .value = .{middle * vec.dot(self.field.along, vec.cross(gap, twice)) / 2},
            .rough = .{@abs(middle) * (eps * self.field.reach * long + vec.length(gap) * (e.d1_off * @abs(run) + eps * long)) + eps * self.field.reach * vec.length(gap) * long},
        };
    }
    pub fn allowed(self: *const Rim, _: [1]f64) [1]f64 {
        return .{self.allowed_off};
    }
};

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
