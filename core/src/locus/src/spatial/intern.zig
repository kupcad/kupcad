//! Interning over a geometry arena (docs/architecture.md §5.1): points welded to the first
//! kept point within `zone` through a hashed grid, and lines, circles, planes, cylinders,
//! cones, spheres and tori to the first kept record that is the same geometry
//! (geometry/canonical.zig), each kind through a grid over its key point. "These two
//! faces lie on the same surface" is then an index compare. The swept kinds are one record
//! for one generator record and one direction or axis, bit for bit (a circle's arcs swept
//! askew; a curve's spans about an axis). Ellipses and NURBS are added as they come: they
//! are made once each, by construction.
//!
//! Every lookup visits a fixed set of cells and takes the least index, so the result is
//! the same whatever the hash map does; the post-condition "no two kept points within
//! zone" holds by construction. A candidate before the first that is the same, which is
//! the zone from the record to within rounding (`canonical.verdict`), is refused
//! (`AtTolerance`, D27): one computation would find it the same and another not.
//!
//! The first kept decides where sameness is over an extent (a line holding a piece's ends,
//! a plane a face's corners): one-sided, so the order of asking does. What a construction
//! knows together it decides together, once, by the set calls (`lineSet`, `planeSet`;
//! `intern_set.zig`, one rule for both): a sheet's straight pieces, an extrusion's lines and
//! side planes, a revolution's lines, a polyhedron's edges and triangles, a hull's faces
//! (each asking once with all its corners). The records a set decides are kept like any
//! other, and a later lookup of one at a time finds them; a set asks no record kept before
//! it (an extrusion asks its caps first, one at a time). Asked one at a time, the first
//! kept: points (welded within the zone; a construction's points are its input's, apart
//! past the zone, or the primitives' own), circles (but a sweep's copies of its sheet's,
//! `ownCircle`) and the curved surfaces (the same as a whole, no extent to hold; but a
//! revolution's sides, `ownSurface`), planes of exact geometry asking for no extent (a
//! sketch's plane, an extrusion's caps, a revolution's caps), the primitives' lines (their
//! edges' own, none near another), and the hull's edges (a follow-up: its loops are made face by face, after `straightThrough`
//! decided which points they pass).

const std = @import("std");
const vec = @import("../math/vec.zig");
const types = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const canonical = @import("../geometry/canonical.zig");
const Geometry = @import("../geometry/arena.zig").Geometry;
const Tolerance = @import("../tolerance.zig").Tolerance;
const grid = @import("grid.zig");
const intern_set = @import("intern_set.zig");
const SCALE_GUARD = @import("../diagnostics.zig").SCALE_GUARD;
const Vec3 = vec.Vec3;
const CurveRef = types.CurveRef;
const SurfaceRef = types.SurfaceRef;
const PointIndex = types.PointIndex;

pub const Error = error{
    OutOfMemory,
    TooMany,
    OutOfRange,
    /// A record the zone from a kept one to within rounding (`Interner.refused` says what
    /// was measured).
    AtTolerance,
};

/// A grid over one kind's key points, with the keys it indexes.
const KeyGrid = struct {
    welder: grid.PointWelder,
    keys: std.ArrayList(Vec3) = .empty,
    /// The records no lookup takes (`addOwn`), by index, ascending.
    own: std.ArrayList(u32) = .empty,

    fn init(radius: f64, margin: f64) KeyGrid {
        return .{ .welder = grid.PointWelder.initWithMargin(radius, margin) };
    }

    fn deinit(self: *KeyGrid, allocator: std.mem.Allocator) void {
        self.welder.deinit(allocator);
        self.keys.deinit(allocator);
        self.own.deinit(allocator);
    }

    /// Every kept index whose key is within `reach` of `key` and which a lookup may take, in
    /// ascending order, into `out`.
    fn candidates(self: *const KeyGrid, allocator: std.mem.Allocator, key: Vec3, reach: f64, out: *std.ArrayList(u32)) Error!void {
        try self.welder.near(allocator, self.keys.items, key, reach, out);
        leaveOut(out, self.own.items);
    }

    /// Room for `count` more keys: a set's records, added at once.
    fn ensureUnusedCapacity(self: *KeyGrid, allocator: std.mem.Allocator, count: usize) Error!void {
        try self.keys.ensureUnusedCapacity(allocator, count);
        try self.welder.ensureUnusedCapacity(allocator, count);
    }

    fn add(self: *KeyGrid, allocator: std.mem.Allocator, key: Vec3) Error!void {
        try self.keys.append(allocator, key);
        errdefer _ = self.keys.pop();
        try self.welder.add(allocator, self.keys.items, @intCast(self.keys.items.len - 1));
    }

    /// `add` for a record that is its asker's alone: no lookup takes it, nor is refused
    /// against it.
    fn addOwn(self: *KeyGrid, allocator: std.mem.Allocator, key: Vec3) Error!void {
        try self.own.ensureUnusedCapacity(allocator, 1);
        try self.add(allocator, key);
        self.own.appendAssumeCapacity(@intCast(self.keys.items.len - 1));
    }
};

