//! What a sketch answers (docs/architecture.md §7.5): its outlines as closed polylines at a
//! `Resolution` (the mesh engine's polygon: lofts and sweeps), or with their arcs kept exact
//! (what SVG and DXF are made of), whether a point is in it (on its outline
//! within a tolerance counts), and whether it is one convex outline. Its area and box are
//! the measures every body has.

const std = @import("std");
const vec = @import("../math/vec.zig");
const trig = @import("../math/trig.zig");
const ray_crossing = @import("../math/ray_crossing.zig");
const curves = @import("../geometry/curves.zig");
const incidence = @import("../geometry/incidence.zig");
const tolerance = @import("../tolerance.zig");
const diagnostics = @import("../diagnostics.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const overlay = @import("overlay.zig");
const boolean = @import("boolean.zig");
const flat = boolean.flat;
const edges = @import("../mesh/edges.zig");
const Body = body_mod.Body;
const Vec2 = vec.Vec2;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// The outlines of a sketch as closed polylines: contour `i` is
/// `points[starts[i]..starts[i + 1]]`, its last point joined to its first. Outer
/// outlines run counter-clockwise, holes clockwise.
pub const Contours = struct {
    points: []Vec2,
    starts: []u32,

    pub fn deinit(self: *Contours, allocator: std.mem.Allocator) void {
        allocator.free(self.points);
        allocator.free(self.starts);
        self.* = undefined;
    }

    pub fn count(self: Contours) usize {
        return self.starts.len - 1;
    }

    pub fn contour(self: Contours, i: usize) []const Vec2 {
        return self.points[self.starts[i]..self.starts[i + 1]];
    }
};

/// The sketch's loops as polylines, each arc cut on the grid a full circle of its radius
/// gets at `resolution` (`mesh/edges.zig`: the mesh engine's polygon), a line kept whole.
/// Owned by `allocator`.
pub fn contours(allocator: std.mem.Allocator, sheet: *const Body, resolution: tolerance.Resolution, diag: *Diagnostics) Error!Contours {
    const out = try walk(allocator, sheet, resolution, false, diag);
    allocator.free(out.arcs);
    return .{ .points = out.points, .starts = out.starts };
}

/// An arc of an outline, exact: the edge from a point of the outline to the next runs
/// along the circle about `c` of radius `r`, counter-clockwise when `ccw`, over `angle`
/// radians (a half turn is exactly π: the edge's own range).
pub const OutlineArc = struct {
    c: Vec2,
    r: f64,
    ccw: bool,
    angle: f64,
};

/// `Contours` whose arcs are kept: `arcs[i]` is the arc the edge from point `i` to the
/// next of its contour runs along, null for a line's edge.
pub const Outlines = struct {
    points: []Vec2,
    starts: []u32,
    arcs: []?OutlineArc,

    pub fn deinit(self: *Outlines, allocator: std.mem.Allocator) void {
        allocator.free(self.points);
        allocator.free(self.starts);
        allocator.free(self.arcs);
        self.* = undefined;
    }

    pub fn count(self: Outlines) usize {
        return self.starts.len - 1;
    }

    pub fn contour(self: Outlines, i: usize) []const Vec2 {
        return self.points[self.starts[i]..self.starts[i + 1]];
    }

    pub fn arcsOf(self: Outlines, i: usize) []const ?OutlineArc {
        return self.arcs[self.starts[i]..self.starts[i + 1]];
    }
};

/// The sketch's loops with their arcs exact (what a drawing writes: SVG's arcs, DXF's
/// bulges), a line an edge of its own, any other curve's edge its polyline at
/// `resolution` as in `contours`. Owned by `allocator`.
pub fn outlines(allocator: std.mem.Allocator, sheet: *const Body, resolution: tolerance.Resolution, diag: *Diagnostics) Error!Outlines {
    return walk(allocator, sheet, resolution, true, diag);
}

/// The loops of `sheet` in order, each coedge's points the coedge's way with its last left
/// to the next coedge; an arc's edge is its two ends with the arc when `keep_arcs`, its
/// chords on the circle grid otherwise.
fn walk(allocator: std.mem.Allocator, sheet: *const Body, resolution: tolerance.Resolution, keep_arcs: bool, diag: *Diagnostics) Error!Outlines {
    // The edges' polylines are the mesh's (mesh/edges.zig): a circle's grid from angle 0,
    // so a contour is the outline the tessellation has, and the mesh engine's polygon
    var edge_points = try edges.discretize(allocator, sheet, resolution, diag);
    defer edge_points.deinit(allocator);
    var points = std.ArrayList(Vec2).empty;
    defer points.deinit(allocator);
    var arcs = std.ArrayList(?OutlineArc).empty;
    defer arcs.deinit(allocator);
    var starts = std.ArrayList(u32).empty;
    defer starts.deinit(allocator);
    var shells = traverse.Shells.init(sheet);
    while (shells.next() catch return corrupt(diag)) |s| {
        var faces = traverse.Faces.init(sheet, s);
        while (faces.next() catch return corrupt(diag)) |f| {
            const down = try boolean.facesDown(sheet, f, diag);
            var loops = traverse.Loops.init(sheet, f);
            while (loops.next() catch return corrupt(diag)) |l| {
                const start = points.items.len;
                try starts.append(allocator, @intCast(start));
                var it = traverse.Coedges.init(sheet, l);
                while (it.next() catch return corrupt(diag)) |c| {
                    const coedge = sheet.coedge(c);
                    const e = sheet.edge(coedge.edge);
                    const arc: ?OutlineArc = if (keep_arcs) switch (sheet.geometry.curve(e.curve)) {
                        .circle => |circle| .{ .c = flat(circle.c), .r = circle.r, .ccw = circle.ccwAbout(vec.Z3, coedge.same_sense), .angle = e.t1 - e.t0 },
                        .line, .ellipse, .nurbs => null,
                    } else null;
                    if (arc != null) {
                        try points.append(allocator, flat(sheet.point(sheet.coedgeStart(c))));
                        try arcs.append(allocator, arc);
                        continue;
                    }
                    const pts = edge_points.of(coedge.edge);
                    // The edge's points the coedge's way, its last left to the next coedge
                    for (0..pts.len - 1) |step| {
                        const k = if (coedge.same_sense) step else pts.len - 1 - step;
                        try points.append(allocator, flat(pts[k]));
                        try arcs.append(allocator, null);
                    }
                }
                if (down) turnAround(points.items[start..], arcs.items[start..]);
            }
        }
    }
    try starts.append(allocator, @intCast(points.items.len));
    const owned_points = try points.toOwnedSlice(allocator);
    errdefer allocator.free(owned_points);
    const owned_starts = try starts.toOwnedSlice(allocator);
    errdefer allocator.free(owned_starts);
    return .{ .points = owned_points, .starts = owned_starts, .arcs = try arcs.toOwnedSlice(allocator) };
}

/// A contour run the other way, its first point last: a face's that faces down
/// (`boolean.facesDown`), whose loops run clockwise about the region seen from above.
fn turnAround(points: []Vec2, arcs: []?OutlineArc) void {
    std.mem.reverse(Vec2, points);
    // The edge from a point to the one before it is now that one's, the closing edge the last
    std.mem.reverse(?OutlineArc, arcs[0 .. arcs.len - 1]);
    for (arcs) |*arc| if (arc.*) |*a| {
        a.ccw = !a.ccw;
    };
}

/// Whether `p` is in the sketch: on an outline within `within` of it, or inside its
/// outlines, by the parity of the crossings of the ray from it to +x with every edge of
/// every face's loops (`math/ray_crossing.zig`, exact; a sheet's faces lie apart and its
/// holes inside them, so the parity is the winding's being non-zero). An arc was once cut
/// into pieces whose ends' heights were the circle's at the ends' angles, a rounding from
/// the vertices' own, which the lines beside it read: at a vertex's height both counted
/// the vertex, and a point 6 to the west of a rounded rectangle, level with a corner's
/// end, was in it (the audit of 2026-11-22).
pub fn contains(sheet: *const Body, p: Vec2, within: f64, diag: *Diagnostics) Error!bool {
    var inside = false;
    var shells = traverse.Shells.init(sheet);
    while (shells.next() catch return corrupt(diag)) |s| {
        var faces = traverse.Faces.init(sheet, s);
        while (faces.next() catch return corrupt(diag)) |f| {
            _ = try boolean.facesDown(sheet, f, diag);
            var loops = traverse.Loops.init(sheet, f);
            while (loops.next() catch return corrupt(diag)) |l| {
                var it = traverse.Coedges.init(sheet, l);
                while (it.next() catch return corrupt(diag)) |c| {
                    const edge = try boolean.inputEdge(sheet, c, diag);
                    if (distanceTo(edge, p) <= within) return true;
                    const crosses = if (edge.arc) |arc| ray_crossing.arc(edge.a, edge.b, arc.c, arc.r, arc.ccw, p) else ray_crossing.line(edge.a, edge.b, p);
                    if (crosses) inside = !inside;
                }
            }
        }
    }
    return inside;
}

/// The distance from `p` to the sketch's boundary: the least to any edge of its faces'
/// loops, each edge's exact (a line's segment, an arc's), not its chords.
pub fn boundaryDistance(sheet: *const Body, p: Vec2, diag: *Diagnostics) Error!f64 {
    var least = std.math.inf(f64);
    var shells = traverse.Shells.init(sheet);
    while (shells.next() catch return corrupt(diag)) |s| {
        var faces = traverse.Faces.init(sheet, s);
        while (faces.next() catch return corrupt(diag)) |f| {
            _ = try boolean.facesDown(sheet, f, diag);
            var loops = traverse.Loops.init(sheet, f);
            while (loops.next() catch return corrupt(diag)) |l| {
                var it = traverse.Coedges.init(sheet, l);
                while (it.next() catch return corrupt(diag)) |c| least = @min(least, distanceTo(try boolean.inputEdge(sheet, c, diag), p));
            }
        }
    }
    return least;
}

/// Whether the sketch is one convex outline: one face of one loop, every corner turning
/// left and every arc bulging outward (counter-clockwise), the arcs' tangents taken at
/// their ends. A sketch with holes or several outlines is not.
pub fn isConvex(sheet: *const Body, diag: *Diagnostics) Error!bool {
    const counts = sheet.counts();
    if (counts.faces != 1 or counts.loops != 1) return false;
    const f = sheet.shell(sheet.first_shell).first_face;
    const face = sheet.face(f);
    const down = try boolean.facesDown(sheet, f, diag);
    var first: ?Edge = null;
    var previous: ?Edge = null;
    var it = traverse.Coedges.init(sheet, face.first_loop);
    while (it.next() catch return corrupt(diag)) |c| {
        const given = try boolean.inputEdge(sheet, c, diag);
        // The way that has the face on its left; its loop then runs backwards
        const edge = if (down) given.reversed() else given;
        if (edge.arc) |arc| if (!arc.ccw) return false;
        if (previous) |prev| if (!turnsLeft(if (down) edge else prev, if (down) prev else edge, sheet.tol)) return false;
        if (first == null) first = edge;
        previous = edge;
    }
    return if (down) turnsLeft(first.?, previous.?, sheet.tol) else turnsLeft(previous.?, first.?, sheet.tol);
}

/// An edge of a sketch as its coedge runs it: from `a` to `b`, straight or an arc.
const Edge = overlay.InputEdge;

/// An arc edge's angle, the way it turns.
fn sweepOf(edge: Edge) f64 {
    return overlay.arcSweep(edge.a, edge.b, edge.arc.?);
}

/// The distance from `p` to an edge.
fn distanceTo(edge: Edge, p: Vec2) f64 {
    if (edge.arc) |arc| {
        // On the arc's circle at p's angle when that lies on the arc, else at the nearer end
        const angle = trig.atan2(p[1] - arc.c[1], p[0] - arc.c[0]);
        const start = trig.atan2(edge.a[1] - arc.c[1], edge.a[0] - arc.c[0]);
        const along = @mod(if (arc.ccw) angle - start else start - angle, 2 * std.math.pi);
        if (along <= sweepOf(edge)) return @abs(vec.distance2(p, arc.c) - arc.r);
        return @min(vec.distance2(p, edge.a), vec.distance2(p, edge.b));
    }
    return incidence.segmentDistance2(edge.a, edge.b, p);
}

/// Whether the corner from `prev` to `next` turns left (or goes straight on, within the
/// angular tolerance), as the overlay decides a corner (`overlay.turnAt`): by the tangents
/// alone a reflex cusp (an arc ending tangent to a line, the tangents opposite) was a turn
/// of 0, left enough, and its sketch convex (2026-11-14). The turn near straight on is a
/// sine (the tangents' cross), so the tolerance is the angle's sine
/// (`Tolerance.angleSine`), not its 1 − cos, which held a corner to 0.0056° (the audit of
/// 2026-12-06, area D).
fn turnsLeft(prev: Edge, next: Edge, tol: tolerance.Tolerance) bool {
    return overlay.turnAt(prev.b, prev.a, prev.arc, prev.endTangent(), next.b, next.arc, next.startTangent(), tol.zone) >= -tol.angleSine();
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the sketch");
}
