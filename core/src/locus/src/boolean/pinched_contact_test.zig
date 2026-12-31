//! The edge matrix's `pinched` refusals, case by case, against the contact each case's
//! construction builds (Leo, 2026-12-21, the springrep guard: a `pinched` refusal is by
//! design only where the case really is pinched; a tolerance, rounding or classification
//! bug refusing so must not hide behind the policy). For every case of the full tier's
//! outcome file (`matrix_test.OUTCOMES`) refused `pinched` in the families below, a reading
//! independent of the refusal path:
//!
//! - (a) the contact the case builds, computed from its parameters and the constructions'
//!   own points (never from the paves or the classification), lies within the
//!   intersection tolerance: two features of the operands, or of the two solids of one
//!   operand, that the result keeps touching inside one solid;
//! - (c) the clear-gap twin, the same case moved off that contact to the tolerance and
//!   `TWIN_ZONES` zones more along the direction that parts it, is made under the edge
//!   matrix's step (`matrix_test.step`: the three operations under the solids oracles,
//!   mirrored and swapped, scaled, renumbered and moved whole): a refusal there is a find.
//!
//! (a) is the distance alone: where a contact lies (over a face, inside a void) the
//! families' constructions settle, and the twin shows the case turns on that distance.
//!
//! (b), the refusal lying at that contact, the refusal cannot show: it names only the shell
//! (`pipeline.pinchedAtPoint`, `overlap.refusePinched`, `overlap.pairFinding`), and naming a
//! place is a kernel change (the M4 freeze). Where a case can show it by itself it does:
//! two solids touching along a line, the second moved along the line, keeps the contact
//! (and every other feature) and stays refused `pinched`, and moved off it is made: the
//! refusal follows the line's contact, though that does not show its place on the line.
//! For the rest it was read once
//! with the refusals instrumented to print where they found the pinch (2026-12-21, not
//! kept), each at the contact named in its family's doc below:
//!
//! - a face along a thin plate: two edges along one line at the box's low bottom edge,
//!   on the plate's bottom;
//! - a face along knife edges (qy, 2026-12-30, the refusal's own distance): the cap over
//!   the box's top, its opposite edges as far apart as (a) says; under the top, the
//!   tetrahedron's lower edge and the top's section drawn to the corner within its reach;
//! - a face at a hollow box's wall: along the cutter's +x face's upper edge, on the
//!   void's -x face;
//! - a box at an edge off its top's plane: along the line the box's bottom meets the
//!   slab's underside face, beside the pocket's bottom edge;
//! - a ridge in a face: along the notched block's far top edge, on the plate's top;
//! - solids touching along a line: a vertex of two fans at (1, 1, 0), the line's end;
//! - a plate joined to a thin wall: a vertex of two fans at the middle of the common
//!   perpendicular of the hull's edge and the wall's front bottom edge (568 of the
//!   difference's 685 refusals, run alone), or on the hull's top ridge where it meets the
//!   wall's outer face, the ridge along the wall's top (the other 117);
//! - a ridge by a chain's edge or by a gapped edge (te, 2026-12-29): two opposite edges of
//!   the tip the wedge cuts off the block, one on its top and one on its front;
//! - a notch's apex at an edge (vc, 2026-12-31): a vertex of two fans at the apex.
//!
//! The cases are the outcome file's, found by their names' keys; each family checks that
//! it found every case of its section refused `pinched`, so a case renamed cannot drop
//! out, and a case of any other section refused `pinched` fails (`COVERED`), so a bless
//! cannot add one unchecked. Run with the full tier only (`-Dedge-matrix=true`), its
//! outcome file the list.

const std = @import("std");
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Affine = @import("../math/mat.zig").Affine;
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const pipeline = @import("pipeline.zig");
const helpers = @import("pipeline_test.zig");
const drawn = @import("degeneracy_test.zig");
const matrix = @import("matrix_test.zig");
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;

/// How many zones past the intersection tolerance a twin is moved off its case's contact.
const TWIN_ZONES = 3;
/// The outcome file's sections whose cases refused `pinched` this file checks; a case of
/// any other section refused so fails `edge matrix pinched: every section`.
const COVERED = [_][]const u8{ "face along a thin plate", "face along knife edges", "face at a hollow box's wall", "box at an edge off its top's plane", "ridge in a face, shallow to it", "solids touching along a line", "plate joined to a thin wall", "edge joined on a line off its end", "a corner, a ridge or a side by a gapped edge, across it", "notch apex at an edge" };
/// The box of "face along a thin plate" in x and y (from 1 to 3, turned about x through
/// y = 2) and the plate's side (0 to 4 in x and y).
const PLATE_BOX = struct {
    const lo: [2]f64 = .{ 1, 1 };
    const hi: [2]f64 = .{ 3, 3 };
    const pivot: [2]f64 = .{ 2, 2 };
};
const THIN_PLATE_SIDE = 4;
/// The hollow-wall cutter's y and z extent (`matrix_test` draws it so).
const CUTTER_LO: [2]f64 = .{ 1.5, 1.5 };
const CUTTER_HI: [2]f64 = .{ 2.5, 2.5 };
const CUTTER_PIVOT: [2]f64 = .{ 2, 2 };
const CUTTER_BACK = -1;
/// The notched block's shallow face runs from its ridge 3 along x (`drawn.RIDGE_NOTCHED`),
/// over the plate of "ridge in a face" (x -5..5, y -2..0).
const RIDGE_FACE_LENGTH = 3;
/// The touching pair (`helpers.touchingPair`): a box (0, 0, 0)–(1, 1, 2) and one
/// (1, 1, 0)–(2, 2, 2), touching along x = y = 1; and how far along that line the second
/// is moved for the twin that keeps the contact.
const PAIR_LEFT_LO: Vec3 = .{ 0, 0, 0 };
const PAIR_LEFT_HI: Vec3 = .{ 1, 1, 2 };
const PAIR_RIGHT_LO: Vec3 = .{ 1, 1, 0 };
const PAIR_RIGHT_HI: Vec3 = .{ 2, 2, 2 };
const PAIR_ALONG = 0.25;
/// The touching pair's cutter before its turn (`matrix_test.turnedCutter`): x -2..4,
/// y -0.5..1 and z -0.5..2.5 moved `off` in y, turned about the line.
const PAIR_CUTTER_LO: Vec3 = .{ -2, -0.5, -0.5 };
const PAIR_CUTTER_HI: Vec3 = .{ 4, 1, 2.5 };
const PAIR_LINE: Vec3 = .{ 1, 1, 0 };
/// The thin wall's front bottom edge (y = 1, mirrored y = 4; z = 1 moved by `WALL_SHIFT`,
/// mirrored the other way) and the wall's z shift (`matrix_test.thinWall`); the hull's
/// edge that crosses it, `matrix_test.WALL_HULL`'s points (0, 3, 0) and (3, 1, 2) moved
/// −1 in y; mirrored, y goes to `WALL_MIRROR_Y` less it (the hull mirrored about 2.5 and
/// moved +1).
const WALL_FRONT_Y = 1;
const WALL_BACK_Y = 4;
const WALL_BOTTOM_Z = 1;
const WALL_SHIFT: f64 = 5e-5;
const WALL_HULL_EDGE = [2]Vec3{ .{ 0, 2, 0 }, .{ 3, 0, 2 } };
/// The wall's top (z = 4, moved as its bottom is); the hull's face through its ridge's end
/// (2, 2, 4) and (3, 4, 3), (3, 1, 2), and a point of the hull off that face, (0, 3, 0), as
/// `matrix_test.WALL_HULL` draws them (before the move of −1 in y, or the mirror's).
const WALL_TOP_Z = 4;
const WALL_HULL_SIDE = [3]Vec3{ .{ 2, 2, 4 }, .{ 3, 4, 3 }, .{ 3, 1, 2 } };
const WALL_HULL_INNER: Vec3 = .{ 0, 3, 0 };
const WALL_MIRROR_Y = 5;

