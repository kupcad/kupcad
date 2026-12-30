//! Bodies put side by side in one: every entity of each copied after those of the ones before
//! it, nothing compared, joined or decided. What that gives is a body only where the bodies lie
//! apart from each other, which the caller knows (`boolean/pipeline.zig`'s chain): then it is
//! their union.

const std = @import("std");
const Geometry = @import("../geometry/arena.zig").Geometry;
const Placed = @import("../geometry/arena.zig").Placed;
const geometry = @import("../geometry/types.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const types = @import("types.zig");
const tags = @import("tags.zig");
const body_mod = @import("body.zig");
const Body = body_mod.Body;

/// `bodies` in one, in their order, at `tol`: solids, or all sheets. Face `i` of `bodies[k]` is
/// face `first_face[k] + i` of it, an entry for each body (tombstoned entities are copied too, so
/// that this holds).
pub fn place(allocator: std.mem.Allocator, bodies: []const *const Body, tol: Tolerance, first_face: []u32) body_mod.Error!Body {
    var out = Body.empty(allocator, tol);
    errdefer out.deinit();
    if (bodies.len > 0) out.kind = bodies[0].kind;
    var last: types.ShellIndex = .none;
    for (bodies, first_face) |body, *first| {
        std.debug.assert(body.kind == out.kind);
        const shift: Shift = .{
            .vertices = try room(out.vertices.items.len, body.vertices.items.len),
            .edges = try room(out.edges.items.len, body.edges.items.len),
            .coedges = try room(out.coedges.items.len, body.coedges.items.len),
            .loops = try room(out.loops.items.len, body.loops.items.len),
            .faces = try room(out.faces.items.len, body.faces.items.len),
            .shells = try room(out.shells.items.len, body.shells.items.len),
            .geometry = try out.geometry.append(allocator, &body.geometry),
            .tags = try out.tags.append(allocator, &body.tags),
        };
        first.* = shift.faces;
        inline for (.{ "vertices", "edges", "coedges", "loops", "faces", "shells" }) |name| {
            const list = &@field(out, name);
            try list.ensureUnusedCapacity(allocator, @field(body, name).items.len);
            for (@field(body, name).items) |record| list.appendAssumeCapacity(shift.record(record));
        }
        if (body.first_shell == .none) continue;
        // The body's shells follow the last one's
        const own = types.ShellIndex.of(@backingInt(body.first_shell) + shift.shells);
        if (last == .none) out.first_shell = own else out.shell(last).next_in_body = own;
        last = own;
        while (out.shell(last).next_in_body != .none) last = out.shell(last).next_in_body;
    }
    return out;
}

/// The index the first of `more` entities gets after `held` of them.
fn room(held: usize, more: usize) body_mod.Error!u32 {
    if (held + more > Body.MAX_ENTITIES) return error.TooMany;
    return @intCast(held);
}

/// How far one body's indices move.
const Shift = struct {
    vertices: u32,
    edges: u32,
    coedges: u32,
    loops: u32,
    faces: u32,
    shells: u32,
    geometry: Placed,
    tags: u32,

    /// An entity with every index in it moved, each field by its type, so a field added to an
    /// entity later moves too.
    fn record(self: Shift, from: anytype) @TypeOf(from) {
        var to = from;
        inline for (comptime std.meta.fieldNames(@TypeOf(from))) |name| {
            const field = &@field(to, name);
            field.* = switch (@TypeOf(field.*)) {
                types.VertexIndex => moved(field.*, self.vertices),
                types.EdgeIndex => moved(field.*, self.edges),
                types.CoedgeIndex => moved(field.*, self.coedges),
                types.LoopIndex => moved(field.*, self.loops),
                types.FaceIndex => moved(field.*, self.faces),
                types.ShellIndex => moved(field.*, self.shells),
                types.Tag => tags.Table.moved(field.*, self.tags),
                geometry.PointIndex => self.geometry.point(field.*),
                geometry.CurveRef => self.geometry.curve(field.*),
                geometry.SurfaceRef => self.geometry.surface(field.*),
                geometry.PCurveRef => self.geometry.pcurve(field.*),
                else => field.*,
            };
        }
        return to;
    }

    fn moved(i: anytype, by: u32) @TypeOf(i) {
        return if (i == .none) .none else .of(@backingInt(i) + by);
    }
};