/// A lookup's candidates without those of `own`, both ascending: records each its asker's
/// alone (a seam's, a sweep's).
fn leaveOut(found: *std.ArrayList(u32), own: []const u32) void {
    if (own.len == 0) return;
    var kept: usize = 0;
    for (found.items) |i| {
        if (std.sort.binarySearch(u32, own, i, order) != null) continue;
        found.items[kept] = i;
        kept += 1;
    }
    found.shrinkRetainingCapacity(kept);
}

fn order(i: u32, kept: u32) std.math.Order {
    return std.math.order(i, kept);
}

/// What a swept surface is made of: its generator's record, and the direction it is swept
/// along (`b` then zero) or the axis it is turned about, its origin and direction.
const SweptKey = struct { turned: bool, curve: u32, a: [3]u64, b: [3]u64 };

pub const Interner = struct {
    tol: Tolerance,
    points: grid.PointWelder,
    lines: KeyGrid,
    circles: KeyGrid,
    planes: KeyGrid,
    cylinders: KeyGrid,
    cones: KeyGrid,
    spheres: KeyGrid,
    tori: KeyGrid,
    swept: std.AutoHashMapUnmanaged(SweptKey, SurfaceRef) = .empty,
    scratch: std.ArrayList(u32) = .empty,
    /// The points no other is welded onto or refused against (`seam`), by index.
    seams: std.ArrayList(u32) = .empty,
    /// The point the lines', planes' and axes' keys are taken from (`canonical.lineKey`):
    /// the first point given, so it moves with the model and the keys are the model's size
    /// from it, whatever its distance from the origin.
    at: ?Vec3 = null,
    /// The largest size of any record given (`canonical.magnitude`): what a comparison's
    /// rounding is at most, so a lookup that reaches the zone and that rounding misses no
    /// candidate.
    largest: f64 = 0,
    /// What the last `AtTolerance` measured.
    refused: ?canonical.Comparison = null,

    /// An interner for an empty arena at `tol`: points weld within `zone`, records are
    /// looked up within `zone` of their key.
    pub fn init(tol: Tolerance) Interner {
        // How far past the zone a lookup may have to reach
        const margin = canonical.widestBand(tol);
        return .{
            .tol = tol,
            .points = grid.PointWelder.initWithMargin(tol.zone, margin),
            .lines = KeyGrid.init(tol.zone, margin),
            .circles = KeyGrid.init(tol.zone, margin),
            .planes = KeyGrid.init(tol.zone, margin),
            .cylinders = KeyGrid.init(tol.zone, margin),
            .cones = KeyGrid.init(tol.zone, margin),
            .spheres = KeyGrid.init(tol.zone, margin),
            .tori = KeyGrid.init(tol.zone, margin),
        };
    }

    pub fn deinit(self: *Interner, allocator: std.mem.Allocator) void {
        self.points.deinit(allocator);
        inline for (.{ "lines", "circles", "planes", "cylinders", "cones", "spheres", "tori" }) |name| @field(self, name).deinit(allocator);
        self.swept.deinit(allocator);
        self.scratch.deinit(allocator);
        self.seams.deinit(allocator);
        self.* = undefined;
    }

    /// The point keys are taken from, `p` when none was given before.
    fn keyOrigin(self: *Interner, p: Vec3) Vec3 {
        if (self.at == null) self.at = p;
        return self.at.?;
    }

    /// How far a lookup reaches for a record of `points` (and lengths up to `size`): the
    /// zone and the rounding at the largest size seen, these included (`canonical.magnitude`,
    /// as the comparisons read theirs), at most the widest a point the tolerance takes has
    /// (`widestBand`, what the grids' cells allow for). A coordinate or length past that is refused (`OutOfRange`,
    /// the scale guard's `too_large_for_tolerance`): its rounding is past what the zone can
    /// decide (keys taken from the model's own point never reach the grid's own limit).
    fn reach(self: *Interner, points: []const Vec3, size: f64) Error!f64 {
        if (!(@max(canonical.largestCoordinate(points), size) <= self.tol.zone / SCALE_GUARD)) return error.OutOfRange;
        self.largest = @max(self.largest, canonical.magnitude(points), size);
        return self.tol.zone + canonical.Comparison.distance(0, self.tol.zone, self.largest).band;
    }

    /// The first candidate the same, null when none is; a candidate before it at the
    /// tolerance is refused. `verdict(i)` is candidate `i`'s.
    fn first(self: *Interner, context: anytype) Error!?u32 {
        for (self.scratch.items) |i| switch (context.verdict(i)) {
            .same => return i,
            .apart => {},
            .at_tolerance => |c| {
                self.refused = c;
                return error.AtTolerance;
            },
        };
        return null;
    }

    /// The index of `p` in the arena: the first kept point within `zone`, else `p` added.
    pub fn point(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, p: Vec3) Error!PointIndex {
        _ = self.keyOrigin(p);
        try self.points.near(allocator, g.points.items, p, try self.reach(&.{p}, 0), &self.scratch);
        // A seam is no point another is the same as (`seam`)
        leaveOut(&self.scratch, self.seams.items);
        const Points = struct {
            kept: []const Vec3,
            p: Vec3,
            zone: f64,
            fn verdict(c: @This(), i: u32) canonical.Verdict {
                return canonical.verdict(&.{canonical.Comparison.distance(vec.distance(c.kept[i], c.p), c.zone, canonical.magnitude(&.{ c.kept[i], c.p }))});
            }
        };
        if (try self.first(Points{ .kept = g.points.items, .p = p, .zone = self.tol.zone })) |found| return PointIndex.of(found);
        const index = try g.addPoint(allocator, p);
        errdefer _ = g.points.pop();
        try self.points.add(allocator, g.points.items, @backingInt(index));
        return index;
    }

    /// `p` added as a seam, where D7 splits a circle (`sketch/boolean.seamOf`): kept as it
    /// is, no kept point taken for it nor refused at the zone of it, and no point asked
    /// later taken for it (`point`). A seam decides nothing (Leo, 2026-12-10): where it
    /// lies is the parameterization's choice, and a sheet's vertex the zone from it to
    /// rounding was refused `at_tolerance` where the frame put the seam there and made
    /// elsewhere (the audit of tolerance semantics).
    pub fn seam(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, p: Vec3) Error!PointIndex {
        _ = self.keyOrigin(p);
        _ = try self.reach(&.{p}, 0);
        try self.seams.ensureUnusedCapacity(allocator, 1);
        const index = try g.addPoint(allocator, p);
        errdefer _ = g.points.pop();
        try self.points.add(allocator, g.points.items, @backingInt(index));
        self.seams.appendAssumeCapacity(@backingInt(index));
        return index;
    }

    /// The line `item` through `a` and `b`: a kept line that is the same and holds both
    /// `a` and `b` within `zone`, else `item` added. The same key and direction within
    /// the angle are not enough: two lines through one point a fraction of a degree apart
    /// are one line there and apart further along, so a line is shared only over the
    /// extent that asks for it.
    pub fn line(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, item: curves.Line, a: Vec3, b: Vec3) Error!CurveRef {
        const at = self.keyOrigin(a);
        const key = canonical.lineKey(item, at);
        try self.lines.candidates(allocator, key, try self.reach(&.{ item.o, a, b }, 0), &self.scratch);
        const Lines = struct {
            kept: []const curves.Line,
            item: curves.Line,
            at: Vec3,
            a: Vec3,
            b: Vec3,
            tol: Tolerance,
            fn verdict(c: @This(), i: u32) canonical.Verdict {
                return canonical.verdict(&canonical.sameLine(c.kept[i], c.item, c.at, c.a, c.b, c.tol));
            }
        };
        if (try self.first(Lines{ .kept = g.lines.items, .item = item, .at = at, .a = a, .b = b, .tol = self.tol })) |i| return CurveRef.of(.line, i);
        const ref = try g.addLine(allocator, item);
        errdefer _ = g.lines.pop();
        try self.lines.add(allocator, key);
        return ref;
    }

    /// The lines of `pieces`, a construction's straight pieces it knows together, decided
    /// as a set (`intern_set.lines`), each piece's record into `out`: the records kept as
    /// `line` keeps them. The records kept before are not asked: a construction asks for
    /// its lines one at a time or as one set.
    pub fn lineSet(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, pieces: []const intern_set.Piece, out: []CurveRef) Error!void {
        for (pieces) |piece| _ = try self.reach(&piece, 0);
        var decided: intern_set.Decided(curves.Line) = .{};
        defer decided.deinit(allocator);
        intern_set.lines(allocator, self.tol, pieces, &decided) catch |err| return self.setError(err, decided.refused);
        const refs = try allocator.alloc(CurveRef, decided.records.items.len);
        defer allocator.free(refs);
        try g.lines.ensureUnusedCapacity(allocator, refs.len);
        try self.lines.ensureUnusedCapacity(allocator, refs.len);
        for (decided.records.items, refs) |record, *ref| {
            ref.* = try g.addLine(allocator, record);
            try self.lines.add(allocator, canonical.lineKey(record, self.keyOrigin(record.o)));
        }
        for (decided.of.items, out) |k, *ref| ref.* = refs[k];
    }

    /// The planes of `faces`, a construction's planar faces it knows together, each with
    /// all its corners, decided as a set (`intern_set.planes`), each face's record into
    /// `out`; as `lineSet`.
    pub fn planeSet(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, faces: []const intern_set.Face, out: []SurfaceRef) Error!void {
        for (faces) |face| {
            _ = try self.reach(face.holds, 0);
            _ = try self.reach(&.{face.frame.origin}, 0);
        }
        var decided: intern_set.Decided(surfaces.Plane) = .{};
        defer decided.deinit(allocator);
        intern_set.planes(allocator, self.tol, faces, &decided) catch |err| return self.setError(err, decided.refused);
        const refs = try allocator.alloc(SurfaceRef, decided.records.items.len);
        defer allocator.free(refs);
        try g.planes.ensureUnusedCapacity(allocator, refs.len);
        try self.planes.ensureUnusedCapacity(allocator, refs.len);
        for (decided.records.items, refs) |record, *ref| {
            ref.* = try g.addPlane(allocator, record);
            try self.planes.add(allocator, canonical.planeKey(record, self.keyOrigin(record.frame.origin)));
        }
        for (decided.of.items, out) |k, *ref| ref.* = refs[k];
    }

    /// A set's error as a lookup's, its refusal's comparison kept (`refused`).
    fn setError(self: *Interner, err: intern_set.Error, refused: ?canonical.Comparison) Error {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.AtTolerance => {
                self.refused = refused;
                return error.AtTolerance;
            },
        };
    }

    /// The circle `item`: a kept circle that is the same, else `item` added. One whose
    /// points' coordinates may pass the scale guard (`Circle.coordinateReach`) is refused
    /// (`OutOfRange`): checked for its centre and its radius apart, a circle of radius 6e6
    /// about a centre 6e6 out passed, its points computed at 1.2e7 (find lh).
    pub fn circle(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, item: curves.Circle) Error!CurveRef {
        try self.circles.candidates(allocator, item.c, try self.reach(&.{item.c}, item.coordinateReach()), &self.scratch);
        if (try self.first(Records(curves.Circle, canonical.sameCircle){ .kept = g.circles.items, .item = item, .tol = self.tol })) |i| return CurveRef.of(.circle, i);
        const ref = try g.addCircle(allocator, item);
        errdefer _ = g.circles.pop();
        try self.circles.add(allocator, item.c);
        return ref;
    }

    /// The circle `item`, added as it is, no kept circle taken for it and none asked later
    /// taken for it: one a seam's point sweeps, as the point (`seam`), and a sweep's copy of
    /// its sheet's circle, whose sameness the sheet decided (`sweep.copyCurve`).
    pub fn ownCircle(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, item: curves.Circle) Error!CurveRef {
        _ = try self.reach(&.{item.c}, item.coordinateReach());
        const ref = try g.addCircle(allocator, item);
        errdefer _ = g.circles.pop();
        try self.circles.addOwn(allocator, item.c);
        return ref;
    }

    /// The plane `item` for a face spanning `holds` (its corners): a kept plane that is the
    /// same and holds every one of them within `zone`, else `item` added. A face of known
    /// exact geometry (a cap of a circle, a sketch's plane) may give none.
    pub fn plane(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, item: surfaces.Plane, holds: []const Vec3) Error!SurfaceRef {
        const at = self.keyOrigin(item.frame.origin);
        const key = canonical.planeKey(item, at);
        _ = try self.reach(holds, 0);
        try self.planes.candidates(allocator, key, try self.reach(&.{item.frame.origin}, 0), &self.scratch);
        const Planes = struct {
            kept: []const surfaces.Plane,
            item: surfaces.Plane,
            at: Vec3,
            holds: []const Vec3,
            tol: Tolerance,
            fn verdict(c: @This(), i: u32) canonical.Verdict {
                var tally: canonical.Tally = .{};
                for (canonical.samePlane(c.kept[i], c.item, c.at, c.tol)) |comparison| tally.add(comparison);
                for (c.holds) |p| tally.add(canonical.planeHolds(c.kept[i], p, c.tol));
                return tally.verdict();
            }
        };
        if (try self.first(Planes{ .kept = g.planes.items, .item = item, .at = at, .holds = holds, .tol = self.tol })) |i| return SurfaceRef.of(.plane, i);
        const ref = try g.addPlane(allocator, item);
        errdefer _ = g.planes.pop();
        try self.planes.add(allocator, key);
        return ref;
    }

    pub fn cylinder(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, item: surfaces.Cylinder) Error!SurfaceRef {
        const at = self.keyOrigin(item.frame.origin);
        const key = canonical.axisKey(item.frame, at);
        try self.cylinders.candidates(allocator, key, try self.reach(&.{item.frame.origin}, item.r), &self.scratch);
        if (try self.first(Keyed(surfaces.Cylinder, canonical.sameCylinder){ .kept = g.cylinders.items, .item = item, .at = at, .tol = self.tol })) |i| return SurfaceRef.of(.cylinder, i);
        const ref = try g.addCylinder(allocator, item);
        errdefer _ = g.cylinders.pop();
        try self.cylinders.add(allocator, key);
        return ref;
    }

    pub fn cone(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, item: surfaces.Cone) Error!SurfaceRef {
        try self.cones.candidates(allocator, canonical.coneKey(item), try self.reach(&.{ item.frame.origin, canonical.coneKey(item) }, 0), &self.scratch);
        if (try self.first(Records(surfaces.Cone, canonical.sameCone){ .kept = g.cones.items, .item = item, .tol = self.tol })) |i| return SurfaceRef.of(.cone, i);
        const ref = try g.addCone(allocator, item);
        errdefer _ = g.cones.pop();
        try self.cones.add(allocator, canonical.coneKey(item));
        return ref;
    }

    pub fn sphere(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, item: surfaces.Sphere) Error!SurfaceRef {
        try self.spheres.candidates(allocator, item.frame.origin, try self.reach(&.{item.frame.origin}, item.r), &self.scratch);
        if (try self.first(Records(surfaces.Sphere, canonical.sameSphere){ .kept = g.spheres.items, .item = item, .tol = self.tol })) |i| return SurfaceRef.of(.sphere, i);
        const ref = try g.addSphere(allocator, item);
        errdefer _ = g.spheres.pop();
        try self.spheres.add(allocator, item.frame.origin);
        return ref;
    }

    pub fn torus(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, item: surfaces.Torus) Error!SurfaceRef {
        try self.tori.candidates(allocator, item.frame.origin, try self.reach(&.{item.frame.origin}, item.major + item.minor), &self.scratch);
        if (try self.first(Records(surfaces.Torus, canonical.sameTorus){ .kept = g.tori.items, .item = item, .tol = self.tol })) |i| return SurfaceRef.of(.torus, i);
        const ref = try g.addTorus(allocator, item);
        errdefer _ = g.tori.pop();
        try self.tori.add(allocator, item.frame.origin);
        return ref;
    }

    /// The surface `item`, a plane, cylinder, cone, sphere or torus, added as it is, no kept
    /// one taken for it and none asked later taken for it: a sweep's side, whose sameness its
    /// generator decides (`sweep.Sides`). Taken for one within the zone, a side's rims lay off
    /// its face by as much (find oz). Its key is its frame's origin, which no lookup reads: a
    /// cone's apex may lie past the scale guard, however near its face.
    pub fn ownSurface(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, item: surfaces.Surface) Error!SurfaceRef {
        const frame, const size: f64 = switch (item) {
            .plane => |plane_of| .{ plane_of.frame, 0 },
            inline .cylinder, .cone, .sphere => |round| .{ round.frame, round.r },
            .torus => |ring| .{ ring.frame, ring.major + ring.minor },
            .extrusion, .revolution, .nurbs => unreachable,
        };
        _ = try self.reach(&.{frame.origin}, size);
        const keys = switch (item) {
            .plane => &self.planes,
            .cylinder => &self.cylinders,
            .cone => &self.cones,
            .sphere => &self.spheres,
            .torus => &self.tori,
            .extrusion, .revolution, .nurbs => unreachable,
        };
        const ref = switch (item) {
            .plane => |record| try g.addPlane(allocator, record),
            .cylinder => |record| try g.addCylinder(allocator, record),
            .cone => |record| try g.addCone(allocator, record),
            .sphere => |record| try g.addSphere(allocator, record),
            .torus => |record| try g.addTorus(allocator, record),
            .extrusion, .revolution, .nurbs => unreachable,
        };
        errdefer switch (item) {
            .plane => _ = g.planes.pop(),
            .cylinder => _ = g.cylinders.pop(),
            .cone => _ = g.cones.pop(),
            .sphere => _ = g.spheres.pop(),
            .torus => _ = g.tori.pop(),
            .extrusion, .revolution, .nurbs => unreachable,
        };
        try keys.addOwn(allocator, frame.origin);
        return ref;
    }

    /// The extrusion of the arena's curve `generator` along unit `d`.
    pub fn extrusion(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, generator: CurveRef, d: Vec3) Error!SurfaceRef {
        const entry = try self.swept.getOrPut(allocator, .{ .turned = false, .curve = @bitCast(generator), .a = @bitCast(d), .b = @splat(0) });
        if (entry.found_existing) return entry.value_ptr.*;
        errdefer self.swept.removeByPtr(entry.key_ptr);
        entry.value_ptr.* = try g.addExtrusion(allocator, generator, d);
        return entry.value_ptr.*;
    }

    /// The revolution of the arena's curve `generator` about the axis through `origin`
    /// along unit `axis`.
    pub fn revolution(self: *Interner, allocator: std.mem.Allocator, g: *Geometry, generator: CurveRef, origin: Vec3, axis: Vec3) Error!SurfaceRef {
        const entry = try self.swept.getOrPut(allocator, .{ .turned = true, .curve = @bitCast(generator), .a = @bitCast(origin), .b = @bitCast(axis) });
        if (entry.found_existing) return entry.value_ptr.*;
        errdefer self.swept.removeByPtr(entry.key_ptr);
        entry.value_ptr.* = try g.addRevolution(allocator, generator, origin, axis);
        return entry.value_ptr.*;
    }
};

/// A lookup's candidates of type `T` compared with `same(kept, item, tol)`.
fn Records(comptime T: type, comptime same: anytype) type {
    return struct {
        kept: []const T,
        item: T,
        tol: Tolerance,
        fn verdict(c: @This(), i: u32) canonical.Verdict {
            return canonical.verdict(&same(c.kept[i], c.item, c.tol));
        }
    };
}

/// A lookup's candidates of type `T` compared with `same(kept, item, at, tol)`, keyed from `at`.
fn Keyed(comptime T: type, comptime same: anytype) type {
    return struct {
        kept: []const T,
        item: T,
        at: Vec3,
        tol: Tolerance,
        fn verdict(c: @This(), i: u32) canonical.Verdict {
            return canonical.verdict(&same(c.kept[i], c.item, c.at, c.tol));
        }
    };
}