test "edge matrix pinched: a face along a thin plate, its box's low bottom edge on the plate's bottom" {
    // A plate t tolerances thick and a box whose bottom, tilted about x, lies inside it:
    // the box's low bottom edge (y = 1) within the tolerance of the plate's bottom (z = 0)
    // or under it by less, the plate left a floor of no thickness along it. The twin: the
    // box lowered until its bottom's high edge is the tolerance and `TWIN_ZONES` zones under
    // the plate's bottom, a hole through the plate
    if (!matrix.FULL or matrix.BLESS) return error.SkipZigTest;
    talloc.begin();
    defer talloc.end();
    var family: Family = try .init("face along a thin plate", matrix.REACH);
    for (matrix.ZONES) |ratio| for (matrix.THICKNESSES) |t| for ([_]f64{ 0.5, 1.5, 2.5 }) |at| for (matrix.ANGLES) |angle| {
        const x = matrix.xsectOf(ratio);
        var name: [160]u8 = undefined;
        const label = try std.fmt.bufPrint(&name, "zone ×{d}, {d} tolerances thick, bottom at {d} of it, {e} rad", .{ ratio, t, at / 2, angle });
        if (!try family.pinched(label)) continue;
        const h = at * t * x / 2;
        const zone = @max(matrix.ZONE, matrix.ZONE * ratio);
        // The bottom's two long edges, turned about x through (2, 2, h)
        const turn = Affine.rotateAbout(.{ 2, PLATE_BOX.pivot[1], h }, vec.X3, angle);
        const low = turn.point(.{ PLATE_BOX.lo[0], PLATE_BOX.lo[1], h });
        const high = turn.point(.{ PLATE_BOX.lo[0], PLATE_BOX.hi[1], h });
        const edge = if (low[2] < high[2]) low else high;
        const top = @max(low[2], high[2]);
        try family.contact(label, @abs(edge[2]), x);
        const down = top + x + TWIN_ZONES * zone;
        try family.twin(label, helpers.boxAt(Tolerance.fromZone(matrix.ZONE), .{ 0, 0, 0 }, .{ THIN_PLATE_SIDE, THIN_PLATE_SIDE, t * x }), matrix.tiltedBox(matrix.ZONE * ratio, .{ PLATE_BOX.lo[0], PLATE_BOX.lo[1], h - down }, .{ PLATE_BOX.hi[0], PLATE_BOX.hi[1], h - down + 1 }, .{ 2, PLATE_BOX.pivot[1], h - down }, vec.X3, angle));
    };
    try family.finish();
}

test "edge matrix pinched: a face along a flat tetrahedron's knife edges, the piece it cuts off thinner than the tolerance" {
    // A tetrahedron 2h thick, its lower edge along x (y = 2, z = -h) and its upper one along
    // y (x = 2, z = h), and a box's top at H over its middle, tilted s about x. The top
    // leaves over it a tetrahedron, its opposite edges the upper edge and the section across
    // the two sides under it at y = 2 - u, 2h(1 - u) apart; and where it crosses the upper
    // edge at y = 2 + v, beyond the lower edge, the piece under it is 2h(1 - v) thick there.
    // Either within the tolerance, the result's two features touch. The twin: every height
    // of the case scaled until that is the tolerance and `TWIN_ZONES` zones (the whole
    // tetrahedron is thinner than that, so no move of the top is enough)
    if (!matrix.FULL or matrix.BLESS) return error.SkipZigTest;
    talloc.begin();
    defer talloc.end();
    var family: Family = try .init("face along knife edges", matrix.REACH);
    for (matrix.ZONES) |ratio| for (matrix.THICKNESSES) |g| for ([_]f64{ -0.6, -0.25, 0, 0.25, 0.6 }) |at| for (matrix.ANGLES) |angle| for (matrix.BOTH) |cut| {
        const x = matrix.xsectOf(ratio);
        var name: [160]u8 = undefined;
        const label = try std.fmt.bufPrint(&name, "zone ×{d}, {d} tolerances thick, top at {d} of it, {e} rad{s}", .{ ratio, g, at, angle, if (cut) ", cut on a diagonal" else "" });
        if (!try family.pinched(label)) continue;
        try family.expect(label, !cut, "a top whole over the tetrahedron");
        const zone = @max(matrix.ZONE, matrix.ZONE * ratio);
        const half = g * x / 2;
        const height = at * g * x;
        const slope = @tan(angle);
        const over = 2 * half * (1 - (height + half) / (2 * half + slope));
        const crossing = (half - height) / slope;
        const thin = if (crossing > 0 and crossing < 1) @min(over, 2 * half * (1 - crossing)) else over;
        try family.contact(label, thin, x);
        const scale = (x + TWIN_ZONES * zone) / thin;
        const h = scale * half;
        const top = scale * height;
        const points = [_]Vec3{ .{ 1, 2, -h }, .{ 3, 2, -h }, .{ 2, 1, h }, .{ 2, 3, h } };
        try family.twin(label, matrix.hullOf(matrix.ZONE, &points), matrix.tiltedBox(matrix.ZONE * ratio, .{ 0, 0, top - 1 }, .{ 4, 4, top }, .{ 2, 2, top }, vec.X3, std.math.atan(scale * slope)));
    };
    try family.finish();
}

