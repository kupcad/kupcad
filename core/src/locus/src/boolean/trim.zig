//! A solid cut by a plane (KupCAD's `trim_by_plane` and `split_by_plane`, the mesh engine's
//! `TrimByPlane` and `SplitByPlane`): the part on the side the normal points to is the
//! solid's intersection with the half-space there, as the mesh engine takes it, the
//! half-space a box from the plane past the solid's box on every side (§7.4's boolean, so
//! planar solids only until M5). A split is the two trims, the second by the plane turned
//! round.

const std = @import("std");
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const geometry = @import("../geometry/types.zig");
const diagnostics = @import("../diagnostics.zig");
const body_mod = @import("../topology/body.zig");
const bbox = @import("../topology/bbox.zig");
const primitives = @import("../construct/primitives.zig");
const hull = @import("../construct/hull.zig");
const transform = @import("../construct/transform.zig");
const pipeline = @import("pipeline.zig");
const Body = body_mod.Body;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;
const Tolerance = @import("../tolerance.zig").Tolerance;

/// The most points `clippedCutter` hulls: a box's eight corners and its twelve edges'
/// crossings.
const CLIPPED_MOST = 20;

/// The part of `body` (a solid) on the side of the plane `n·p = offset` that `normal`
/// points to (`normal` of any length; `offset` along its unit), a new solid; the empty
/// solid when nothing of it is there.
pub fn trimByPlane(allocator: std.mem.Allocator, body: *const Body, normal: Vec3, offset: f64, options: pipeline.Options, diag: *Diagnostics, report: ?*pipeline.Report) Error!Body {
    for (normal) |c| try diagnostics.input.finite(diag, "the plane's normal", c);
    try diagnostics.input.finite(diag, "the plane's offset", offset);
    const n = vec.normalized(normal) orelse return diag.fail(error.InvalidInput, .{ .code = .not_positive, .entity = .{ .kind = .argument }, .label = "the plane's normal" });
    if (body.kind != .solid) return diag.fail(error.InvalidInput, .{ .code = .empty_input, .label = "the body: a solid" });
    const tol = options.common.tolerance orelse body.tol;
    const box = bbox.bodyBounds(body) catch return diagnostics.corrupt(diag, "the body");
    if (body.isEmpty() or box.isEmpty()) return emptySolid(allocator, tol);
    // The plane's frame, its origin the plane's point nearest the origin
    const frame = geometry.Frame.fromAxis(vec.scale(n, offset), n);
    var lo: Vec3 = .{ std.math.inf(f64), std.math.inf(f64), std.math.inf(f64) };
    var hi: Vec3 = .{ -std.math.inf(f64), -std.math.inf(f64), -std.math.inf(f64) };
    for ([_]f64{ box.min[0], box.max[0] }) |x| for ([_]f64{ box.min[1], box.max[1] }) |y| for ([_]f64{ box.min[2], box.max[2] }) |z| {
        const l = frame.toLocal(.{ x, y, z });
        lo = vec.min(lo, l);
        hi = vec.max(hi, l);
    };
    // Nothing of the solid beyond the plane: nothing kept
    if (hi[2] <= tol.zone) return emptySolid(allocator, tol);
    const margin = cutterMargin(frame, lo, hi, box.extent(), tol) orelse {
        var clipped = try clippedCutter(allocator, box, n, offset, tol, diag);
        defer clipped.deinit();
        return pipeline.boolean(allocator, body, &clipped, .intersection, options, diag, report);
    };
    var half = try primitives.box(allocator, tol, hi[0] - lo[0] + 2 * margin, hi[1] - lo[1] + 2 * margin, hi[2] + margin, false, diag);
    defer half.deinit();
    const corner = frame.toWorld(.{ lo[0] - margin, lo[1] - margin, 0 });
    const place = mat.Affine.fromColumns(.{ frame.x[0], frame.x[1], frame.x[2], frame.y[0], frame.y[1], frame.y[2], frame.z[0], frame.z[1], frame.z[2], corner[0], corner[1], corner[2] });
    var space = try transform.transform(allocator, &half, &place, options.common, diag);
    defer space.deinit();
    return pipeline.boolean(allocator, body, &space, .intersection, options, diag, report);
}

