//! A solid's faces by the way they face (docs/architecture.md §7.6; KupCAD's `on_face`):
//! the planar faces whose outward normal is the direction's within the body's angle
//! tolerance, the farthest along it first, each with its exact area and area centroid
//! (`spreadOf`: triangles for its corners, Gauss–Legendre quadrature for what lies between a
//! curved edge and its chord) and its tag. Between straight sides both are to rounding, however
//! long and thin the face; so is what an arc or an ellipse adds, a NURBS's to the rule. But what
//! two nearly concentric arcs add cancels: of a ring about 1e8 times longer than wide the
//! centroid is off by up to 2,992 zones, as far as one ulp of its coordinates moves it. A curved
//! face has no one normal and is never matched.

const std = @import("std");
const vec = @import("../math/vec.zig");
const predicates = @import("../math/predicates.zig");
const surfaces = @import("../geometry/surfaces.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const integrals = @import("../topology/integrals.zig");
const Vec3 = vec.Vec3;
const Body = body_mod.Body;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

pub const Match = struct {
    face: types.FaceIndex,
    /// The face's outward normal.
    normal: Vec3,
    /// The centroid of its area.
    centroid: Vec3,
    area: f64,
    /// How far along the direction its plane lies (the centroid's dot with it).
    depth: f64,
    tag: types.Tag,

    fn farther(_: void, a: Match, b: Match) bool {
        return a.depth > b.depth or (a.depth == b.depth and @backingInt(a.face) < @backingInt(b.face));
    }
};

/// The planar faces of `body` facing `direction` (any length), farthest first, ties by
/// face index. Owned by `allocator`.
pub fn byDirection(allocator: std.mem.Allocator, body: *const Body, direction: Vec3, diag: *Diagnostics) Error![]Match {
    const d = vec.normalized(direction) orelse return diag.fail(error.InvalidInput, .{ .code = .not_positive, .entity = .{ .kind = .argument }, .label = "the direction's length" });
    var out: std.ArrayList(Match) = .empty;
    errdefer out.deinit(allocator);
    var shells = traverse.Shells.init(body);
    while (shells.next() catch return corrupt(diag)) |s| {
        var it = traverse.Faces.init(body, s);
        while (it.next() catch return corrupt(diag)) |f| {
            const face = body.face(f);
            if (face.surface.kind != .plane) continue;
            const plane = body.geometry.surface(face.surface).plane;
            const n0 = plane.normal(0, 0);
            const normal = if (face.same_sense) n0 else vec.neg(n0);
            if (1 - vec.dot(normal, d) > body.tol.angle) continue;
            const spread = try spreadOf(body, f, plane, diag) orelse continue;
            try out.append(allocator, .{ .face = f, .normal = normal, .centroid = spread.centroid, .area = spread.area, .depth = vec.dot(spread.centroid, d), .tag = face.tag });
        }
    }
    std.mem.sort(Match, out.items, {}, Match.farther);
    return out.toOwnedSlice(allocator);
}

/// The area and the area's centroid of a planar face.
const Spread = struct { area: f64, centroid: Vec3 };

/// Planar face `f`'s area and centroid, null for a face of no area. The area is the sum over
/// its edges, each loop the way it runs so that holes subtract, of the triangle from one of
/// the face's corners to the edge's two ends, and of what lies between a curved edge and
/// its chord (`½∮ q × dq`, `⅓∮ q (q × dq)` by Gauss–Legendre, `q` from the edge's own start,
/// about which a chord adds nothing). A triangle's is the exact cross product of its corners,
/// rounded once (`predicates.planeNormal`), and its centroid is its corners' middle, so a
/// long thin face's lies on it: by the edges' integrals in the plane's coordinates,
/// `∮ u²/2 dv`, the squares of the face's length cancelled down to its width, and the
/// centroid of one 1e5 long and 1e-3 wide was up to 6,500 zones off, beside the face (the rounding
/// audit of 2026-12-27, D8).
fn spreadOf(body: *const Body, f: types.FaceIndex, plane: surfaces.Plane, diag: *Diagnostics) Error!?Spread {
    const n = plane.normal(0, 0);
    var on: ?Vec3 = null;
    var area: f64 = 0;
    // Of the area, about `on`
    var moment = vec.ZERO3;
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            const edge = body.edge(body.coedge(c).edge);
            if (edge.flags.degenerate) continue;
            const a = body.point(body.coedgeStart(c));
            const b = body.point(body.coedgeEnd(c));
            const corner = on orelse a;
            on = corner;
            const triangle = vec.dot(predicates.planeNormal(corner, a, b), n) / 2;
            area += triangle;
            const middle = vec.scale(vec.add(vec.sub(a, corner), vec.sub(b, corner)), 1.0 / 3.0);
            moment = vec.addScaled(moment, middle, triangle);
            const curve = body.geometry.curve(edge.curve);
            if (curve == .line) continue;
            const from, const to = if (body.coedge(c).same_sense) .{ edge.t0, edge.t1 } else .{ edge.t1, edge.t0 };
            const start = curve.eval(from);
            const step = (to - from) / @as(f64, @floatFromInt(integrals.EDGE_SPANS));
            for (0..integrals.EDGE_SPANS) |k| {
                const at = from + step * @as(f64, @floatFromInt(k));
                for (integrals.GAUSS_10.nodes, integrals.GAUSS_10.weights) |x, w| {
                    const s = curve.sample(at + step * (x + 1) / 2);
                    const q = vec.sub(s.p, start);
                    const swept = w * step / 2 * vec.dot(vec.cross(q, s.d1), n);
                    area += swept / 2;
                    moment = vec.add(moment, vec.add(vec.scale(vec.sub(start, corner), swept / 2), vec.scale(q, swept / 3)));
                }
            }
        }
    }
    if (area == 0) return null;
    const uv = plane.project(vec.addScaled(on.?, moment, 1 / area));
    return .{ .area = @abs(area), .centroid = plane.eval(uv[0], uv[1]) };
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