test "edge matrix pinched: a face at a hollow box's wall, the cutter's face edge on the void's side" {
    // A box with a void, its wall toward -x w tolerances thick, and a box whose +x face, d
    // tolerances from the void's side and tilted about y, has an edge within the tolerance
    // of the void's -x face: the wall left between them no thicker along that edge. The
    // twin: the cutter moved +x until its face is the tolerance and `TWIN_ZONES` zones
    // inside the void everywhere, a hole into it
    if (!matrix.FULL or matrix.BLESS) return error.SkipZigTest;
    talloc.begin();
    defer talloc.end();
    var family: Family = try .init("face at a hollow box's wall", matrix.REACH);
    for (matrix.ZONES) |ratio| for (matrix.THICKNESSES) |w| for ([_]f64{ -1.1, -0.5, 0, 0.5, 1.1 }) |d| for (matrix.ANGLES) |angle| {
        const x = matrix.xsectOf(ratio);
        var name: [160]u8 = undefined;
        const label = try std.fmt.bufPrint(&name, "zone ×{d}, wall {d} tolerances, face {d} from the void, {e} rad", .{ ratio, w, d, angle });
        if (!try family.pinched(label)) continue;
        const wall = w * x;
        const face = wall + d * x;
        const zone = @max(matrix.ZONE, matrix.ZONE * ratio);
        // The +x face's edges at z 1.5 and 2.5, turned about y through (face, 2, 2)
        const turn = Affine.rotateAbout(.{ face, CUTTER_PIVOT[0], CUTTER_PIVOT[1] }, vec.Y3, angle);
        var nearest: f64 = std.math.inf(f64);
        var least: f64 = std.math.inf(f64);
        for ([_]f64{ CUTTER_LO[1], CUTTER_HI[1] }) |z| {
            const p = turn.point(.{ face, CUTTER_PIVOT[0], z });
            nearest = @min(nearest, @abs(p[0] - wall));
            least = @min(least, p[0]);
        }
        try family.contact(label, nearest, x);
        const shift = wall + x + TWIN_ZONES * zone - least;
        try family.twin(label, matrix.hollow(wall), matrix.tiltedBox(matrix.ZONE * ratio, .{ CUTTER_BACK + shift, CUTTER_LO[0], CUTTER_LO[1] }, .{ face + shift, CUTTER_HI[0], CUTTER_HI[1] }, .{ face + shift, CUTTER_PIVOT[0], CUTTER_PIVOT[1] }, vec.Y3, angle));
    };
    try family.finish();
}

test "edge matrix pinched: a box in a slab's top by its edge off the top's plane, its bottom edge on the slab's underside" {
    // The slab whose edge lies l tolerances off its top's plane (`drawn.lippedSlabTurned`)
    // and a box inside its top, its side o tolerances in from the edge, its bottom h
    // tolerances over it: the box's bottom edge within the tolerance of the slab's
    // underside face, the hull's face under that edge (its corners (3, 0, 2), (4, 2, 0) and
    // (0, 1, 2)), which leans in under the top: the rim between the pocket and the
    // underside no thicker along it. The twin: the box moved in across the edge until its
    // bottom edge is the tolerance and `TWIN_ZONES` zones inside the underside
    if (!matrix.FULL or matrix.BLESS) return error.SkipZigTest;
    talloc.begin();
    defer talloc.end();
    var family: Family = try .init("box at an edge off its top's plane", matrix.REACH);
    const x = drawn.LIP_TOLERANCE.xsect;
    const zone = drawn.LIP_TOLERANCE.zone;
    for (matrix.LIPS) |lip| for (matrix.LIP_TURNS) |turn| for (matrix.BOTH) |mirrored| for (matrix.LIP_ACROSS) |o| for (matrix.BOTH) |outside| for (matrix.LIP_OVER_EDGE) |h| {
        var name: [240]u8 = undefined;
        const label = try std.fmt.bufPrint(&name, "edge {d} tolerances over, cut at {e}{s}: a box {s}, its bottom edge {d} tolerances in from the edge and {d} over it", .{ lip, turn, if (mirrored) ", mirrored" else "", if (outside) "outside" else "inside", o, h });
        if (!try family.pinched(label)) continue;
        const under = underside(mirrored);
        const frame = drawn.lipFrame(mirrored, false);
        const lo: f64 = if (outside) o * x - 1 else o * x;
        const z = drawn.LIP_Z + h * x;
        // The box's bottom edge across the edge from it, its ends along the edge
        var depth: f64 = -std.math.inf(f64);
        var nearest: f64 = std.math.inf(f64);
        for ([_]f64{ -0.5, 0.5 }) |along| {
            const p = vec.add(vec.addScaled(vec.addScaled(frame.origin, frame.along, along), frame.inward, lo), .{ 0, 0, z });
            const s = vec.dot(under.normal, p) - under.offset;
            depth = @max(depth, s);
            nearest = @min(nearest, @abs(s));
        }
        try family.contact(label, nearest, x);
        // Each tolerance across moves the edge `vec.dot(normal, inward)` off the plane
        const across = (-(x + TWIN_ZONES * zone) - depth) / vec.dot(under.normal, frame.inward);
        const shape: drawn.LipShape = .{ .by_edge = .{ .{ -0.5, lo + across, z }, .{ 0.5, lo + across + 1, 3 } } };
        try family.twin(label, drawn.lippedSlabTurned(lip * x, turn, mirrored), drawn.lipOperand(shape, lip * x, mirrored));
    };
    try family.finish();
}

