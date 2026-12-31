//! The records of an arena that a part of a body uses, copied to an arena of their own in the
//! order they had, and what a reference to one becomes there. The generator of a swept
//! surface is taken with it.

const std = @import("std");
const types = @import("types.zig");
const arena = @import("arena.zig");
const Numbering = @import("../math/numbering.zig").Numbering;
const Geometry = arena.Geometry;
const CurveRef = types.CurveRef;
const SurfaceRef = types.SurfaceRef;
const PCurveRef = types.PCurveRef;
const PointIndex = types.PointIndex;

pub const Extractor = struct {
    from: *const Geometry,
    points: Numbering,
    curves: ByKind(types.CurveKind),
    surfaces: ByKind(types.SurfaceKind),
    pcurves: ByKind(types.PCurveKind),

    pub fn init(allocator: std.mem.Allocator, from: *const Geometry) error{OutOfMemory}!Extractor {
        var points = try Numbering.init(allocator, from.points.items.len);
        errdefer points.deinit(allocator);
        var curves = try ByKind(types.CurveKind).init(allocator, from);
        errdefer curves.deinit(allocator);
        var surfaces = try ByKind(types.SurfaceKind).init(allocator, from);
        errdefer surfaces.deinit(allocator);
        return .{ .from = from, .points = points, .curves = curves, .surfaces = surfaces, .pcurves = try .init(allocator, from) };
    }

    pub fn deinit(self: *Extractor, allocator: std.mem.Allocator) void {
        self.points.deinit(allocator);
        self.curves.deinit(allocator);
        self.surfaces.deinit(allocator);
        self.pcurves.deinit(allocator);
        self.* = undefined;
    }

    pub fn takePoint(self: *Extractor, allocator: std.mem.Allocator, i: PointIndex) error{OutOfMemory}!void {
        _ = try self.points.take(allocator, @backingInt(i));
    }

    pub fn takeCurve(self: *Extractor, allocator: std.mem.Allocator, ref: CurveRef) error{OutOfMemory}!void {
        _ = try self.curves.take(allocator, ref);
    }

    pub fn takeSurface(self: *Extractor, allocator: std.mem.Allocator, ref: SurfaceRef) error{OutOfMemory}!void {
        if (!try self.surfaces.take(allocator, ref)) return;
        switch (ref.kind) {
            .extrusion => try self.takeCurve(allocator, self.from.extrusions.items[ref.index].curve),
            .revolution => try self.takeCurve(allocator, self.from.revolutions.items[ref.index].curve),
            .plane, .cylinder, .cone, .sphere, .torus, .nurbs => {},
        }
    }

    pub fn takePCurve(self: *Extractor, allocator: std.mem.Allocator, ref: PCurveRef) error{OutOfMemory}!void {
        if (!ref.isNone()) _ = try self.pcurves.take(allocator, ref);
    }

    /// The arena of what was taken; `point`, `curve`, `surface` and `pcurve` then tell where each
    /// went, until `clear`.
    pub fn copy(self: *Extractor, allocator: std.mem.Allocator) arena.Error!Geometry {
        self.points.settle();
        self.curves.settle();
        self.surfaces.settle();
        self.pcurves.settle();
        const from = self.from;
        var out: Geometry = .empty;
        errdefer out.deinit(allocator);
        for (self.points.taken.items) |i| _ = try out.addPoint(allocator, from.points.items[i]);
        for (std.enums.values(types.CurveKind)) |kind| for (self.curves.taken(kind)) |i| {
            _ = switch (from.curve(.of(kind, i))) {
                .line => |line| try out.addLine(allocator, line),
                .circle => |circle| try out.addCircle(allocator, circle),
                .ellipse => |ellipse| try out.addEllipse(allocator, ellipse),
                .nurbs => |spline| try out.addNurbsCurve(allocator, spline),
            };
        };
        for (std.enums.values(types.SurfaceKind)) |kind| for (self.surfaces.taken(kind)) |i| {
            _ = switch (from.surface(.of(kind, i))) {
                .plane => |plane| try out.addPlane(allocator, plane),
                .cylinder => |cylinder| try out.addCylinder(allocator, cylinder),
                .cone => |cone| try out.addCone(allocator, cone),
                .sphere => |sphere| try out.addSphere(allocator, sphere),
                .torus => |torus| try out.addTorus(allocator, torus),
                .extrusion => |swept| try out.addExtrusion(allocator, self.curve(from.extrusions.items[i].curve), swept.d),
                .revolution => |turned| try out.addRevolution(allocator, self.curve(from.revolutions.items[i].curve), turned.frame),
                .nurbs => |patch| try out.addNurbsSurface(allocator, patch),
            };
        };
        for (std.enums.values(types.PCurveKind)) |kind| for (self.pcurves.taken(kind)) |i| {
            _ = switch (from.pcurve(.of(kind, i))) {
                .line2 => |line| try out.addLine2(allocator, line),
                .circle2 => |circle| try out.addCircle2(allocator, circle),
                .nurbs2 => |spline| try out.addNurbs2(allocator, spline),
            };
        };
        return out;
    }

    pub fn point(self: *const Extractor, i: PointIndex) PointIndex {
        return self.points.of(i);
    }

    pub fn curve(self: *const Extractor, ref: CurveRef) CurveRef {
        return self.curves.of(ref);
    }

    pub fn surface(self: *const Extractor, ref: SurfaceRef) SurfaceRef {
        return self.surfaces.of(ref);
    }

    pub fn pcurve(self: *const Extractor, ref: PCurveRef) PCurveRef {
        return if (ref.isNone()) ref else self.pcurves.of(ref);
    }

    pub fn clear(self: *Extractor) void {
        self.points.clear();
        self.curves.clear();
        self.surfaces.clear();
        self.pcurves.clear();
    }
};

/// A numbering of each of `Kind`'s arrays.
fn ByKind(comptime Kind: type) type {
    return struct {
        const Self = @This();
        kinds: std.EnumArray(Kind, Numbering),

        fn init(allocator: std.mem.Allocator, from: *const Geometry) error{OutOfMemory}!Self {
            var self: Self = .{ .kinds = .initFill(.{ .map = &.{} }) };
            errdefer self.deinit(allocator);
            for (std.enums.values(Kind)) |kind| self.kinds.set(kind, try .init(allocator, from.count(kind)));
            return self;
        }

        fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            for (&self.kinds.values) |*numbers| numbers.deinit(allocator);
        }

        fn take(self: *Self, allocator: std.mem.Allocator, ref: anytype) error{OutOfMemory}!bool {
            return self.kinds.getPtr(ref.kind).take(allocator, ref.index);
        }

        fn settle(self: *Self) void {
            for (&self.kinds.values) |*numbers| numbers.settle();
        }

        fn taken(self: *const Self, kind: Kind) []const u32 {
            return self.kinds.getPtrConst(kind).taken.items;
        }

        fn of(self: *const Self, ref: anytype) @TypeOf(ref) {
            return .of(ref.kind, self.kinds.getPtrConst(ref.kind).map[ref.index]);
        }

        fn clear(self: *Self) void {
            for (&self.kinds.values) |*numbers| numbers.clear();
        }
    };
}