/// How far the half-space's box reaches past the solid's (`lo`, `hi` its corners' bounds in
/// the plane's `frame`) on every side but the plane: its own extent and one more, as far
/// as the scale guard leaves room. The cutter's coordinates must stay within the guard as the model's
/// do (`diagnostics.input.scale`, `zone / SCALE_GUARD`), or the boolean refuses a model
/// it can decide for the box `trimByPlane` chose (`too_large_for_tolerance`: a 6e6 cube
/// at a zone of 1e-5 cut through its middle, the box out to 1.2e7; the audit of
/// 2026-12-06, B3). Where its size does not fit, half the room the guard leaves at the
/// first coordinate to reach it (each of the box's corners, and the box built at the
/// origin before it is placed, linear in the margin), so the room's rounding never puts a
/// coordinate past. Null where the box about the solid in the plane's frame is itself past
/// the guard (a slanted plane, its box's corners beyond the solid's in the world), which
/// leaves no room: `clippedCutter` cuts there. The margin only keeps the box's other faces
/// off the solid; at any margin the intersection is the part beyond the plane, as the
/// boolean decides faces that lie on each other.
fn cutterMargin(frame: geometry.Frame, lo: Vec3, hi: Vec3, extent: f64, tol: Tolerance) ?f64 {
    const limit = tol.zone / diagnostics.SCALE_GUARD;
    var room = std.math.inf(f64);
    // The box at the origin: its sides, `hi − lo` and twice the margin across, its
    // height `hi[2]` and the margin
    for ([_]f64{ (limit - (hi[0] - lo[0])) / 2, (limit - (hi[1] - lo[1])) / 2, limit - hi[2] }) |r| room = @min(room, r);
    // Each corner placed, its coordinates `at + margin·toward`
    for ([_]f64{ -1, 1 }) |sx| for ([_]f64{ -1, 1 }) |sy| for ([_]f64{ 0, 1 }) |sz| {
        const local: Vec3 = .{ if (sx < 0) lo[0] else hi[0], if (sy < 0) lo[1] else hi[1], sz * hi[2] };
        const at = frame.toWorld(local);
        const toward = vec.add(vec.add(vec.scale(frame.x, sx), vec.scale(frame.y, sy)), vec.scale(frame.z, sz));
        for (0..3) |k| {
            if (toward[k] == 0) continue;
            const s: f64 = if (toward[k] > 0) 1 else -1;
            room = @min(room, (limit - s * at[k]) / @abs(toward[k]));
        }
    };
    if (room < 0) return null;
    return @min(extent + 1, room / 2);
}

/// The half-space as the solid's own box in the world, grown by its extent and one (as far
/// as the guard leaves room, half of it, as `cutterMargin`), cut by the plane: the hull of
/// the grown box's corners beyond the plane and its edges' crossings with it. Its
/// coordinates are the grown box's, inside the guard wherever the model is, where the box
/// in the plane's frame reaches past the solid's corners by up to √3 of its size and a
/// slant of a model inside the guard took a cutter past it (`too_large_for_tolerance`; the
/// audit of 2026-12-06, B3). Only where that box leaves no room (`cutterMargin`), so every
/// cut it makes is made as before. Its face on the plane is the hull's record of the
/// crossings, within rounding of the plane.
fn clippedCutter(allocator: std.mem.Allocator, box: geometry.Box3, n: Vec3, offset: f64, tol: Tolerance, diag: *Diagnostics) Error!Body {
    const limit = tol.zone / diagnostics.SCALE_GUARD;
    var room = std.math.inf(f64);
    for (0..3) |k| room = @min(room, limit - @max(@abs(box.min[k]), @abs(box.max[k])));
    const margin = @min(box.extent() + 1, @max(0, room / 2));
    const grown: geometry.Box3 = .{ .min = vec.sub(box.min, @splat(margin)), .max = vec.add(box.max, @splat(margin)) };
    var corners: [8]Vec3 = undefined;
    for (&corners, 0..) |*c, i| {
        for (0..3) |k| c[k] = if (i >> @intCast(k) & 1 == 0) grown.min[k] else grown.max[k];
    }
    // The corners beyond the plane, and each edge's crossing (its ends on either side)
    var points: [CLIPPED_MOST]Vec3 = undefined;
    var count: usize = 0;
    for (corners) |c| if (vec.dot(n, c) >= offset) {
        points[count] = c;
        count += 1;
    };
    for (0..8) |i| for (0..3) |k| {
        const j = i | (@as(usize, 1) << @intCast(k));
        if (j == i) continue;
        const hi = vec.dot(n, corners[i]) - offset;
        const hj = vec.dot(n, corners[j]) - offset;
        if ((hi < 0) == (hj < 0)) continue;
        points[count] = vec.lerp(corners[i], corners[j], hi / (hi - hj));
        count += 1;
    };
    return hull.hull(allocator, tol, points[0..count], diag);
}

/// `body` cut in two by the plane `n·p = offset`: the part the normal points to, then the
/// other.
pub fn splitByPlane(allocator: std.mem.Allocator, body: *const Body, normal: Vec3, offset: f64, options: pipeline.Options, diag: *Diagnostics) Error![2]Body {
    var front = try trimByPlane(allocator, body, normal, offset, options, diag, null);
    errdefer front.deinit();
    const back = try trimByPlane(allocator, body, vec.neg(normal), -offset, options, diag, null);
    return .{ front, back };
}

fn emptySolid(allocator: std.mem.Allocator, tol: Tolerance) Body {
    var empty = Body.empty(allocator, tol);
    empty.kind = .solid;
    return empty;
}