/// The slab's underside under its edge off the top's plane: the plane of the lipped hull's
/// face through its corners (3, 0, 2), (4, 2, 0) and (0, 1, 2), nudged and mirrored as
/// `drawn.lippedHull` places them, its unit normal out of the hull.
fn underside(mirrored: bool) struct { normal: Vec3, offset: f64 } {
    var points: [3]Vec3 = .{ drawn.LIPPED_HULL[3], drawn.LIPPED_HULL[5], drawn.LIPPED_HULL[6] };
    var inner = drawn.LIPPED_HULL[1];
    const nudge: Vec3 = .{ drawn.LIP_NUDGE[0], if (mirrored) -drawn.LIP_NUDGE[1] else drawn.LIP_NUDGE[1], drawn.LIP_NUDGE[2] };
    for (&points) |*p| {
        if (mirrored) p[1] = 4 - p[1];
        p.* = vec.add(p.*, nudge);
    }
    if (mirrored) inner[1] = 4 - inner[1];
    inner = vec.add(inner, nudge);
    var normal = vec.normalized(vec.cross(vec.sub(points[1], points[0]), vec.sub(points[2], points[0]))).?;
    if (vec.dot(normal, vec.sub(inner, points[0])) > 0) normal = vec.neg(normal);
    return .{ .normal = normal, .offset = vec.dot(normal, points[0]) };
}

test "edge matrix pinched: a ridge in a face, the notched block's far top edge on the plate's top" {
    // A notched block whose ridge lies l tolerances off a plate's face y = 0, its shallow
    // face from the ridge turned by θ: an edge of that face (the ridge, or the far edge 3
    // along) within the tolerance of the plate's top; the plate keeps a fin over the face
    // no thicker there. The twin: the block lifted until its
    // shallow face is the tolerance and `TWIN_ZONES` zones over the plate's top, the plate
    // cut through
    if (!matrix.FULL or matrix.BLESS) return error.SkipZigTest;
    talloc.begin();
    defer talloc.end();
    var family: Family = try .init("ridge in a face, shallow to it", matrix.REACH);
    for (matrix.ZONES) |ratio| for (matrix.RIDGE_TURNS) |turn| for ([_]f64{ 1, -1 }) |sign| for (matrix.RIDGE_LIFTS) |l| for (matrix.BOTH) |mirrored| {
        const x = matrix.xsectOf(ratio);
        var name: [240]u8 = undefined;
        const label = try std.fmt.bufPrint(&name, "zone ×{d}, {s}, a {s} turned {e}, its ridge {d} tolerances off{s}", .{ ratio, "a plate", "notched block", sign * turn, l, if (mirrored) ", mirrored" else "" });
        if (!try family.pinched(label)) continue;
        const zone = @max(matrix.ZONE, matrix.ZONE * ratio);
        // The ridge and the far edge, turned about the ridge and lifted (mirrored in x,
        // the plate's own mirror, y as it is)
        const ridge = l * x;
        const far = ridge + RIDGE_FACE_LENGTH * @sin(sign * turn);
        try family.contact(label, @min(@abs(ridge), @abs(far)), x);
        const lift = x + TWIN_ZONES * zone - @min(ridge, far);
        try family.twin(label, helpers.boxAt(Tolerance.fromZone(matrix.ZONE * ratio), .{ -5, -2, -1 }, .{ 5, 0, 3 }), drawn.ridgePrism(&drawn.RIDGE_NOTCHED, sign * turn, if (mirrored) vec.X3 else null, ridge + lift));
    };
    try family.finish();
}

test "edge matrix pinched: two solids touching along a line, joined into one by a cutter" {
    // Two boxes touching along x = y = 1 and a box whose face is turned by φ about that
    // line and moved d tolerances off it: the cutter reaching into both boxes past the
    // tolerance joins them into one solid, the line past the tolerance outside it, so the
    // union keeps that solid touching itself along the line. The refusal follows the
    // line: the second box moved along it keeps the contact and every other feature and is
    // refused alike (which does not show where on the line); moved off it, the tolerance
    // and `TWIN_ZONES` zones along the cutter's face (its distance from the face kept),
    // the twin, made
    if (!matrix.FULL or matrix.BLESS) return error.SkipZigTest;
    talloc.begin();
    defer talloc.end();
    var family: Family = try .init("solids touching along a line", matrix.REACH);
    var buffer: [2 * matrix.DISTANCES.len]f64 = undefined;
    for (matrix.ZONES) |ratio| for (matrix.TURNS) |phi| for (signedLadder(&buffer)) |d| {
        const x = matrix.xsectOf(ratio);
        var name: [160]u8 = undefined;
        const label = try std.fmt.bufPrint(&name, "zone ×{d}, turned {d}, {d} tolerances off the line", .{ ratio, phi, d });
        if (!try family.pinched(label)) continue;
        const zone = @max(matrix.ZONE, matrix.ZONE * ratio);
        // How deep each box's corners lie in the cutter, and how far the line lies out of it
        const into_left = cutterDepth(.{ PAIR_LEFT_LO, PAIR_LEFT_HI }, phi, d * x);
        const into_right = cutterDepth(.{ PAIR_RIGHT_LO, PAIR_RIGHT_HI }, phi, d * x);
        const line_out = -cutterDepthAt(PAIR_LINE, phi, d * x);
        // The boxes touch along the line by construction: the case is one solid there
        try family.expect(label, into_left > x and into_right > x and line_out > x, "the cutter joining both boxes, the line outside it");
        const apart = vec.scale(.{ @cos(phi), @sin(phi), 0 }, x + TWIN_ZONES * zone);
        try family.twin(label, pairMoved(apart), matrix.turnedCutter(matrix.ZONE * ratio, phi, d * x));
        try family.refusedAlike(label, pairMoved(.{ 0, 0, PAIR_ALONG }), matrix.turnedCutter(matrix.ZONE * ratio, phi, d * x));
    };
    try family.finish();
}

test "edge matrix pinched: a notch's apex on a plate's front, between two strips the two solids lie on each other over" {
    // A solid's front, y = 0, notched down to an apex d tolerances under the top edge of a plate
    // whose front turns away from it about that edge: the apex d times the angle's sine off the
    // plate's front, and the fronts on each other either side of the notch, from the edge's ends
    // down to it. The union is one solid over those strips, which meet at the apex alone. The
    // twin: the plate moved off along y until its front is the tolerance and `TWIN_ZONES` zones
    // from the solid's
    if (!matrix.FULL or matrix.BLESS) return error.SkipZigTest;
    talloc.begin();
    defer talloc.end();
    var family: Family = try .init("notch apex at an edge", matrix.REACH);
    var buffer: [2 * matrix.DISTANCES.len]f64 = undefined;
    for (matrix.ZONES) |ratio| for (signedLadder(&buffer)) |d| for (matrix.ANGLES) |angle| {
        const x = matrix.xsectOf(ratio);
        var name: [160]u8 = undefined;
        const label = try std.fmt.bufPrint(&name, "zone ×{d}, apex {d} tolerances under the edge, {e} rad", .{ ratio, d, angle });
        if (!try family.pinched(label)) continue;
        try family.expect(label, d > 0, "an apex under the edge, beside the plate's front");
        try family.contact(label, d * x * @sin(angle), x);
        const off = x + TWIN_ZONES * @max(matrix.ZONE, matrix.ZONE * ratio);
        try family.twin(label, helpers.notchedPrism(Tolerance.fromZone(matrix.ZONE), 1 - d * x), matrix.tiltedBox(matrix.ZONE * ratio, .{ 0, off, 0.5 }, .{ 10, 5 + off, 1 }, .{ 0, off, 1 }, vec.X3, angle));
    };
    try family.finish();
}

/// The signed ladder of `matrix_test.DISTANCES`, the full tier's.
fn signedLadder(buffer: []f64) []const f64 {
    var n: usize = 0;
    for (matrix.DISTANCES) |d| {
        buffer[n] = d;
        n += 1;
        if (d == 0) continue;
        buffer[n] = -d;
        n += 1;
    }
    return buffer[0..n];
}

/// How deep the deepest corner (in x and y) of the box `box` lies in the touching pair's
/// cutter moved `off` and turned by `phi`: negative when every corner lies out of it.
fn cutterDepth(box: [2]Vec3, phi: f64, off: f64) f64 {
    var deepest: f64 = -std.math.inf(f64);
    for ([_]f64{ box[0][0], box[1][0] }) |cx| for ([_]f64{ box[0][1], box[1][1] }) |cy| {
        deepest = @max(deepest, cutterDepthAt(.{ cx, cy, 0 }, phi, off));
    };
    return deepest;
}

/// How deep `p` (in x and y) lies in that cutter: its least distance in from the cutter's
/// sides, negative outside.
fn cutterDepthAt(p: Vec3, phi: f64, off: f64) f64 {
    const back = Affine.rotateAbout(PAIR_LINE, vec.Z3, -phi).point(p);
    const lo = PAIR_CUTTER_LO[1] + off;
    const hi = PAIR_CUTTER_HI[1] + off;
    return @min(@min(back[0] - PAIR_CUTTER_LO[0], PAIR_CUTTER_HI[0] - back[0]), @min(back[1] - lo, hi - back[1]));
}

/// The touching pair, its second box moved by `by`: one body of two solids.
fn pairMoved(by: Vec3) !Body {
    var left = try helpers.boxAt(Tolerance.fromZone(matrix.ZONE), PAIR_LEFT_LO, PAIR_LEFT_HI);
    defer left.deinit();
    var right = try helpers.boxAt(Tolerance.fromZone(matrix.ZONE), vec.add(PAIR_RIGHT_LO, by), vec.add(PAIR_RIGHT_HI, by));
    defer right.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return pipeline.boolean(talloc.allocator(), &left, &right, .@"union", .{}, &diag, null);
}

test "edge matrix pinched: a plate joined to a thin wall, a hull's edge across the wall's bottom edge" {
    // The union of a plate and a thin wall (a box less a cavity) and a hull nudged along x
    // and up: the hull's edge from (0, 2, 0) to (3, 0, 2) (nudged) crosses the plane of
    // the wall's front face y = 1 at x = 1.5 + along, z = 1 + up, by the wall's front
    // bottom edge (z = 1 less 5e-5; mirrored, the back edge y = 4 and z = 1 plus 5e-5):
    // the two edges' distance |up ± 5e-5| / √2 within the tolerance at every nudge up the
    // ladder takes short of its clear 5, the difference leaving the wall touching itself
    // at the crossing. The hull's top ridge, from (along, 3) to (2 + along, 1) at
    // z = 4 + up, lies along the wall's top as near (|up ± 5e-5|) where the ladder's
    // cases are refused at it first (117 of the difference's 685 refusals run alone).
    //
    // The twin: the hull lifted until its edge is the tolerance and `TWIN_ZONES` zones over
    // the wall's, and further where the lift brings the hull's face through the ridge's
    // end V = (2 + along, 1, 4 + up) within as much of the wall's top corner by it
    // (x = 2 + g / 2): under that face as far (bp's hull lifted 3.5 tolerances over a wall
    // 2.1 thick, that face 0.9 of a tolerance from the corner, is refused
    // `below_feature_size` by design). Lifted, V stands clear over the wall's top. Lowered
    // instead (2026-12-22, all 615 run once), V lies in the wall's front face's plane 3.5
    // tolerances under the top, its edges to (3, 0, 2) and (0, 2, 0) passing the wall's
    // upright front edge at x = 2 + g / 2: the edge to (3, 0, 2) at |g / 2 − along| / √2
    // tolerances, its nearest point inside the edge; the edge to (0, 2, 0) nearest at V
    // itself, |g / 2 − along| off (its line's nearest point lies past V when g / 2 > along):
    // where |g / 2 − along| is 1.25 (wall 2.5 along 0, wall 3 along 0.25) the first is 0.88
    // of a tolerance, and 40 of those lowered twins are refused `pinched` at V; where it is
    // 1.5 or more none is, and the rest are made or refused otherwise
    if (!matrix.FULL or matrix.BLESS) return error.SkipZigTest;
    talloc.begin();
    defer talloc.end();
    var family: Family = try .init("plate joined to a thin wall", matrix.PLATE_REACH);
    const x = Tolerance.fromZone(matrix.WALL_ZONE).xsect;
    const zone = matrix.WALL_ZONE;
    for (matrix.WALL_GAPS) |g| for (matrix.WALL_PLATE_SIDES) |p| for (matrix.BOTH) |mirrored| for (matrix.WALL_HULL_ALONG) |along| for (matrix.WALL_HULL_UP) |up| {
        var name: [240]u8 = undefined;
        const label = try std.fmt.bufPrint(&name, "wall {d} tolerances, plate's side {d} from its middle{s}: a hull nudged {d} along and {d} up", .{ g, p, if (mirrored) ", mirrored" else "", along, up });
        if (!try family.pinched(label)) continue;
        const crossing = wallCrossing(along * x, up * x, mirrored);
        try family.contact(label, @abs(crossing.over), x);
        // Lifting the hull by u moves its edge u / √2 up from the wall's
        const clear = x + TWIN_ZONES * zone;
        var lift = (clear - crossing.over) * std.math.sqrt2;
        // And the wall's top corner by the ridge's end clear of the hull's face through
        // that end, which a lift sweeps past it: over it, or under it as far
        const corner: Vec3 = .{ matrix.WALL_AT + g * x / 2, if (mirrored) WALL_BACK_Y else WALL_FRONT_Y, WALL_TOP_Z + (if (mirrored) WALL_SHIFT else -WALL_SHIFT) };
        const side = wallSide(along * x, up * x + lift, mirrored);
        const out = vec.dot(side.normal, corner) - side.offset;
        if (@abs(out) < clear) lift += (out + clear) / side.normal[2];
        try family.twin(label, matrix.plateOnWall(g * x, p * x, mirrored), matrix.wallHull(along * x, up * x + lift, mirrored));
    };
    try family.finish();
}

/// The plane of the hull's face through its ridge's end by the wall's top corner (the
/// hull's points (2, 2, 4), (3, 4, 3) and (3, 1, 2), placed as `matrix_test.wallHull`
/// places them, nudged `along` and `up`), its unit normal out of the hull.
fn wallSide(along: f64, up: f64, mirrored: bool) struct { normal: Vec3, offset: f64 } {
    var points = WALL_HULL_SIDE;
    var inner = WALL_HULL_INNER;
    for ([_]*Vec3{ &points[0], &points[1], &points[2], &inner }) |q| {
        q[1] = if (mirrored) WALL_MIRROR_Y - (q[1] - 1) else q[1] - 1;
        q.* = vec.add(q.*, .{ along, 0, up });
    }
    var normal = vec.normalized(vec.cross(vec.sub(points[1], points[0]), vec.sub(points[2], points[0]))).?;
    if (vec.dot(normal, vec.sub(inner, points[0])) > 0) normal = vec.neg(normal);
    return .{ .normal = normal, .offset = vec.dot(normal, points[0]) };
}

/// The hull's edge (`WALL_HULL_EDGE`, nudged `along` and `up`, mirrored) and the wall's
/// front bottom edge (the back one mirrored) along x: their distance, signed positive
/// with the hull's edge over the wall's (a skew pair; the hull's edge crosses the plane of
/// the wall's front face at x = 1.5 + along, over the wall's edge).
fn wallCrossing(along: f64, up: f64, mirrored: bool) struct { over: f64 } {
    var ends = WALL_HULL_EDGE;
    for (&ends) |*e| {
        if (mirrored) e[1] = WALL_MIRROR_Y - e[1];
        e.* = vec.add(e.*, .{ along, 0, up });
    }
    const y: f64 = if (mirrored) WALL_BACK_Y else WALL_FRONT_Y;
    const z: f64 = WALL_BOTTOM_Z + (if (mirrored) WALL_SHIFT else -WALL_SHIFT);
    const dir = vec.sub(ends[1], ends[0]);
    // Perpendicular to x and to the hull's edge, upward
    var normal = vec.normalized(vec.cross(vec.X3, dir)).?;
    if (normal[2] < 0) normal = vec.neg(normal);
    return .{ .over = vec.dot(vec.sub(ends[0], .{ 0, y, z }), normal) };
}

/// The tip a wedge cuts off a block at its front top edge (`tipOf`): how far apart its two
/// opposite edges are, one the block's top's on a side of the wedge and one its front's on
/// the other side, and how far past the block's end the ridge leaves the front (negative
/// before it).
const Tip = struct { apart: f64, past: f64 };

/// The tip of the wedge whose ridge passes `point` at `angle` to the edge from `corner` to
/// `end`, `inward` back along it: the edge on the front y = 0, under or over the top
/// z = `top` by its ends' offsets, the block's end face at `end`'s x. The wedge's faces cross
/// the edge, the ridge crosses the top and the front, and those four places are the tip's
/// corners. Past the end the edge ends in its corner, and the ridge and the wedge's face leave
/// by the end face, one vertex at their middle where within the tolerance `xsect` of each
/// other.
fn tipOf(point: Vec3, angle: f64, inward: Vec3, corner: Vec3, end: Vec3, top: f64, xsect: f64) Tip {
    const wedge: matrix.OffEndWedge = .of(angle, inward);
    const along = vec.sub(end, corner);
    const over = through(point, wedge.ridge, vec.Z3, top);
    const front = through(point, wedge.ridge, vec.Y3, 0);
    var apart = std.math.inf(f64);
    for ([_]f64{ 1, -1 }) |side| {
        const near = wedge.normal(side);
        const far = wedge.normal(-side);
        var a = through(corner, along, near, vec.dot(near, point));
        var b = through(corner, along, far, vec.dot(far, point));
        var c = front;
        if (front[0] > end[0]) {
            const ridge = through(point, wedge.ridge, vec.X3, end[0]);
            const face = if (b[0] < end[0]) through(b, vec.sub(front, b), vec.X3, end[0]) else end;
            c = if (vec.distance(ridge, face) <= xsect) vec.scale(vec.add(ridge, face), 0.5) else face;
        }
        // Both past the end: the edge meets neither face, and the two are one corner
        if (a[0] > end[0] and b[0] > end[0]) continue;
        if (a[0] > end[0]) a = end;
        if (b[0] > end[0]) b = end;
        apart = @min(apart, segmentsApart(.{ over, a }, .{ b, c }));
    }
    return .{ .apart = apart, .past = front[0] - end[0] };
}

/// The least distance of two segments: their lines' where the nearest places of both lie
/// inside them, else an end's of one from the other.
fn segmentsApart(one: [2]Vec3, other: [2]Vec3) f64 {
    var least = std.math.inf(f64);
    for ([_][2][2]Vec3{ .{ one, other }, .{ other, one } }) |pair| for (pair[0]) |p| {
        const d = vec.sub(pair[1][1], pair[1][0]);
        const t = std.math.clamp(vec.dot(vec.sub(p, pair[1][0]), d) / vec.dot(d, d), 0, 1);
        least = @min(least, vec.distance(p, vec.addScaled(pair[1][0], d, t)));
    };
    const u = vec.sub(one[1], one[0]);
    const v = vec.sub(other[1], other[0]);
    const w = vec.sub(other[0], one[0]);
    const n = vec.cross(u, v);
    const square = vec.dot(n, n);
    const s = vec.dot(vec.cross(w, v), n) / square;
    const t = vec.dot(vec.cross(w, u), n) / square;
    return if (s >= 0 and s <= 1 and t >= 0 and t <= 1) @min(least, @abs(vec.dot(w, n)) / @sqrt(square)) else least;
}

/// Where the line through `p` along `d` meets the plane of normal `n` at `offset`.
fn through(p: Vec3, d: Vec3, n: Vec3, offset: f64) Vec3 {
    return vec.addScaled(p, d, (offset - vec.dot(n, p)) / vec.dot(n, d));
}

test "edge matrix pinched: a ridge by a chain's edge joined on a line off its end, the tip it cuts off the edge" {
    // The wedge's ridge 1.5 tolerances into the block at 0.3 rad to its edge: the
    // intersection is the tip between the wedge's faces and the block's top and front, a
    // tetrahedron whose two opposite edges on those lie nearer than the tolerance, by the
    // edge's far end, where the end face cuts it off, or half along an edge off the top's
    // plane (1.983 and 1.979 zones; on it 2.02, made). The twin: the ridge deeper until they
    // are the tolerance and `TWIN_ZONES` zones apart, and back from the end until the tip is
    // as clear of it
    if (!matrix.FULL or matrix.BLESS) return error.SkipZigTest;
    talloc.begin();
    defer talloc.end();
    var family: Family = try .init("edge joined on a line off its end", matrix.REACH);
    const Reader = struct {
        family: *Family,
        top: f64,

        pub fn notBuilt(_: @This(), _: []const u8, _: usize) !void {}

        pub fn case(self: @This(), label: []const u8, first: *const Body, place: matrix.OffEndPlace) !void {
            if (!try self.family.pinched(label)) return;
            const angle = place.meet.across orelse return self.family.expect(label, false, "a ridge");
            const x = matrix.xsectOf(1);
            const corner: Vec3 = .{ 0, 0, matrix.OFF_END_LOW };
            try self.family.contact(label, tipOf(place.point, angle, place.inward, corner, place.end, self.top, x).apart, x);
            const point = clearTip(place.point, place.into, angle, place.inward, corner, place.end, self.top);
            try self.family.twin(label, helpers.moved(first, vec.ZERO3), matrix.offEndMeeting(place.meet, point, place.inward));
        }
    };
    for (matrix.OFF_END_STEPS) |config| for (matrix.OFF_END_HEIGHTS) |height| {
        const h = height[0] * matrix.xsectOf(1) + height[1] * matrix.OFF_END_BAND;
        const top = matrix.OFF_END_LOW - (if (config.off_plane) h else 0);
        try matrix.offEndCases(Reader{ .family = &family, .top = top }, config, height, .line, &matrix.OFF_END_ALONG, &matrix.OFF_END_MEETS, &matrix.OFF_END_ATS);
    };
    try family.finish();
}

/// The place of a wedge's ridge `into` the block and back from its end from `point`, until its
/// tip (`tipOf`) is the tolerance and `TWIN_ZONES` zones across, and as far from the end.
fn clearTip(point: Vec3, into: Vec3, angle: f64, inward: Vec3, corner: Vec3, end: Vec3, top: f64) Vec3 {
    const x = matrix.xsectOf(1);
    const clear = x + TWIN_ZONES * matrix.ZONE;
    // Clear of the end the tip grows as its depth does; the edge's offset from the top is
    // under the tolerance, so a tolerance past the depth that makes it so is enough
    const inside = vec.addScaled(point, inward, 1);
    const unit = tipOf(vec.addScaled(inside, into, 1e-2), angle, inward, corner, end, top, x).apart / 1e-2;
    const deep = vec.addScaled(point, into, clear / unit + x);
    const past = tipOf(deep, angle, inward, corner, end, top, x).past;
    return if (past > -clear) vec.addScaled(deep, inward, past + clear) else deep;
}

test "edge matrix pinched: a ridge by a gapped edge, the tip it cuts off the edge" {
    // The same tip off a box's front top edge whose ends carry gaps, the ridge at 0.3 rad
    // through the top 3.25 zones in: its two opposite edges 1.5475 zones apart
    if (!matrix.FULL or matrix.BLESS) return error.SkipZigTest;
    talloc.begin();
    defer talloc.end();
    var family: Family = try .init("a corner, a ridge or a side by a gapped edge, across it", matrix.REACH);
    const x = matrix.xsectOf(1);
    const corner: Vec3 = .{ 0, 0, matrix.GAP_BOX[2] };
    const end: Vec3 = .{ matrix.GAP_BOX[0], 0, matrix.GAP_BOX[2] };
    for (matrix.GAP_ENDS) |ends| for (std.enums.values(matrix.GapMeet)) |meet| for (matrix.GAP_ACROSS) |across| for (matrix.BOTH) |swapped| {
        const s = across.xsects * x + across.gaps * @max(ends.gaps[0], ends.gaps[1]) * matrix.ZONE + across.bands * matrix.GAP_BAND;
        var name: [200]u8 = undefined;
        const label = try std.fmt.bufPrint(&name, "{s}, {t} {e} across the edge ({d} tolerances, {d} gaps, {d} bands){s}", .{ ends.name, meet, s, across.xsects, across.gaps, across.bands, if (swapped) ", the meeting solid first" else "" });
        if (!try family.pinched(label)) continue;
        if (meet != .ridge_turned) {
            try family.expect(label, false, "a ridge at an angle to the edge");
            continue;
        }
        const point: Vec3 = .{ matrix.GAP_ALONG, s, matrix.GAP_BOX[2] };
        try family.contact(label, tipOf(point, matrix.GAP_RIDGE_ANGLE, vec.X3, corner, end, matrix.GAP_BOX[2], x).apart, x);
        const inside: Vec3 = .{ 0, std.math.sqrt1_2, -std.math.sqrt1_2 };
        const box = matrix.gapEdgeBox(ends);
        const wedge = matrix.gapMeeting(meet, clearTip(point, inside, matrix.GAP_RIDGE_ANGLE, vec.X3, corner, end, matrix.GAP_BOX[2]));
        try if (swapped) family.twin(label, wedge, box) else family.twin(label, box, wedge);
    };
    try family.finish();
}

test "edge matrix pinched: every section's cases refused pinched are checked here" {
    // A case refused `pinched` in a section this file does not walk (`COVERED`) goes
    // unchecked: a bless that adds one fails here until a family checks it
    if (!matrix.FULL or matrix.BLESS) return error.SkipZigTest;
    var unchecked: usize = 0;
    // The covered sections met, so a file this cannot read (no section found) fails here
    // too, not only in the families' tests
    var covered_met: usize = 0;
    var sections = matrix.Sections{ .text = matrix.OUTCOMES };
    while (sections.next()) |section| {
        const covered = for (COVERED) |name| {
            if (std.mem.eql(u8, name, section.family)) break true;
        } else false;
        if (covered) {
            covered_met += 1;
            continue;
        }
        var lines = std.mem.splitScalar(u8, section.lines, '\n');
        while (lines.next()) |line| if (refusedPinched(line)) {
            unchecked += 1;
            std.debug.print("pinched contact: the case {s} of \"{s}\" is refused pinched and no family of src/boolean/pinched_contact_test.zig checks its contact; add one\n", .{ line[0..std.mem.indexOfScalar(u8, line, '\t').?], section.family });
        };
    }
    try std.testing.expectEqual(COVERED.len, covered_met);
    try std.testing.expectEqual(0, unchecked);
}

/// A family's section of the outcome file and its checks' tally: every case refused
/// `pinched` there met (`pinched`), its contact asserted (`contact`) and its twin run
/// (`twin`); a failure printed with the case and counted, the family failing at `finish`.
const Family = struct {
    name: []const u8,
    section: []const u8,
    /// How far the family's solids reach from the origin (`matrix_test`'s tally's).
    reach: f64,
    /// The cases of the section refused `pinched`, and those the family's walk met.
    refused: usize,
    met: usize = 0,
    finds: usize = 0,

    fn init(name: []const u8, reach: f64) !Family {
        const section = matrix.sectionOf(matrix.OUTCOMES, name) orelse {
            std.debug.print("pinched contact: no section \"{s}\" in the outcome file\n", .{name});
            return error.PinchedSectionMissing;
        };
        var refused: usize = 0;
        var lines = std.mem.splitScalar(u8, section, '\n');
        while (lines.next()) |line| refused += @intFromBool(refusedPinched(line));
        return .{ .name = name, .section = section, .reach = reach, .refused = refused };
    }

    /// Whether the case `label` is one of the section's refused `pinched`.
    fn pinched(self: *Family, label: []const u8) !bool {
        const key = matrix.keyOf(label);
        var lines = std.mem.splitScalar(u8, self.section, '\n');
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, &key) or line.len <= key.len or line[key.len] != '\t') continue;
            if (!refusedPinched(line)) return false;
            self.met += 1;
            return true;
        }
        return false;
    }

    /// The case's contact: `distance` within the tolerance `xsect`.
    fn contact(self: *Family, label: []const u8, distance: f64, xsect: f64) !void {
        if (distance <= xsect) return;
        self.finds += 1;
        std.debug.print("pinched contact, {s}: {s}: refused pinched with no contact built (distance {e}, tolerance {e})\n", .{ self.name, label, distance, xsect });
    }

    /// A condition `what` of the case's contact other than a distance, `holds`.
    fn expect(self: *Family, label: []const u8, holds: bool, what: []const u8) !void {
        if (holds) return;
        self.finds += 1;
        std.debug.print("pinched contact, {s}: {s}: refused pinched without {s}\n", .{ self.name, label, what });
    }

    /// The twin `a`, `b`, made under the matrix's step.
    fn twin(self: *Family, label: []const u8, a: anyerror!Body, b: anyerror!Body) !void {
        const code = try self.run(label, a, b) orelse return;
        self.finds += 1;
        std.debug.print("pinched contact, {s}: {s}: the clear-gap twin refused {t}\n", .{ self.name, label, code });
    }

    /// The case moved keeping its contact, `a` and `b`, refused `pinched` as the case is.
    fn refusedAlike(self: *Family, label: []const u8, a: anyerror!Body, b: anyerror!Body) !void {
        const code = try self.run(label, a, b);
        if (code == .pinched) return;
        self.finds += 1;
        std.debug.print("pinched contact, {s}: {s}: moved along its contact, {s}{t}\n", .{ self.name, label, if (code == null) "made" else "refused ", code orelse .pinched });
    }

    /// `a` and `b` under `matrix_test.step`, at the family's `reach`: null when made, else
    /// the code refused; an oracle failing fails the test.
    fn run(self: *Family, label: []const u8, a: anyerror!Body, b: anyerror!Body) !?diagnostics.Code {
        var first = a catch |err| {
            if (b) |built| {
                var second = built;
                second.deinit();
            } else |_| {}
            return self.unbuilt(label, err);
        };
        defer first.deinit();
        var second = b catch |err| return self.unbuilt(label, err);
        defer second.deinit();
        var results: [3]Body = undefined;
        var made: usize = 0;
        defer for (results[0..made]) |*r| r.deinit();
        const ended = matrix.step(&first, &second, false, self.reach, std.hash.Wyhash.hash(0, label), &results, &made) catch |err| {
            std.debug.print("pinched contact, {s}: {s}: an oracle failed: {t}\n", .{ self.name, label, err });
            return err;
        };
        return switch (ended) {
            .made => null,
            .refused => |r| r.code,
            else => unreachable,
        };
    }

    fn unbuilt(self: *Family, label: []const u8, err: anyerror) anyerror {
        std.debug.print("pinched contact, {s}: {s}: an operand not built: {t}\n", .{ self.name, label, err });
        return err;
    }

    /// Fails on a find, or where the walk missed a case of the section refused `pinched`.
    fn finish(self: *const Family) !void {
        std.debug.print("pinched contact, {s}: {d} cases refused pinched, {d} checked, {d} finds\n", .{ self.name, self.refused, self.met, self.finds });
        if (self.met != self.refused) return error.PinchedCaseMissed;
        if (self.finds > 0) return error.PinchedWithoutContact;
    }
};

/// Whether the outcome line `line` is a case's own refusal `pinched` (not a next step's).
fn refusedPinched(line: []const u8) bool {
    const tab = std.mem.indexOfScalar(u8, line, '\t') orelse return false;
    const ended = line[tab + 1 ..];
    return ended.len == 9 and std.mem.endsWith(u8, ended, ":pinched");
}
