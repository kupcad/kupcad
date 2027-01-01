//! Extrusions of the sketch faces: the counts, the checker, the bounds, and every face's
//! outward normal pointing away from the material (what the checker's orientation rules
//! do not yet test).

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const Affine = @import("../math/mat.zig").Affine;
const Body = @import("../topology/body.zig").Body;
const check = @import("../topology/check.zig");
const mass = @import("../measure/mass.zig");
const geometry = @import("../geometry/types.zig");
const canonical = @import("../geometry/canonical.zig");
const curves = @import("../geometry/curves.zig");
const nurbs = @import("../geometry/nurbs.zig");
const types = @import("../topology/types.zig");
const sew = @import("sew.zig");
const primitives = @import("primitives.zig");
const sweep = @import("sweep.zig");
const bbox = @import("../topology/bbox.zig");
const test_helpers = @import("../test_helpers.zig");
const test_moves = @import("../test_moves.zig");
const expectValid = test_helpers.expectValid;
const expectVec = test_helpers.expectVec;
const expectCounts = test_helpers.expectCounts;
const warned = test_helpers.warned;
const Vec3 = vec.Vec3;

const tol = Tolerance.fromZone(1e-5);
/// The zone the level sides' profiles are drawn at, finer than they are turned at.
const level_fine = Tolerance.fromZone(1e-7);
/// A turn past the half by less than one, and how large its profile and tolerance are: from a
/// zone of 1e-5 to one of 10.
const LONG_TURN: f64 = 4;

/// Discs reaching so many zones past the axis, their circles split at these angles, and the turns
/// they make; what their sides may be off by, in zones over the whole surface.
const PAST_RADII = [_]f64{ 1e-4, 3e-4, 1e-3, 1, 1e3 };
const PAST_OVERS = [_]f64{ 0.1, 0.5, 0.99 };
const PAST_SPLITS = [_]f64{ 0, 0.85, std.math.pi / 2.0 };
const PAST_TURNS = [_]f64{ 0.3, 2.7, 4, 6 };
const PAST_OFF: f64 = 0.1;
const TURN_SCALES = [_]f64{ 1, 1024, 131072, 1048576 };
/// Where a spline's parameter, 0 to 1, has it turn back, how much later it turns on again, less
/// than a quarter, and how far it reaches.
const FOLD_BACK = [_]f64{ 0.02, 0.31, 0.59, 0.88 };
const FOLD_AFTER: f64 = 0.09;
const FOLD_REACH = [_]f64{ 10, 100, 1000 };
/// The most corners a sheet of `arcSheet` has.
const ARC_SHEET_CORNERS = 9;
/// The turns, and the placements, of the tests of what a sweep takes for one by the rounding. A
/// mirror turns the axis round, which a profile lies on one side of.
const TIED_TURNS = [_]f64{ 2 * std.math.pi, 1 };
const TIED_MOVES = [_]struct { name: []const u8, map: @import("../math/mat.zig").Affine, mirrors: bool = false }{
    .{ .name = "in place", .map = .identity },
    .{ .name = "mirrored in x", .map = .mirror(.{ 1, 0, 0 }), .mirrors = true },
    .{ .name = "mirrored in y", .map = .mirror(.{ 0, 1, 0 }), .mirrors = true },
    .{ .name = "tilted", .map = .rotate(.{ 0.36, 0.48, 0.8 }, 2.1) },
    .{ .name = "far out", .map = .translate(.{ 3e5, -2e5, 1e5 }) },
};
/// The angles the level sides' profiles are turned by: fully, and partway.
const LEVEL_TURNS = [_]f64{ 2 * std.math.pi, 2 };
/// The widths, in zones, of the strip or the gap of a sheet in the tests of a sheet's
/// features nearer than a solid's can be: between the zone, past which a sheet keeps its
/// features apart, and the intersection tolerance, twice it, past which a solid keeps its
/// faces apart; and past that (under a solid's minimum feature size, four zones, and over
/// it). Not the zone or twice it themselves, where rounding has it either way.
const NARROW_WIDTHS = [_]f64{ 1.5, 1.9 };
const WIDE_WIDTHS = [_]f64{ 2.5, 3, 5 };
/// Where those sheets are put after a quarter turn about z, mirrored in x first or not.
const NARROW_PLACE: Vec3 = .{ 2, 4, 0 };
const QUARTER_TURNS = 4;
/// How those sheets come by their strip or gap: drawn, a strip with ends askew (ends
/// square to it are edges shorter than a sheet may have); a square grown by the width less
/// the square, a frame; a square grown and cut to what a neighbour with sides askew holds
/// of it, a strip; and a square joined with its neighbour shrunk, the two apart by the width.
const Narrow = enum { drawn, frame, strip, gap };
/// The profiles of the tests of an extrusion askew to its sheet (each counter-clockwise):
/// a unit square, and an L whose inner corner is reflex.
const ASKEW_SQUARE = [_]vec.Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
const ASKEW_L = [_]vec.Vec2{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 }, .{ 1, 2 }, .{ 0, 2 } };
/// The directions those profiles are extruded along: each leaves the sheet's plane askew,
/// one of them downward-leaning, and one rising less than its length.
const ASKEW_DIRECTIONS = [_]Vec3{ .{ 0, 3, 3 }, .{ 1, 0, 4 }, .{ -2, 1, 0.5 } };
/// The discs (radii) of the tests of a disc swept askew, the directions they are swept
/// along (leaning every way, steep and shallow, down too), and where they are put first.
const SKEW_DISC_RADII = [_]f64{ 0.5, 2, 10 };
const SKEW_DISC_DIRECTIONS = [_]Vec3{ .{ 1, 0, 1 }, .{ -1, 0, 1 }, .{ 0, 1, 1 }, .{ 0, -1, 1 }, .{ 1, 1, 1 }, .{ 2, 0, 1 }, .{ 1, 0, 0.5 }, .{ 1, 0, -1 }, .{ 1, 0, 3 }, .{ -3, 2, 0.4 } };
const SKEW_DISC_PLACES = [_]Vec3{ .{ 0, 0, 0 }, .{ 3e5, -2e5, 1e5 } };
/// How far the first vertex of a quarter disc's arc lies off the arc's circle, along the
/// radius, outward positive: within the zone (an outline's ends may be), both ways, at and
/// past the approximation tolerance a pcurve is held to (find cr).
const OFF_CIRCLE = [_]f64{ -9.9e-6, -9e-6, -5e-6, 5e-6, 9e-6, 9.9e-6 };
/// The angles the off-circle sheet is revolved by.
const OFF_CIRCLE_TURNS = [_]f64{ std.math.pi / 2.0, std.math.pi };
/// The sheet of the tests of a short arc swept: a pentagon whose top corner, `SHORT_ARC_TOP`,
/// is cut by an arc piece from it, `SHORT_ARC_LENGTHS` long (past the shortest edge a sheet
/// may have) or sweeping `SHORT_ARC_SWEEPS` radians (either side of the parametric
/// tolerance, 1e-5, the sweep once took for a full turn), on a circle of each of
/// `SHORT_ARC_RADII` bulging out of the sheet or into it.
const SHORT_ARC_BASE = [_]vec.Vec2{ .{ -3, 4 }, .{ -3, 0 }, .{ 3, 0 }, .{ 3, 4 } };
const SHORT_ARC_TOP: vec.Vec2 = .{ 0, 5 };
const SHORT_ARC_RADII = [_]f64{ 2.5, 5, 100, 1e4 };
const SHORT_ARC_LENGTHS = [_]f64{ 2.5e-5, 4e-5 };
const SHORT_ARC_SWEEPS = [_]f64{ 0.9e-5, 1.1e-5 };
/// How far along x the sheet is put for its revolution about the y axis, and the angle.
const SHORT_ARC_OUT: f64 = 10;
const SHORT_ARC_TURN: f64 = std.math.pi / 2.0;
/// The same at a zone of 1e-4, whose parametric tolerance is 1e-4: the radius and the
/// pieces' lengths.
const COARSE_ARC_RADIUS: f64 = 5;
const COARSE_ARC_LENGTHS = [_]f64{ 2.5e-4, 3e-4, 4.5e-4, 5.5e-4 };
/// The profiles of the tests of a revolution's angle by its size: a unit square stood up
/// with its far side at each radius; the turn short of a full one, and the thin wedge's
/// angle, by the same 8e-6 rad, which at these radii opens 8e-4 and 8e-3 (far past a
/// solid's feature size) and at a radius of 1 opens 8e-6, within the zone.
const TURN_RADII = [_]f64{ 100, 1000 };
const TURN_SHORT: f64 = 8e-6;
const TURN_NEAR_RADIUS: f64 = 1;
/// A strip 3 zones wide and 2 long, extruded along a direction rising 1.5 zones over 0.1
/// across: its caps lie within the intersection tolerance of each other.
const ASKEW_STRIP = [_]vec.Vec2{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 3e-5 }, .{ 0, 3e-5 } };
const ASKEW_LOW: Vec3 = .{ 0.1, 0, 1.5e-5 };
/// A height between the zone and twice it: past the extrusion's old guard, an edge too
/// short for the checker.
const LOW_HEIGHT: f64 = 1.5e-5;
/// The tests of a revolution's decisions at the zone (D27): how far a rectangle's side lies
/// from the axis, a line's two ends lie apart along the axis or in their distance from it,
/// or a turn falls short of the full one at a radius of 1, in zones; at 1 exactly each is
/// the zone to rounding in every frame, 1e-2 zones either side clear of the band far out.
const AXIS_ZONES = [_]f64{ 0.99, 1, 1.01 };
/// What each decision gives within the zone and past it: a pole or a hole (the faces), a
/// plane or a cone, a cylinder or a cone (the cone's faces, two spans), a full turn or a
/// wedge refused. A full turn's plane is one face, bounded by whole circles
/// (`sweep.planeWhole`), a curved face two spans: the side's pole a cylinder of two and two
/// discs, its hole two cylinders of two each and two annuli.
const AXIS_FACES_WITHIN = 4;
const AXIS_FACES_PAST = 6;
const AXIS_CONES_PAST = 2;
/// The bottom across the axis: within the zone a plane, the solid two cylinders of two
/// spans and two annuli; past it a cone of two spans in its place, the top the only plane,
/// one face, so one face more than the side's hole, by the geometry, in every frame.
const AXIS_ACROSS_FACES_WITHIN = 6;
const AXIS_ACROSS_FACES_PAST = 7;
/// How near a moved solid's volume comes to its base's (in place, or far out): the
/// rounding of the moves, where a plane through the other end of a line 0.99 zones up
/// changed it by 9e-6 of itself.
const AXIS_VOLUME_RELATIVE = 1e-9;

/// The tests of a seam deciding nothing in a swept solid (`topology/smooth.zig`): a unit
/// disc united with a triangle whose tip lies this many zones above the disc's seam (its
/// circle's +x point, where the sheet build splits the union's arc, D7), the triangle
/// running out `SEAM_REACH` from it `SEAM_HALF_WIDTH` either side; the disc's own seams
/// turned by each of `SEAM_TURNS` first; the union placed by each of `SEAM_SHIFTS`, turned
/// by each of `SEAM_ANGLES`, mirrored in x, y or not; extruded `SEAM_HEIGHT` up, and stood
/// up `SEAM_RADIUS` from the z axis and revolved a full turn about it.
const SEAM_TIP_ZONES = [_]f64{ 1.01, 1.5, 1.99 };
const SEAM_REACH: f64 = 1;
const SEAM_HALF_WIDTH: f64 = 0.3;
const SEAM_TURNS = [_]f64{ 0, std.math.pi / 2.0 };
const SEAM_SHIFTS = [_]vec.Vec2{ .{ 0, 0 }, .{ 1e3, 2e3 }, .{ 3e5, -3e5 } };
const SEAM_ANGLES = [_]f64{ 0, std.math.pi / 2.0, 0.3 };
const SEAM_HEIGHT: f64 = 2;
const SEAM_RADIUS: f64 = 3;

/// The frames of the tests of a revolve about an axis off the world's axes: the profile,
/// drawn about the y axis, and its axis turned by each of `OFF_AXIS_TURNS` (radians) about
/// z, the profile's normal, and by `OFF_AXIS_OBLIQUE_ANGLE` about `OFF_AXIS_OBLIQUE`, which
/// stands it out of the xy plane; each in place, mirrored in x and moved `OFF_AXIS_FAR`.
const OFF_AXIS_TURNS = [_]f64{ 0, 0.3, std.math.pi / 6.0, std.math.pi / 4.0, 1.2, std.math.pi / 2.0 };
const OFF_AXIS_OBLIQUE: Vec3 = .{ 1, 2, 3 };
const OFF_AXIS_OBLIQUE_ANGLE: f64 = 0.7;
const OFF_AXIS_FAR: Vec3 = .{ 3e5, -3e5, 3e5 };
/// Where the profiles of those tests start along the radius (on the axis, or off it), and
/// the angles they are turned by.
const OFF_AXIS_INNER = [_]f64{ 0, 0.5 };
const OFF_AXIS_ANGLES = [_]f64{ 2 * std.math.pi, 1 };
/// The tests of an arc beside its circle's seam (find nd): a D of each of `SEAM_ARC_RADII`,
/// `SEAM_ARC_SPAN` round, its arc starting or ending off the seam (`+x` of its centre, and a
/// revolved arc's farthest point from the axis) by each of `SEAM_ARC_ROUNDING` radians or
/// `SEAM_ARC_ZONES` zones: nothing, a rounding either side, or the part of the zone a sheet
/// takes for being on it, which on the small radius is past the parametric tolerance; the D
/// `SEAM_ARC_OUT` radii from the axis, alone or a hole in a square `SEAM_ARC_FRAME` radii to
/// its middle's side.
const SEAM_ARC_RADII = [_]f64{ 0.1, 1 };
const SEAM_ARC_SPAN: f64 = 1;
const SEAM_ARC_ROUNDING = [_]f64{ 0, 1e-16, -4e-16 };
const SEAM_ARC_ZONES = [_]f64{ 0.5, -0.5, 0.95, -0.95 };
const SEAM_ARC_OUT: f64 = 3;
const SEAM_ARC_FRAME: f64 = 2;
/// How each is swept: up, leaning, turned part of the way, back past a half turn, fully.
const SeamSweep = enum { up, leaning, turned, back, full };
/// The test of a D off its circle's seam far from the axis (find sa): each radius, how far
/// out its centre stands, how far off the seam its arc starts or ends (zones), and by how much
/// its volume may be off the exact one as a share of it (the sheet's area far out is a
/// difference of coordinates).
const FAR_SEAM_RADII = [_]f64{ 0.1, 1, 50 };
const FAR_SEAM_OUT = [_]f64{ 0, 100, 1000 };
const FAR_SEAM_ZONES = [_]f64{ -0.99, -0.5, -0.1, 0.1, 0.5, 0.99, 1.2, 1.9 };
const FAR_SEAM_SPAN: f64 = 2;
const FAR_SEAM_CLOSE: f64 = 1e-7;
/// The test of an arc's end at the limit of being at its seam (find nk): the zone, and shares
/// of it either side.
const SEAM_LIMIT_SHARES = [_]f64{ 1 - 1e-6, 1 - 1e-12, 1, 1 + 1e-12, 1 + 1e-6 };
/// The test of ends rounded far out (find sa's rule): the bodies' sizes, how far along their
/// axis it is named, and how far out they are moved and back.
const CARRIED_SIZES = [_]f64{ 0.01, 1, 50 };
const CARRIED_FAR = [_]f64{ 0, 1e3, 1e5, 4e6 };
/// How near its closed form a volume comes, relatively: the smallest 4e6 out, where an ulp
/// of a coordinate is 5e-10, a 2e7th of its size.
const CARRIED_CLOSE: f64 = 1e-6;
/// The test of a ball's arc that ends beside the axis: how far, in zones, and the ball's radii.
const POLE_SHORT = [_]f64{ 0.1, 0.5, 0.9 };
const POLE_SHORT_RADII = [_]f64{ 0.01, 1, 100 };
/// The test of an axis leaning from its profile's plane: how far beside the profile, in zones,
/// where along it it is named and how far out the profile lies.
const LEAN_ZONES = [_]f64{ 0.5, 0.99, 1.01, 1.4, 1.9, 2.1, 5 };
const LEAN_NAMED = [_]f64{ 0, 7, -1000 };
const LEAN_OUT = [_]f64{ 3, 300 };
/// The test of an ellipse split at its seam beside an arc's end: how far past the end, in zones.
const OVAL_PAST = [_]f64{ -5, -2.1, -1.9, -1.2, -1, -0.3, 0, 0.3, 1, 1.2, 1.9, 2.1, 5 };
/// Where along its curve the test of a sheet's range across a seam starts it (find nj).
const ACROSS_STARTS = [_]f64{ 1, 3, 6, -1 };
/// The balls of the test of an arc past its sphere's pole: radii, and how far their arc's
/// centre is from the axis, in zones, within it: at a half of it a full turn's two generators
/// are the zone apart.
const POLE_RADII = [_]f64{ 0.1, 1 };
const POLE_CENTRES = [_]f64{ 0.3, -0.3, 0.9, -0.9 };
/// Rods with a domed or a dished end about a centre beside the axis: the sphere's radius, and in
/// zones the rod's radius, the centre's distance from the axis and where the arc ends by it.
const ROD_SPHERES = [_]f64{ 1.25e-3, 0.02, 1, 4e4 };
const ROD_RADII = [_]f64{ 2.6, 3, 5, 100, 3e4 };
const ROD_CENTRES = [_]f64{ 0.3, -0.3, 0.9, -0.9, 0.999 };
const ROD_ENDS = [_]f64{ 0, 0.9, -0.9 };
/// The pies of the test of a cone's apex: their radii, and from what angle up to the axis
/// they are cut of a ball about a point of it, `APEX_PIE_HEIGHTS` radii along it, their
/// corner there off it by each of `APEX_PIE_ZONES` zones.
const APEX_PIE_RADII = [_]f64{ 1, 7 };
const APEX_PIE_FROM: f64 = 0.3;
const APEX_PIE_HEIGHTS = [_]f64{ 0, 1, 0.37 };
const APEX_PIE_ZONES = [_]f64{ 0, 0.5, -0.5 };
/// The needles of the test of a slanted line from the axis: how far off it in zones the line
/// starts, all of them on it, and how far off it ends, `NEEDLE_RISE` zones up, with the turn
/// it is revolved by and whether it is made.
const NEEDLE_STARTS = [_]f64{ 0, -0.95, -0.5, 0.5, 0.95 };
const NEEDLE_RISE: f64 = 1000;
const NEEDLES = [_]struct { end: f64, angle: f64, made: bool }{ .{ .end = 1.5, .angle = 3, .made = true }, .{ .end = 2.1, .angle = -1, .made = false }, .{ .end = 9, .angle = -1, .made = true } };
/// The disc of the tests of a turn short of the full one by an arc's reach: radius
/// `REACH_DISC_RADIUS` about `REACH_DISC_CENTRE` from the axis, so farthest from it at
/// their sum; the turn short there by each of `REACH_SHORT_ZONES` zones (within the zone,
/// the full turn; past it, open), none at the zone to rounding.
const REACH_DISC_RADIUS: f64 = 1;
const REACH_DISC_CENTRE: f64 = 2;
const REACH_SHORT_ZONES = [_]f64{ 0.5, 0.95, 1.05, 1.5 };
/// The strip of the tests of a narrow strip turned about an axis across it: from
/// `ACROSS_INNER` radii out, one long, `NARROW_WIDTHS` or `WIDE_WIDTHS` zones wide along
/// the axis, its ends askew (as `narrowSheet`'s drawn strip), turned fully or by
/// `ACROSS_PART`.
const ACROSS_INNER = [_]f64{ 1, 0.25 };
const ACROSS_PART: f64 = 1.5;
/// The profiles of the tests of an arc turned about an axis through its centre or past it:
/// a half disc and a quarter disc of radius 1 whose straight sides lie on the axis or
/// along it, their arc's centre on it or `ROUND_CENTRES` (zones; just past the zone, and
/// well off) from it; turned by each of `ROUND_ANGLES` (by 1 just past the zone, the caps
/// at the side along the axis lie within the intersection tolerance, refused).
const ROUND_CENTRES = [_]f64{ 0, 1.5, 2e5 };
const ROUND_ANGLES = [_]f64{ 2 * std.math.pi, std.math.pi, 1 };

/// Profiles touching the axis with an arc (find mh): an arc of radius 1 whose centre lies
/// so far off the axis (a ball, a lens, an apple), its ends on the axis, drawn whole or
/// split at `MH_SPLIT` from its middle; alone, or a bite off the axis side of a block
/// `MH_BLOCK_WIDE` out and `MH_BLOCK_HIGH` up and down.
const MH_CENTRES = [_]f64{ 0, 4e-6, -4e-6, 0.5, -0.5, 0.9, -0.9 };
const MH_ANGLES = [_]f64{ 2 * std.math.pi, -2 * std.math.pi, std.math.pi, 2, -4 };
const MH_SPLIT: f64 = 0.3;
const MH_BLOCK_WIDE: f64 = 3;
const MH_BLOCK_HIGH: f64 = 2;
/// Every how many of `OFF_AXIS_FRAMES` a case is made in (every turn, in place, mirrored
/// and far between them).
const MH_FRAME_STEP = 4;
/// How far a centre within the zone of the axis leaves the volume from the sphere's.
const MH_WITHIN_RELATIVE = 1e-5;
/// How far, in zones, an arc reaches the axis's side of the line between its ends on it, or
/// a disc of radius 1 passes the axis: along the axis or touching it, at the zone to
/// rounding, or apart.
const MH_ZONES = [_]f64{ 0.5, 1, 1.5, 10 };
/// An arc between two points of the axis 20 apart bulging 5 zones: its radius 1e6, its seam
/// the parametric tolerance (as radians) from both ends.
const MH_FLAT_HALF: f64 = 10;
const MH_FLAT_BULGE: f64 = 5e-5;
/// How far along its arc from where a disc touches the axis a vertex of it lies: on the touch,
/// under the shortest edge from it, on the axis still (within the zone of it, to √(2·r·zone),
/// 4.5e-3 on a disc of radius 1 and ten times that on one of 100) and off it.
const MH_BESIDE = [_]f64{ 0, 0.5e-5, 0.9e-5, 1.1e-5, 1.5e-5, 1.99e-5, 2.01e-5, 3e-5, 4.1e-5, 1e-4, 1e-3, 3e-3, 4.4e-3, 1e-2, 0.044, 0.1, 1 };
/// How steeply a flank leaves the axis, and how far under its corner a line along the axis has
/// a vertex: on the flank's line carried on, within the zone, and past it.
const MH_FLANKS = [_]f64{ 1e-3, 1e-2, 0.1 };
const MH_UNDER = [_]f64{ 5e-5, 5e-4, 5e-3, 0.02, 0.5 };
/// An edge just past the shortest a sheet takes (two zones), and how far off a flank's line, in
/// zones, a vertex is a corner of it: far under the zone, far past the rounding in place.
const MH_SHORT: f64 = 2.5e-5;
const MH_CORNER: f64 = 1e-4;
/// The zone a sketch is drawn at whose outline lies within the zone it is revolved at.
const MH_FINE_ZONE: f64 = 1e-8;
const MH_SLIVER_HALF: f64 = 0.01;
/// The user's disc (find mh), and the bigger square that takes half of it off.
const MH_DISC: f64 = 5;
const MH_SQUARE: f64 = 20;
/// The tests of a seam deciding nothing in what a turn sweeps (find mg): a segment of a unit
/// disc, its arc from `delta` before a seam of its circle round to `MG_FAR_CORNER` (radians
/// on), the corner nearer the seam than the shortest edge, between the zone and twice it,
/// or past that; the seam one the sheet's build put at the circle's +x point, the farthest
/// from the axis or the nearest to it, or the one `splitArcs` puts at the farthest
/// (`MgPlace`). The disc's centre is `MG_CENTRE` from the y axis, about which the profile is
/// turned by each of `MG_ANGLES`, below a half turn and past it, either way, and fully, in
/// every `MG_FRAME_STEP`th of `OFF_AXIS_FRAMES`, the profile extruded as well.
const MG_DELTAS = [_]f64{ 1.05e-5, 1.5e-5, 1.9e-5, 2.5e-5 };
const MG_FAR_CORNER: f64 = 2;
const MG_CENTRE: f64 = 3;
const MG_ANGLES = [_]f64{ 1.3, 3.1, 3.2, 4, -4, 2 * std.math.pi };
const MG_FRAME_STEP = 4;
const MgPlace = enum { built_farthest, built_nearest, split_farthest };
/// How far the corner of a block lies from a disc's point nearest the axis in the test of the
/// vertices where seams alone meet: past the intersection tolerance, within the nearest
/// features' reach, twice it.
const MG_CROWN_GAP: f64 = 2e-5 + 1e-6;
/// The tests of a cap's edges past a half turn (find mz), `MG_CENTRE` from the axis: a lens of
/// an arc and its chord `2 * MZ_LENS_HALF` long, level across the radius, `MZ_LENS_THIN`
/// across (its arc within the intersection tolerance of the chord's plane) or `MZ_LENS_WIDE`;
/// and a triangle's tip `MZ_TIP_GAP` from a square's side, past the tolerance and within the
/// nearest features' reach. Turned by each of `MZ_ANGLES`, either side of a half turn, in
/// every `MG_FRAME_STEP`th of `OFF_AXIS_FRAMES`.
const MZ_LENS_HALF: f64 = 0.01;
const MZ_LENS_THIN: f64 = 1.9e-5;
const MZ_LENS_WIDE: f64 = 2.5e-5;
const MZ_TIP_GAP: f64 = 2.5e-5;
const MZ_ANGLES = [_]f64{ 1.3, 3.1, 3.2, 4, 1.5 * std.math.pi, -4 };
/// The tests of a whole circle's seam (the review of find mz): a disc of each radius, its
/// centre `MG_CENTRE` from the axis, its halves meeting `WHOLE_SEAMS` along the circle from
/// its point farthest from the axis, where the turn splits it, or `WHOLE_SEAM_ANGLES` round,
/// so two of its pieces are as short as that (none the parametric tolerance from the split to
/// rounding, which the UV box's rule refuses, whatever the vertex: 1e-5 on a radius of 1);
/// turned by each of `WHOLE_TURNS`, in every
/// `MG_FRAME_STEP`th of `OFF_AXIS_FRAMES`. And a hole of radius `WHOLE_SMALL_HOLE`, 1.2 zones
/// across, each half of it under the shortest edge and its whole turn over it.
const WHOLE_RADII = [_]f64{ 1.02e-5, 1.1e-5, 1.3e-5, 1.5e-5, 0.3, 0.9 };
const WHOLE_SEAMS = [_]f64{ 0, 4e-6, 1e-5, 1.1e-5, 1.5e-5, 2.1e-5 };
const WHOLE_SEAM_ANGLES = [_]f64{ 0.3, 0.25 * std.math.pi, 0.5 * std.math.pi - 0.1, 2.5 };
const WHOLE_TURNS = [_]f64{ 1.3, 3.1, std.math.pi, 3.2, 4, -4, 2 * std.math.pi };
const WHOLE_SMALL_HOLE: f64 = 6e-6;
/// How far a block's floor lies over a ball's pole on the axis: past the intersection
/// tolerance and within the nearest features' reach, twice it.
const POLE_GAPS = [_]f64{ 2.1e-5, 3e-5 };
/// The test of a seam's point: a segment of a disc of radius `r`, its corner `delta` along
/// the arc from the seam at `place`, within the zone of it or the zone from it to rounding
/// (a hair past, where the sheet's build still splits the arc there).
const SEAM_POINT_CASES = [_]struct { place: MgPlace, r: f64, delta: f64 }{
    .{ .place = .split_farthest, .r = 0.3, .delta = 5e-6 },
    .{ .place = .split_farthest, .r = 0.3, .delta = 1e-5 },
    .{ .place = .split_farthest, .r = 0.9, .delta = 1e-5 + 1e-14 },
    .{ .place = .built_farthest, .r = 0.9, .delta = 1e-5 + 1e-14 },
    .{ .place = .built_nearest, .r = 0.9, .delta = 1e-5 + 1e-14 },
};

/// The test of a turn close to a half (find oe): a rectangle from `inner` zones off the axis,
/// each of `HALF_RIMS` zones across and `height` times that high (against the axis, a drum's
/// wall about a narrow hole and about a wider one), turned by a half turn less or more by
/// what is each of `HALF_ZONES` at its rim. And how near the exact volume a turned solid's is.
const HALF_PROFILES = [_]struct { inner: f64, height: f64 }{ .{ .inner = 0, .height = 2 }, .{ .inner = 5, .height = 1 }, .{ .inner = 40, .height = 1 } };
const HALF_RIMS = [_]f64{ 10, 100 };
const HALF_ZONES = [_]f64{ 0.1, 0.9, 1.5, 10 };
const TURNED_RELATIVE: f64 = 1e-9;
/// The frames of `offAxisFrame` those tests take: in place, turned and mirrored, turned out
/// of the xy plane, and that mirrored; never far out, where such a body's volume is the
/// coordinates' rounding away.
const HALF_FRAMES = [_]usize{ 0, 13, 18, 19 };
/// The test of a ball's caps (find og): half discs of each of `BALL_ZONES` zones about a centre
/// each of `BALL_CENTRES` zones behind the axis, a sphere's still, turned by each of
/// `BALL_TURNS` degrees: about a quarter, a half (the caps within the zone of one another's
/// circle, one plane or two), three quarters, and a whole turn. How far an arc's end may be
/// from its vertex, in zones: a rounding.
const BALL_ZONES = [_]f64{ 5, 57, 1000 };
const BALL_CENTRES = [_]f64{ 0, 0.4 };
const BALL_TURNS = [_]f64{ 90, 175, 178, 179.5, 180, 180.05, 181, 185, 270, 360 };
const BALL_ARC_END: f64 = 1e-3;

/// How far along the axis its origin is given, the rounding there past the profile's own.
const FAR_ORIGIN: f64 = 1e5;

/// How far into a face from its first edge the probe point sits, and how far off the face
/// the two probes are placed (the first small against any curvature).
const INTO_FACE = 5e-3;
const OFF_FACE = 1e-3;

/// Every face has the material on its left and its outward normal leaving it: from the
/// middle of its first edge, a step into the face (to the coedge's left) lands on the face,
/// and from there a step along the outward normal lands outside the solid `inside`
/// describes, a step against it inside.
fn expectOutward(body: *const Body, comptime inside: fn (Vec3) bool) !void {
    const traverse = @import("../topology/traverse.zig");
    for (body.faces.items, 0..) |f, fi| {
        if (f.flags.tombstone) continue;
        const s = body.geometry.surface(f.surface);
        var it = traverse.Coedges.init(body, f.first_loop);
        const c = (try it.next()).?;
        const coedge = body.coedge(c);
        const e = body.edge(coedge.edge);
        const curve = body.geometry.curve(e.curve);
        const t = (e.t0 + e.t1) / 2.0;
        const on_edge = curve.eval(t);
        const tangent = vec.normalized(vec.scale(curve.d1(t), if (coedge.same_sense) @as(f64, 1) else -1)).?;
        const uv = s.project(on_edge, body.tol.approx, 50);
        const n = vec.scale(s.normal(uv[0], uv[1]), if (f.same_sense) @as(f64, 1) else -1);
        const p = vec.addScaled(on_edge, vec.normalized(vec.cross(n, tangent)).?, INTO_FACE);
        errdefer std.debug.print("face {d}: probe {d:.3} {d:.3} {d:.3}, normal {d:.3} {d:.3} {d:.3}\n", .{ fi, p[0], p[1], p[2], n[0], n[1], n[2] });
        try testing.expect(!inside(vec.addScaled(p, n, OFF_FACE)));
        try testing.expect(inside(vec.addScaled(p, n, -OFF_FACE)));
    }
}

/// The solids the tests build, as what a point of them is.
const Solids = struct {
    fn box(p: Vec3) bool {
        return p[0] > 0 and p[0] < 2 and p[1] > 0 and p[1] < 3 and p[2] > 0 and p[2] < 4;
    }
    fn cylinder(p: Vec3) bool {
        return radial(p) < 2 and p[2] > 0 and p[2] < 5;
    }
    fn platePlusHole(p: Vec3, z0: f64, z1: f64) bool {
        const in_plate = @abs(p[0]) < 10 and @abs(p[1]) < 10 and p[2] > z0 and p[2] < z1;
        const in_hole = @abs(p[0]) < 2 and @abs(p[1]) < 2;
        return in_plate and !in_hole;
    }
    fn plateUp(p: Vec3) bool {
        return platePlusHole(p, 0, 3);
    }
    fn plateDown(p: Vec3) bool {
        return platePlusHole(p, -3, 0);
    }
    fn skew(p: Vec3) bool {
        // The circle of radius 2 swept along (1, 0, 4): at height z its centre is at x = z/4
        if (p[2] <= 0 or p[2] >= 4) return false;
        const cx = p[2] / 4.0;
        return (p[0] - cx) * (p[0] - cx) + p[1] * p[1] < 4;
    }
    fn ring(p: Vec3) bool {
        const r = radial(p);
        return r > 1 and r < 3 and p[2] > 0 and p[2] < 3;
    }
    fn drum(p: Vec3) bool {
        return radial(p) < 2 and p[2] > 0 and p[2] < 3;
    }
    fn cone(p: Vec3) bool {
        // Radius 2 at z = 0 to 0 at z = 3
        return p[2] > 0 and p[2] < 3 and radial(p) < 2.0 * (1.0 - p[2] / 3.0);
    }
    fn torus(p: Vec3) bool {
        const d = radial(p) - 3.0;
        return d * d + p[2] * p[2] < 1;
    }
    fn quarterRing(p: Vec3) bool {
        return ring(p) and p[0] > 0 and p[1] > 0;
    }
    fn mostOfRing(p: Vec3) bool {
        // All but the quarter x > 0, y < 0
        return ring(p) and !(p[0] > 0 and p[1] < 0);
    }
    fn backQuarter(p: Vec3) bool {
        return ring(p) and p[0] > 0 and p[1] < 0;
    }
    fn radial(p: Vec3) f64 {
        return @sqrt(p[0] * p[0] + p[1] * p[1]);
    }
};

/// `revolve`, with the diagnostics printed when it fails.
fn revolved(profile: *const Body, angle: f64, diag: *Diagnostics) !Body {
    return sweep.revolve(talloc.allocator(), profile, vec.ZERO3, vec.Z3, angle, .{}, diag) catch |e| {
        var buf: [512]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        diag.format(&w) catch {};
        std.debug.print("revolve: {s}\n", .{w.buffered()});
        return e;
    };
}

test "extrude: a square is a box, a circle a cylinder, each outward" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sq = try primitives.square(talloc.allocator(), tol, 2, 3, false, &diag);
    defer sq.deinit();
    var box = try sweep.extrude(talloc.allocator(), &sq, .{ 0, 0, 4 }, .{}, &diag);
    defer box.deinit();
    try expectCounts(&box, 8, 12, 6, 6);
    try expectValid(&box);
    const bb = try bbox.bodyBounds(&box);
    try expectVec(.{ 0, 0, 0 }, bb.min, 1e-12);
    try expectVec(.{ 2, 3, 4 }, bb.max, 1e-12);
    try expectOutward(&box, Solids.box);
    try testing.expectEqual(@as(usize, 6), box.geometry.planes.items.len);

    var ci = try primitives.circle(talloc.allocator(), tol, 2, &diag);
    defer ci.deinit();
    var cyl = try sweep.extrude(talloc.allocator(), &ci, .{ 0, 0, 5 }, .{}, &diag);
    defer cyl.deinit();
    try expectCounts(&cyl, 4, 6, 4, 4);
    try expectValid(&cyl);
    const cb = try bbox.bodyBounds(&cyl);
    try expectVec(.{ -2, -2, 0 }, cb.min, 1e-12);
    try expectVec(.{ 2, 2, 5 }, cb.max, 1e-12);
    try expectOutward(&cyl, Solids.cylinder);
    try testing.expectEqual(@as(usize, 1), cyl.geometry.cylinders.items.len);
    for (cyl.coedges.items) |c| {
        const on_side = cyl.face(cyl.loop(c.loop).face).surface.kind == .cylinder;
        try testing.expectEqual(on_side, !c.pcurve.isNone());
    }
}

test "extrude: a plate with a hole has the hole through it; downward and askew sweeps stay outward" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const outer = [_]vec.Vec2{ .{ -10, -10 }, .{ 10, -10 }, .{ 10, 10 }, .{ -10, 10 } };
    const inner = [_]vec.Vec2{ .{ -2, -2 }, .{ -2, 2 }, .{ 2, 2 }, .{ 2, -2 } };
    var plate = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &outer, &inner }, &diag);
    defer plate.deinit();
    var solid = try sweep.extrude(talloc.allocator(), &plate, .{ 0, 0, 3 }, .{}, &diag);
    defer solid.deinit();
    try expectCounts(&solid, 16, 24, 10, 12);
    try expectValid(&solid);
    try expectOutward(&solid, Solids.plateUp);

    // Downward: the same solid below the plane
    var down = try sweep.extrude(talloc.allocator(), &plate, .{ 0, 0, -3 }, .{}, &diag);
    defer down.deinit();
    try expectCounts(&down, 16, 24, 10, 12);
    try expectValid(&down);
    const db = try bbox.bodyBounds(&down);
    try expectVec(.{ -10, -10, -3 }, db.min, 1e-12);
    try expectVec(.{ 10, 10, 0 }, db.max, 1e-12);
    try expectOutward(&down, Solids.plateDown);

    // Askew: a circle's side is an extrusion surface, one for its two arcs (a polygon's,
    // planes: the askew tests below)
    var ci = try primitives.circle(talloc.allocator(), tol, 2, &diag);
    defer ci.deinit();
    var skew = try sweep.extrude(talloc.allocator(), &ci, .{ 1, 0, 4 }, .{}, &diag);
    defer skew.deinit();
    try expectCounts(&skew, 4, 6, 4, 4);
    try expectValid(&skew);
    try testing.expectEqual(@as(usize, 1), skew.geometry.extrusions.items.len);
    try expectOutward(&skew, Solids.skew);

    // Refusals: no rise, a solid as a profile
    try testing.expectError(error.InvalidInput, sweep.extrude(talloc.allocator(), &plate, .{ 1, 0, 0 }, .{}, &diag));
    try testing.expectError(error.InvalidInput, sweep.extrude(talloc.allocator(), &solid, .{ 0, 0, 1 }, .{}, &diag));
    try testing.expectError(error.InvalidInput, sweep.extrude(talloc.allocator(), &plate, .{ 0, 0, 0 }, .{}, &diag));
}

test "revolve: a sheet with a hole revolves into a solid with a void, the cavity its hole sweeps" {
    // The hole's faces, sewn as an outer shell's, face into the cavity: a shell enclosing
    // negative volume is a void (`primitives.markVoids`, the boolean's rule), where every
    // shell was taken for an outer one and the checker found the cavity's wound inward
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const outer = [_]vec.Vec2{ .{ 1, 0 }, .{ 5, 0 }, .{ 5, 4 }, .{ 1, 4 } };
    const hole = [_]vec.Vec2{ .{ 2, 1 }, .{ 4, 1 }, .{ 4, 3 }, .{ 2, 3 } };
    var sheet = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &outer, &hole }, &diag);
    defer sheet.deinit();
    var profile = try stoodUp(&sheet, &diag);
    defer profile.deinit();
    var ring = try sweep.revolve(talloc.allocator(), &profile, .{ 0, 0, 0 }, .{ 0, 0, 1 }, 2.0 * std.math.pi, .{}, &diag);
    defer ring.deinit();
    try expectValid(&ring);
    var kinds = [2]usize{ 0, 0 };
    for (ring.shells.items) |s| {
        if (s.tombstone) continue;
        kinds[@intFromBool(s.kind == .void)] += 1;
    }
    try testing.expectEqual([2]usize{ 1, 1 }, kinds);
    // Pappus: the sheet's area (16 less 4) about the axis at its centroid's radius, 3
    try testing.expectApproxEqRel(72.0 * std.math.pi, (try mass.mass(&ring, .{}, &diag)).volume, 1e-9);
}

test "extrude and revolve: a sheet whose hole touches its side at a corner sweeps a solid touching itself, refused by design" {
    // A square less a diamond whose corner lies on the square's side: one region through
    // that corner twice. Extruded, the solid touches itself along the corner's line;
    // revolved, its void touches its outer shell along the corner's circle. One solid
    // cannot hold either (ISO 10303-42; the boolean refuses them by P1), so the sweeps
    // refuse them at the source (Leo, 2026-11-14), by the overlap rules' one rule.
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const outer = [_]vec.Vec2{ .{ 1, 0 }, .{ 5, 0 }, .{ 5, 4 }, .{ 1, 4 } };
    const diamond = [_]vec.Vec2{ .{ 3, 0 }, .{ 4, 1 }, .{ 3, 2 }, .{ 2, 1 } };
    var sheet = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &outer, &diamond }, &diag);
    defer sheet.deinit();
    try testing.expectError(error.Degenerate, sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 3 }, .{}, &diag));
    try testing.expectEqual(@import("../diagnostics.zig").Code.pinched, diag.first().?.code);
    var profile = try stoodUp(&sheet, &diag);
    defer profile.deinit();
    var again = Diagnostics.init(talloc.allocator());
    defer again.deinit();
    try testing.expectError(error.Degenerate, sweep.revolve(talloc.allocator(), &profile, .{ 0, 0, 0 }, .{ 0, 0, 1 }, 2.0 * std.math.pi, .{}, &again));
    try testing.expectEqual(@import("../diagnostics.zig").Code.pinched, again.first().?.code);

    // The diamond a hair inside: a solid with a hole through it, and a ring with a void
    const inside = [_]vec.Vec2{ .{ 3, 0.5 }, .{ 4, 1.5 }, .{ 3, 2.5 }, .{ 2, 1.5 } };
    var apart = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &outer, &inside }, &diag);
    defer apart.deinit();
    var solid = try sweep.extrude(talloc.allocator(), &apart, .{ 0, 0, 3 }, .{}, &diag);
    defer solid.deinit();
    try expectValid(&solid);
    var standing = try stoodUp(&apart, &diag);
    defer standing.deinit();
    var ring = try sweep.revolve(talloc.allocator(), &standing, .{ 0, 0, 0 }, .{ 0, 0, 1 }, 2.0 * std.math.pi, .{}, &diag);
    defer ring.deinit();
    try expectValid(&ring);
}

/// The sketch stood up in the xz-plane: its x the radius, its y the height (what KupCAD
/// revolves about z).
fn stoodUp(sketch: *const Body, diag: *Diagnostics) !Body {
    const transform = @import("transform.zig");
    const mat = @import("../math/mat.zig");
    const up = mat.Affine.rotate(vec.X3, std.math.pi / 2.0);
    return transform.transform(talloc.allocator(), sketch, &up, .{}, diag);
}

test "revolve: a square off the axis is a ring, on the axis a cylinder, a triangle a cone, a circle a torus" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // A ring: two cylinders, each in two halves, and two annuli, each one face bounded by
    // two whole circles (a plane has no period: `sweep.planeWhole`)
    var sq = try primitives.square(talloc.allocator(), tol, 2, 3, false, &diag);
    defer sq.deinit();
    const transform = @import("transform.zig");
    const mat = @import("../math/mat.zig");
    var shifted = try transform.transform(talloc.allocator(), &sq, &mat.Affine.translate(.{ 1, 0, 0 }), .{}, &diag);
    defer shifted.deinit();
    var profile = try stoodUp(&shifted, &diag);
    defer profile.deinit();
    var ring = try revolved(&profile, 2.0 * std.math.pi, &diag);
    defer ring.deinit();
    try expectCounts(&ring, 8, 12, 6, 8);
    try expectValid(&ring);
    const rb = try bbox.bodyBounds(&ring);
    try expectVec(.{ -3, -3, 0 }, rb.min, 1e-12);
    try expectVec(.{ 3, 3, 3 }, rb.max, 1e-12);
    try expectOutward(&ring, Solids.ring);
    try testing.expectEqual(@as(usize, 2), ring.geometry.cylinders.items.len);

    // A cylinder: the edge on the axis sweeps nothing, and its ends, the discs' centres, are
    // no vertices: each disc is one face bounded by its whole circle
    var on_axis = try stoodUp(&sq, &diag);
    defer on_axis.deinit();
    var cyl = try revolved(&on_axis, 2.0 * std.math.pi, &diag);
    defer cyl.deinit();
    try expectCounts(&cyl, 4, 6, 4, 4);
    try expectValid(&cyl);
    const cb = try bbox.bodyBounds(&cyl);
    try expectVec(.{ -2, -2, 0 }, cb.min, 1e-12);
    try expectVec(.{ 2, 2, 3 }, cb.max, 1e-12);
    try expectOutward(&cyl, Solids.drum);

    // A cone with its apex on the axis: degenerate edges there
    var tri_sketch = try primitives.polygon(talloc.allocator(), tol, &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 0, 3 } }, &diag);
    defer tri_sketch.deinit();
    var tri = try stoodUp(&tri_sketch, &diag);
    defer tri.deinit();
    var cone = try revolved(&tri, 2.0 * std.math.pi, &diag);
    defer cone.deinit();
    try expectValid(&cone);
    try testing.expectEqual(@as(usize, 1), cone.geometry.cones.items.len);
    try expectOutward(&cone, Solids.cone);
    var degenerate: usize = 0;
    for (cone.edges.items) |e| degenerate += @intFromBool(e.flags.degenerate);
    try testing.expectEqual(@as(usize, 2), degenerate);

    // A torus from a circle off the axis
    var ci = try primitives.circle(talloc.allocator(), tol, 1, &diag);
    defer ci.deinit();
    var ci_off = try transform.transform(talloc.allocator(), &ci, &mat.Affine.translate(.{ 3, 0, 0 }), .{}, &diag);
    defer ci_off.deinit();
    var ci_up = try stoodUp(&ci_off, &diag);
    defer ci_up.deinit();
    var torus = try revolved(&ci_up, 2.0 * std.math.pi, &diag);
    defer torus.deinit();
    try expectCounts(&torus, 4, 8, 4, 4);
    try expectValid(&torus);
    try testing.expectEqual(@as(usize, 1), torus.geometry.tori.items.len);
    const tb = try bbox.bodyBounds(&torus);
    try expectVec(.{ -4, -4, -1 }, tb.min, 1e-12);
    try expectVec(.{ 4, 4, 1 }, tb.max, 1e-12);
    try expectOutward(&torus, Solids.torus);
}

test "revolve: a partial turn has caps, a long one is split, a negative one turns the other way; crossings are refused" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const transform = @import("transform.zig");
    const mat = @import("../math/mat.zig");
    var sq = try primitives.square(talloc.allocator(), tol, 2, 3, false, &diag);
    defer sq.deinit();
    var shifted = try transform.transform(talloc.allocator(), &sq, &mat.Affine.translate(.{ 1, 0, 0 }), .{}, &diag);
    defer shifted.deinit();
    var profile = try stoodUp(&shifted, &diag);
    defer profile.deinit();

    var quarter = try revolved(&profile, std.math.pi / 2.0, &diag);
    defer quarter.deinit();
    try expectCounts(&quarter, 8, 12, 6, 6);
    try expectValid(&quarter);
    const qb = try bbox.bodyBounds(&quarter);
    try expectVec(.{ 0, 0, 0 }, qb.min, 1e-12);
    try expectVec(.{ 3, 3, 3 }, qb.max, 1e-12);
    try expectOutward(&quarter, Solids.quarterRing);

    var most = try revolved(&profile, 1.5 * std.math.pi, &diag);
    defer most.deinit();
    // Split at its middle, the cylinders in halves (D7); each plane one face across the
    // split, the middle's line no edge (`sweep.planeWhole`, find kx)
    try expectCounts(&most, 12, 18, 8, 8);
    try expectValid(&most);
    const mb = try bbox.bodyBounds(&most);
    try expectVec(.{ -3, -3, 0 }, mb.min, 1e-12);
    try expectVec(.{ 3, 3, 3 }, mb.max, 1e-12);
    try expectOutward(&most, Solids.mostOfRing);

    var back = try revolved(&profile, -std.math.pi / 2.0, &diag);
    defer back.deinit();
    try expectValid(&back);
    const bb = try bbox.bodyBounds(&back);
    try expectVec(.{ 0, -3, 0 }, bb.min, 1e-12);
    try expectVec(.{ 3, 0, 3 }, bb.max, 1e-12);
    try expectOutward(&back, Solids.backQuarter);

    // Refusals: a profile across the axis, an axis out of the plane, a turn of nothing
    var centred = try primitives.square(talloc.allocator(), tol, 2, 2, true, &diag);
    defer centred.deinit();
    var crossing = try stoodUp(&centred, &diag);
    defer crossing.deinit();
    try testing.expectError(error.NotRepresentable, sweep.revolve(talloc.allocator(), &crossing, vec.ZERO3, vec.Z3, 1, .{}, &diag));
    try testing.expectError(error.InvalidInput, sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, 1, .{}, &diag));
    try testing.expectError(error.InvalidInput, sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Z3, 0, .{}, &diag));
}

test "extrude: a sheet whose arc crosses its circle's seam sweeps two cylinder faces, not a periodic one" {
    // A stadium from outlines: its right arc runs from −90° through 0° to 90° about
    // (4, 1), split at the seam into two edges, so the extrusion has two side faces
    // there, each within its cylinder's period (the fuzzer's and the case rig's closed
    // paths, 2026-11-11)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const Arc = primitives.OutlineArc;
    const stadium = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, 0 }, .b = .{ 4, 0 } },
        .{ .a = .{ 4, 0 }, .b = .{ 4, 2 }, .arc = Arc{ .c = .{ 4, 1 }, .r = 1, .ccw = true } },
        .{ .a = .{ 4, 2 }, .b = .{ 0, 2 } },
        .{ .a = .{ 0, 2 }, .b = .{ 0, 0 }, .arc = Arc{ .c = .{ 0, 1 }, .r = 1, .ccw = true } },
    };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&stadium}, &diag);
    defer sheet.deinit();
    var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 2 }, .{}, &diag);
    defer solid.deinit();
    try expectValid(&solid);
    // Two caps and five sides
    try std.testing.expectEqual(@as(usize, 7), solid.counts().faces);
    const m = try @import("../measure/mass.zig").mass(&solid, .{}, &diag);
    try std.testing.expectApproxEqRel((8 + std.math.pi) * 2, m.volume, 1e-9);
}

test "revolve: a profile arc across its torus's seam is split there and the ring is valid, its volume Pappus's" {
    // A 2 by 1 rectangle with a round top: the arc from (1, 1) to (-1, 1) about (0, 0.5),
    // radius √1.25, runs from 0.4636 to π − 0.4636 and so across π/2; turned about an
    // axis along x through (0, -5, 0), the radial direction is +y and the torus's seam is
    // at the arc's top, inside it
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const r = @sqrt(1.25);
    const Arc = primitives.OutlineArc;
    const outline = [_]primitives.OutlineEdge{
        .{ .a = .{ -1, 0 }, .b = .{ 1, 0 } },
        .{ .a = .{ 1, 0 }, .b = .{ 1, 1 } },
        .{ .a = .{ 1, 1 }, .b = .{ -1, 1 }, .arc = Arc{ .c = .{ 0, 0.5 }, .r = r, .ccw = true } },
        .{ .a = .{ -1, 1 }, .b = .{ -1, 0 } },
    };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
    defer sheet.deinit();
    try testing.expectEqual(@as(usize, 4), sheet.counts().edges);
    // (The radial direction is the axis crossed with the sheet's normal, +y for −x and
    // +z, so the axis runs along −x to keep the profile on the radial side)
    var ring = try sweep.revolve(talloc.allocator(), &sheet, .{ 0, -5, 0 }, vec.neg(vec.X3), 2 * std.math.pi, .{}, &diag);
    defer ring.deinit();
    var report = try check.run(talloc.allocator(), &ring, .global);
    defer report.deinit(talloc.allocator());
    if (report.first()) |f| std.debug.print("checker: {f}\n", .{f});
    try testing.expect(report.ok());
    // Two torus faces per half turn: the arc was split at the seam
    var tori: usize = 0;
    for (ring.faces.items) |f| tori += @intFromBool(!f.flags.tombstone and f.surface.kind == .torus);
    try testing.expectEqual(@as(usize, 4), tori);
    // Pappus: the profile's area times the circle its centroid runs (the rectangle and
    // the circular segment over the chord y = 1)
    const half: f64 = 0.5;
    const theta = 2 * (std.math.pi / 2.0 - std.math.atan2(half, 1.0));
    const segment = r * r / 2.0 * (theta - @sin(theta));
    const segment_centroid = 0.5 + 4 * r * std.math.pow(f64, @sin(theta / 2), 3) / (3 * (theta - @sin(theta)));
    const area = 2 + segment;
    const centroid_y = (2 * 0.5 + segment * segment_centroid) / area;
    const m = try mass.mass(&ring, .{}, &diag);
    try testing.expectApproxEqRel(2 * std.math.pi * (centroid_y + 5) * area, m.volume, 1e-9);
    // About an axis along y, the seam at the arc's ends: nothing split, the same validity
    var about_y = try sweep.revolve(talloc.allocator(), &sheet, .{ -5, 0, 0 }, vec.Y3, std.math.pi, .{}, &diag);
    defer about_y.deinit();
    var r2 = try check.run(talloc.allocator(), &about_y, .global);
    defer r2.deinit(talloc.allocator());
    try testing.expect(r2.ok());
}

/// A profile whose arc runs against its circle across the seam of the torus it sweeps
/// (audit E1, 2026-12-06), with the axis that puts the seam inside the arc and the volume
/// Pappus gives the full turn.
const AgainstSeam = struct { sheet: Body, origin: Vec3, axis: Vec3, volume: f64 };

/// `hole`: a 4 by 3 rectangle with a round hole of radius 0.5 about (0, 1.5), drawn as two
/// arcs, turned about an axis along −x through (0, −5, 0): the radial direction is +y and
/// the seam is the hole's top, inside its upper arc, whose one coedge (the hole's, on a
/// sheet's boundary) runs against it. Otherwise a concave notch of radius 0.5 about
/// (0, 3) in the rectangle's top, turned about +x through (0, 8, 0): the radial direction
/// is −y and the seam is the notch's bottom, inside an arc the outer loop runs clockwise.
fn againstSeam(hole: bool, diag: *Diagnostics) !AgainstSeam {
    const Arc = primitives.OutlineArc;
    const rect: f64 = 12;
    const disc: f64 = std.math.pi * 0.25;
    if (hole) {
        const outer = [_]primitives.OutlineEdge{
            .{ .a = .{ -2, 0 }, .b = .{ 2, 0 } },
            .{ .a = .{ 2, 0 }, .b = .{ 2, 3 } },
            .{ .a = .{ 2, 3 }, .b = .{ -2, 3 } },
            .{ .a = .{ -2, 3 }, .b = .{ -2, 0 } },
        };
        const inner = [_]primitives.OutlineEdge{
            .{ .a = .{ 0.5, 1.5 }, .b = .{ -0.5, 1.5 }, .arc = Arc{ .c = .{ 0, 1.5 }, .r = 0.5, .ccw = true } },
            .{ .a = .{ -0.5, 1.5 }, .b = .{ 0.5, 1.5 }, .arc = Arc{ .c = .{ 0, 1.5 }, .r = 0.5, .ccw = true } },
        };
        const sheet = try primitives.outlines(talloc.allocator(), tol, &.{ &outer, &inner }, diag);
        // Both centroids 6.5 from the axis
        return .{ .sheet = sheet, .origin = .{ 0, -5, 0 }, .axis = vec.neg(vec.X3), .volume = 2 * std.math.pi * 6.5 * (rect - disc) };
    }
    const outline = [_]primitives.OutlineEdge{
        .{ .a = .{ -2, 0 }, .b = .{ 2, 0 } },
        .{ .a = .{ 2, 0 }, .b = .{ 2, 3 } },
        .{ .a = .{ 2, 3 }, .b = .{ 0.5, 3 } },
        .{ .a = .{ 0.5, 3 }, .b = .{ -0.5, 3 }, .arc = Arc{ .c = .{ 0, 3 }, .r = 0.5, .ccw = false } },
        .{ .a = .{ -0.5, 3 }, .b = .{ -2, 3 } },
        .{ .a = .{ -2, 3 }, .b = .{ -2, 0 } },
    };
    const sheet = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, diag);
    // The rectangle's centroid 6.5 from the axis, the half disc's 5 + 4r/3π
    const notch = 5 + 4 * 0.5 / (3 * std.math.pi);
    return .{ .sheet = sheet, .origin = .{ 0, 8, 0 }, .axis = vec.X3, .volume = 2 * std.math.pi * (6.5 * rect - disc / 2 * notch) };
}

test "revolve: a profile arc running against its circle across the torus's seam (a hole's, a concave notch's) is split there, in place, turned, mirrored in x, y and z and far out (audit E1)" {
    const transform = @import("transform.zig");
    const mat = @import("../math/mat.zig");
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const far = mat.Affine.translate(.{ 3e5, -2e5, 1e5 });
    const turn = mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.7);
    const moves = [_]mat.Affine{
        mat.Affine.translate(vec.ZERO3),
        turn,
        mat.Affine.mirror(vec.X3),
        mat.Affine.mirror(vec.Y3),
        mat.Affine.mirror(vec.Z3),
        far,
        far.compose(&turn),
    };
    for ([_]bool{ true, false }) |hole| {
        var made = try againstSeam(hole, &diag);
        defer made.sheet.deinit();
        for (moves) |m| {
            var sheet = try transform.transform(talloc.allocator(), &made.sheet, &m, .{}, &diag);
            defer sheet.deinit();
            // A mirror turns the sheet's normal against the axis: the axis turns too, to
            // keep the profile on the radial side
            const along = m.vector(made.axis);
            const axis = if (m.determinant() < 0) vec.neg(along) else along;
            var ring = try sweep.revolve(talloc.allocator(), &sheet, m.point(made.origin), axis, 2 * std.math.pi, .{}, &diag);
            defer ring.deinit();
            try expectValid(&ring);
            const v = (try mass.mass(&ring, .{}, &diag)).volume;
            try testing.expectApproxEqRel(made.volume, v, 1e-9);
            // A partial turn crossing the seam's split the same way has caps
            var part = try sweep.revolve(talloc.allocator(), &sheet, m.point(made.origin), axis, 4, .{}, &diag);
            defer part.deinit();
            try expectValid(&part);
            try testing.expectApproxEqRel(made.volume * 4 / (2 * std.math.pi), (try mass.mass(&part, .{}, &diag)).volume, 1e-9);
        }
    }
}

test "extrude and revolve: every face swept from a sheet's face keeps its attribute, and a clone keeps them" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var square = try primitives.square(talloc.allocator(), tol, 2, 3, false, &diag);
    defer square.deinit();
    for (square.faces.items) |*f| f.attribute = 5;
    var prism = try sweep.extrude(talloc.allocator(), &square, .{ 0, 0, 4 }, .{}, &diag);
    defer prism.deinit();
    var lathe = try sweep.revolve(talloc.allocator(), &square, vec.ZERO3, vec.Y3, std.math.pi / 2.0, .{}, &diag);
    defer lathe.deinit();
    for ([_]*const Body{ &prism, &lathe }) |solid| {
        try expectValid(solid);
        var live: usize = 0;
        for (solid.faces.items) |f| {
            try testing.expectEqual(@as(u32, 5), f.attribute);
            live += 1;
        }
        // A prism's six faces; the quarter turn's caps and three sides (its edge on the axis sweeps none)
        try testing.expect(live >= 5);
        var copy = try solid.clone(talloc.allocator());
        defer copy.deinit();
        for (copy.faces.items) |f| try testing.expectEqual(@as(u32, 5), f.attribute);
    }
}

test "extrude and revolve: regions touching at a corner sweep solids touching along a line or a circle, each with its own edge" {
    // KupCAD's parabolic_dish example (2026-11-12): a profile whose outline crosses itself
    // fills regions that touch at the crossings. The edge swept from such a vertex was
    // one edge of four faces (an irregular shell); now each passage of the profile through
    // the vertex sweeps its own edge. A bow tie: two triangles touching at (1, 1), whose
    // crossing diagonals put pieces of one line on either side of it, so the sides they
    // sweep are coplanar planes (extruded) or one cone (revolved) facing opposite ways
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var bow = try primitives.polygon(talloc.allocator(), tol, &.{ .{ 0, 0 }, .{ 2, 2 }, .{ 2, 0 }, .{ 0, 2 } }, &diag);
    defer bow.deinit();
    try testing.expectEqual(@as(usize, 2), bow.counts().faces);
    var prism = try sweep.extrude(talloc.allocator(), &bow, .{ 0, 0, 3 }, .{}, &diag);
    defer prism.deinit();
    try expectValid(&prism);
    try testing.expectEqual(@as(usize, 2), prism.counts().shells);
    // Six vertical edges: one per corner of each triangle, the shared corner's two apart
    var vertical: usize = 0;
    for (prism.edges.items) |e| {
        const c = prism.geometry.curve(e.curve);
        if (c == .line and @abs(c.line.d[2]) > 0.5) vertical += 1;
    }
    try testing.expectEqual(@as(usize, 6), vertical);
    const m = try mass.mass(&prism, .{}, &diag);
    try testing.expectApproxEqRel(@as(f64, 6), m.volume, 1e-12);
    try testing.expectApproxEqRel(4 + 3 * 2 * (2 + 2 * @sqrt(2.0)), m.area, 1e-12);
    // Off the axis and stood up, turned about it: two rings touching along a circle, by
    // Pappus each triangle's area times its centroid's path, 2π (3 + 1/3) and 2π (3 + 5/3)
    var moved = try @import("transform.zig").transform(talloc.allocator(), &bow, &@import("../math/mat.zig").Affine.translate(.{ 3, 0, 0 }), .{}, &diag);
    defer moved.deinit();
    var lathe = try sweep.revolve(talloc.allocator(), &moved, vec.ZERO3, vec.Y3, 2 * std.math.pi, .{}, &diag);
    defer lathe.deinit();
    try expectValid(&lathe);
    try testing.expectEqual(@as(usize, 2), lathe.counts().shells);
    try testing.expectApproxEqRel(16 * std.math.pi, (try mass.mass(&lathe, .{}, &diag)).volume, 1e-9);
}

test "extrude: two blocks whose sides lie in one plane facing opposite ways are each the right way out" {
    // KupCAD's planetary_gearbox example (2026-11-12): an even-toothed gear's opposite
    // teeth have their flanks on one line through the centre, their material on opposite
    // sides. The interner keeps one record of a plane, so the second side took the first
    // one's normal and its loop ran the wrong way round; a planar face now takes the
    // record's sense against its own normal (`Builder.facingPlane`)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var two = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 0, 1 } }, &.{ .{ 3, -1 }, .{ 5, -1 }, .{ 5, 0 }, .{ 3, 0 } } }, &diag);
    defer two.deinit();
    var blocks = try sweep.extrude(talloc.allocator(), &two, .{ 0, 0, 2 }, .{}, &diag);
    defer blocks.deinit();
    try expectValid(&blocks);
    const m = try mass.mass(&blocks, .{}, &diag);
    try testing.expectApproxEqRel(@as(f64, 8), m.volume, 1e-12);
    try testing.expectApproxEqRel(@as(f64, 2 * (2 * 2 + 2 * 6)), m.area, 1e-12);
    // The two faces on y = 0 share a plane record and face apart
    var on_y0: usize = 0;
    var senses: [2]bool = undefined;
    var record: ?u32 = null;
    for (blocks.faces.items) |f| {
        if (f.surface.kind != .plane) continue;
        const plane = blocks.geometry.surface(f.surface).plane;
        if (@abs(plane.frame.z[1]) < 0.5 or @abs(plane.frame.origin[1]) > 1e-12) continue;
        if (record) |r| try testing.expectEqual(r, f.surface.index) else record = f.surface.index;
        senses[on_y0] = f.same_sense;
        on_y0 += 1;
    }
    try testing.expectEqual(@as(usize, 2), on_y0);
    try testing.expect(senses[0] != senses[1]);
}

/// A sheet with a strip or a gap `width` across (`Narrow`), each made as its kind says.
fn narrowSheet(kind: Narrow, width: f64, diag: *Diagnostics) !Body {
    const sketch_boolean = @import("../sketch/boolean.zig");
    const offset = @import("../sketch/offset.zig");
    if (kind == .drawn) return primitives.polygon(talloc.allocator(), tol, &.{ .{ 0, 0 }, .{ width, width }, .{ width, 1 + width }, .{ 0, 1 } }, diag);
    var block = try primitives.square(talloc.allocator(), tol, 1, 1, false, diag);
    defer block.deinit();
    switch (kind) {
        .drawn => unreachable,
        .frame => {
            var grown = try offset.offset(talloc.allocator(), &block, width, .miter, offset.LEAST_MITER_LIMIT, .{}, diag);
            defer grown.deinit();
            return sketch_boolean.boolean(talloc.allocator(), &.{ &grown, &block }, .difference, .{}, diag);
        },
        .strip => {
            var grown = try offset.offset(talloc.allocator(), &block, width, .miter, offset.LEAST_MITER_LIMIT, .{}, diag);
            defer grown.deinit();
            var beside = try primitives.polygon(talloc.allocator(), tol, &.{ .{ -1, -1 }, .{ 0, 0.25 }, .{ 0, 0.75 }, .{ -1, 2 } }, diag);
            defer beside.deinit();
            return sketch_boolean.boolean(talloc.allocator(), &.{ &grown, &beside }, .intersection, .{}, diag);
        },
        .gap => {
            var beside = try primitives.polygon(talloc.allocator(), tol, &.{ .{ 1, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 } }, diag);
            defer beside.deinit();
            var shrunk = try offset.offset(talloc.allocator(), &beside, -width, .miter, offset.LEAST_MITER_LIMIT, .{}, diag);
            defer shrunk.deinit();
            return sketch_boolean.boolean(talloc.allocator(), &.{ &block, &shrunk }, .@"union", .{}, diag);
        },
    }
}

/// `sheet` mirrored in x or not, turned `turn` quarter turns about z and put at
/// `NARROW_PLACE`.
fn placedSheet(sheet: *const Body, turn: usize, mirrored: bool, diag: *Diagnostics) !Body {
    var place = Affine.rotate(.{ 0, 0, 1 }, @as(f64, @floatFromInt(turn)) * std.math.pi / 2.0);
    if (mirrored) place = place.compose(&Affine.mirror(.{ 1, 0, 0 }));
    place = Affine.translate(NARROW_PLACE).compose(&place);
    return @import("transform.zig").transform(talloc.allocator(), sheet, &place, .{}, diag);
}

test "extrude: a sheet with a strip or a gap past the zone and within the intersection tolerance across is refused below a solid's feature size, however it was made, turned or mirrored; past the tolerance it is swept" {
    talloc.begin();
    defer talloc.end();
    // The locus fuzzer's find (the session on 6f83a2ff, bv): an offset by two zones and an
    // intersection left a strip two zones wide and one long, its ends askew (3.4e-5 and
    // 2.8e-5, no edge shorter than a sheet may have). The sheet is sound: its edges meet
    // only at its vertices, and a touch is within the zone. Extruded, the strip was a wall
    // whose sides lay within the intersection tolerance of each other, and its end face in
    // its side's plane by its corners: `faces_intersect` by the overlap rules, from a sweep
    // that asked them only for a pinch. The boolean asks them of its own result wherever
    // its features come nearer than the minimum feature size and refuses what they find
    // (`below_feature_size`, `overlap.nearRules`); the sweep asks the same now
    const overlap = @import("../query/overlap.zig");
    const Code = @import("../diagnostics.zig").Code;
    for (std.enums.values(Narrow)) |kind| for (0..QUARTER_TURNS) |turn| for ([_]bool{ false, true }) |mirrored| {
        for (NARROW_WIDTHS) |zones| {
            errdefer std.debug.print("{t}, {d} zones, {d} quarter turns, mirrored {}\n", .{ kind, zones, turn, mirrored });
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            // Made by a sketch boolean, a strip or gap within twice the zone is refused there
            // already (Leo 2026-12-04: as the 3D booleans, `Overlay.nearAcrossInputs`)
            var drawn = narrowSheet(kind, zones * tol.zone, &diag) catch |e| {
                try testing.expect(kind != .drawn);
                try testing.expectEqual(error.Degenerate, e);
                try testing.expectEqual(Code.below_feature_size, diag.first().?.code);
                continue;
            };
            defer drawn.deinit();
            try testing.expectEqual(Narrow.drawn, kind);
            var sheet = try placedSheet(&drawn, turn, mirrored, &diag);
            defer sheet.deinit();
            try expectValid(&sheet);
            try overlap.check(talloc.allocator(), &sheet, .{}, &diag);
            try testing.expectError(error.Degenerate, sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 3 }, .{}, &diag));
            try testing.expectEqual(Code.below_feature_size, diag.first().?.code);
        }
        for (WIDE_WIDTHS) |zones| {
            errdefer std.debug.print("{t}, {d} zones, {d} quarter turns, mirrored {}\n", .{ kind, zones, turn, mirrored });
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var drawn = try narrowSheet(kind, zones * tol.zone, &diag);
            defer drawn.deinit();
            var sheet = try placedSheet(&drawn, turn, mirrored, &diag);
            defer sheet.deinit();
            var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 3 }, .{}, &diag);
            defer solid.deinit();
            try expectValid(&solid);
            try overlap.check(talloc.allocator(), &solid, .{}, &diag);
            try testing.expectEqual(@as(usize, if (kind == .gap) 2 else 1), solid.counts().shells);
        }
    };
}

/// `points` turned `quarter` quarter turns about the origin, then mirrored in the y axis when
/// `mirrored` (exact on these coordinates).
fn askewMoved(points: []const vec.Vec2, quarter: usize, mirrored: bool, out: []vec.Vec2) []vec.Vec2 {
    for (points, 0..) |p, i| {
        var q = p;
        for (0..quarter) |_| {
            const turned: vec.Vec2 = .{ -q[1], q[0] };
            q = turned;
        }
        out[i] = if (mirrored) .{ -q[0], q[1] } else q;
    }
    return out[0..points.len];
}

test "extrude: a sheet swept askew to its plane has plane sides through each edge and the direction" {
    // A straight edge's side was the plane through the edge and the sheet's normal, which
    // holds the swept edge only when the sweep runs along that normal: a unit square along
    // (0, 3, 3) had sides y = 0 and y = 1 while their top copies lay 3 further along y,
    // refused `edge_off_surface` (0.21 at the swept edge's first sample). The plane through
    // the edge and the direction holds both, as the arc's extrusion surface already did
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_][]const vec.Vec2{ &ASKEW_SQUARE, &ASKEW_L }) |profile| {
        for (ASKEW_DIRECTIONS) |d| for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| {
            errdefer std.debug.print("{d} corners along {any}, quarter turns {d}, mirrored {}: {any}\n", .{ profile.len, d, quarter, mirrored, diag.first() });
            var moved: [ASKEW_L.len]vec.Vec2 = undefined;
            var sheet = try primitives.polygon(talloc.allocator(), tol, askewMoved(profile, quarter, mirrored, &moved), &diag);
            defer sheet.deinit();
            const area = (try mass.mass(&sheet, .{}, &diag)).area;
            var solid = try sweep.extrude(talloc.allocator(), &sheet, d, .{}, &diag);
            defer solid.deinit();
            try expectValid(&solid);
            // Cavalieri: the volume is the area times the rise; positive, so outward
            try testing.expectApproxEqRel(area * d[2], (try mass.mass(&solid, .{}, &diag)).volume, 1e-9);
        };
    }
}

test "extrude: a strip swept askew so that its caps lie within the tolerance is refused below the feature size" {
    // Its rise is 1.5 zones: the caps, 3 zones wide, lie on each other within the
    // intersection tolerance, which the sweep's rules refuse as the boolean's do
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try primitives.polygon(talloc.allocator(), tol, &ASKEW_STRIP, &diag);
    defer sheet.deinit();
    try testing.expectError(error.Degenerate, sweep.extrude(talloc.allocator(), &sheet, ASKEW_LOW, .{}, &diag));
    try testing.expectEqual(.below_feature_size, diag.first().?.code);
}

test "extrude: a sheet swept leaning is made where its caps lie two zones apart or more, refused below the feature size under that, at it to rounding so, turned and mirrored (one rising less than the zone was made, of no volume)" {
    const transform = @import("transform.zig");
    const Case = struct { zones: f64, want: ?@import("../diagnostics.zig").Code };
    const cases = [_]Case{
        .{ .zones = 0.5, .want = .below_feature_size },   .{ .zones = 0.99, .want = .below_feature_size },
        .{ .zones = 1, .want = .below_feature_size },     .{ .zones = 1.5, .want = .below_feature_size },
        .{ .zones = 1.999, .want = .below_feature_size }, .{ .zones = 2, .want = .at_tolerance },
        .{ .zones = 2.001, .want = null },                .{ .zones = 2.5, .want = null },
    };
    for (cases) |case| for ([_]f64{ 1, -1 }) |way| for ([_][2]f64{ .{ 0.04, 0 }, .{ -0.03, 0.02 } }) |lean| for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| for (test_moves.AFFINES, 0..) |move, m| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} zones, way {d}, leaning {any}, {d} quarter turns, mirrored {}, move {d}: {f}\n", .{ case.zones, way, lean, quarter, mirrored, m, diag });
        var corners: [ASKEW_SQUARE.len]vec.Vec2 = undefined;
        var flat = try primitives.polygon(talloc.allocator(), tol, askewMoved(&ASKEW_SQUARE, quarter, mirrored, &corners), &diag);
        defer flat.deinit();
        var sheet = try transform.transform(talloc.allocator(), &flat, &move, .{}, &diag);
        defer sheet.deinit();
        const rise = case.zones * tol.zone;
        const built = sweep.extrude(talloc.allocator(), &sheet, move.vector(.{ lean[0], lean[1], way * rise }), .{}, &diag);
        if (case.want) |code| {
            try testing.expectError(error.Degenerate, built);
            try testing.expectEqual(code, diag.first().?.code);
            continue;
        }
        var solid = try built;
        defer solid.deinit();
        try expectValid(&solid);
        // The caps lie the rise apart but for the coordinates' rounding out there
        const got = try mass.mass(&solid, .{}, &diag);
        try testing.expectApproxEqAbs(rise, got.volume, got.volume_error + 16 * std.math.floatEps(f64) * (vec.length(move.point(vec.ZERO3)) + 4));
    };
}

test "extrude: a height between the zone and twice it is refused as the input, not a solid with edges too short" {
    // The guard was at the zone; the checker's shortest edge is twice it, so a height
    // between was swept into sides whose upright edges the checker refused (`NotValid`,
    // `edge_too_short`, reading as the kernel's fault)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sq = try primitives.square(talloc.allocator(), tol, 1, 1, false, &diag);
    defer sq.deinit();
    try testing.expectError(error.InvalidInput, sweep.extrude(talloc.allocator(), &sq, .{ 0, 0, LOW_HEIGHT }, .{}, &diag));
    try testing.expectEqual(.not_positive, diag.first().?.code);
}

test "extrude and revolve: solids swept touching along a line or a circle warn so, as the boolean's do; a cylinder's halves do not" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var bow = try primitives.polygon(talloc.allocator(), tol, &.{ .{ 0, 0 }, .{ 2, 2 }, .{ 2, 0 }, .{ 0, 2 } }, &diag);
    defer bow.deinit();
    var prism = try sweep.extrude(talloc.allocator(), &bow, .{ 0, 0, 3 }, .{}, &diag);
    defer prism.deinit();
    try testing.expectEqual(@as(usize, 1), warned(&diag, .solids_touch));
    var standing = try stoodUp(&bow, &diag);
    defer standing.deinit();
    var moved = try @import("transform.zig").transform(talloc.allocator(), &standing, &@import("../math/mat.zig").Affine.translate(.{ 1, 0, 0 }), .{}, &diag);
    defer moved.deinit();
    var ring = try revolved(&moved, 2.0 * std.math.pi, &diag);
    defer ring.deinit();
    try testing.expect(warned(&diag, .solids_touch) >= 2);
    // A circle swept along its normal: its top and bottom circles each two halves between
    // the same two vertices, one solid
    diag.deinit();
    diag = Diagnostics.init(talloc.allocator());
    var ci = try primitives.circle(talloc.allocator(), tol, 2, &diag);
    defer ci.deinit();
    var drum = try sweep.extrude(talloc.allocator(), &ci, .{ 0, 0, 3 }, .{}, &diag);
    defer drum.deinit();
    try testing.expectEqual(@as(usize, 0), warned(&diag, .solids_touch));
}

/// A quarter of the unit disc about `centre`, from its point on +x, moved `off` along the
/// radius (outward positive), counter-clockwise to its point on +y, then back by its two
/// radii; each point turned `turn` quarter turns about the origin, mirrored in x first or
/// not (exact for these points).
fn offCircleSheet(centre: vec.Vec2, off: f64, turn: usize, mirrored: bool, diag: *Diagnostics) !Body {
    const at = struct {
        fn place(p: vec.Vec2, quarters: usize, mirror: bool) vec.Vec2 {
            var q: vec.Vec2 = if (mirror) .{ -p[0], p[1] } else p;
            for (0..quarters) |_| {
                const turned: vec.Vec2 = .{ -q[1], q[0] };
                q = turned;
            }
            return q;
        }
    };
    const a = at.place(.{ centre[0] + 1 + off, centre[1] }, turn, mirrored);
    const b = at.place(.{ centre[0], centre[1] + 1 }, turn, mirrored);
    const c = at.place(centre, turn, mirrored);
    const ring = [_]primitives.OutlineEdge{
        .{ .a = a, .b = b, .arc = .{ .c = c, .r = 1, .ccw = !mirrored } },
        .{ .a = b, .b = c },
        .{ .a = c, .b = a },
    };
    return primitives.outlines(talloc.allocator(), tol, &.{&ring}, diag);
}

test "sweep: a sheet whose vertex lies off its arc's circle within the zone extrudes into a valid solid in every quarter turn, mirrored or not (find cr)" {
    // Batch E's probe (2026-11-22, cr): the edge swept from the vertex ran through it, and
    // its pcurve on the cylinder, at the arc's end, lifted onto the circle, the vertex's
    // offset away, past the approximation tolerance with no gap: a valid sheet extruded to
    // NotValid (`pcurve_off_edge`); the gap carries it now (cover.coverEdge)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (OFF_CIRCLE) |off| for (0..QUARTER_TURNS) |turn| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("off {e}, quarter turns {d}, mirrored {}\n", .{ off, turn, mirrored });
        var sheet = try offCircleSheet(.{ 0, 0 }, off, turn, mirrored, &diag);
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 1 }, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        try testing.expectApproxEqAbs(std.math.pi / 4.0, (try mass.mass(&solid, .{}, &diag)).volume, 1e-4);
    };
}

test "sweep: a sheet whose vertex lies off its arc's circle within the zone revolves into a valid solid (find cr)" {
    // The same with the vertex swept round the axis: a circle through it whose pcurve on
    // the arc's torus, at the arc's end, lifted onto the parallel the vertex's offset away
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (OFF_CIRCLE) |off| for (OFF_CIRCLE_TURNS) |angle| {
        errdefer std.debug.print("off {e}, angle {d}\n", .{ off, angle });
        var sheet = try offCircleSheet(.{ 2, 0 }, off, 0, false, &diag);
        defer sheet.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &sheet, .{ 0, 0, 0 }, .{ 0, 1, 0 }, angle, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        // Pappus: the quarter disc's area times the path of its centroid
        const centroid = 2.0 + 4.0 / (3.0 * std.math.pi);
        try testing.expectApproxEqAbs(std.math.pi / 4.0 * centroid * angle, (try mass.mass(&solid, .{}, &diag)).volume, 1e-3);
    };
}

/// The short-arc sheet: `SHORT_ARC_BASE` closed over `SHORT_ARC_TOP` by an arc piece
/// `length` long from it, on a circle of radius `r` through it, its centre below (`bulging`
/// out of the sheet) or above; shifted `out` along x, then turned and mirrored. With the
/// polygon's area and its centroid's x (the arc's segment, r·φ³/12, is nothing).
const ShortArc = struct { sheet: Body, area: f64, centroid_x: f64 };

fn shortArcSheet(t: Tolerance, r: f64, length: f64, bulging: bool, out: f64, turn: usize, mirrored: bool, diag: *Diagnostics) !ShortArc {
    const at = struct {
        fn place(p: vec.Vec2, quarters: usize, mirror: bool) vec.Vec2 {
            var q: vec.Vec2 = if (mirror) .{ -p[0], p[1] } else p;
            for (0..quarters) |_| {
                const turned: vec.Vec2 = .{ -q[1], q[0] };
                q = turned;
            }
            return q;
        }
    };
    const phi = length / r;
    const side: f64 = if (bulging) 1 else -1;
    const centre: vec.Vec2 = .{ SHORT_ARC_TOP[0] + out, SHORT_ARC_TOP[1] - side * r };
    // From the top, leftward along the circle: counter-clockwise about a centre below
    const end: vec.Vec2 = .{ centre[0] - r * @sin(phi), centre[1] + side * r * @cos(phi) };
    const points = [_]vec.Vec2{
        .{ SHORT_ARC_BASE[0][0] + out, SHORT_ARC_BASE[0][1] }, .{ SHORT_ARC_BASE[1][0] + out, SHORT_ARC_BASE[1][1] },
        .{ SHORT_ARC_BASE[2][0] + out, SHORT_ARC_BASE[2][1] }, .{ SHORT_ARC_BASE[3][0] + out, SHORT_ARC_BASE[3][1] },
        .{ SHORT_ARC_TOP[0] + out, SHORT_ARC_TOP[1] },         end,
    };
    var edges: [points.len]primitives.OutlineEdge = undefined;
    for (points, 0..) |p, k| edges[k] = .{ .a = at.place(p, turn, mirrored), .b = at.place(points[(k + 1) % points.len], turn, mirrored) };
    edges[4].arc = .{ .c = at.place(centre, turn, mirrored), .r = r, .ccw = bulging != mirrored };
    var twice: f64 = 0;
    var moment: f64 = 0;
    for (points, 0..) |p, k| {
        const q = points[(k + 1) % points.len];
        const cross = vec.cross2(p, q);
        twice += cross;
        moment += (p[0] + q[0]) * cross;
    }
    return .{ .sheet = try primitives.outlines(talloc.allocator(), t, &.{&edges}, diag), .area = twice / 2, .centroid_x = moment / (3 * twice) };
}

fn expectShortArcSwept(t: Tolerance, r: f64, length: f64) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]bool{ true, false }) |bulging| {
        for (0..QUARTER_TURNS) |turn| for ([_]bool{ false, true }) |mirrored| {
            errdefer std.debug.print("radius {d}, piece {e} long, bulging {}, quarter turns {d}, mirrored {}\n", .{ r, length, bulging, turn, mirrored });
            var drawn = try shortArcSheet(t, r, length, bulging, 0, turn, mirrored, &diag);
            defer drawn.sheet.deinit();
            var solid = try sweep.extrude(talloc.allocator(), &drawn.sheet, .{ 0, 0, 2 }, .{}, &diag);
            defer solid.deinit();
            try expectValid(&solid);
            try testing.expectApproxEqAbs(2 * drawn.area, (try mass.mass(&solid, .{}, &diag)).volume, 1e-6);
        };
        errdefer std.debug.print("radius {d}, piece {e} long, bulging {}, revolved\n", .{ r, length, bulging });
        var drawn = try shortArcSheet(t, r, length, bulging, SHORT_ARC_OUT, 0, false, &diag);
        defer drawn.sheet.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &drawn.sheet, .{ 0, 0, 0 }, .{ 0, 1, 0 }, SHORT_ARC_TURN, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        // Pappus: the area times the path of its centroid
        try testing.expectApproxEqAbs(drawn.area * drawn.centroid_x * SHORT_ARC_TURN, (try mass.mass(&solid, .{}, &diag)).volume, 1e-5);
    }
}

test "sweep: an arc piece sweeping less than the parametric tolerance is swept as itself, not as its whole circle" {
    talloc.begin();
    defer talloc.end();
    // The audit of 2026-11-22: the copy of a sheet's arc took its range from its ends'
    // angles and read an end no more than the parametric tolerance (1e-5, as radians) past
    // the start as the start again, a full turn: a piece 2.5e-5 long on a radius of 2.5,
    // a legal edge, ran the long way round its circle in the solid
    for (SHORT_ARC_RADII) |r| {
        for (SHORT_ARC_LENGTHS) |length| try expectShortArcSwept(tol, r, length);
        for (SHORT_ARC_SWEEPS) |phi| try expectShortArcSwept(tol, r, phi * r);
    }
}

test "sweep: an arc piece sweeping less than a coarse zone's parametric tolerance is swept as itself" {
    // At a zone of 1e-4 the window was ten times wider: pieces up to 5e-4 long on a radius of 5
    for (COARSE_ARC_LENGTHS) |length| try expectShortArcSwept(Tolerance.fromZone(1e-4), COARSE_ARC_RADIUS, length);
}

/// A unit square stood up in the xz-plane, its far side `radius` from the z axis.
fn squareAt(radius: f64, diag: *Diagnostics) !Body {
    const transform = @import("transform.zig");
    const mat = @import("../math/mat.zig");
    var sq = try primitives.square(talloc.allocator(), tol, 1, 1, false, diag);
    defer sq.deinit();
    var shifted = try transform.transform(talloc.allocator(), &sq, &mat.Affine.translate(.{ radius - 1, 0, 0 }), .{}, diag);
    defer shifted.deinit();
    return stoodUp(&shifted, diag);
}

test "revolve: a turn short of a full one by an angle that opens past the feature size at the profile's radius has caps; a wedge that thick is made" {
    // The audit of 2026-11-22: the angle was compared with the parametric tolerance (1e-5,
    // as radians) whatever the profile's radius: 2π − 8e-6 at a radius of 100 leaves a gap
    // 8e-4 wide and was closed, a ring; 8e-6 at a radius of 1000 is a wedge 8e-3 thick and
    // was refused as no angle. The opening at the profile's largest radius decides
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (TURN_RADII) |radius| {
        errdefer std.debug.print("radius {d}\n", .{radius});
        var profile = try squareAt(radius, &diag);
        defer profile.deinit();
        const centroid = radius - 0.5;
        for ([_]f64{ 1, -1 }) |way| {
            const most = way * (2.0 * std.math.pi - TURN_SHORT);
            var open = try revolved(&profile, most, &diag);
            defer open.deinit();
            try expectValid(&open);
            // Two cylinders in two spans each, two planes whole across the middle split
            // (`sweep.planeWhole`, find kx), and two caps
            try testing.expectEqual(@as(usize, 8), open.counts().faces);
            try testing.expectApproxEqRel(centroid * @abs(most), (try mass.mass(&open, .{}, &diag)).volume, 1e-9);

            var wedge = try revolved(&profile, way * TURN_SHORT, &diag);
            defer wedge.deinit();
            try expectValid(&wedge);
            try testing.expectEqual(@as(usize, 6), wedge.counts().faces);
            try testing.expectApproxEqRel(centroid * TURN_SHORT, (try mass.mass(&wedge, .{}, &diag)).volume, 1e-6);
        }
    }
}

test "revolve: a turn short of a full one by an opening within the zone at the profile's radius is the full turn; a wedge that thin is refused below the feature size" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var profile = try squareAt(TURN_NEAR_RADIUS, &diag);
    defer profile.deinit();
    var ring = try revolved(&profile, 2.0 * std.math.pi - TURN_SHORT, &diag);
    defer ring.deinit();
    try expectValid(&ring);
    // A cylinder: its side in two spans, its two discs one face each (the side on the axis
    // sweeps nothing), no caps
    try testing.expectEqual(@as(usize, 4), ring.counts().faces);
    try testing.expectError(error.Degenerate, sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Z3, TURN_SHORT, .{}, &diag));
    try testing.expectEqual(@import("../diagnostics.zig").Code.below_feature_size, diag.findings.items[diag.findings.items.len - 1].code);
    // No angle at all is the argument's fault
    try testing.expectError(error.InvalidInput, sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Z3, 0, .{}, &diag));
}

test "revolve: a needle's turn short of a full one is closed only by less than the angular tolerance too, its caps within the zone of each other at any opening; past it refused, never grown (find qp)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // A cone 2.66 zones across at its foot: open by 0.3 its caps are 0.8 zones apart there
    var flat = try primitives.polygon(talloc.allocator(), tol, &.{ .{ 0, 0 }, .{ 2.66e-5, 0 }, .{ 0, 10 } }, &diag);
    defer flat.deinit();
    var profile = try stoodUp(&flat, &diag);
    defer profile.deinit();
    const angle = std.math.acos(1.0 - tol.angle);
    for ([_]f64{ 1, -1 }) |way| {
        var whole = try revolved(&profile, way * (2.0 * std.math.pi - 0.9 * angle), &diag);
        defer whole.deinit();
        try expectValid(&whole);
        for ([_]f64{ 1.1 * angle, 0.297 }) |short| {
            try testing.expectError(error.Degenerate, revolved(&profile, way * (2.0 * std.math.pi - short), &diag));
            try testing.expectEqual(@import("../diagnostics.zig").Code.below_feature_size, diag.findings.items[diag.findings.items.len - 1].code);
        }
    }
}

test "extrude: a disc swept askew along any direction is a valid solid of its volume, in place, far out and mirrored (the sweep's own check found a side 3.02 off its edge along (1, 0, 1))" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (SKEW_DISC_RADII) |r| {
        var disc = try primitives.circle(talloc.allocator(), tol, r, &diag);
        defer disc.deinit();
        for (SKEW_DISC_PLACES) |place| for ([_]bool{ false, true }) |mirrored| {
            const mat = @import("../math/mat.zig");
            const map = if (mirrored) mat.Affine.translate(place).compose(&mat.Affine.mirror(vec.X3)) else mat.Affine.translate(place);
            var sheet = try @import("transform.zig").transform(talloc.allocator(), &disc, &map, .{}, &diag);
            defer sheet.deinit();
            for (SKEW_DISC_DIRECTIONS) |direction| {
                errdefer std.debug.print("radius {d} at {any} mirrored {} along {any}: {any}\n", .{ r, place, mirrored, direction, diag.first() });
                var solid = try sweep.extrude(talloc.allocator(), &sheet, direction, .{}, &diag);
                defer solid.deinit();
                try expectValid(&solid);
                const volume = std.math.pi * r * r * @abs(direction[2]);
                try testing.expectApproxEqRel(volume, (try mass.mass(&solid, .{}, &diag)).volume, 1e-6);
            }
        };
    }
}

/// The profile of a test of a revolution's decisions at the zone (`AXIS_ZONES`), `d` the
/// zone times its entry, stood up in the xz plane, and the angle it is turned by: a
/// rectangle whose side lies `d` from the axis; a quadrilateral whose bottom runs across
/// the axis, its far end `d` up; one whose inner side runs along it, its top `d` out; a
/// unit square on the axis turned `d` short of the full turn.
const AxisCase = enum { side, across, along, turn };

/// How many of `body`'s faces lie on cones.
fn conesOf(body: *const Body) usize {
    var n: usize = 0;
    for (body.faces.items) |f| {
        if (!f.flags.tombstone and f.surface.kind == .cone) n += 1;
    }
    return n;
}

fn axisProfile(case: AxisCase, d: f64, diag: *Diagnostics) !struct { profile: Body, angle: f64 } {
    const full = 2 * std.math.pi;
    const points: [4]vec.Vec2, const angle: f64 = switch (case) {
        .side => .{ .{ .{ d, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ d, 1 } }, full },
        .across => .{ .{ .{ 1, 0 }, .{ 2, d }, .{ 2, 1 }, .{ 1, 1 } }, full },
        .along => .{ .{ .{ 1, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1 + d, 1 } }, full },
        .turn => .{ .{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }, full - d },
    };
    var flat = try primitives.polygon(talloc.allocator(), tol, &points, diag);
    defer flat.deinit();
    return .{ .profile = try stoodUp(&flat, diag), .angle = angle };
}

test "revolve: a profile's point the zone from the axis, a line's ends the zone apart about it, a turn the zone short of the full one, each to rounding, are refused at_tolerance, turned, mirrored and far; either side made alike (the audit of tolerance semantics)" {
    // Decided by plain comparisons with the zone, a rectangle's side 1e-5 from the axis
    // swept a pole in place and a hole 2e-5 across moved 3e5 out whole, and a bottom whose
    // far end lay 1e-5 up swept a plane in place and a cone far out: one model, two solids
    const transform = @import("transform.zig");
    const Code = @import("../diagnostics.zig").Code;
    for (std.enums.values(AxisCase)) |case| for (AXIS_ZONES) |zones| {
        errdefer std.debug.print("{t}, {d} zones\n", .{ case, zones });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var made = try axisProfile(case, zones * tol.zone, &diag);
        defer made.profile.deinit();
        var base: ?f64 = null;
        for (test_moves.MOVES, 0..) |move, m| {
            errdefer std.debug.print("{s}\n", .{move.name});
            if (m == test_moves.FAR_BASE) base = null;
            var profile = try transform.transform(talloc.allocator(), &made.profile, &move.affine, .{}, &diag);
            defer profile.deinit();
            // A mirror turns the profile's normal against the axis: the axis turns too, to
            // keep the profile on the radial side
            const along = move.affine.vector(vec.Z3);
            const axis = if (move.mirrored) vec.neg(along) else along;
            const swept = sweep.revolve(talloc.allocator(), &profile, move.affine.point(vec.ZERO3), axis, made.angle, .{}, &diag);
            if (zones == 1) {
                try testing.expectError(error.Degenerate, swept);
                try testing.expectEqual(Code.at_tolerance, diag.findings.items[diag.findings.items.len - 1].code);
                continue;
            }
            if (case == .turn and zones > 1) {
                // A wedge as thin as the turn leaves open: below a solid's feature size
                try testing.expectError(error.Degenerate, swept);
                try testing.expectEqual(Code.below_feature_size, diag.findings.items[diag.findings.items.len - 1].code);
                continue;
            }
            var solid = try swept;
            defer solid.deinit();
            try expectValid(&solid);
            if (case == .side) {
                try testing.expectEqual(@as(usize, if (zones < 1) AXIS_FACES_WITHIN else AXIS_FACES_PAST), solid.counts().faces);
            } else {
                if (case == .across) try testing.expectEqual(@as(usize, if (zones < 1) AXIS_ACROSS_FACES_WITHIN else AXIS_ACROSS_FACES_PAST), solid.counts().faces);
                try testing.expectEqual(@as(usize, if (zones < 1) 0 else AXIS_CONES_PAST), conesOf(&solid));
            }
            // Mirrored, the coedges run the other way: the plane or the cylinder of a line
            // level about the axis the same
            const volume = (try mass.mass(&solid, .{}, &diag)).volume;
            if (base) |v| try testing.expectApproxEqRel(v, volume, AXIS_VOLUME_RELATIVE) else base = volume;
        }
    };
}

/// The union of a unit disc, its seams turned by `seam_turn`, and a triangle whose tip lies
/// `tip` above the disc's +x point, both placed by `move` in the sketch's plane.
fn seamUnion(tip: f64, seam_turn: f64, move: *const @import("../math/mat.zig").Affine, diag: *Diagnostics) !Body {
    const transform = @import("transform.zig");
    const mat = @import("../math/mat.zig");
    const sketch_boolean = @import("../sketch/boolean.zig");
    const triangle = [_]vec.Vec2{ .{ 1, tip }, .{ 1 + SEAM_REACH, tip - SEAM_HALF_WIDTH }, .{ 1 + SEAM_REACH, tip + SEAM_HALF_WIDTH } };
    var disc0 = try primitives.circle(talloc.allocator(), tol, 1, diag);
    defer disc0.deinit();
    var triangle0 = try primitives.polygon(talloc.allocator(), tol, &triangle, diag);
    defer triangle0.deinit();
    var disc = try transform.transform(talloc.allocator(), &disc0, &move.compose(&mat.Affine.rotate(vec.Z3, seam_turn)), .{}, diag);
    defer disc.deinit();
    var tri = try transform.transform(talloc.allocator(), &triangle0, move, .{}, diag);
    defer tri.deinit();
    return sketch_boolean.boolean(talloc.allocator(), &.{ &disc, &tri }, .@"union", .{}, diag);
}

test "extrude and revolve: a disc united with a triangle whose tip lies between one and two zones from the seam sweeps a valid solid in every placement, the seam deciding nothing (Leo 2026-12-10)" {
    talloc.begin();
    defer talloc.end();
    // The union's arc is split at the circle's +x point (D7), a vertex the tip's height
    // from the tip; swept, its upright a seam of the side faces and the arcs at it one run.
    // Taken for features, the solids kept an arc from the tip's upright to the seam's,
    // refused `edge_too_short` in place, mirrored in y and 3e5 out, made mirrored in x and
    // turned 0.3, where the seam lay by the circle's other side
    const transform = @import("transform.zig");
    const mat = @import("../math/mat.zig");
    for (SEAM_TURNS) |seam_turn| for (SEAM_TIP_ZONES) |zones| {
        var volume: ?f64 = null;
        for (SEAM_SHIFTS) |shift| for (SEAM_ANGLES) |angle| for ([_]?Vec3{ null, vec.X3, vec.Y3 }) |mirror_in| {
            errdefer std.debug.print("seams turned {d}, {d} zones, moved {any}, turned {d}, mirrored in {any}\n", .{ seam_turn, zones, shift, angle, mirror_in });
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            const mirror = if (mirror_in) |n| mat.Affine.mirror(n) else mat.Affine.identity;
            const move = mat.Affine.translate(.{ shift[0], shift[1], 0 }).compose(&mat.Affine.rotate(vec.Z3, angle).compose(&mirror));
            var sheet = try seamUnion(zones * tol.zone, seam_turn, &move, &diag);
            defer sheet.deinit();
            var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, SEAM_HEIGHT }, .{}, &diag);
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            const v = (try mass.mass(&solid, .{}, &diag)).volume;
            if (volume) |want| try testing.expectApproxEqRel(want, v, 1e-9) else volume = v;
        };
        // Revolved: in place and turned in the sketch's plane, stood up off the axis
        for (SEAM_ANGLES) |angle| for ([_]?Vec3{ null, vec.X3, vec.Y3 }) |mirror_in| {
            errdefer std.debug.print("revolved: seams turned {d}, {d} zones, turned {d}, mirrored in {any}\n", .{ seam_turn, zones, angle, mirror_in });
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            const mirror = if (mirror_in) |n| mat.Affine.mirror(n) else mat.Affine.identity;
            const move = mat.Affine.rotate(vec.Z3, angle).compose(&mirror);
            var sheet = try seamUnion(zones * tol.zone, seam_turn, &move, &diag);
            defer sheet.deinit();
            const up = mat.Affine.rotate(vec.X3, std.math.pi / 2.0).compose(&mat.Affine.translate(.{ SEAM_RADIUS, 0, 0 }));
            var profile = try transform.transform(talloc.allocator(), &sheet, &up, .{}, &diag);
            defer profile.deinit();
            var ring = try sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Z3, 2 * std.math.pi, .{}, &diag);
            defer ring.deinit();
            try test_helpers.expectValidAt(&ring, .global);
        };
    };
}

/// The frames `offAxisFrames` gives: each turn about z, then the oblique turn; each in place,
/// mirrored in x and moved far out.
const OFF_AXIS_FRAMES = (OFF_AXIS_TURNS.len + 1) * 3;

/// Frame `k` of `OFF_AXIS_FRAMES` (`OFF_AXIS_TURNS` about z, then the oblique turn; in
/// place, mirrored in x, far out) and whether it mirrors.
fn offAxisFrame(k: usize) struct { map: @import("../math/mat.zig").Affine, mirrored: bool } {
    const mat = @import("../math/mat.zig");
    const which = k / 3;
    const turn = if (which < OFF_AXIS_TURNS.len) mat.Affine.rotate(vec.Z3, OFF_AXIS_TURNS[which]) else mat.Affine.rotate(vec.normalized(OFF_AXIS_OBLIQUE).?, OFF_AXIS_OBLIQUE_ANGLE);
    return switch (k % 3) {
        0 => .{ .map = turn, .mirrored = false },
        1 => .{ .map = turn.compose(&mat.Affine.mirror(vec.X3)), .mirrored = true },
        else => .{ .map = mat.Affine.translate(OFF_AXIS_FAR).compose(&turn), .mirrored = false },
    };
}

/// `profile`, drawn about the y axis through the origin, moved by frame `k` and revolved by
/// `angle` about the axis moved with it (turned against the profile's normal when the frame
/// mirrors, to keep the profile on the radial side).
fn revolvedInFrame(profile: *const Body, k: usize, angle: f64, diag: *Diagnostics) !Body {
    const transform = @import("transform.zig");
    const frame = offAxisFrame(k);
    var moved = try transform.transform(talloc.allocator(), profile, &frame.map, .{}, diag);
    defer moved.deinit();
    const along = frame.map.vector(vec.Y3);
    return sweep.revolve(talloc.allocator(), &moved, frame.map.point(vec.ZERO3), if (frame.mirrored) vec.neg(along) else along, angle, .{}, diag);
}

test "revolve: a profile about an axis turned off the world's axes is made as in place, on the axis or off it, its outer side straight or round, turned, mirrored and far (the audit of curved edges: refused as crossing the axis by its edges' boxes)" {
    // `profileFrame` read each edge's least radius off its box's corners: an edge along an
    // axis turned 30° about z had a corner 0.87 across it, and every profile about such an
    // axis was refused as crossing it (NotRepresentable). By its own extremes
    // (`curve_surface.heights`: a line's ends, an arc's ends and turns), the same in every
    // frame
    for (OFF_AXIS_INNER) |inner| for ([_]bool{ false, true }) |round| for (OFF_AXIS_ANGLES) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const outer = inner + 1;
        var ring: [4]primitives.OutlineEdge = .{
            .{ .a = .{ inner, -1 }, .b = .{ outer, -1 } },
            .{ .a = .{ outer, -1 }, .b = .{ outer, 1 } },
            .{ .a = .{ outer, 1 }, .b = .{ inner, 1 } },
            .{ .a = .{ inner, 1 }, .b = .{ inner, -1 } },
        };
        // The outer side a half circle bulging out from the axis
        if (round) ring[1].arc = .{ .c = .{ outer, 0 }, .r = 1, .ccw = true };
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{&ring}, &diag);
        defer profile.deinit();
        var volume: ?f64 = null;
        for (0..OFF_AXIS_FRAMES) |k| {
            errdefer std.debug.print("inner {d}, round {}, angle {d}, frame {d}: {f}\n", .{ inner, round, angle, k, diag });
            var solid = try revolvedInFrame(&profile, k, angle, &diag);
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            const v = (try mass.mass(&solid, .{}, &diag)).volume;
            if (volume) |want| try testing.expectApproxEqRel(want, v, 1e-9) else volume = v;
        }
    };
}

/// The profiles of the tests of a point the zone past the axis, its least radius `x`, `q` its
/// size: a corner between two lines there; an arc dipping there between its ends, both clear of
/// it; a disc whose vertex it is; and a rectangle's side along the axis.
const PastAxis = enum { corner, dip, disc, side };

fn pastAxis(kind: PastAxis, x: f64, q: f64, out: *[4]primitives.OutlineEdge) []primitives.OutlineEdge {
    const loop: []const primitives.OutlineEdge = switch (kind) {
        .corner => &.{ .{ .a = .{ x, 0.31 * q }, .b = .{ 2 * q, 0 } }, .{ .a = .{ 2 * q, 0 }, .b = .{ 2 * q, q } }, .{ .a = .{ 2 * q, q }, .b = .{ x, 0.31 * q } } },
        // An arc of radius 1.25 between heights -1 and 1 about its centre: its ends are 0.5
        // farther from the axis than its middle
        .dip => &.{
            .{ .a = .{ x + 0.5 * q, -q }, .b = .{ 3 * q, -q } },
            .{ .a = .{ 3 * q, -q }, .b = .{ 3 * q, q } },
            .{ .a = .{ 3 * q, q }, .b = .{ x + 0.5 * q, q } },
            .{ .a = .{ x + 0.5 * q, q }, .b = .{ x + 0.5 * q, -q }, .arc = .{ .c = .{ x + 1.25 * q, 0 }, .r = 1.25 * q, .ccw = true } },
        },
        .disc => &.{
            .{ .a = .{ x, 0 }, .b = .{ x + 2 * q, 0 }, .arc = .{ .c = .{ x + q, 0 }, .r = q, .ccw = true } },
            .{ .a = .{ x + 2 * q, 0 }, .b = .{ x, 0 }, .arc = .{ .c = .{ x + q, 0 }, .r = q, .ccw = true } },
        },
        .side => &.{ .{ .a = .{ x, 0 }, .b = .{ 2 * q, 0 } }, .{ .a = .{ 2 * q, 0 }, .b = .{ 2 * q, q } }, .{ .a = .{ 2 * q, q }, .b = .{ x, q } }, .{ .a = .{ x, q }, .b = .{ x, 0 } } },
    };
    @memcpy(out[0..loop.len], loop);
    return out[0..loop.len];
}

test "revolve: a profile whose nearest point is the zone past the axis, or the zone short of it, to rounding is refused at the tolerance in every frame, begun at any edge; past it crossing the axis (find nr: by two codes, and a disc made)" {
    // By the plain comparison the zone past the axis was a crossing in 49 to 91 of 96 frames
    // and turns, at the tolerance in most others, and a disc there made in 5
    const E = @import("../diagnostics.zig").Code;
    for (std.enums.values(PastAxis)) |kind| for ([_]f64{ 1, 100 }) |scale| for ([_]f64{ -1.01, -1, 1 }) |zones| for (0..OFF_AXIS_FRAMES) |k| for ([_]f64{ 2 * std.math.pi, 1.1 }) |angle| {
        errdefer std.debug.print("{t}, scale {d}, {d} zones, frame {d}, turned {d}\n", .{ kind, scale, zones, k, angle });
        const t = tol.scaled(scale);
        var room: [4]primitives.OutlineEdge = undefined;
        const loop = pastAxis(kind, zones * t.zone, scale, &room);
        std.mem.rotate(primitives.OutlineEdge, loop, k % loop.len);
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var profile = try primitives.outlines(talloc.allocator(), t, &.{loop}, &diag);
        defer profile.deinit();
        try testing.expectError(if (zones < -1) error.NotRepresentable else error.Degenerate, revolvedInFrame(&profile, k, angle, &diag));
        try testing.expectEqual(@as(E, if (zones < -1) .not_implemented else .at_tolerance), diag.first().?.code);
    };
}

test "revolve: a profile crossing the axis at one corner and the zone past it to rounding at another is refused as crossing it, whichever comes first (find nr)" {
    const z = tol.zone;
    const corners = [_]vec.Vec2{ .{ -z, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ -3 * z, 1 } };
    for (0..corners.len) |start| for ([_]bool{ false, true }) |over| {
        errdefer std.debug.print("begun at {d}, turned over {}\n", .{ start, over });
        var loop: [corners.len]primitives.OutlineEdge = undefined;
        for (&loop, 0..) |*e, i| {
            const a = corners[(start + i) % corners.len];
            const b = corners[(start + i + 1) % corners.len];
            // Turned over, the corners change places along the axis
            e.* = if (over) .{ .a = .{ b[0], -b[1] }, .b = .{ a[0], -a[1] } } else .{ .a = a, .b = b };
        }
        if (over) std.mem.reverse(primitives.OutlineEdge, &loop);
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{&loop}, &diag);
        defer profile.deinit();
        try testing.expectError(error.NotRepresentable, sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, 2 * std.math.pi, .{}, &diag));
    };
}

test "revolve: an axis the intersection tolerance off the profile's plane to rounding is refused at the tolerance in every frame, a millionth either side made or no axis of it (find nr's sibling: made in 55 frames of 96)" {
    const loop = [_]primitives.OutlineEdge{ .{ .a = .{ 1, 0 }, .b = .{ 2, 0 } }, .{ .a = .{ 2, 0 }, .b = .{ 2, 1 } }, .{ .a = .{ 2, 1 }, .b = .{ 1, 0 } } };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var profile = try primitives.outlines(talloc.allocator(), tol, &.{&loop}, &diag);
    defer profile.deinit();
    for ([_]f64{ 1 - 1e-6, 1, 1 + 1e-6 }) |share| for (0..24) |k| {
        errdefer std.debug.print("{d} tolerances off, turn {d}: {f}\n", .{ share, k, diag });
        diag.clear();
        const map = @import("../math/mat.zig").Affine.rotate(vec.normalized(.{ 0.2, 0.9, -0.4 }).?, 0.2618 * @as(f64, @floatFromInt(k)));
        var moved = try @import("transform.zig").transform(talloc.allocator(), &profile, &map, .{}, &diag);
        defer moved.deinit();
        const off = share * tol.xsect * @as(f64, if (k % 2 == 0) 1 else -1);
        const turned = sweep.revolve(talloc.allocator(), &moved, map.point(.{ 0, 0, off }), map.vector(vec.Y3), 2 * std.math.pi, .{}, &diag);
        if (share < 1) {
            var solid = try turned;
            solid.deinit();
        } else {
            try testing.expectError(if (share > 1) error.InvalidInput else error.Degenerate, turned);
            if (share == 1) try testing.expectEqual(.at_tolerance, diag.first().?.code);
        }
    };
}

test "revolve: an axis off the profile's plane by less than the intersection tolerance, or leaning from it by as much along the profile, turns the profile as one in the plane does, valid to every rule; one farther at the profile's far end is no axis of it (find sa's class: every arc about the axis ended off its vertex)" {
    const Edge = primitives.OutlineEdge;
    const side = [_]Edge{ .{ .a = .{ 1, 0 }, .b = .{ 2, 0 } }, .{ .a = .{ 2, 0 }, .b = .{ 1, 1 } }, .{ .a = .{ 1, 1 }, .b = .{ 1, 0 } } };
    const round = [_]Edge{ .{ .a = .{ 0, -1 }, .b = .{ 0, 1 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } }, .{ .a = .{ 0, 1 }, .b = .{ 0, -1 } } };
    // Areas times their centroids' distances from the axis
    const moments = [2]f64{ 2.0 / 3.0, 2.0 / 3.0 };
    for ([_][]const Edge{ &side, &round }, moments) |loop, moment| for ([_][2]f64{ .{ 0.9, 0 }, .{ -0.5, 0 }, .{ 0, 0.9 }, .{ 0.4, -0.5 }, .{ 0, 1e-3 }, .{ 0, 1.1 }, .{ 0.8, 0.5 }, .{ 1.9, 0 }, .{ 0, 2.1 }, .{ 1.6, 0.5 } }) |at| for ([_]f64{ 1, -4, 2 * std.math.pi }) |angle| for (0..OFF_AXIS_FRAMES) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} zones off, {d} a unit along, turned {d}, frame {d}: {f}\n", .{ at[0], at[1], angle, k, diag });
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{loop}, &diag);
        defer profile.deinit();
        const frame = offAxisFrame(k);
        var moved = try @import("transform.zig").transform(talloc.allocator(), &profile, &frame.map, .{}, &diag);
        defer moved.deinit();
        const along = frame.map.vector(.{ 0, 1, at[1] * tol.zone });
        const turned = sweep.revolve(talloc.allocator(), &moved, frame.map.point(.{ 0, 0, at[0] * tol.zone }), if (frame.mirrored) vec.neg(along) else along, angle, .{}, &diag);
        if (@max(@abs(at[0]), @abs(at[0] + at[1])) > tol.xsect / tol.zone) {
            try testing.expectError(error.InvalidInput, turned);
            continue;
        }
        var solid = try turned;
        defer solid.deinit();
        try test_helpers.expectValidAt(&solid, .global);
        // A lean of a part of the zone a unit moves the volume by its square
        try testing.expectApproxEqRel(@abs(angle) * moment, (try mass.mass(&solid, .{}, &diag)).volume, 1e-9);
    };
}

test "revolve: a turn short of the full one by an opening within the zone at an arc's farthest point from the axis is the full turn in every frame, past it refused alike (the audit of curved edges: by the arc's box, open turned 45°)" {
    // `profileReach` took an arc's largest radius off its box's corners: a disc of radius 1
    // about 2 from the axis reached 3 in place and 3.41 turned 45° about the profile's
    // normal, and a turn short by 0.95 zones at 3 was a closed torus in place and an open
    // one, refused, turned. By the arc's own farthest point (`curve_surface.heights`), the
    // same in every frame
    const Code = @import("../diagnostics.zig").Code;
    const reach = REACH_DISC_CENTRE + REACH_DISC_RADIUS;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var disc_shape = try primitives.circle(talloc.allocator(), tol, REACH_DISC_RADIUS, &diag);
    defer disc_shape.deinit();
    const mat = @import("../math/mat.zig");
    var disc = try @import("transform.zig").transform(talloc.allocator(), &disc_shape, &mat.Affine.translate(.{ REACH_DISC_CENTRE, 0, 0 }), .{}, &diag);
    defer disc.deinit();
    var full = try revolvedInFrame(&disc, 0, 2 * std.math.pi, &diag);
    const full_faces = full.counts().faces;
    full.deinit();
    for (REACH_SHORT_ZONES) |zones| {
        const angle = 2 * std.math.pi - zones * tol.zone / reach;
        var refused: ?Code = null;
        for (0..OFF_AXIS_FRAMES) |k| {
            errdefer std.debug.print("{d} zones short, frame {d}: {f}\n", .{ zones, k, diag });
            diag.clear();
            const swept = revolvedInFrame(&disc, k, angle, &diag);
            if (zones < 1) {
                var solid = try swept;
                defer solid.deinit();
                try test_helpers.expectValidAt(&solid, .global);
                try testing.expectEqual(full_faces, solid.counts().faces);
                continue;
            }
            try testing.expectError(error.Degenerate, swept);
            const code = diag.first().?.code;
            if (refused) |want| try testing.expectEqual(want, code) else refused = code;
        }
    }
}

test "revolve: a strip within the intersection tolerance across, turned about an axis across it, is refused below a solid's feature size, a full turn as a part one and its extrusion; past it made, in every frame (the audit of curved edges)" {
    talloc.begin();
    defer talloc.end();
    // A full turn's profile has no real vertex off the axis (each sweeps a circle whose
    // vertices are smooth) and no straight edge but its seams, and `overlap.nearest` took
    // straight edges only: a strip 1.5 zones wide across the axis swept two annuli within
    // the tolerance of each other, the solid made, and its check refused it (`pinched`,
    // the two faces back to back over an area); turned part way (its caps' corners real)
    // or extruded, the same strip was refused below the feature size. The circles are edges
    // of the nearest pairs now (`overlap.edgesApart`), the two rims of the annuli the
    // strip's width apart
    const overlap = @import("../query/overlap.zig");
    const Code = @import("../diagnostics.zig").Code;
    for (ACROSS_INNER) |inner| for (NARROW_WIDTHS ++ WIDE_WIDTHS, 0..) |zones, n| for ([_]f64{ 2 * std.math.pi, ACROSS_PART }) |angle| {
        const narrow = n < NARROW_WIDTHS.len;
        const w = zones * tol.zone;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var strip = try primitives.polygon(talloc.allocator(), tol, &.{ .{ inner, 0 }, .{ inner + 1, 0 }, .{ inner + 1 + w, w }, .{ inner + w, w } }, &diag);
        defer strip.deinit();
        for (0..OFF_AXIS_FRAMES) |k| {
            errdefer std.debug.print("inner {d}, {d} zones, angle {d}, frame {d}: {f}\n", .{ inner, zones, angle, k, diag });
            diag.clear();
            const swept = revolvedInFrame(&strip, k, angle, &diag);
            if (narrow) {
                try testing.expectError(error.Degenerate, swept);
                try testing.expectEqual(Code.below_feature_size, diag.first().?.code);
                continue;
            }
            var solid = try swept;
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            try overlap.check(talloc.allocator(), &solid, .{}, &diag);
        }
        if (angle != ACROSS_PART) continue;
        // The same strip extruded, its sides the strip's width apart
        diag.clear();
        const extruded = sweep.extrude(talloc.allocator(), &strip, .{ 0, 0, 3 }, .{}, &diag);
        if (narrow) {
            try testing.expectError(error.Degenerate, extruded);
            try testing.expectEqual(Code.below_feature_size, diag.first().?.code);
        } else {
            var solid = try extruded;
            solid.deinit();
        }
    };
}

test "revolve: a half or a quarter disc whose arc is centred on the axis is a sphere's ball or half, turned fully or by π as by 1, its centre just past the zone or off the axis a torus's, in every frame (the audit of curved edges: the copy at π read on the profile's own circle the wrong way round)" {
    talloc.begin();
    defer talloc.end();
    // An arc centred on the axis, turned by π, lies on the profile's own circle the other
    // way round, which the interner gave for it (a circle is the same either way round): the
    // copy read that record its own way, the quarter below the axis's foot on the far side
    // ran as the near side's, a seam edge 2 off its sphere (`gap_too_large`), and no full or
    // half turn of such a profile was made. Each copy has a circle of its own since find og,
    // but a full turn's two, one circle the other way round (`CopiedConics`)
    for (ROUND_CENTRES) |zones| for ([_]bool{ false, true }) |quarter| for (ROUND_ANGLES) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const d = zones * tol.zone;
        // Counter-clockwise: the side on (or along) the axis downward, the arc out and up
        const low: vec.Vec2 = if (quarter) .{ d, 0 } else .{ d, -1 };
        const ring = [_]primitives.OutlineEdge{
            .{ .a = .{ d, 1 }, .b = low },
            .{ .a = low, .b = .{ d + 1, 0 } },
            .{ .a = .{ d + 1, 0 }, .b = .{ d, 1 }, .arc = .{ .c = .{ d, 0 }, .r = 1, .ccw = true } },
        };
        // The half disc's arc runs from the bottom: its bottom side is a point
        const half = [_]primitives.OutlineEdge{
            .{ .a = .{ d, 1 }, .b = low },
            .{ .a = low, .b = .{ d, 1 }, .arc = .{ .c = .{ d, 0 }, .r = 1, .ccw = true } },
        };
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{if (quarter) &ring else &half}, &diag);
        defer profile.deinit();
        // Pappus: the profile's area about its centroid's radius
        const area: f64 = if (quarter) std.math.pi / 4.0 else std.math.pi / 2.0;
        const want = angle * area * (d + 4.0 / (3.0 * std.math.pi));
        for (0..OFF_AXIS_FRAMES) |k| {
            errdefer std.debug.print("centre {d} zones off, quarter {}, angle {d}, frame {d}: {f}\n", .{ zones, quarter, angle, k, diag });
            diag.clear();
            const swept = revolvedInFrame(&profile, k, angle, &diag);
            // Just past the zone from the axis, the side along it is the profile's nearest
            // point off the axis, where the caps turned by 1 lie the chord across the angle
            // apart, within the intersection tolerance: refused as near (`Turn.of`, find
            // ky's review; `edge_too_short` before, for the arc it sweeps, as short)
            if (zones > 0 and angle < 2 * std.math.pi and 2 * d * @sin(@min(angle, 2 * std.math.pi - angle) / 2) <= check.shortest(tol)) {
                try testing.expectError(error.Degenerate, swept);
                try testing.expectEqual(@import("../diagnostics.zig").Code.below_feature_size, diag.first().?.code);
                continue;
            }
            var solid = try swept;
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            try testing.expectApproxEqRel(want, (try mass.mass(&solid, .{}, &diag)).volume, 1e-9);
        }
    };
}

/// The sheet of `loops` (the outer counter-clockwise, holes clockwise, each edge's end the
/// next one's start), its edges as drawn: `primitives.outlines` splits an arc at its circle's
/// seams, where a sketch boolean may leave one whole.
fn drawnSheet(t: Tolerance, loops: []const []const primitives.OutlineEdge, diag: *Diagnostics) !Body {
    const allocator = talloc.allocator();
    var b = try primitives.Builder.init(allocator, t, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    var box = geometry.Box2.empty;
    var specs: std.ArrayList(sew.EdgeSpec) = .empty;
    defer specs.deinit(allocator);
    var laid: std.ArrayList(sew.LoopSpec) = .empty;
    defer laid.deinit(allocator);
    var count: usize = 0;
    for (loops) |l| count += l.len;
    try specs.ensureTotalCapacity(allocator, count);
    for (loops) |l| {
        const first = specs.items.len;
        const starts = try allocator.alloc(@import("../topology/types.zig").VertexIndex, l.len);
        defer allocator.free(starts);
        for (l, starts) |e, *v| v.* = try b.vertex(.{ e.a[0], e.a[1], 0 });
        for (l, 0..) |e, i| {
            const va = starts[i];
            const vb = starts[(i + 1) % l.len];
            if (e.arc) |arc| {
                // A record of its own, its angle 0 at the arc's counter-clockwise start: a
                // sheet's arc stays within one turn of its record
                const from = if (arc.ccw) e.a else e.b;
                const to = if (arc.ccw) e.b else e.a;
                const x = vec.normalized(.{ from[0] - arc.c[0], from[1] - arc.c[1], 0 }).?;
                const ref = try b.body.geometry.addCircle(allocator, .{ .c = .{ arc.c[0], arc.c[1], 0 }, .x = x, .y = vec.cross(vec.Z3, x), .r = arc.r });
                specs.appendAssumeCapacity(.{ .start = va, .end = vb, .curve = ref, .t0 = 0, .t1 = b.body.geometry.curve(ref).circle.project(.{ to[0], to[1], 0 }), .forward = arc.ccw });
                box.grow(.{ arc.c[0] - arc.r, arc.c[1] - arc.r });
                box.grow(.{ arc.c[0] + arc.r, arc.c[1] + arc.r });
            } else specs.appendAssumeCapacity(try b.straight(va, vb));
            box.grow(e.a);
        }
        try laid.append(allocator, .{ .edges = specs.items[first..] });
    }
    const plane = try b.plane(geometry.Frame.world, &.{});
    return b.finish(&.{.{ .surface = plane, .loops = laid.items, .uv_box = box }}, .sheet);
}

/// The arc from `a` to `b` bulging `bulge` to the right of the way from one to the other
/// (to the left when negative).
fn bulgingArc(a: vec.Vec2, b: vec.Vec2, bulge: f64) primitives.OutlineEdge {
    const along = vec.sub2(b, a);
    const half = vec.distance2(a, b) / 2;
    const off = (bulge * bulge - half * half) / (2 * bulge);
    const c: vec.Vec2 = .{ (a[0] + b[0]) / 2 + along[1] / (2 * half) * off, (a[1] + b[1]) / 2 - along[0] / (2 * half) * off };
    return .{ .a = a, .b = b, .arc = .{ .c = c, .r = vec.distance2(c, a), .ccw = bulge > 0 } };
}

/// A block from the axis whose axis side has `edges` (from (0, `from`) down to (0, −`from`))
/// between its two pieces along the axis.
fn bittenBlock(from: f64, edges: []const primitives.OutlineEdge, out: *[8]primitives.OutlineEdge) []const primitives.OutlineEdge {
    const w = MH_BLOCK_WIDE;
    const h = from + MH_BLOCK_HIGH - 1;
    out[0..4].* = .{
        .{ .a = .{ 0, -h }, .b = .{ w, -h } },
        .{ .a = .{ w, -h }, .b = .{ w, h } },
        .{ .a = .{ w, h }, .b = .{ 0, h } },
        .{ .a = .{ 0, h }, .b = .{ 0, from } },
    };
    @memcpy(out[4..][0..edges.len], edges);
    out[4 + edges.len] = .{ .a = .{ 0, -from }, .b = .{ 0, -h } };
    return out[0 .. 5 + edges.len];
}

test "revolve: an arc from the axis to the axis sweeps its ball, lens or apple, alone and as a bite off a block, whole as split, every turn, in every frame (find mh: it was read as lying along the axis, the ball nothing at all and the bite not taken, with no finding)" {
    talloc.begin();
    defer talloc.end();
    // An edge was along the axis by its two ends: a half disc whose arc was one edge turned
    // into an empty solid, a block with such a bite into the block whole, and turned partway
    // both were refused `edge_off_surface`. Only a sphere's arc came so far: one whose centre
    // is off the axis is split at its torus's seam first
    for (MH_CENTRES) |c| for ([_]bool{ false, true }) |bite| for ([_]bool{ false, true }) |split| for (MH_ANGLES) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        // The arc spans `half` either side of its middle; its segment past the axis has area
        // `area`, moment `moment` about the axis, and the arc itself `side`
        const half = std.math.acos(-c);
        const y = @sin(half);
        const area = half - @sin(half) * @cos(half);
        const moment = c * area + 2.0 / 3.0 * y * y * y;
        const side = 2 * (c * half + y);
        const part = @abs(angle) < 2 * std.math.pi;
        const w = MH_BLOCK_WIDE;
        const h = y + MH_BLOCK_HIGH - 1;
        const profile_area = if (bite) 2 * w * h - area else area;
        const volume = @abs(angle) * if (bite) w * w * h - moment else moment;
        const surface = @abs(angle) * (side + if (bite) 2 * w * h + w * w else 0) + if (part) 2 * profile_area else 0;
        const m: vec.Vec2 = .{ c + @cos(MH_SPLIT), @sin(MH_SPLIT) };
        const arc: primitives.OutlineArc = .{ .c = .{ c, 0 }, .r = 1, .ccw = !bite };
        const low: vec.Vec2 = .{ 0, if (bite) y else -y };
        const high: vec.Vec2 = .{ 0, -low[1] };
        const pieces = if (split)
            &[_]primitives.OutlineEdge{ .{ .a = low, .b = m, .arc = arc }, .{ .a = m, .b = high, .arc = arc } }
        else
            &[_]primitives.OutlineEdge{.{ .a = low, .b = high, .arc = arc }};
        var room: [8]primitives.OutlineEdge = undefined;
        const loop = if (bite) bittenBlock(y, pieces, &room) else alone: {
            @memcpy(room[0..pieces.len], pieces);
            room[pieces.len] = .{ .a = high, .b = low };
            break :alone room[0 .. pieces.len + 1];
        };
        var profile = try drawnSheet(tol, &.{loop}, &diag);
        defer profile.deinit();
        try testing.expectEqual(loop.len, profile.counts().edges);
        const relative: f64 = if (c != 0 and @abs(c) < tol.zone) MH_WITHIN_RELATIVE else 1e-9;
        var k: usize = 0;
        while (k < OFF_AXIS_FRAMES) : (k += MH_FRAME_STEP) {
            errdefer std.debug.print("centre {d}, bite {}, split {}, angle {d}, frame {d}: {f}\n", .{ c, bite, split, angle, k, diag });
            diag.clear();
            var solid = try revolvedInFrame(&profile, k, angle, &diag);
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            const got = try mass.mass(&solid, .{}, &diag);
            try testing.expectApproxEqRel(volume, got.volume, relative);
            try testing.expectApproxEqRel(surface, got.area, relative);
        }
    };
}

test "revolve: a disc cut in half through its two vertices, its arc one edge, is a ball, and written to STEP whole (find mh, as a user has it)" {
    const transform = @import("transform.zig");
    const mat = @import("../math/mat.zig");
    const step_write = @import("../io/step_write.zig");
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var disc = try primitives.circle(talloc.allocator(), tol, MH_DISC, &diag);
    defer disc.deinit();
    var square = try primitives.square(talloc.allocator(), tol, MH_SQUARE, MH_SQUARE / 2, false, &diag);
    defer square.deinit();
    var above = try transform.transform(talloc.allocator(), &square, &mat.Affine.translate(.{ -MH_SQUARE / 2, 0, 0 }), .{}, &diag);
    defer above.deinit();
    var below = try @import("../sketch/boolean.zig").boolean(talloc.allocator(), &.{ &disc, &above }, .difference, .{}, &diag);
    defer below.deinit();
    var half = try transform.transform(talloc.allocator(), &below, &mat.Affine.rotate(vec.Z3, std.math.pi / 2.0), .{}, &diag);
    defer half.deinit();
    // The arc and the diameter
    try testing.expectEqual(@as(usize, 2), half.counts().edges);
    var ball = try sweep.revolve(talloc.allocator(), &half, vec.ZERO3, vec.Y3, 2 * std.math.pi, .{}, &diag);
    defer ball.deinit();
    try test_helpers.expectValidAt(&ball, .global);
    // The sphere the primitive makes: two hemispheres, two meridians, two poles in each
    var sphere = try primitives.sphere(talloc.allocator(), tol, MH_DISC, &diag);
    defer sphere.deinit();
    try testing.expectEqual(sphere.counts(), ball.counts());
    const got = try mass.mass(&ball, .{}, &diag);
    try testing.expectApproxEqRel(4.0 / 3.0 * std.math.pi * MH_DISC * MH_DISC * MH_DISC, got.volume, 1e-12);
    try testing.expectApproxEqRel(4 * std.math.pi * MH_DISC * MH_DISC, got.area, 1e-12);
    try testing.expect(step_write.writesWhole(&ball));
    const text = try step_write.write(talloc.allocator(), &.{&ball});
    defer talloc.allocator().free(text);
    try testing.expect(std.mem.indexOf(u8, text, "SPHERICAL_SURFACE") != null);
}

test "revolve: a profile between two arcs from the axis to the axis touches it at two points: turned fully refused, pinched, turned partway made, the arcs whole or split (find mh: their ends read as along the axis)" {
    const Code = @import("../diagnostics.zig").Code;
    const inner: vec.Vec2 = .{ 0.5, 0 };
    for ([_]bool{ false, true }) |split| for (MH_ANGLES) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        // The unit half disc less a shallower lens (its chord the same) bulging to `inner`
        const back = bulgingArc(.{ 0, 1 }, .{ 0, -1 }, -inner[0]);
        const out: primitives.OutlineArc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true };
        const whole = [_]primitives.OutlineEdge{ .{ .a = .{ 0, -1 }, .b = .{ 0, 1 }, .arc = out }, back };
        const halves = [_]primitives.OutlineEdge{
            .{ .a = .{ 0, -1 }, .b = .{ 1, 0 }, .arc = out },
            .{ .a = .{ 1, 0 }, .b = .{ 0, 1 }, .arc = out },
            .{ .a = .{ 0, 1 }, .b = inner, .arc = back.arc },
            .{ .a = inner, .b = .{ 0, -1 }, .arc = back.arc },
        };
        var profile = try drawnSheet(tol, &.{if (split) &halves else &whole}, &diag);
        defer profile.deinit();
        const r = back.arc.?.r;
        const c = back.arc.?.c[0];
        const half = std.math.acos(-c / r);
        const moment = 2.0 / 3.0 - (c * r * r * (half - @sin(half) * @cos(half)) + 2.0 / 3.0);
        var k: usize = 0;
        while (k < OFF_AXIS_FRAMES) : (k += MH_FRAME_STEP) {
            errdefer std.debug.print("split {}, angle {d}, frame {d}: {f}\n", .{ split, angle, k, diag });
            diag.clear();
            const swept = revolvedInFrame(&profile, k, angle, &diag);
            if (@abs(angle) == 2 * std.math.pi) {
                try testing.expectError(error.Degenerate, swept);
                try testing.expectEqual(Code.pinched, diag.first().?.code);
                continue;
            }
            var solid = try swept;
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            try testing.expectApproxEqRel(@abs(angle) * moment, (try mass.mass(&solid, .{}, &diag)).volume, 1e-9);
        }
    };
}

test "revolve: a disc touching the axis inside an edge is what it is touching it at a vertex: turned fully refused, pinched, turned partway made, at the zone from it to rounding refused (find mh: made, a horn torus touching itself at its centre)" {
    const Code = @import("../diagnostics.zig").Code;
    for ([_]bool{ false, true }) |at_vertex| for ([_]f64{ -1, 1 }) |way| for ([_]f64{0} ++ MH_ZONES) |zones| for ([_]f64{ 2 * std.math.pi, 2 }) |angle| {
        // Past the axis by more than the zone is a crossing, another refusal
        if (way < 0 and zones >= 1) continue;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const c: vec.Vec2 = .{ 1 + way * zones * tol.zone, 0 };
        const arc: primitives.OutlineArc = .{ .c = c, .r = 1, .ccw = true };
        const a: vec.Vec2 = if (at_vertex) .{ way * zones * tol.zone, 0 } else .{ c[0], -1 };
        const b: vec.Vec2 = if (at_vertex) .{ c[0] + 1, 0 } else .{ c[0], 1 };
        var profile = try drawnSheet(tol, &.{&.{ .{ .a = a, .b = b, .arc = arc }, .{ .a = b, .b = a, .arc = arc } }}, &diag);
        defer profile.deinit();
        var k: usize = 0;
        while (k < OFF_AXIS_FRAMES) : (k += MH_FRAME_STEP) {
            errdefer std.debug.print("at a vertex {}, {d} zones, angle {d}, frame {d}: {f}\n", .{ at_vertex, way * zones, angle, k, diag });
            diag.clear();
            const swept = revolvedInFrame(&profile, k, angle, &diag);
            const refused: ?Code = if (zones == 1) .at_tolerance else if (zones < 1 and angle != 2) .pinched else null;
            if (refused) |code| {
                try testing.expectError(error.Degenerate, swept);
                try testing.expectEqual(code, diag.first().?.code);
                continue;
            }
            var solid = try swept;
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            try testing.expectApproxEqRel(angle * std.math.pi * c[0], (try mass.mass(&solid, .{}, &diag)).volume, 1e-9);
        }
    };
}

test "revolve: a disc reaching past the axis by part of the zone is turned partway whatever its radius, wherever its circle is split: its arc lies on the tube from either side (the sweep of the conditions: refused edge_off_surface where small, the arc past the axis measured from its own side's tube alone)" {
    for (PAST_RADII) |r| for (PAST_OVERS) |over| for (PAST_SPLITS) |at| for (PAST_TURNS) |angle| {
        // The caps of the smallest turned a little, or all but a little, are too near at its vertices
        if (r < 1e-3 and @abs(angle - std.math.pi) > 1) continue;
        const centre = r - over * tol.zone;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const halves = circleHalves(.{ centre, 0 }, r, at, true);
        var profile = try drawnSheet(tol, &.{&halves}, &diag);
        defer profile.deinit();
        for ([_]usize{ 0, 4, 11, 20 }) |k| {
            errdefer std.debug.print("radius {e}, {d} zones past, split at {d}, angle {d}, frame {d}: {f}\n", .{ r, over, at, angle, k, diag });
            var solid = try revolvedInFrame(&profile, k, angle, &diag);
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            const m = try mass.mass(&solid, .{}, &diag);
            try testing.expectApproxEqAbs(angle * std.math.pi * r * r * centre, m.volume, m.area * PAST_OFF * tol.zone);
        }
    };
}

test "revolve: a disc reaching past the axis by more than half the zone is refused where its turn lays its caps in one plane, over each other, and made where by less or turned otherwise (the review of m5-hold3, its open find A: made, and faces_intersect by the overlap rules)" {
    const overlap = @import("../query/overlap.zig");
    for ([_]f64{ 1e-3, 1, 1e3 }) |r| for ([_]f64{ -0.9, 0.3, 0.6, 0.95 }) |over| for ([_]f64{ std.math.pi, -std.math.pi, 2.7, 4 }) |angle| for ([_]usize{ 0, 4, 11, 20 }) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("radius {e}, {d} zones past, angle {d}, frame {d}: {f}\n", .{ r, over, angle, k, diag });
        const halves = circleHalves(.{ r - over * tol.zone, 0 }, r, 0.85, true);
        var profile = try drawnSheet(tol, &.{&halves}, &diag);
        defer profile.deinit();
        if (over > 0.5 and @abs(angle) == std.math.pi) {
            try testing.expectError(error.Degenerate, revolvedInFrame(&profile, k, angle, &diag));
            const found = diag.first().?;
            try testing.expectEqual(.below_feature_size, found.code);
            try testing.expectApproxEqAbs(2 * over * tol.zone, found.measured, 1e-3 * tol.zone);
            continue;
        }
        var solid = try revolvedInFrame(&profile, k, angle, &diag);
        defer solid.deinit();
        try test_helpers.expectValidAt(&solid, .global);
        try overlap.check(talloc.allocator(), &solid, .{}, &diag);
    };
}

test "revolve: where a disc touching the axis has its vertices decides nothing: turned fully refused, pinched, turned partway made, a vertex beside the touch, on the axis or off it, or one on either side (find mh: made fully or refused edge_too_short partway, by the vertex)" {
    const Code = @import("../diagnostics.zig").Code;
    // A vertex within the zone of the axis is on it, and the arc between two such, or between
    // one and the touch, along it: read as a line of the profile there, the touch was none
    for ([_]f64{ 1, 100 }) |r| for (MH_BESIDE) |before| for ([_]?f64{ null, 0, 1, 0.3, 7 }) |ratio| for ([_]f64{ 2 * std.math.pi, 2 }) |angle| {
        // The second vertex so many times as far the other side, not too near the first
        const after = (ratio orelse 0) * before;
        if (ratio != null and (before + after <= 1.05 * 2 * tol.zone or before + after > r)) continue;
        // A vertex between one zone and two and a half off the axis sweeps an edge too short
        var short = false;
        for ([_]f64{ before, after }) |along| {
            const off = along * along / (2 * r) / tol.zone;
            short = short or (off > 0.99 and off < 2.5);
        }
        if (short) continue;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const arc: primitives.OutlineArc = .{ .c = .{ r, 0 }, .r = r, .ccw = true };
        const place = struct {
            fn at(radius: f64, along: f64) vec.Vec2 {
                const half = @sin(along / radius / 2);
                return .{ 2 * radius * half * half, -radius * @sin(along / radius) };
            }
        }.at;
        const a = place(r, before);
        const far: vec.Vec2 = .{ 2 * r, 0 };
        const b = place(r, -after);
        const edges = [_]primitives.OutlineEdge{ .{ .a = a, .b = far, .arc = arc }, .{ .a = far, .b = if (ratio != null) b else a, .arc = arc }, .{ .a = b, .b = a, .arc = arc } };
        var profile = try drawnSheet(tol, &.{edges[0..if (ratio != null) 3 else 2]}, &diag);
        defer profile.deinit();
        for ([_]usize{ 0, 4, 20 }) |k| {
            errdefer std.debug.print("radius {d}, vertex {d} from the touch, the other {?d} times, angle {d}, frame {d}: {f}\n", .{ r, before, ratio, angle, k, diag });
            diag.clear();
            const swept = revolvedInFrame(&profile, k, angle, &diag);
            if (angle != 2) {
                try testing.expectError(error.Degenerate, swept);
                try testing.expectEqual(Code.pinched, diag.first().?.code);
                continue;
            }
            var solid = try swept;
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            try testing.expectApproxEqRel(angle * std.math.pi * r * r * r, (try mass.mass(&solid, .{}, &diag)).volume, 1e-9);
        }
    };
}

test "revolve: a vertex within the zone of the axis on a curve leaving it decides nothing: a point touching the axis is pinched with it as without, a bite or a cone beside a line along the axis made (find mh)" {
    const Code = @import("../diagnostics.zig").Code;
    const E = primitives.OutlineEdge;
    // A side leaving the axis at 1e-3 has a vertex 5e-3 up it, half a zone off
    const near: vec.Vec2 = .{ 5e-6, 5e-3 };
    const top: vec.Vec2 = .{ 1e-3, 1 };
    const spike = [_]E{ .{ .a = .{ 0, 0 }, .b = .{ 1, 0 } }, .{ .a = .{ 1, 0 }, .b = top }, .{ .a = top, .b = .{ 0, 0 } } };
    const spike_split = [_]E{ spike[0], spike[1], .{ .a = top, .b = near }, .{ .a = near, .b = .{ 0, 0 } } };
    // The same beside a line along the axis under it: a cone's flank from a cylinder's foot
    const foot: vec.Vec2 = .{ 0, -1 };
    const cone = [_]E{ .{ .a = foot, .b = .{ 1, -1 } }, .{ .a = .{ 1, -1 }, .b = top }, .{ .a = top, .b = .{ 0, 0 } }, .{ .a = .{ 0, 0 }, .b = foot } };
    const cone_split = [_]E{ cone[0], cone[1], .{ .a = top, .b = near }, .{ .a = near, .b = .{ 0, 0 } }, cone[3] };
    const cases = [_]struct { whole: []const E, split: []const E, pinched: bool }{
        .{ .whole = &spike, .split = &spike_split, .pinched = true },
        .{ .whole = &cone, .split = &cone_split, .pinched = false },
    };
    for (cases) |case| for ([_]f64{ 2 * std.math.pi, 2 }) |angle| for ([_]usize{ 0, 4, 20 }) |k| {
        var volumes: [2]f64 = undefined;
        for ([_][]const E{ case.whole, case.split }, &volumes) |loop, *volume| {
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            errdefer std.debug.print("{d} edges, angle {d}, frame {d}: {f}\n", .{ loop.len, angle, k, diag });
            var profile = try drawnSheet(tol, &.{loop}, &diag);
            defer profile.deinit();
            const swept = revolvedInFrame(&profile, k, angle, &diag);
            if (case.pinched and angle != 2) {
                try testing.expectError(error.Degenerate, swept);
                try testing.expectEqual(Code.pinched, diag.first().?.code);
                volume.* = 0;
                continue;
            }
            var solid = try swept;
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            volume.* = (try mass.mass(&solid, .{}, &diag)).volume;
        }
        // A vertex put on the axis moves its faces within the zone
        try testing.expectApproxEqAbs(volumes[0], volumes[1], tol.zone);
    };
}

/// A profile's code turned fully, or null where it is made, a valid solid of `volume`.
fn expectTurned(loop: []const primitives.OutlineEdge, code: ?@import("../diagnostics.zig").Code, volume: f64) !void {
    for ([_]usize{ 0, 4, 20 }) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} edges, frame {d}: {f}\n", .{ loop.len, k, diag });
        var profile = try drawnSheet(tol, &.{loop}, &diag);
        defer profile.deinit();
        const swept = revolvedInFrame(&profile, k, 2 * std.math.pi, &diag);
        if (code) |c| {
            try testing.expectError(error.Degenerate, swept);
            try testing.expectEqual(c, diag.first().?.code);
            continue;
        }
        var solid = try swept;
        defer solid.deinit();
        try test_helpers.expectValidAt(&solid, .global);
        try testing.expectApproxEqRel(volume, (try mass.mass(&solid, .{}, &diag)).volume, 1e-9);
    }
}

test "revolve: a vertex on a line along the axis decides nothing, however near the corner a shallow flank leaves it at (find mh's second review: refused pinched, the line read as the flank's through the piece between)" {
    const E = primitives.OutlineEdge;
    const foot: vec.Vec2 = .{ 0, -1 };
    const out: vec.Vec2 = .{ 1, -1 };
    for (MH_FLANKS) |slope| {
        const top: vec.Vec2 = .{ slope, 1 };
        // The frustum from the foot to the top less the cone over the corner
        const volume = std.math.pi * (2.0 / 3.0 * (1 + slope + slope * slope) - slope * slope / 3.0);
        const flank = [_]E{ .{ .a = foot, .b = out }, .{ .a = out, .b = top }, .{ .a = top, .b = .{ 0, 0 } } };
        try expectTurned(&(flank ++ [_]E{.{ .a = .{ 0, 0 }, .b = foot }}), null, volume);
        for (MH_UNDER) |under| {
            const at: vec.Vec2 = .{ 0, -under };
            try expectTurned(&(flank ++ [_]E{ .{ .a = .{ 0, 0 }, .b = at }, .{ .a = at, .b = foot } }), null, volume);
            // Two of them, and the outline begun at one, so the run passes its first edge
            const between: vec.Vec2 = .{ 0, -(under + 1) / 2 };
            try expectTurned(&([_]E{ .{ .a = at, .b = between }, .{ .a = between, .b = foot } } ++ flank ++ [_]E{.{ .a = .{ 0, 0 }, .b = at }}), null, volume);
        }
    }
}

/// Twice a profile of lines' moment about the axis over the turn's angle: its volume turned
/// fully over π.
fn turnedVolume(loop: []const primitives.OutlineEdge) f64 {
    var moment: f64 = 0;
    for (loop) |e| moment += (e.b[1] - e.a[1]) * (e.a[0] * e.a[0] + e.a[0] * e.b[0] + e.b[0] * e.b[0]) / 6;
    return 2 * std.math.pi * moment;
}

/// `loop` turned fully as `expectTurned` has it, begun at each of its edges and run either way
/// (mirrored across the radius, so still counter-clockwise).
fn expectTurnedAnyway(loop: []const primitives.OutlineEdge, code: ?@import("../diagnostics.zig").Code, volume: f64) !void {
    var room: [16]primitives.OutlineEdge = undefined;
    const n = loop.len;
    for (0..n) |from| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("begun at edge {d}, mirrored {}\n", .{ from, mirrored });
        for (room[0..n], 0..) |*to, i| {
            const e = loop[if (mirrored) (from + n - i) % n else (from + i) % n];
            to.* = if (mirrored) .{ .a = .{ e.b[0], -e.b[1] }, .b = .{ e.a[0], -e.a[1] }, .arc = if (e.arc) |c| .{ .c = .{ c.c[0], -c.c[1] }, .r = c.r, .ccw = c.ccw } else null } else e;
        }
        try expectTurned(room[0..n], code, volume);
    };
}

/// A profile between two flanks leaving the axis at `slope`, the lower from `under` the origin,
/// which the upper leaves; the line of the axis between them split at `at`.
fn betweenFlanks(slope: f64, under: f64, at: []const f64, out: *[16]primitives.OutlineEdge) []const primitives.OutlineEdge {
    const h = MH_BLOCK_HIGH;
    const w = MH_BLOCK_WIDE;
    out[0..4].* = .{
        .{ .a = .{ slope * h, -under - h }, .b = .{ w, -under - 2 * h } },
        .{ .a = .{ w, -under - 2 * h }, .b = .{ w, 2 * h } },
        .{ .a = .{ w, 2 * h }, .b = .{ slope * h, h } },
        .{ .a = .{ slope * h, h }, .b = .{ 0, 0 } },
    };
    var n: usize = 4;
    var from: f64 = 0;
    for (at) |s| {
        out[n] = .{ .a = .{ 0, -from }, .b = .{ 0, -s } };
        from = s;
        n += 1;
    }
    out[n] = .{ .a = .{ 0, -from }, .b = .{ 0, -under } };
    out[n + 1] = .{ .a = .{ 0, -under }, .b = .{ slope * h, -under - h } };
    return out[0 .. n + 2];
}

test "revolve: a line along the axis beside a shallow flank is a line of its own, however short: made, with more of the axis under a bite or none (find mh's third review: refused pinched, the first zone over the slope of it read as the flank's)" {
    const E = primitives.OutlineEdge;
    // The least an edge may be, half and ten times the stretch the flank's line holds within
    // the zone
    for (MH_FLANKS) |slope| for ([_]f64{ 0, 0.5, 10 }) |share| for ([_]bool{ false, true }) |more| {
        const under = @max(share * tol.zone / slope, MH_SHORT);
        const top: vec.Vec2 = .{ slope, 1 };
        const at: vec.Vec2 = .{ 0, -under };
        const tip: vec.Vec2 = .{ 0.5, -under - 0.3 };
        const back: vec.Vec2 = .{ if (more) 0 else 0.1, -under - 0.5 };
        const low: vec.Vec2 = .{ back[0], -under - 1 };
        const loop = [_]E{ .{ .a = low, .b = .{ 1, low[1] } }, .{ .a = .{ 1, low[1] }, .b = top }, .{ .a = top, .b = .{ 0, 0 } }, .{ .a = .{ 0, 0 }, .b = at }, .{ .a = at, .b = tip }, .{ .a = tip, .b = back }, .{ .a = back, .b = low } };
        errdefer std.debug.print("slope {e}, {e} under the corner, more of the axis {}\n", .{ slope, under, more });
        try expectTurned(&loop, null, turnedVolume(&loop));
    };
}

test "revolve: a line along the axis between two shallow flanks is made, whole or split at a vertex or two, begun at any edge and either way, whichever of the three lines' records the sheet shares (find mh's third review: made whole, refused pinched with a vertex in its middle)" {
    var shared: usize = 0;
    for ([_]f64{ 1e-3, 1e-2 }) |slope| for ([_]f64{ 0.5, 1.5 }) |share| {
        const under = share * tol.zone / slope;
        for ([_][]const f64{ &.{}, &.{under / 2}, &.{ under / 3, 2 * under / 3 } }) |at| {
            var room: [16]primitives.OutlineEdge = undefined;
            const loop = betweenFlanks(slope, under, at, &room);
            errdefer std.debug.print("slope {e}, {e} long, {d} vertices on it\n", .{ slope, under, at.len });
            try expectTurnedAnyway(loop, null, turnedVolume(loop));
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            // Begun at the lower flank, from its corner: its record holds the line's edges, asked
            // after it
            std.mem.rotate(primitives.OutlineEdge, room[0..loop.len], loop.len - 1);
            var profile = try drawnSheet(tol, &.{room[0..loop.len]}, &diag);
            defer profile.deinit();
            for (profile.edges.items) |a| for (profile.edges.items) |b| {
                const along = profile.point(a.start)[0] == 0 and profile.point(a.end)[0] == 0;
                shared += @intFromBool(a.curve.eql(b.curve) and along and profile.point(b.end)[0] + profile.point(b.start)[0] > 0);
            };
        }
    };
    // The case the sheet's records would answer wrong is among them
    try testing.expect(shared > 0);
}

test "revolve: flanks touching the axis at a point are pinched wherever vertices split them, near the touch or not, steep or shallow, begun at any edge and either way; a corner off a flank's line is no such vertex, told by the rounding (find mh)" {
    const E = primitives.OutlineEdge;
    const h = 9.01510448019361;
    for ([_]f64{ 1e-3, 0.267 }) |slope| for ([_]f64{ 1e-3, 0.267 }) |lower| {
        // On the flank by the way from its far end, as a vertex of a drawing is: rounded at that
        // end's size, not at its own beside the origin
        const split = struct {
            fn at(s: f64, y: f64) vec.Vec2 {
                const k = (h - y) / h;
                return .{ s * h - s * h * k, h - h * k };
            }
        }.at;
        const near = [2]vec.Vec2{ split(slope, 0.7 * tol.zone / slope), split(slope, @max(0.3 * tol.zone / slope, MH_SHORT)) };
        const below = split(lower, @max(0.5 * tol.zone / lower, MH_SHORT));
        const top: vec.Vec2 = .{ slope * h, h };
        const foot: vec.Vec2 = .{ lower * h, -h };
        const right = [_]E{ .{ .a = foot, .b = .{ 4, -h - 1 } }, .{ .a = .{ 4, -h - 1 }, .b = .{ 4, h + 1 } }, .{ .a = .{ 4, h + 1 }, .b = top } };
        const low: vec.Vec2 = .{ below[0], -below[1] };
        errdefer std.debug.print("slopes {e} and {e}\n", .{ slope, lower });
        const down = [_]E{ .{ .a = .{ 0, 0 }, .b = low }, .{ .a = low, .b = foot } };
        try expectTurnedAnyway(&(right ++ [_]E{.{ .a = top, .b = .{ 0, 0 } }} ++ down), .pinched, 0);
        try expectTurnedAnyway(&(right ++ [_]E{ .{ .a = top, .b = near[1] }, .{ .a = near[1], .b = .{ 0, 0 } } } ++ down), .pinched, 0);
        if (slope > 0.1) continue;
        try expectTurnedAnyway(&(right ++ [_]E{ .{ .a = top, .b = near[0] }, .{ .a = near[0], .b = near[1] }, .{ .a = near[1], .b = .{ 0, 0 } } } ++ down), .pinched, 0);
        // Off the line by a ten thousandth of the zone, far past the rounding: a corner, and the
        // edge under it a line of the profile within the zone of the axis
        const off: vec.Vec2 = .{ near[1][0] + MH_CORNER * tol.zone, near[1][1] };
        const bent = right ++ [_]E{ .{ .a = top, .b = off }, .{ .a = off, .b = .{ 0, 0 } } } ++ down;
        // Both corners by the origin are within the zone of the axis, so on it, and the flanks
        // are cones from there: as drawn, the lower one's 0.67 zones off, the volume is 1.5e-4
        // less (find nm)
        const at_off: vec.Vec2 = .{ 0, off[1] };
        const at_low: vec.Vec2 = .{ 0, low[1] };
        const swept = right ++ [_]E{ .{ .a = top, .b = at_off }, .{ .a = at_off, .b = at_low }, .{ .a = at_low, .b = foot } };
        for ([_]usize{ 0, 4 }) |k| {
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var profile = try drawnSheet(tol, &.{&bent}, &diag);
            defer profile.deinit();
            var solid = try revolvedInFrame(&profile, k, 2 * std.math.pi, &diag);
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            try testing.expectApproxEqAbs(turnedVolume(&swept), (try mass.mass(&solid, .{}, &diag)).volume, tol.zone);
        }
    };
}

test "revolve: how large the circles of a profile are does not decide what its lines are: a line along the axis beside a shallow flank is made with a nearly flat outer wall (find mh's fourth review: refused pinched, the rounding read at the wall's radius)" {
    const E = primitives.OutlineEdge;
    for ([_]f64{ 1e3, 1e5, 1e6 }) |r| for ([_]f64{ 1e-4, 1e-3 }) |slope| for ([_]f64{ MH_SHORT, 1e-4 }) |under| {
        const c: vec.Vec2 = .{ 5 - @sqrt(r * r - 4), 0 };
        const loop = [_]E{ .{ .a = .{ 0, -under }, .b = .{ 1, -2 } }, .{ .a = .{ 1, -2 }, .b = .{ 5, -2 } }, .{ .a = .{ 5, -2 }, .b = .{ 5, 2 }, .arc = .{ .c = c, .r = r, .ccw = true } }, .{ .a = .{ 5, 2 }, .b = .{ 2 * slope, 2 } }, .{ .a = .{ 2 * slope, 2 }, .b = .{ 0, 0 } }, .{ .a = .{ 0, 0 }, .b = .{ 0, -under } } };
        for ([_]usize{ 0, 4 }) |k| {
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            errdefer std.debug.print("radius {e}, slope {e}, {e} under, frame {d}: {f}\n", .{ r, slope, under, k, diag });
            var profile = try drawnSheet(tol, &.{&loop}, &diag);
            defer profile.deinit();
            var solid = try revolvedInFrame(&profile, k, 2 * std.math.pi, &diag);
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            // The wall bulges 2/r at its middle: 2π·5 times its segment's 16/(3r), and past that
            const wall = 2 * std.math.pi * 5 * 16.0 / (3 * r);
            try testing.expectApproxEqAbs(turnedVolume(&loop) + wall, (try mass.mass(&solid, .{}, &diag)).volume, 1e-3 * wall + 1e-6);
        }
    };
}

test "revolve: an edge leaving the axis square to it but for a denormal is square to it: a cylinder, whichever way it leans (find mh's fourth review: refused pinched, its slope no number)" {
    for ([_]f64{ 0, 1e-300, 1e-308, 1e-310, 5e-324 }) |h| for ([_]f64{ 1, -1 }) |way| {
        const lip: vec.Vec2 = .{ 5, way * h };
        try expectTurned(&.{ .{ .a = .{ 0, 0 }, .b = .{ 0, -1 } }, .{ .a = .{ 0, -1 }, .b = .{ 5, -1 } }, .{ .a = .{ 5, -1 }, .b = lip }, .{ .a = lip, .b = .{ 0, 0 } } }, null, 25 * std.math.pi);
    };
}

test "revolve: far out, a flank split either side of the zone holds no more of the axis than it does whole: every vertex on the way is asked, not the nearest (find mh)" {
    const E = primitives.OutlineEdge;
    // The corner 9e-9 off the way to the line's end, past the band of 7.4e-9; the vertex 0.9
    // zones off the axis 6.3e-9, within it
    const slope = 3e-4;
    const under = 3e-5;
    const top: vec.Vec2 = .{ 2 * slope, 2 };
    const out: vec.Vec2 = .{ 3 * tol.zone, 3 * tol.zone / slope };
    const in: vec.Vec2 = .{ 0.9 * tol.zone, 0.9 * tol.zone / slope };
    const rest = [_]E{ .{ .a = .{ 0, 0 }, .b = .{ 0, -under } }, .{ .a = .{ 0, -under }, .b = .{ 1, -2 } }, .{ .a = .{ 1, -2 }, .b = .{ 1, 3 } }, .{ .a = .{ 1, 3 }, .b = top } };
    const whole = rest ++ [_]E{.{ .a = top, .b = .{ 0, 0 } }};
    const split = rest ++ [_]E{ .{ .a = top, .b = out }, .{ .a = out, .b = in }, .{ .a = in, .b = .{ 0, 0 } } };
    for ([_][]const E{ &whole, &split }) |loop| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} edges: {f}\n", .{ loop.len, diag });
        var profile = try drawnSheet(tol, &.{loop}, &diag);
        defer profile.deinit();
        var solid = try revolvedInFrame(&profile, 20, 2 * std.math.pi, &diag);
        defer solid.deinit();
        try test_helpers.expectValidAt(&solid, .global);
        try testing.expectApproxEqAbs(turnedVolume(&whole), (try mass.mass(&solid, .{}, &diag)).volume, tol.zone);
    }
}

test "revolve: an arc and a flank touching the axis at a point are pinched however vertices split both beside it: the two stretches add up to the run to rounding (find mh)" {
    const E = primitives.OutlineEdge;
    const slope = 1e-3;
    const arc: primitives.OutlineArc = .{ .c = .{ 1, 0 }, .r = 1, .ccw = true };
    const on = struct {
        fn at(y: f64) vec.Vec2 {
            const half = @sin(std.math.asin(y) / 2);
            return .{ 2 * half * half, y };
        }
    }.at;
    const foot: vec.Vec2 = .{ slope, -1 };
    for (1..12) |i| {
        const step = 1e-4 * (1 + 0.137 * @as(f64, @floatFromInt(i)));
        const a = on(3 * step);
        const b = on(1.3 * step);
        const p: vec.Vec2 = .{ slope * 1.7 * step, -1.7 * step };
        const q: vec.Vec2 = .{ slope * 4.1 * step, -4.1 * step };
        const loop = [_]E{ .{ .a = .{ 1, 1 }, .b = a, .arc = arc }, .{ .a = a, .b = b, .arc = arc }, .{ .a = b, .b = .{ 0, 0 }, .arc = arc }, .{ .a = .{ 0, 0 }, .b = p }, .{ .a = p, .b = q }, .{ .a = q, .b = foot }, .{ .a = foot, .b = .{ 1, -1 } }, .{ .a = .{ 1, -1 }, .b = .{ 1, 1 } } };
        errdefer std.debug.print("step {e}\n", .{step});
        try expectTurnedAnyway(&loop, .pinched, 0);
    }
}

test "revolve: a disc whose arc over the touch is on a circle the zone to rounding from the rest's is pinched as on theirs (find mh)" {
    const arc: primitives.OutlineArc = .{ .c = .{ 1, 0 }, .r = 1, .ccw = true };
    const beside: primitives.OutlineArc = .{ .c = .{ 1, tol.zone }, .r = 1, .ccw = true };
    const half = @sin(@as(f64, 1e-3) / 2);
    const a: vec.Vec2 = .{ 2 * half * half, @sin(@as(f64, 1e-3)) };
    const b: vec.Vec2 = .{ a[0], -a[1] };
    const far: vec.Vec2 = .{ 2, 0 };
    try expectTurnedAnyway(&.{ .{ .a = b, .b = far, .arc = arc }, .{ .a = far, .b = a, .arc = arc }, .{ .a = a, .b = b, .arc = beside } }, .pinched, 0);
}

test "revolve: far out, where the corner between a flank and a line along the axis is within the rounding of the flank's line, the turn is refused with a vertex on that line as without, and made in place (find mh, D27)" {
    const Code = @import("../diagnostics.zig").Code;
    // 1.2e-8 off the line of either flank at the other's corner: past the band 5.2e5 out,
    // 7.4e-9; half of it, at a vertex in the middle, within
    const under = 1.2e-4;
    for ([_][]const f64{ &.{}, &.{under / 2.0} }) |at| {
        var room: [16]primitives.OutlineEdge = undefined;
        const loop = betweenFlanks(1e-4, under, at, &room);
        for ([_]usize{ 0, 4, 20 }) |k| {
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            errdefer std.debug.print("{d} vertices, frame {d}: {f}\n", .{ at.len, k, diag });
            var profile = try drawnSheet(tol, &.{loop}, &diag);
            defer profile.deinit();
            const swept = revolvedInFrame(&profile, k, 2 * std.math.pi, &diag);
            if (k == 20) {
                try testing.expectError(error.Degenerate, swept);
                try testing.expectEqual(Code.pinched, diag.first().?.code);
                continue;
            }
            var solid = try swept;
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            try testing.expectApproxEqRel(turnedVolume(loop), (try mass.mass(&solid, .{}, &diag)).volume, 1e-9);
        }
    }
}

test "revolve: an arc from the axis to the axis within the zone of it all along lies along it, to rounding is refused, past it sweeps its lens, whole as split; and a flat one of radius 1e6 (find mh)" {
    const Code = @import("../diagnostics.zig").Code;
    for (MH_ZONES) |zones| for ([_]bool{ false, true }) |split| for ([_]f64{ 2 * std.math.pi, 2 }) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const bulge = zones * tol.zone;
        const back = bulgingArc(.{ 0, 1 }, .{ 0, -1 }, -bulge);
        const m: vec.Vec2 = .{ bulge, 0 };
        const halves = [_]primitives.OutlineEdge{ .{ .a = back.a, .b = m, .arc = back.arc }, .{ .a = m, .b = back.b, .arc = back.arc } };
        var room: [8]primitives.OutlineEdge = undefined;
        var profile = try drawnSheet(tol, &.{bittenBlock(1, if (split) &halves else &.{back}, &room)}, &diag);
        defer profile.deinit();
        var k: usize = 0;
        while (k < OFF_AXIS_FRAMES) : (k += MH_FRAME_STEP) {
            errdefer std.debug.print("{d} zones, split {}, angle {d}, frame {d}: {f}\n", .{ zones, split, angle, k, diag });
            diag.clear();
            const swept = revolvedInFrame(&profile, k, angle, &diag);
            if (zones == 1) {
                try testing.expectError(error.Degenerate, swept);
                try testing.expectEqual(Code.at_tolerance, diag.first().?.code);
                continue;
            }
            var solid = try swept;
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            // Along the axis nothing is swept: no torus
            try testing.expectEqual(zones > 1, solid.geometry.tori.items.len > 0);
            try testing.expectApproxEqRel(angle * MH_BLOCK_WIDE * MH_BLOCK_WIDE * MH_BLOCK_HIGH, (try mass.mass(&solid, .{}, &diag)).volume, 1e-8);
        }
    };
    // The seam 10 from both ends of an arc of radius 1e6, the parametric tolerance off them
    // as radians: not split there, the arc was read as along the axis by its ends
    const h = MH_FLAT_HALF;
    const flat = bulgingArc(.{ 0, -h }, .{ 0, h }, MH_FLAT_BULGE);
    for ([_]f64{ 2 * std.math.pi, 2 }) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var profile = try drawnSheet(tol, &.{&.{ flat, .{ .a = .{ 0, h }, .b = .{ 0, -h } } }}, &diag);
        defer profile.deinit();
        var solid = try revolvedInFrame(&profile, 0, angle, &diag);
        defer solid.deinit();
        try test_helpers.expectValidAt(&solid, .global);
        // Split at its seam: a face for each half and each of the turn's spans, the caps
        try testing.expectEqual(@as(usize, 4), solid.counts().faces);
        // A parabola to the bulge's square over the chord's: ∫ x²/2 dy = 8/15 s²h
        // An ulp of the radius is 2.3e-6 of the bulge, which its edges round by
        try testing.expectApproxEqRel(angle * 8.0 / 15.0 * MH_FLAT_BULGE * MH_FLAT_BULGE * h, (try mass.mass(&solid, .{}, &diag)).volume, 1e-5);
    }
}

test "revolve: an outline of the profile lying along the axis sweeps nothing and is refused below the feature size, a region alone or a hole (find mh: an empty solid, a hole lost, with no finding)" {
    const Code = @import("../diagnostics.zig").Code;
    // Drawn at a finer zone than the one it is revolved at, the only way a sound sheet has one
    const fine = Tolerance.fromZone(MH_FINE_ZONE);
    const E = primitives.OutlineEdge;
    const sliver = [_]E{ bulgingArc(.{ 0, -MH_SLIVER_HALF }, .{ 0, MH_SLIVER_HALF }, tol.zone / 2), .{ .a = .{ 0, MH_SLIVER_HALF }, .b = .{ 0, -MH_SLIVER_HALF } } };
    const block = [_]E{ .{ .a = .{ 0, -2 }, .b = .{ 2, -2 } }, .{ .a = .{ 2, -2 }, .b = .{ 2, 2 } }, .{ .a = .{ 2, 2 }, .b = .{ 0, 2 } }, .{ .a = .{ 0, 2 }, .b = .{ 0, -2 } } };
    const near = tol.zone / 4;
    const hole = [_]E{ .{ .a = .{ near, 1 }, .b = .{ 2 * near, 1 } }, .{ .a = .{ 2 * near, 1 }, .b = .{ 2 * near, -1 } }, .{ .a = .{ 2 * near, -1 }, .b = .{ near, -1 } }, .{ .a = .{ near, -1 }, .b = .{ near, 1 } } };
    const profiles = [_][]const []const E{ &.{&sliver}, &.{ &block, &hole } };
    for (profiles) |loops| for ([_]f64{ 2 * std.math.pi, 2 }) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} outlines, angle {d}: {f}\n", .{ loops.len, angle, diag });
        var profile = try drawnSheet(fine, loops, &diag);
        defer profile.deinit();
        try testing.expectError(error.Degenerate, sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, angle, .{ .tolerance = tol }, &diag));
        try testing.expectEqual(Code.below_feature_size, diag.first().?.code);
    };
}

test "sweep: a D whose arc starts or ends at its circle's seam, to rounding or part of the zone either side, alone or a hole, is swept up, leaning and round an axis as anywhere else, in every frame (find nd: read at a whole turn less a rounding, its side ran past the turn, uv_box_outside_domain)" {
    // An arc's copy was put on its circle by asking the angle of the vertex it starts at: at
    // the seam a rounding, or the zone a sheet lets the vertex lie off, before it. A D turned
    // about z and extruded was refused in a third of the frames, one starting half a zone
    // before its seam in every one; turned about an axis, the torus's angle was asked of the
    // vertex as well
    talloc.begin();
    defer talloc.end();
    const transform = @import("transform.zig");
    const Edge = primitives.OutlineEdge;
    for (SEAM_ARC_RADII) |r| for (0..SEAM_ARC_ROUNDING.len + SEAM_ARC_ZONES.len) |i| for ([_]bool{ false, true }) |ends| for ([_]bool{ false, true }) |hole| {
        const off = if (i < SEAM_ARC_ROUNDING.len) SEAM_ARC_ROUNDING[i] else SEAM_ARC_ZONES[i - SEAM_ARC_ROUNDING.len] * tol.zone / r;
        const from = if (ends) off - SEAM_ARC_SPAN else off;
        const to = from + SEAM_ARC_SPAN;
        const x = SEAM_ARC_OUT * r;
        const a: vec.Vec2 = .{ x + r * @cos(from), r * @sin(from) };
        const b: vec.Vec2 = .{ x + r * @cos(to), r * @sin(to) };
        const dee = [_]Edge{ .{ .a = a, .b = b, .arc = .{ .c = .{ x, 0 }, .r = r, .ccw = true } }, .{ .a = b, .b = a } };
        const half = SEAM_ARC_FRAME * r;
        const corners = [4]vec.Vec2{ .{ x - half, -half }, .{ x + half, -half }, .{ x + half, half }, .{ x - half, half } };
        var around: [4]Edge = undefined;
        for (&around, 0..) |*e, k| e.* = .{ .a = corners[k], .b = corners[(k + 1) % 4] };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = try primitives.outlines(talloc.allocator(), tol, if (hole) &.{ &around, &dee } else &.{&dee}, &diag);
        defer sheet.deinit();
        // The D's area, and its moment about the axis
        const cut = r * r * (SEAM_ARC_SPAN - @sin(SEAM_ARC_SPAN)) / 2;
        const cut_moment = cut * x + 2 * std.math.pow(f64, r * @sin(SEAM_ARC_SPAN / 2), 3) / 3 * @cos((from + to) / 2);
        const whole = 4 * half * half;
        const area = if (hole) whole - cut else cut;
        const moment = if (hole) whole * x - cut_moment else cut_moment;
        // The area's and the moment's rounding: no crack where an arc ends off the seam
        const slack = 1e-6 * area;
        for (0..OFF_AXIS_FRAMES) |k| for ([_]SeamSweep{ .up, .leaning, .turned, .back, .full }) |how| {
            errdefer std.debug.print("radius {d}, off {d}, ends {}, hole {}, frame {d}, {s}: {f}\n", .{ r, off, ends, hole, k, @tagName(how), diag });
            diag.clear();
            const map = offAxisFrame(k).map;
            const angle: f64 = switch (how) {
                .up, .leaning => 0,
                .turned => 1,
                .back => -4,
                .full => 2 * std.math.pi,
            };
            var solid = if (angle != 0) try revolvedInFrame(&sheet, k, angle, &diag) else up: {
                var moved = try transform.transform(talloc.allocator(), &sheet, &map, .{}, &diag);
                defer moved.deinit();
                break :up try sweep.extrude(talloc.allocator(), &moved, map.vector(.{ if (how == .leaning) r / 2 else 0, 0, r }), .{}, &diag);
            };
            defer solid.deinit();
            try expectValid(&solid);
            const want = if (angle != 0) @abs(angle) * moment else area * r;
            const reach = if (angle != 0) @abs(angle) * (x + r) else r;
            try testing.expectApproxEqAbs(want, (try mass.mass(&solid, .{}, &diag)).volume, reach * slack);
        };
    };
}

test "sweep: a D near an axis or far from it, its arc starting or ending up to two zones off its circle's seam, has the volume its area and its centroid give, extruded and turned, in place and mirrored (find sa: open there by up to the zone, 0.945 of its volume at 100 and valid to every rule)" {
    talloc.begin();
    defer talloc.end();
    const Edge = primitives.OutlineEdge;
    for (FAR_SEAM_RADII) |r| for (FAR_SEAM_OUT) |out| for (FAR_SEAM_ZONES) |zones| for ([_]bool{ false, true }) |ends| for ([_]bool{ false, true }) |mirrored| {
        const off = zones * tol.zone / r;
        const from = if (ends) off - FAR_SEAM_SPAN else off;
        const x = out + 3 * r;
        // Mirrored in x's axis, the arc runs the other way and ends where it started
        const flip: f64 = if (mirrored) -1 else 1;
        const a: vec.Vec2 = .{ x + r * @cos(from), flip * r * @sin(from) };
        const b: vec.Vec2 = .{ x + r * @cos(from + FAR_SEAM_SPAN), flip * r * @sin(from + FAR_SEAM_SPAN) };
        const dee = [_]Edge{ .{ .a = a, .b = b, .arc = .{ .c = .{ x, 0 }, .r = r, .ccw = !mirrored } }, .{ .a = b, .b = a } };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("radius {d}, {d} out, {d} zones, ends {}, mirrored {}: {f}\n", .{ r, out, zones, ends, mirrored, diag });
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&dee}, &diag);
        defer sheet.deinit();
        try expectValid(&sheet);
        const area = r * r * (FAR_SEAM_SPAN - @sin(FAR_SEAM_SPAN)) / 2;
        const moment = area * x + 2 * std.math.pow(f64, r * @sin(FAR_SEAM_SPAN / 2), 3) / 3 * @cos(from + FAR_SEAM_SPAN / 2);
        for ([_]f64{ 0, 1, 2 * std.math.pi }) |angle| {
            errdefer std.debug.print("turned {d}\n", .{angle});
            var solid = if (angle == 0) try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, r }, .{}, &diag) else try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, angle, .{}, &diag);
            defer solid.deinit();
            try expectValid(&solid);
            try testing.expectApproxEqRel(if (angle == 0) area * r else moment * angle, (try mass.mass(&solid, .{}, &diag)).volume, FAR_SEAM_CLOSE);
        }
    };
}

test "sweep: a D whose arc ends the zone off its circle's seam to rounding, or a part in a million either side, is extruded and turned in every frame (find nk: the limit an end is at the seam by was the checker's of a UV box, uv_box_outside_domain by rounding)" {
    talloc.begin();
    defer talloc.end();
    const transform = @import("transform.zig");
    const Edge = primitives.OutlineEdge;
    for (FAR_SEAM_RADII) |r| for (SEAM_LIMIT_SHARES) |share| for ([_]f64{ -1, 1 }) |side| for ([_]bool{ false, true }) |ends| {
        const off = side * share * tol.zone / r;
        const from = if (ends) off - 1 else off;
        const x = 3 * r;
        const a: vec.Vec2 = .{ x + r * @cos(from), r * @sin(from) };
        const b: vec.Vec2 = .{ x + r * @cos(from + 1), r * @sin(from + 1) };
        const dee = [_]Edge{ .{ .a = a, .b = b, .arc = .{ .c = .{ x, 0 }, .r = r, .ccw = true } }, .{ .a = b, .b = a } };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&dee}, &diag);
        defer sheet.deinit();
        const area = r * r * (1 - @sin(1.0)) / 2;
        const moment = area * x + 2 * std.math.pow(f64, r * @sin(0.5), 3) / 3 * @cos(from + 0.5);
        for (0..OFF_AXIS_FRAMES) |k| for ([_]f64{ 0, 1, 2 * std.math.pi }) |angle| {
            errdefer std.debug.print("radius {d}, {d} of the zone, ends {}, frame {d}, turned {d}: {f}\n", .{ r, side * share, ends, k, angle, diag });
            diag.clear();
            const map = offAxisFrame(k).map;
            var solid = if (angle != 0) try revolvedInFrame(&sheet, k, angle, &diag) else up: {
                var moved = try transform.transform(talloc.allocator(), &sheet, &map, .{}, &diag);
                defer moved.deinit();
                break :up try sweep.extrude(talloc.allocator(), &moved, map.vector(.{ 0, 0, r }), .{}, &diag);
            };
            defer solid.deinit();
            try expectValid(&solid);
            try testing.expectApproxEqRel(if (angle == 0) area * r else moment * angle, (try mass.mass(&solid, .{}, &diag)).volume, 1e-5);
        };
    };
}

test "sweep: a sheet whose circle's or ellipse's range crosses the curve's seam, as one read from outside may have it, is extruded up and leaning and revolved, split at the seam (find nj: uv_box_outside_domain)" {
    const test_bodies = @import("test_bodies.zig");
    for (ACROSS_STARTS) |start| for ([_]f64{ 2, 1 }) |minor| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("from {d}, 2 by {d}: {f}\n", .{ start, minor, diag });
        var sheet = if (minor == 1) try test_bodies.ellipseDisc(talloc.allocator(), tol, vec.X3, vec.Y3, 2, 1, start, std.math.pi, &diag) else try primitives.circle(talloc.allocator(), tol, 2, &diag);
        defer sheet.deinit();
        if (minor == 2) {
            // The circle's record started `start` on, its ranges as much less
            for (sheet.geometry.circles.items) |*c| {
                const x = c.x;
                const y = c.y;
                c.x = vec.add(vec.scale(x, @cos(start)), vec.scale(y, @sin(start)));
                c.y = vec.add(vec.scale(x, -@sin(start)), vec.scale(y, @cos(start)));
            }
            for (sheet.edges.items) |*e| {
                e.t0 -= start;
                e.t1 -= start;
            }
        }
        try expectValid(&sheet);
        const area = 2 * minor * std.math.pi;
        for ([_]Vec3{ .{ 0, 0, 3 }, .{ 0.5, 0, 3 }, .{ 0, 1, -3 } }) |direction| {
            var solid = try sweep.extrude(talloc.allocator(), &sheet, direction, .{}, &diag);
            defer solid.deinit();
            try expectValid(&solid);
            try testing.expectApproxEqRel(3 * area, (try mass.mass(&solid, .{}, &diag)).volume, 1e-9);
        }
        for ([_]f64{ 1, 2 * std.math.pi }) |angle| {
            var ring = try sweep.revolve(talloc.allocator(), &sheet, .{ 0, -5, 0 }, vec.neg(vec.X3), angle, .{}, &diag);
            defer ring.deinit();
            try expectValid(&ring);
            try testing.expectApproxEqRel(angle * 5 * area, (try mass.mass(&ring, .{}, &diag)).volume, 1e-9);
        }
    };
}

test "extrude: a sheet whose arc's or ellipse's ranges are a turn on, as one read from outside may have them, is swept and turned in the turn its surface has" {
    const test_bodies = @import("test_bodies.zig");
    for ([_]f64{ 0, 2 * std.math.pi, -2 * std.math.pi }) |on| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("ranges {d} on: {f}\n", .{ on, diag });
        var disc = try primitives.circle(talloc.allocator(), tol, 2, &diag);
        defer disc.deinit();
        for (disc.edges.items) |*e| {
            e.t0 += on;
            e.t1 += on;
        }
        var oval = try test_bodies.ellipseDisc(talloc.allocator(), tol, vec.X3, vec.Y3, 2, 1, on, std.math.pi, &diag);
        defer oval.deinit();
        for ([_]*const Body{ &disc, &oval }, [_]f64{ 4, 2 }) |sheet, area| {
            try expectValid(sheet);
            var solid = try sweep.extrude(talloc.allocator(), sheet, .{ 0.5, 0, 3 }, .{}, &diag);
            defer solid.deinit();
            try expectValid(&solid);
            try testing.expectApproxEqRel(3 * std.math.pi * area, (try mass.mass(&solid, .{}, &diag)).volume, 1e-9);
        }
        // Revolved about a line beside it, the disc's point farthest from the axis, its
        // torus's seam, is the middle of an arc, found there in the turn the arc's range is in
        var ring = try sweep.revolve(talloc.allocator(), &disc, .{ 0, -5, 0 }, vec.neg(vec.X3), 2 * std.math.pi, .{}, &diag);
        defer ring.deinit();
        try expectValid(&ring);
        try testing.expectApproxEqRel(2 * std.math.pi * 5 * std.math.pi * 4, (try mass.mass(&ring, .{}, &diag)).volume, 1e-9);
    }
}

test "revolve: a small half or quarter disc whose arc's centre is off the axis within the zone is a ball or half of one, its arc's end past the pole the pole (find nd's class: the sphere's latitude past its pole, uv_box_outside_domain)" {
    // The arc runs past the axis by its centre's distance from it; on a radius of 0.1 that
    // is past the parametric tolerance as an angle, and the sphere's face past its pole
    const Edge = primitives.OutlineEdge;
    for (POLE_RADII) |r| for (POLE_CENTRES) |zones| for ([_]bool{ false, true }) |quarter| for (OFF_AXIS_ANGLES) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const x = zones * tol.zone;
        const arc: primitives.OutlineArc = .{ .c = .{ x, 0 }, .r = r, .ccw = true };
        const top: vec.Vec2 = .{ 0, r };
        const low: vec.Vec2 = if (quarter) .{ 0, 0 } else .{ 0, -r };
        const side: vec.Vec2 = .{ x + r, 0 };
        const ball = [_]Edge{ .{ .a = top, .b = low }, .{ .a = low, .b = top, .arc = arc } };
        const cap = [_]Edge{ .{ .a = top, .b = low }, .{ .a = low, .b = side }, .{ .a = side, .b = top, .arc = arc } };
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{if (quarter) &cap else &ball}, &diag);
        defer profile.deinit();
        const want = angle * r * r * r * @as(f64, if (quarter) 1 else 2) / 3;
        for (0..OFF_AXIS_FRAMES) |k| {
            errdefer std.debug.print("radius {d}, centre {d} zones, quarter {}, angle {d}, frame {d}: {f}\n", .{ r, zones, quarter, angle, k, diag });
            diag.clear();
            var solid = try revolvedInFrame(&profile, k, angle, &diag);
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            try testing.expectApproxEqRel(want, (try mass.mass(&solid, .{}, &diag)).volume, 10 * tol.zone / r);
        }
    };
}

test "extrude: a disc, a half disc and a segment turned about z in steps of 15 degrees, swept up or leaning, have their area times their height for a volume (find nd: a third refused, and a leaning disc of 4.18879 for 3.14159, one of its halves a part of a turn off)" {
    const transform = @import("transform.zig");
    const Edge = primitives.OutlineEdge;
    const at = [_]vec.Vec2{ .{ 0, 0 }, .{ 3, 2 } };
    for (at) |c| for (0..3) |shape| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        // The ends about the centre of a full disc's halves, a half disc's quarters, a segment's arc
        const far: f64 = if (shape == 2) 2 else std.math.pi;
        const arc: primitives.OutlineArc = .{ .c = c, .r = 1, .ccw = true };
        const ends = [3]f64{ if (shape == 1) -std.math.pi / 2.0 else 0, if (shape == 1) 0 else far, if (shape == 1) std.math.pi / 2.0 else 2 * std.math.pi };
        var p: [3]vec.Vec2 = undefined;
        for (ends, &p) |t, *q| q.* = .{ c[0] + @cos(t), c[1] + @sin(t) };
        const outline: []const Edge = switch (shape) {
            0 => &.{ .{ .a = p[0], .b = p[1], .arc = arc }, .{ .a = p[1], .b = p[2], .arc = arc } },
            1 => &.{ .{ .a = p[0], .b = p[1], .arc = arc }, .{ .a = p[1], .b = p[2], .arc = arc }, .{ .a = p[2], .b = p[0] } },
            else => &.{ .{ .a = p[0], .b = p[1], .arc = arc }, .{ .a = p[1], .b = p[0] } },
        };
        const areas = [3]f64{ std.math.pi, std.math.pi / 2.0, (2 - @sin(2.0)) / 2.0 };
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{outline}, &diag);
        defer sheet.deinit();
        for (0..24) |step| for ([_]Vec3{ vec.Z3, .{ 0.5, 0.2, 1 }, .{ 1, 0, -1 } }) |direction| {
            errdefer std.debug.print("shape {d} about {any}, turned {d} steps, along {any}: {f}\n", .{ shape, c, step, direction, diag });
            diag.clear();
            var turned = try transform.transform(talloc.allocator(), &sheet, &@import("../math/mat.zig").Affine.rotate(vec.Z3, @as(f64, @floatFromInt(step)) * std.math.pi / 12.0), .{}, &diag);
            defer turned.deinit();
            var solid = try sweep.extrude(talloc.allocator(), &turned, direction, .{}, &diag);
            defer solid.deinit();
            try expectValid(&solid);
            try testing.expectApproxEqRel(areas[shape], (try mass.mass(&solid, .{}, &diag)).volume, 1e-9);
        };
    };
}

/// Every edge of `body` flagged a seam, smooth across, exactly where its two faces lie on one
/// curved surface record, one way out.
fn expectSeamsByFaces(body: *const Body) !void {
    for (body.edges.items, 0..) |e, i| {
        if (e.flags.tombstone or e.flags.degenerate) continue;
        const f = body.face(body.loop(body.coedge(e.coedge).loop).face);
        const g = body.face(body.loop(body.coedge(body.coedge(e.coedge).partner).loop).face);
        const one = f.surface.kind != .plane and f.surface.eql(g.surface) and f.same_sense == g.same_sense;
        errdefer std.debug.print("edge {d}: one surface {}, flagged {}, {t}\n", .{ i, one, e.flags.seam, e.regularity });
        try testing.expectEqual(one, e.flags.seam);
        try testing.expectEqual(one, e.regularity == .g1);
    }
}

/// How many of `body`'s edges lie between two faces of one torus record, one way out, and
/// how many of those are flagged seams, smooth across.
fn torusSeams(body: *const Body) [2]usize {
    var found: [2]usize = .{ 0, 0 };
    for (body.edges.items) |e| {
        if (e.flags.tombstone or e.flags.degenerate) continue;
        const f = body.face(body.loop(body.coedge(e.coedge).loop).face);
        const g = body.face(body.loop(body.coedge(body.coedge(e.coedge).partner).loop).face);
        if (f.surface.kind != .torus or !f.surface.eql(g.surface) or f.same_sense != g.same_sense) continue;
        found[0] += 1;
        found[1] += @intFromBool(e.flags.seam and e.regularity == .g1);
    }
    return found;
}

test "revolve: a corner of the profile near a seam of its arc is made at every turn, as extruded, wherever the seam lies: the latitude a smooth vertex sweeps is a seam (find mg: refused edge_too_short by a half turn or less)" {
    talloc.begin();
    defer talloc.end();
    // The latitude was no seam, so on a cap the vertex between the arc's two pieces had
    // three edges, read as a corner, and the piece from the profile's corner to it was
    // measured alone. An extrusion's upright from it is a seam, and a full turn has no cap
    const transform = @import("transform.zig");
    for (std.enums.values(MgPlace)) |place| for (MG_DELTAS) |delta| {
        const x: f64 = if (place == .built_farthest) MG_CENTRE else -MG_CENTRE;
        const from = @as(f64, if (place == .split_farthest) std.math.pi else 0) - delta;
        const p = vec.Vec2{ x + @cos(from), @sin(from) };
        const q = vec.Vec2{ x + @cos(from + MG_FAR_CORNER), @sin(from + MG_FAR_CORNER) };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("seam {t}, delta {e}: {f}\n", .{ place, delta, diag });
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{&.{ .{ .a = p, .b = q, .arc = .{ .c = .{ x, 0 }, .r = 1, .ccw = true } }, .{ .a = q, .b = p } }}, &diag);
        defer profile.deinit();
        var extruded = try sweep.extrude(talloc.allocator(), &profile, vec.Z3, .{}, &diag);
        defer extruded.deinit();
        try test_helpers.expectValidAt(&extruded, .global);
        // A turn's volume is the angle times one number, the area's moment about the axis
        var moment: ?f64 = null;
        for (MG_ANGLES) |angle| {
            var k: usize = 0;
            while (k < OFF_AXIS_FRAMES) : (k += MG_FRAME_STEP) {
                errdefer std.debug.print("angle {d}, frame {d}\n", .{ angle, k });
                const frame = offAxisFrame(k);
                var moved = try transform.transform(talloc.allocator(), &profile, &frame.map, .{}, &diag);
                defer moved.deinit();
                // The axis the way that keeps the profile on its radial side
                const along = vec.scale(frame.map.vector(vec.Y3), if (frame.mirrored == (x > 0)) -1 else 1);
                var solid = try sweep.revolve(talloc.allocator(), &moved, frame.map.point(vec.ZERO3), along, angle, .{}, &diag);
                defer solid.deinit();
                try test_helpers.expectValidAt(&solid, .global);
                const seams = torusSeams(&solid);
                try testing.expect(seams[0] > 0);
                try testing.expectEqual(seams[0], seams[1]);
                const volume = (try mass.mass(&solid, .{}, &diag)).volume;
                if (moment) |m| try testing.expectApproxEqRel(m * @abs(angle), volume, 1e-9) else moment = volume / @abs(angle);
            }
        }
    };
}

test "revolve: a disc's vertices nearest the axis, where seams alone meet once turned, are no features beside a block's corner: the disc is as near it wherever its circle is split (find mg)" {
    talloc.begin();
    defer talloc.end();
    // Turned fully the disc is a torus, every edge of it a seam and no vertex on a run of
    // arcs. Read as corners, the points its halves meet at came within reach of the block's
    // edge, and those of a disc drawn a quarter turn round, above and below, did not
    const Outline = primitives.OutlineEdge;
    const overlap = @import("../query/overlap.zig");
    const transform = @import("transform.zig");
    const mat = @import("../math/mat.zig");
    const edge = MG_CENTRE - 1 - MG_CROWN_GAP;
    const block = [_]vec.Vec2{ .{ 1, 0 }, .{ edge, 0 }, .{ edge, 1 }, .{ 1, 1 } };
    for ([_]bool{ false, true }) |turned| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("drawn a quarter turn round {}: {f}\n", .{ turned, diag });
        // Drawn a quarter turn round and turned back: a sheet's circle is split at its ±x
        const c: vec.Vec2 = if (turned) .{ 0, MG_CENTRE } else .{ MG_CENTRE, 0 };
        const right = vec.Vec2{ c[0] + 1, c[1] };
        const left = vec.Vec2{ c[0] - 1, c[1] };
        const round: primitives.OutlineArc = .{ .c = c, .r = 1, .ccw = true };
        var beside: [block.len]Outline = undefined;
        for (&beside, 0..) |*e, i| {
            const a = block[i];
            const b = block[(i + 1) % block.len];
            e.* = if (turned) .{ .a = .{ -a[1], a[0] }, .b = .{ -b[1], b[0] } } else .{ .a = a, .b = b };
        }
        var drawn = try primitives.outlines(talloc.allocator(), tol, &.{ &.{ .{ .a = right, .b = left, .arc = round }, .{ .a = left, .b = right, .arc = round } }, &beside }, &diag);
        defer drawn.deinit();
        var profile = try transform.transform(talloc.allocator(), &drawn, &mat.Affine.rotate(vec.Z3, if (turned) @as(f64, -std.math.pi / 2.0) else 0), .{}, &diag);
        defer profile.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, 2 * std.math.pi, .{}, &diag);
        defer solid.deinit();
        try test_helpers.expectValidAt(&solid, .global);
        diag.clear();
        try overlap.check(talloc.allocator(), &solid, .{}, &diag);
        // By its side, the generator of the two, not by a vertex (te)
        try testing.expectEqual(@as(usize, 1), warned(&diag, .features_near));
        const near = for (diag.findings.items) |item| {
            if (item.code == .features_near) break item;
        } else unreachable;
        try testing.expectEqual(.edge, near.entity.kind);
        try testing.expectApproxEqAbs(MG_CROWN_GAP, near.measured, 1e-14);
    }
}

test "revolve: past a half turn a cap's edges are edges, not seams: a thin lens is refused below the feature size and a tip by a side is near, at every part turn and frame (find mz: made and not seen past a half turn)" {
    talloc.begin();
    defer talloc.end();
    // One answer for a span's two sides flagged the generators at the turn's start and end,
    // the caps' own edges, seams: the length rule and the nearest features left them out
    const Code = @import("../diagnostics.zig").Code;
    const overlap = @import("../query/overlap.zig");
    const Outline = primitives.OutlineEdge;
    const Case = enum { thin, wide, tip };
    for (std.enums.values(Case)) |case| {
        const x = MG_CENTRE;
        const across: f64 = if (case == .thin) MZ_LENS_THIN else MZ_LENS_WIDE;
        const lens = [_]Outline{ .{ .a = .{ x - MZ_LENS_HALF, 0 }, .b = .{ x + MZ_LENS_HALF, 0 } }, bulgingArc(.{ x + MZ_LENS_HALF, 0 }, .{ x - MZ_LENS_HALF, 0 }, across) };
        const square = [_]Outline{ .{ .a = .{ x - 1, 0 }, .b = .{ x, 0 } }, .{ .a = .{ x, 0 }, .b = .{ x, 1 } }, .{ .a = .{ x, 1 }, .b = .{ x - 1, 1 } }, .{ .a = .{ x - 1, 1 }, .b = .{ x - 1, 0 } } };
        const tip = vec.Vec2{ x + MZ_TIP_GAP, 0.5 };
        const triangle = [_]Outline{ .{ .a = tip, .b = .{ x + 1, 0.2 } }, .{ .a = .{ x + 1, 0.2 }, .b = .{ x + 1, 0.8 } }, .{ .a = .{ x + 1, 0.8 }, .b = tip } };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{t}: {f}\n", .{ case, diag });
        var profile = try primitives.outlines(talloc.allocator(), tol, if (case == .tip) &.{ &square, &triangle } else &.{&lens}, &diag);
        defer profile.deinit();
        for (MZ_ANGLES) |angle| {
            var k: usize = 0;
            while (k < OFF_AXIS_FRAMES) : (k += MG_FRAME_STEP) {
                errdefer std.debug.print("angle {d}, frame {d}\n", .{ angle, k });
                diag.clear();
                if (case == .thin) {
                    if (revolvedInFrame(&profile, k, angle, &diag)) |made| {
                        var body = made;
                        body.deinit();
                        return error.TestMadeThin;
                    } else |e| try testing.expectEqual(error.Degenerate, e);
                    try testing.expectEqual(Code.below_feature_size, diag.first().?.code);
                    continue;
                }
                var solid = try revolvedInFrame(&profile, k, angle, &diag);
                defer solid.deinit();
                try test_helpers.expectValidAt(&solid, .global);
                try expectSeamsByFaces(&solid);
                diag.clear();
                try overlap.check(talloc.allocator(), &solid, .{}, &diag);
                try testing.expectEqual(@as(usize, 1), warned(&diag, .features_near));
            }
        }
    }
}

test "sweeps and primitives: an edge is flagged a seam exactly between two faces of one curved surface: a disc, a square and a ball's quarter turned below a half turn, past it and fully, extruded straight and askew; the round primitives (find mz, find mg)" {
    const Outline = primitives.OutlineEdge;
    const x = MG_CENTRE;
    const round: primitives.OutlineArc = .{ .c = .{ x, 0 }, .r = 1, .ccw = true };
    const disc = [_]Outline{ .{ .a = .{ x + 1, 0 }, .b = .{ x - 1, 0 }, .arc = round }, .{ .a = .{ x - 1, 0 }, .b = .{ x + 1, 0 }, .arc = round } };
    const square = [_]Outline{ .{ .a = .{ x, 0 }, .b = .{ x + 1, 0 } }, .{ .a = .{ x + 1, 0 }, .b = .{ x + 1, 1 } }, .{ .a = .{ x + 1, 1 }, .b = .{ x, 1 } }, .{ .a = .{ x, 1 }, .b = .{ x, 0 } } };
    const quarter = [_]Outline{ .{ .a = .{ 0, 0 }, .b = .{ 1, 0 } }, .{ .a = .{ 1, 0 }, .b = .{ 0, 1 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } }, .{ .a = .{ 0, 1 }, .b = .{ 0, 0 } } };
    for ([_][]const Outline{ &disc, &square, &quarter }, 0..) |outline, i| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var profile = try primitives.outlines(testing.allocator, tol, &.{outline}, &diag);
        defer profile.deinit();
        var extruded = try sweep.extrude(testing.allocator, &profile, vec.Z3, .{}, &diag);
        defer extruded.deinit();
        try expectSeamsByFaces(&extruded);
        // Askew a circle sweeps no cylinder, its two arcs' faces one extrusion's record
        for (SKEW_DISC_DIRECTIONS) |direction| {
            var askew = try sweep.extrude(testing.allocator, &profile, direction, .{}, &diag);
            defer askew.deinit();
            try expectSeamsByFaces(&askew);
            if (outline.len == disc.len) try testing.expectEqual(@as(usize, 2), seamCount(&askew));
        }
        for (MZ_ANGLES ++ [_]f64{ std.math.pi, 2 * std.math.pi }) |angle| {
            errdefer std.debug.print("outline {d}, angle {d}: {f}\n", .{ i, angle, diag });
            var solid = try sweep.revolve(testing.allocator, &profile, vec.ZERO3, vec.Y3, angle, .{}, &diag);
            defer solid.deinit();
            try expectSeamsByFaces(&solid);
        }
    }
    // The primitives' builders say nothing of seams (the torus's never did, and none of its
    // eight edges was flagged): the sewing tells them
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var solids = [_]Body{
        try primitives.torus(testing.allocator, tol, 3, 1, &diag),
        try primitives.sphere(testing.allocator, tol, 1, &diag),
        try primitives.cylinder(testing.allocator, tol, 1, 2, false, &diag),
        try primitives.cone(testing.allocator, tol, 2, 1, 2, false, &diag),
    };
    defer for (&solids) |*solid| solid.deinit();
    for (&solids, [_]usize{ 8, 2, 2, 2 }) |*solid, seams| {
        try expectSeamsByFaces(solid);
        try testing.expectEqual(seams, seamCount(solid));
    }
}

fn seamCount(body: *const Body) usize {
    var n: usize = 0;
    for (body.edges.items) |e| n += @intFromBool(!e.flags.tombstone and e.flags.seam);
    return n;
}

test "sew: two uses of an edge that say different things of it are refused, a builder's fault (find mz: the first kept, the other dropped)" {
    for ([_]enum { agree, flags, regularity }{ .agree, .flags, .regularity }) |differ| {
        errdefer std.debug.print("{t}\n", .{differ});
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var b = try primitives.Builder.init(testing.allocator, tol, .sheet, &diag);
        defer b.deinit();
        defer b.body.deinit();
        // Two triangles of the unit square, sharing its diagonal
        const v = [4]@import("../topology/types.zig").VertexIndex{ try b.vertex(.{ 0, 0, 0 }), try b.vertex(.{ 1, 0, 0 }), try b.vertex(.{ 1, 1, 0 }), try b.vertex(.{ 0, 1, 0 }) };
        const plane = try b.plane(geometry.Frame.world, &.{});
        const low = [3]sew.EdgeSpec{ try b.straight(v[0], v[1]), try b.straight(v[1], v[2]), try b.straight(v[2], v[0]) };
        var high = [3]sew.EdgeSpec{ try b.straight(v[0], v[2]), try b.straight(v[2], v[3]), try b.straight(v[3], v[0]) };
        switch (differ) {
            .agree => {},
            .flags => high[0].flags.approx = true,
            .regularity => high[0].regularity = .g1,
        }
        const faces = [2]sew.FaceSpec{ .{ .surface = plane, .loops = &.{.{ .edges = &low }} }, .{ .surface = plane, .loops = &.{.{ .edges = &high }} } };
        const sewn = sew.sew(&b.body, &faces, .sheet);
        if (differ != .agree) try testing.expectError(error.UsesDisagree, sewn) else _ = try sewn;
    }
}

/// The circle of radius `r` about `c` in halves from its point `at` round, counter-clockwise
/// or, a hole, clockwise.
fn circleHalves(c: vec.Vec2, r: f64, at: f64, ccw: bool) [2]primitives.OutlineEdge {
    const a = vec.Vec2{ c[0] + r * @cos(at), c[1] + r * @sin(at) };
    const b = vec.Vec2{ c[0] - r * @cos(at), c[1] - r * @sin(at) };
    const round: primitives.OutlineArc = .{ .c = c, .r = r, .ccw = ccw };
    return .{ .{ .a = a, .b = b, .arc = round }, .{ .a = b, .b = a, .arc = round } };
}

/// The sheet of `loops`, its circles split at the angle `at` round: a sheet splits them at 0,
/// however they are drawn, so it is made turned back by `at` and turned.
fn outlinesSplitAt(t: Tolerance, loops: []const []const primitives.OutlineEdge, at: f64, diag: *Diagnostics) !Body {
    const mat = @import("../math/mat.zig");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const Back = struct {
        fn of(p: vec.Vec2, angle: f64) vec.Vec2 {
            return .{ p[0] * @cos(angle) + p[1] * @sin(angle), p[1] * @cos(angle) - p[0] * @sin(angle) };
        }
    };
    const back = try arena.allocator().alloc([]const primitives.OutlineEdge, loops.len);
    for (loops, back) |loop, *out| {
        const edges = try arena.allocator().dupe(primitives.OutlineEdge, loop);
        for (edges) |*e| {
            e.a = Back.of(e.a, at);
            e.b = Back.of(e.b, at);
            if (e.arc) |*arc| arc.c = Back.of(arc.c, at);
        }
        out.* = edges;
    }
    var drawn = try primitives.outlines(talloc.allocator(), t, back, diag);
    defer drawn.deinit();
    return @import("transform.zig").transform(talloc.allocator(), &drawn, &mat.Affine.rotate(vec.Z3, at), .{}, diag);
}

/// The disc of radius `r` about (`MG_CENTRE`, 0), its halves meeting `at` round from its
/// point farthest from the y axis: a sheet's circle is split at its +x point, so it is made
/// about the origin and turned in its plane there.
fn discSplitAt(r: f64, at: f64, diag: *Diagnostics) !Body {
    const transform = @import("transform.zig");
    const mat = @import("../math/mat.zig");
    var made = try primitives.outlines(talloc.allocator(), tol, &.{&circleHalves(.{ 0, 0 }, r, 0, true)}, diag);
    defer made.deinit();
    return transform.transform(talloc.allocator(), &made, &mat.Affine.translate(.{ MG_CENTRE, 0, 0 }).compose(&mat.Affine.rotate(vec.Z3, at)), .{}, diag);
}

test "revolve: a disc is made at every turn, whatever its radius, wherever its circle is split (the review of find mz: refused edge_too_short but turned fully, two of its pieces shorter than the shortest edge)" {
    talloc.begin();
    defer talloc.end();
    // No real vertex lies on a cap's circle. Its run closes on itself, which was no run, so
    // each piece between two seams was measured alone
    for (WHOLE_RADII) |r| for (0..WHOLE_SEAMS.len + WHOLE_SEAM_ANGLES.len) |i| {
        const at = if (i < WHOLE_SEAMS.len) WHOLE_SEAMS[i] / r else WHOLE_SEAM_ANGLES[i - WHOLE_SEAMS.len];
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("radius {e}, split at {e}: {f}\n", .{ r, at, diag });
        var profile = try discSplitAt(r, at, &diag);
        defer profile.deinit();
        for (WHOLE_TURNS) |angle| {
            var k: usize = 0;
            while (k < OFF_AXIS_FRAMES) : (k += MG_FRAME_STEP) {
                errdefer std.debug.print("angle {d}, frame {d}\n", .{ angle, k });
                var solid = try revolvedInFrame(&profile, k, angle, &diag);
                defer solid.deinit();
                try test_helpers.expectValidAt(&solid, .global);
            }
        }
    };
}

test "extrude: a disc is swept up and leaning whatever its radius, wherever its circle is split, in every frame, its area times its height for a volume, and refused where the lean makes it thinner than two zones (finds nd and mz together: the one tested the extrusion of large discs, the other small ones' turns; te)" {
    talloc.begin();
    defer talloc.end();
    const mat = @import("../math/mat.zig");
    for (WHOLE_RADII) |r| for (0..WHOLE_SEAMS.len + WHOLE_SEAM_ANGLES.len) |i| {
        const at = if (i < WHOLE_SEAMS.len) WHOLE_SEAMS[i] / r else WHOLE_SEAM_ANGLES[i - WHOLE_SEAMS.len];
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("radius {e}, split at {e}: {f}\n", .{ r, at, diag });
        var profile = try discSplitAt(r, at, &diag);
        defer profile.deinit();
        for (0..OFF_AXIS_FRAMES) |k| for ([_]Vec3{ vec.Z3, .{ 0.5, 0.2, 1 }, .{ 1, 0, -1 } }) |direction| {
            errdefer std.debug.print("along {any}, frame {d}\n", .{ direction, k });
            const frame: mat.Affine = offAxisFrame(k).map;
            var moved = try @import("transform.zig").transform(talloc.allocator(), &profile, &frame, .{}, &diag);
            defer moved.deinit();
            // Seen along the lean the disc is as thick as its diameter by the lean's sine
            const lean = direction[2] / vec.length(direction);
            if (2 * r * @abs(lean) < tol.xsect) {
                try testing.expectError(error.Degenerate, sweep.extrude(talloc.allocator(), &moved, frame.vector(direction), .{}, &diag));
                try testing.expectEqual(check.Rule.pinched, diag.first().?.code);
                diag.clear();
                continue;
            }
            var solid = try sweep.extrude(talloc.allocator(), &moved, frame.vector(direction), .{}, &diag);
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            // Far out a small disc's points are rounded at the coordinates' size
            if (k % 3 != 2) try testing.expectApproxEqRel(std.math.pi * r * r, (try mass.mass(&solid, .{}, &diag)).volume, 1e-6);
        };
    };
}

test "sweeps: a seam's point and its upright are their own: a corner of the profile within the zone of a seam, or the zone from it to rounding, is made at every turn and extruded (the review of find mz: one point, or refused at_tolerance)" {
    talloc.begin();
    defer talloc.end();
    const transform = @import("transform.zig");
    for (SEAM_POINT_CASES) |case| {
        const x: f64 = if (case.place == .built_farthest) MG_CENTRE else -MG_CENTRE;
        const from = @as(f64, if (case.place == .split_farthest) std.math.pi else 0) - case.delta / case.r;
        const p = vec.Vec2{ x + case.r * @cos(from), case.r * @sin(from) };
        const q = vec.Vec2{ x + case.r * @cos(from + MG_FAR_CORNER), case.r * @sin(from + MG_FAR_CORNER) };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("seam {t}, radius {d}, delta {e}: {f}\n", .{ case.place, case.r, case.delta, diag });
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{&.{ .{ .a = p, .b = q, .arc = .{ .c = .{ x, 0 }, .r = case.r, .ccw = true } }, .{ .a = q, .b = p } }}, &diag);
        defer profile.deinit();
        var extruded = try sweep.extrude(talloc.allocator(), &profile, vec.Z3, .{}, &diag);
        defer extruded.deinit();
        try test_helpers.expectValidAt(&extruded, .global);
        for (MG_ANGLES) |angle| {
            var k: usize = 0;
            while (k < OFF_AXIS_FRAMES) : (k += MG_FRAME_STEP) {
                errdefer std.debug.print("angle {d}, frame {d}\n", .{ angle, k });
                const frame = offAxisFrame(k);
                var moved = try transform.transform(talloc.allocator(), &profile, &frame.map, .{}, &diag);
                defer moved.deinit();
                const along = vec.scale(frame.map.vector(vec.Y3), if (frame.mirrored == (x > 0)) -1 else 1);
                var solid = try sweep.revolve(talloc.allocator(), &moved, frame.map.point(vec.ZERO3), along, angle, .{}, &diag);
                defer solid.deinit();
                try test_helpers.expectValidAt(&solid, .global);
                try expectVerticesOnCurves(&solid);
            }
        }
    }
}

/// Every vertex of `body` on its edges' curves to well within the zone.
fn expectVerticesOnCurves(body: *const Body) !void {
    for (body.edges.items) |e| {
        if (e.flags.tombstone or e.flags.degenerate) continue;
        const curve = body.geometry.curve(e.curve);
        try testing.expect(vec.distance(curve.eval(e.t0), body.point(e.start)) <= tol.zone / 100);
        try testing.expect(vec.distance(curve.eval(e.t1), body.point(e.end)) <= tol.zone / 100);
    }
}

test "outlines: a hole 1.2 zones across is refused too short an edge, by the length of its circle's halves (its whole turn is long enough)" {
    const Code = @import("../diagnostics.zig").Code;
    for ([_]f64{ 0, 0.4 }) |at| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const rim = circleHalves(.{ 0, 0 }, 1, 0, true);
        const hole = circleHalves(.{ 0.2, 0.1 }, WHOLE_SMALL_HOLE, at, false);
        if (primitives.outlines(testing.allocator, tol, &.{ &rim, &hole }, &diag)) |made| {
            var body = made;
            body.deinit();
            return error.TestMadeSmallHole;
        } else |e| try testing.expectEqual(error.Degenerate, e);
        try testing.expectEqual(Code.edge_too_short, diag.first().?.code);
    }
}

test "revolve: a ball's pole is a feature, though seams end at it: turned fully under a block's floor it is near it, at every frame (the review of find mz)" {
    talloc.begin();
    defer talloc.end();
    // Every edge at a pole is a seam but the degenerate one, the pole itself: a vertex where
    // seams alone meet decides nothing, and this is none
    const overlap = @import("../query/overlap.zig");
    const Outline = primitives.OutlineEdge;
    for (POLE_GAPS) |gap| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("gap {e}: {f}\n", .{ gap, diag });
        const ball = [_]Outline{ .{ .a = .{ 0, -1 }, .b = .{ 0, 1 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } }, .{ .a = .{ 0, 1 }, .b = .{ 0, -1 } } };
        const floor = 1 + gap;
        const block = [_]Outline{ .{ .a = .{ 0, floor }, .b = .{ 1, floor } }, .{ .a = .{ 1, floor }, .b = .{ 1, 2 } }, .{ .a = .{ 1, 2 }, .b = .{ 0, 2 } }, .{ .a = .{ 0, 2 }, .b = .{ 0, floor } } };
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{ &ball, &block }, &diag);
        defer profile.deinit();
        var k: usize = 0;
        while (k < OFF_AXIS_FRAMES) : (k += MG_FRAME_STEP) {
            errdefer std.debug.print("frame {d}\n", .{k});
            var solid = try revolvedInFrame(&profile, k, 2 * std.math.pi, &diag);
            defer solid.deinit();
            diag.clear();
            try overlap.check(talloc.allocator(), &solid, .{}, &diag);
            try testing.expectEqual(@as(usize, 1), warned(&diag, .features_near));
        }
    }
}

test "extrude: a ring's two circles swept askew are two surfaces, one for each circle's arcs, its volume the ring's (the review of find mz: a sweep's record is its generator's too)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    var profile = try primitives.outlines(testing.allocator, tol, &.{ &circleHalves(.{ 0, 0 }, 1, 0, true), &circleHalves(.{ 0, 0 }, 0.5, 0, false) }, &diag);
    defer profile.deinit();
    var ring = try sweep.extrude(testing.allocator, &profile, .{ 1, 0, 1 }, .{}, &diag);
    defer ring.deinit();
    try test_helpers.expectValidAt(&ring, .global);
    try testing.expectEqual(@as(usize, 2), ring.geometry.extrusions.items.len);
    try testing.expectEqual(@as(usize, 4), seamCount(&ring));
    try testing.expectApproxEqRel(0.75 * std.math.pi, (try mass.mass(&ring, .{}, &diag)).volume, 1e-9);
}

/// ∫ x²/2 dy round `outline`: what it sweeps a radian, whichever way it runs.
fn radianVolume(outline: []const vec.Vec2) f64 {
    var sum: f64 = 0;
    for (outline, 0..) |p, i| {
        const q = outline[(i + 1) % outline.len];
        sum += (q[1] - p[1]) * (p[0] * p[0] + p[0] * q[0] + q[0] * q[0]) / 6;
    }
    return @abs(sum);
}

test "revolve: a face of a profile touching the axis at a point is pinched turned fully whatever other faces have there, a line along the axis among it; turned partway each face is made that passes the point once (find my: another face's line along the axis hid the touch, a body touching itself made)" {
    const Code = @import("../diagnostics.zig").Code;
    const P = []const vec.Vec2;
    // About the point (0, 0) of the axis, each outline with one corner there: a pit's profile
    // over a disc, a ring with a cone in and out, and one over it that leaves the axis steeply
    const pit: P = &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 } };
    const wedge: P = &.{ .{ 0, 0 }, .{ 2, -1 }, .{ 2, 1 } };
    const steep: P = &.{ .{ 0, 0 }, .{ 1, 2 }, .{ 0.5, 3 } };
    // Lines along the axis up from the point, down from it, and past it on both sides
    const up: P = &.{ .{ 0, 0 }, .{ 0.4, 2 }, .{ 0.2, 3 }, .{ 0, 3 } };
    const down: P = &.{ .{ 0, 0 }, .{ 0, -3 }, .{ 0.2, -3 }, .{ 0.4, -2 } };
    const block: P = &.{ .{ 0, -4 }, .{ 4, -4 }, .{ 4, 4 }, .{ 0, 4 } };
    // A line along the axis that ends at the pit's point from a corner of its own between
    const corner: P = &.{ .{ 0, 0 }, .{ 0, -1 }, .{ 0.2, -1 }, .{ 0.2, -2 }, .{ 0.6, -2 }, .{ 0.3, -0.6 } };
    // Over `up`, touching the axis at the other end of its line
    const above: P = &.{ .{ 0, 3 }, .{ 2, 3.5 }, .{ 2, 4 } };
    const cases = [_]struct { of: []const P, less: []const P = &.{}, whole: ?Code, part: ?Code = null, shells: usize }{
        .{ .of = &.{pit}, .whole = .pinched, .shells = 1 },
        .{ .of = &.{ pit, down }, .whole = .pinched, .shells = 2 },
        .{ .of = &.{ pit, up }, .whole = .pinched, .shells = 2 },
        .{ .of = &.{ pit, corner }, .whole = .pinched, .shells = 2 },
        .{ .of = &.{ pit, up, down }, .whole = .pinched, .shells = 3 },
        .{ .of = &.{ wedge, up }, .whole = .pinched, .shells = 2 },
        .{ .of = &.{ wedge, down }, .whole = .pinched, .shells = 2 },
        .{ .of = &.{ steep, down }, .whole = .pinched, .shells = 2 },
        .{ .of = &.{ up, above }, .whole = .pinched, .shells = 2 },
        // Every face with a line of its own: solids touching at a point
        .{ .of = &.{up}, .whole = null, .shells = 1 },
        .{ .of = &.{ up, down }, .whole = null, .shells = 2 },
        .{ .of = &.{ up, corner }, .whole = null, .shells = 2 },
        // One face through the point twice, its line on both sides: two fans in either turn
        .{ .of = &.{block}, .less = &.{pit}, .whole = .pinched, .part = .pinched, .shells = 1 },
        .{ .of = &.{block}, .less = &.{wedge}, .whole = .pinched, .part = .pinched, .shells = 1 },
    };
    for (cases, 0..) |case, which| for ([_]bool{ false, true }) |last_first| for ([_]f64{ 2 * std.math.pi, -2 * std.math.pi, 2, -4 }) |angle| for ([_]usize{ 0, 4, 20 }) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("case {d}, last first {}, angle {d}, frame {d}: {f}\n", .{ which, last_first, angle, k, diag });
        var contours: [4]P = undefined;
        var volume: f64 = 0;
        for (case.of, 0..) |outline, i| {
            contours[i] = outline;
            volume += radianVolume(outline);
        }
        for (case.less, case.of.len..) |outline, i| contours[i] = outline;
        const drawn = contours[0 .. case.of.len + case.less.len];
        if (last_first) std.mem.reverse(P, drawn);
        var profile = try primitives.polygonsEvenOdd(talloc.allocator(), tol, drawn, &diag);
        defer profile.deinit();
        try testing.expectEqual(case.of.len, profile.counts().faces);
        const swept = revolvedInFrame(&profile, k, angle, &diag);
        if (if (@abs(angle) == 2 * std.math.pi) case.whole else case.part) |code| {
            try testing.expectError(error.Degenerate, swept);
            try testing.expectEqual(code, diag.first().?.code);
            continue;
        }
        var solid = try swept;
        defer solid.deinit();
        try test_helpers.expectValidAt(&solid, .global);
        try testing.expectEqual(case.shells, solid.counts().shells);
        try testing.expectApproxEqRel(@abs(angle) * volume, (try mass.mass(&solid, .{}, &diag)).volume, 1e-9);
    };
}

test "revolve: a pit whose apex stops within the intersection tolerance of the disc under it is a solid touching itself, refused pinched as the overlap rules read it; past the tolerance made (find my: the rules read no curved face's corner)" {
    const overlap = @import("../query/overlap.zig");
    // Drawn finer than the zone it is turned at: its line along the axis is that short
    const fine = Tolerance.fromZone(MH_FINE_ZONE);
    for ([_]f64{ 1.1, 1.5, 1.9, 2.1, 3 }) |zones| for ([_]f64{ 0, 0.3 }) |lean| for ([_]f64{ 1, -1 }) |way| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} zones, leaning {d}, {d}: {f}\n", .{ zones, lean, way, diag });
        const depth = zones * tol.zone;
        var drawn = try primitives.polygonsEvenOdd(talloc.allocator(), fine, &.{&.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, way }, .{ 0, way * depth } }}, &diag);
        defer drawn.deinit();
        const turn = @import("../math/mat.zig").Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, lean);
        var profile = try @import("transform.zig").transform(talloc.allocator(), &drawn, &turn, .{}, &diag);
        defer profile.deinit();
        const swept = sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, turn.vector(vec.Y3), 2 * std.math.pi, .{ .tolerance = tol }, &diag);
        if (depth < tol.xsect) {
            try testing.expectError(error.Degenerate, swept);
            try testing.expectEqual(@import("../diagnostics.zig").Code.pinched, diag.first().?.code);
            continue;
        }
        var solid = try swept;
        defer solid.deinit();
        try test_helpers.expectValidAt(&solid, .global);
        try overlap.check(talloc.allocator(), &solid, .{}, &diag);
    };
}

test "revolve: a pit the intersection tolerance deep to rounding is refused at_tolerance in every frame, and a cone that thin by the overlap rules, neither made in one and pinched in the next (D27)" {
    const overlap = @import("../query/overlap.zig");
    const fine = Tolerance.fromZone(MH_FINE_ZONE);
    for ([_]f64{ 0.4, 1, 7 }) |size| for (0..OFF_AXIS_FRAMES) |k| {
        // Far out the tolerance is below the frame's rounding
        if (k % 3 == 2) continue;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("size {d}, frame {d}: {f}\n", .{ size, k, diag });
        var drawn = try primitives.polygonsEvenOdd(talloc.allocator(), fine, &.{&.{ .{ 0, 0 }, .{ 2 * size, 0 }, .{ 2 * size, size }, .{ 0, tol.xsect } }}, &diag);
        defer drawn.deinit();
        const frame = offAxisFrame(k);
        var profile = try @import("transform.zig").transform(talloc.allocator(), &drawn, &frame.map, .{}, &diag);
        defer profile.deinit();
        const along = frame.map.vector(vec.Y3);
        try testing.expectError(error.Degenerate, sweep.revolve(talloc.allocator(), &profile, frame.map.point(vec.ZERO3), if (frame.mirrored) vec.neg(along) else along, 2 * std.math.pi, .{ .tolerance = tol }, &diag));
        try testing.expectEqual(@import("../diagnostics.zig").Code.at_tolerance, diag.first().?.code);
    };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // The cone's own rules are these: made finer than it is asked at
    var thin = try primitives.cone(talloc.allocator(), fine, 1, 0, tol.xsect, false, &diag);
    defer thin.deinit();
    try testing.expectError(error.Degenerate, overlap.check(talloc.allocator(), &thin, .{ .tolerance = tol }, &diag));
    try testing.expectEqual(@import("../diagnostics.zig").Code.at_tolerance, diag.first().?.code);
}

test "revolve: a cone from its apex on the axis has radius 0 there, exactly, in every frame, the apex drawn on the axis or part of the zone off it (find nm: a rounding below 0, written to STEP, where OpenCASCADE dropped the face)" {
    talloc.begin();
    defer talloc.end();
    const Edge = primitives.OutlineEdge;
    for (APEX_PIE_RADII) |r| for (APEX_PIE_HEIGHTS) |height| for (APEX_PIE_ZONES) |zones| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const y = height * r;
        const apex: vec.Vec2 = .{ zones * tol.zone, y };
        const side: vec.Vec2 = .{ r * @cos(APEX_PIE_FROM), y + r * @sin(APEX_PIE_FROM) };
        const top: vec.Vec2 = .{ 0, y + r };
        var pie = try primitives.outlines(talloc.allocator(), tol, &.{&[_]Edge{
            .{ .a = apex, .b = side },
            .{ .a = side, .b = top, .arc = .{ .c = .{ 0, y }, .r = r, .ccw = true } },
            .{ .a = top, .b = apex },
        }}, &diag);
        defer pie.deinit();
        for ([_]f64{ -1, 1, 2 * std.math.pi }) |angle| for (0..OFF_AXIS_FRAMES) |k| {
            errdefer std.debug.print("radius {d}, height {d}, apex {d} zones off, angle {d}, frame {d}: {f}\n", .{ r, height, zones, angle, k, diag });
            diag.clear();
            var solid = try revolvedInFrame(&pie, k, angle, &diag);
            defer solid.deinit();
            try expectValid(&solid);
            try testing.expect(solid.geometry.cones.items.len > 0);
            // Widening along the axis it begins at its apex; in a mirrored frame the axis runs
            // down, and it begins at its rim
            for (solid.geometry.cones.items) |cone| {
                if (cone.half_angle > 0) try testing.expectEqual(@as(f64, 0), cone.r) else try testing.expect(cone.r > r / 2);
            }
            const want = @abs(angle) * r * r * r * (1 - @sin(APEX_PIE_FROM)) / 3;
            try testing.expectApproxEqRel(want, (try mass.mass(&solid, .{}, &diag)).volume, 10 * tol.zone / r);
        };
    };
}

test "revolve: a slanted line from the axis is made or refused alike wherever within the zone of the axis its end is drawn, the vertex being on it (find nm: its slope read from the end as measured, a needle was made or refused by it)" {
    for (NEEDLES) |needle| for (NEEDLE_STARTS) |start| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("from {d} zones to {d}, angle {d}: {f}\n", .{ start, needle.end, needle.angle, diag });
        const rise = NEEDLE_RISE * tol.zone;
        const a: vec.Vec2 = .{ start * tol.zone, 0 };
        const b: vec.Vec2 = .{ needle.end * tol.zone, rise };
        const c: vec.Vec2 = .{ 1, rise + 2 };
        const d: vec.Vec2 = .{ 0, rise + 3 };
        var sheet = try primitives.outlines(testing.allocator, tol, &.{&[_]primitives.OutlineEdge{ .{ .a = a, .b = b }, .{ .a = b, .b = c }, .{ .a = c, .b = d }, .{ .a = d, .b = a } }}, &diag);
        defer sheet.deinit();
        if (sweep.revolve(testing.allocator, &sheet, vec.ZERO3, vec.Y3, needle.angle, .{}, &diag)) |made| {
            var solid = made;
            defer solid.deinit();
            try testing.expect(needle.made);
            try expectValid(&solid);
        } else |_| {
            try testing.expect(!needle.made);
            try testing.expectEqual(check.Rule.below_feature_size, diag.first().?.code);
        }
    };
}

/// Find nc's level features, their thickness left to the test: a strip, a slot, a pit's flat
/// floor (find na), a lens of a line and an arc whole or split in two, over the line or under
/// it, a groove's sharp ring over the floor and under the roof, and a ball's cap over its disc.
const Level = enum { strip, slot, pit, dome, lens, lens_split, lens_under, ring_floor, ring_roof };

fn levelOutline(level: Level, h: f64, edges: *[2][8]primitives.OutlineEdge) [2][]const primitives.OutlineEdge {
    const half = 0.01;
    const Ring = struct {
        fn of(points: []const vec.Vec2, out: *[8]primitives.OutlineEdge) []const primitives.OutlineEdge {
            for (points, out[0..points.len], 0..) |p, *e, i| e.* = .{ .a = p, .b = points[(i + 1) % points.len] };
            return out[0..points.len];
        }
    };
    switch (level) {
        .strip => return .{ Ring.of(&.{ .{ 2, 0 }, .{ 3, 0 }, .{ 3.01, h }, .{ 2.01, h } }, &edges[0]), &.{} },
        .slot => return .{ Ring.of(&.{ .{ 2, 0 }, .{ 3, 0 }, .{ 3.1, 1 }, .{ 1.9, 1 } }, &edges[0]), Ring.of(&.{ .{ 2.2, 1 + h }, .{ 2.8, 1 + h }, .{ 2.8, 2 }, .{ 2.2, 2 } }, &edges[1]) },
        .pit => return .{ Ring.of(&.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 0.5, h }, .{ 0, h } }, &edges[0]), &.{} },
        .dome => {
            const rim: vec.Vec2 = .{ @sqrt(h * (2 - h)), 0 };
            edges[0][0] = .{ .a = .{ 0, 0 }, .b = rim };
            edges[0][1] = .{ .a = rim, .b = .{ 0, h }, .arc = .{ .c = .{ 0, h - 1 }, .r = 1, .ccw = true } };
            edges[0][2] = .{ .a = .{ 0, h }, .b = .{ 0, 0 } };
            return .{ edges[0][0..3], &.{} };
        },
        .lens, .lens_split, .lens_under => {
            const way: f64 = if (level == .lens_under) -1 else 1;
            const a: vec.Vec2 = .{ 3 - way * half, 0 };
            const b: vec.Vec2 = .{ 3 + way * half, 0 };
            edges[0][0] = .{ .a = a, .b = b };
            edges[0][1] = bulgingArc(b, a, h);
            return .{ edges[0][0..2], &.{} };
        },
        .ring_floor => return .{ Ring.of(&.{ .{ 1, 0 }, .{ 6, 0 }, .{ 6, 4 }, .{ 1, 4 } }, &edges[0]), Ring.of(&.{ .{ 3, h }, .{ 4, 2 }, .{ 2, 2 } }, &edges[1]) },
        .ring_roof => return .{ Ring.of(&.{ .{ 1, 0 }, .{ 6, 0 }, .{ 6, 4 }, .{ 1, 4 } }, &edges[0]), Ring.of(&.{ .{ 3, 4 - h }, .{ 2, 2 }, .{ 4, 2 } }, &edges[1]) },
    }
}

test "revolve: a level feature thinner than the intersection tolerance is refused turned fully as turned partway, in every frame, and past it made (finds na and nc: its faces bounded by whole circles, no vertex of theirs a feature, nothing compared them)" {
    const overlap = @import("../query/overlap.zig");
    const Code = @import("../diagnostics.zig").Code;
    const fine = Tolerance.fromZone(MH_FINE_ZONE);
    for (std.enums.values(Level)) |level| for ([_]f64{ 1.05, 1.5, 1.9, 2.2, 3 }) |zones| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{t}, {d} zones: {f}\n", .{ level, zones, diag });
        var edges: [2][8]primitives.OutlineEdge = undefined;
        const loops = levelOutline(level, zones * tol.zone, &edges);
        // A lens split at its top, a vertex on its arc
        var drawn = try outlinesSplitAt(fine, loops[0..if (loops[1].len > 0) 2 else 1], if (level == .lens_split) std.math.pi / 2.0 else 0, &diag);
        defer drawn.deinit();
        try testing.expectEqual(loops[0].len + loops[1].len + @intFromBool(level == .lens_split), drawn.edges.items.len);
        for ([_]f64{ 2 * std.math.pi, 1.3, 4 }) |angle| for (0..OFF_AXIS_FRAMES) |k| {
            // A part turn's line along the axis is as short as the pit or the dome is thin
            if ((level == .pit or level == .dome) and angle < 6 or k % 3 == 2) continue;
            errdefer std.debug.print("angle {d}, frame {d}\n", .{ angle, k });
            diag.clear();
            const frame = offAxisFrame(k);
            var profile = try @import("transform.zig").transform(talloc.allocator(), &drawn, &frame.map, .{}, &diag);
            defer profile.deinit();
            const along = frame.map.vector(vec.Y3);
            const swept = sweep.revolve(talloc.allocator(), &profile, frame.map.point(vec.ZERO3), if (frame.mirrored) vec.neg(along) else along, angle, .{ .tolerance = tol }, &diag);
            if (zones > 2) {
                var solid = try swept;
                defer solid.deinit();
                try test_helpers.expectValidAt(&solid, .global);
                try overlap.check(talloc.allocator(), &solid, .{}, &diag);
                continue;
            }
            try testing.expectError(error.Degenerate, swept);
            const code = diag.first().?.code;
            // A lens so thin that a cap of it is a sliver is refused as one
            const sliver = angle < 6 and (level == .lens or level == .lens_split or level == .lens_under);
            if (!(sliver and code == .sliver_face)) try testing.expectEqual(if (level == .ring_floor or level == .ring_roof) Code.pinched else Code.below_feature_size, code);
        };
    };
}

test "revolve: a dome turned fully is refused below the feature size under two zones, and made past them, wherever its arc's centre lies beside the axis within the zone, in every frame (op: read by the seams' two circles, one only to rounding, it was pinched)" {
    const overlap = @import("../query/overlap.zig");
    const fine = Tolerance.fromZone(1e-9);
    for ([_]f64{ 0, 1e-10, 1e-7, 1e-3, 0.1, 0.9 }) |beside| for ([_]f64{ 1, -1 }) |side| for ([_]f64{ 0.03, 50 }) |r| for ([_]f64{ 1.05, 1.99, 2.05 }) |zones| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("centre {e} zones beside, side {d}, radius {d}, {d} zones: {f}\n", .{ beside, side, r, zones, diag });
        const off = beside * side * tol.zone;
        const h = zones * tol.zone;
        const rim: vec.Vec2 = .{ @sqrt(h * (2 * r - h)) + off, 0 };
        const pole: vec.Vec2 = .{ 0, @sqrt(r * r - off * off) - (r - h) };
        var drawn = try primitives.outlines(talloc.allocator(), fine, &.{&.{
            .{ .a = .{ 0, 0 }, .b = rim },
            .{ .a = rim, .b = pole, .arc = .{ .c = .{ off, h - r }, .r = r, .ccw = true } },
            .{ .a = pole, .b = .{ 0, 0 } },
        }}, &diag);
        defer drawn.deinit();
        for (0..OFF_AXIS_FRAMES) |k| {
            // Far out, a sheet of so fine a zone is not kept
            if (k % 3 == 2) continue;
            errdefer std.debug.print("frame {d}\n", .{k});
            diag.clear();
            const frame = offAxisFrame(k);
            var profile = try @import("transform.zig").transform(talloc.allocator(), &drawn, &frame.map, .{}, &diag);
            defer profile.deinit();
            const along = frame.map.vector(vec.Y3);
            const swept = sweep.revolve(talloc.allocator(), &profile, frame.map.point(vec.ZERO3), if (frame.mirrored) vec.neg(along) else along, 2 * std.math.pi, .{ .tolerance = tol }, &diag);
            if (zones > 2) {
                var solid = try swept;
                defer solid.deinit();
                try overlap.check(talloc.allocator(), &solid, .{}, &diag);
                continue;
            }
            try testing.expectError(error.Degenerate, swept);
            try testing.expectEqual(@import("../diagnostics.zig").Code.below_feature_size, diag.first().?.code);
        }
    };
}

test "revolve: the caps of a small disc turned partway are as near as their circles' nearest places, wherever the circles are split (find nc: two circles at an angle were compared nowhere)" {
    const overlap = @import("../query/overlap.zig");
    const FaceIndex = @import("../query/index.zig").FaceIndex;
    const fine = Tolerance.fromZone(MH_FINE_ZONE);
    for ([_]f64{ 2e-5, 4e-5 }) |r| for ([_]f64{ 0, 0.4, 1.7 }) |split| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("radius {e}, split at {d}: {f}\n", .{ r, split, diag });
        const off = 2.5e-5;
        var drawn = try outlinesSplitAt(fine, &.{&circleHalves(.{ off + r, 0 }, r, split, true)}, split, &diag);
        defer drawn.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &drawn, vec.ZERO3, vec.Y3, 1, .{ .tolerance = tol }, &diag);
        defer solid.deinit();
        var index = try FaceIndex.build(talloc.allocator(), &solid, &diag);
        defer index.deinit(talloc.allocator());
        const near = try overlap.nearest(talloc.allocator(), &solid, &index, tol, 0, &diag) orelse return error.TestNoNearPair;
        try testing.expectApproxEqAbs(2 * off * @sin(0.5), near.distance, 1e-9);
        try testing.expectEqual(.edge, near.b.kind);
    };
}

test "extrude: a notch's tip by a pin hole, extruded leaning over the hole, is as near its rim at the far end as at the near one, however long (find nz: the long edge read from its other end, the pair not seen)" {
    const overlap = @import("../query/overlap.zig");
    const FaceIndex = @import("../query/index.zig").FaceIndex;
    for ([_]f64{ 1.5, 20 }) |zones| for ([_]f64{ 1, 1e3, 7e3 }) |height| for ([_]f64{ 0, 0.7, 2, 4 }) |turn| for ([_]f64{ -1, 1 }) |lean| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("hole {d} zones, {d} high, turned {d}, leaning {d}: {f}\n", .{ zones, height, turn, lean, diag });
        const At = struct {
            fn at(angle: f64, p: vec.Vec2) vec.Vec2 {
                return .{ 0.3 + @cos(angle) * p[0] - @sin(angle) * p[1], 0.2 + @sin(angle) * p[0] + @cos(angle) * p[1] };
            }
        };
        const r = zones * tol.zone;
        // The hole's rim five zones from the notch's tip, in the way the edge leans or its opposite
        const apart = 5 * tol.zone;
        const corners = [_]vec.Vec2{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 }, .{ -1, 0.3 }, .{ 0, 0 }, .{ -1, -0.3 } };
        var outline: [corners.len]primitives.OutlineEdge = undefined;
        for (&outline, 0..) |*e, i| e.* = .{ .a = At.at(turn, corners[i]), .b = At.at(turn, corners[(i + 1) % corners.len]) };
        var plate = try primitives.outlines(talloc.allocator(), tol, &.{ &outline, &circleHalves(At.at(turn, .{ apart + r, 0 }), r, 0, true) }, &diag);
        defer plate.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &plate, .{ lean * height * @cos(turn), lean * height * @sin(turn), height }, .{}, &diag);
        defer solid.deinit();
        var index = try FaceIndex.build(talloc.allocator(), &solid, &diag);
        defer index.deinit(talloc.allocator());
        // The edge leans at 45 degrees over the hole at one cap, whichever its lean; the small
        // hole, seen along the lean, is narrower itself (te)
        const near = try overlap.nearest(talloc.allocator(), &solid, &index, tol, 0, &diag) orelse return error.TestNoNearPair;
        try testing.expectApproxEqAbs(@min(apart, 2 * r) / @sqrt(2.0), near.distance, 1e-15 * height + 1e-14);
    };
}

test "revolve: a round ring cavity a little over the floor is refused wherever its circle is split: a vertex where seams alone meet is no corner (my's review: no test held it)" {
    const overlap = @import("../query/overlap.zig");
    const fine = Tolerance.fromZone(MH_FINE_ZONE);
    // Split at the lowest point of the ring, where a latitude's seam crosses a generator's, and beside it
    for ([_]f64{ 0, std.math.pi / 2.0 }) |split| for ([_]f64{ 2 * std.math.pi, -4 }) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("split at {d}, turned {d}: {f}\n", .{ split, angle, diag });
        var box: [4]primitives.OutlineEdge = undefined;
        const corners = [_]vec.Vec2{ .{ 1, 0 }, .{ 6, 0 }, .{ 6, 9 }, .{ 1, 9 } };
        for (&box, 0..) |*e, i| e.* = .{ .a = corners[i], .b = corners[(i + 1) % 4] };
        const ring = circleHalves(.{ 3, 1 + 1.2 * tol.zone }, 1, split, true);
        var drawn = try outlinesSplitAt(fine, &.{ &box, &ring }, split, &diag);
        defer drawn.deinit();
        const made = if (sweep.revolve(talloc.allocator(), &drawn, vec.ZERO3, vec.Y3, angle, .{ .tolerance = tol }, &diag)) |swept| made: {
            var solid = swept;
            defer solid.deinit();
            try overlap.check(talloc.allocator(), &solid, .{}, &diag);
            break :made true;
        } else |err| switch (err) {
            error.OutOfMemory => return err,
            else => false,
        };
        try testing.expect(!made);
    };
}

test "revolve: a cavity too near the roof and the tolerance to rounding from the floor is pinched in every frame, and a thin lens beside one the tolerance across below the feature size, not at the tolerance in one mirrored (my's review: the first corner asked decided)" {
    const Code = @import("../diagnostics.zig").Code;
    const fine = Tolerance.fromZone(MH_FINE_ZONE);
    const near = 1.5 * tol.zone;
    // Two lenses, one thinner than the tolerance and one it to rounding, either first: thin
    const half = 0.01;
    for ([_][2]f64{ .{ tol.xsect, near }, .{ near, tol.xsect } }) |across| for ([_]f64{ 2 * std.math.pi, 1.3 }) |angle| for (0..OFF_AXIS_FRAMES) |k| {
        if (k % 3 == 2) continue;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("lenses {any} across, turned {d}, frame {d}: {f}\n", .{ across, angle, k, diag });
        var lenses: [2][2]primitives.OutlineEdge = undefined;
        for (&lenses, across, 0..) |*lens, thick, i| {
            const a: vec.Vec2 = .{ 3 - half, @floatFromInt(i) };
            const b: vec.Vec2 = .{ 3 + half, @floatFromInt(i) };
            lens.* = .{ .{ .a = a, .b = b }, bulgingArc(b, a, thick) };
        }
        var drawn = try primitives.outlines(talloc.allocator(), fine, &.{ &lenses[0], &lenses[1] }, &diag);
        defer drawn.deinit();
        const frame = offAxisFrame(k);
        var profile = try @import("transform.zig").transform(talloc.allocator(), &drawn, &frame.map, .{}, &diag);
        defer profile.deinit();
        const along = frame.map.vector(vec.Y3);
        try testing.expectError(error.Degenerate, sweep.revolve(talloc.allocator(), &profile, frame.map.point(vec.ZERO3), if (frame.mirrored) vec.neg(along) else along, angle, .{ .tolerance = tol }, &diag));
        const code = diag.first().?.code;
        if (angle > 6) try testing.expectEqual(Code.below_feature_size, code) else try testing.expect(code == .below_feature_size or code == .sliver_face);
    };
    // Its corners on the axis, or sharp rings about it
    for ([_]bool{ false, true }) |rings| for ([_][2]f64{ .{ tol.xsect, near }, .{ near, tol.xsect } }) |gaps| for (0..OFF_AXIS_FRAMES) |k| {
        // Far out the tolerance is below the frame's rounding
        if (k % 3 == 2) continue;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("rings {}, {any} from floor and roof, frame {d}: {f}\n", .{ rings, gaps, k, diag });
        const block = [_]vec.Vec2{ .{ 1, 0 }, .{ 5, 0 }, .{ 5, 2 }, .{ 1, 2 } };
        const groove = [_]vec.Vec2{ .{ 3, gaps[0] }, .{ 4, 1 }, .{ 3, 2 - gaps[1] }, .{ 2, 1 } };
        const apexes = [_]vec.Vec2{ .{ 0, 0 }, .{ 3, 0 }, .{ 3, 2 }, .{ 0, 2 }, .{ 0, 2 - gaps[1] }, .{ 1, 1 }, .{ 0, gaps[0] } };
        var drawn = try primitives.polygonsEvenOdd(talloc.allocator(), fine, if (rings) &.{ &block, &groove } else &.{&apexes}, &diag);
        defer drawn.deinit();
        const frame = offAxisFrame(k);
        var profile = try @import("transform.zig").transform(talloc.allocator(), &drawn, &frame.map, .{}, &diag);
        defer profile.deinit();
        const along = frame.map.vector(vec.Y3);
        try testing.expectError(error.Degenerate, sweep.revolve(talloc.allocator(), &profile, frame.map.point(vec.ZERO3), if (frame.mirrored) vec.neg(along) else along, 2 * std.math.pi, .{ .tolerance = tol }, &diag));
        try testing.expectEqual(Code.pinched, diag.first().?.code);
    };
}

test "revolve: a ball or a lemon turned about a half turn is made, its caps either side of the axis no near pair; about none or a whole one they are (find ny: the seam at the half turn was read as lying in the cap a degree from it, and a cap's edge as near the other's plane where the other is not)" {
    const overlap = @import("../query/overlap.zig");
    const FaceIndex = @import("../query/index.zig").FaceIndex;
    const Turn = struct { degrees: f64, apart: enum { sides, near, thin } };
    const turns = [_]Turn{
        .{ .degrees = 177, .apart = .sides },
        .{ .degrees = 179, .apart = .sides },
        .{ .degrees = 180.5, .apart = .sides },
        .{ .degrees = 181, .apart = .sides },
        .{ .degrees = 182, .apart = .sides },
        .{ .degrees = 183, .apart = .sides },
        .{ .degrees = 192, .apart = .sides },
        // The arc's farthest place from the axis under the tolerance from the other cap, and past it
        .{ .degrees = 0.8, .apart = .thin },
        .{ .degrees = 359.2, .apart = .thin },
        .{ .degrees = 1.8, .apart = .near },
        .{ .degrees = 358.2, .apart = .near },
    };
    // How far the arc's centre is behind the axis, as a part of its radius: a ball, a lemon
    for ([_]f64{ 0, 0.4 }) |behind| for ([_]f64{ 25, 50, 100 }) |zones| for (turns) |turn| for (0..OFF_AXIS_FRAMES) |k| {
        // Far out the tolerance is below the frame's rounding
        if (k % 3 == 2) continue;
        // The caps' distances are set for the largest
        if (turn.apart != .sides and zones < 100) continue;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} behind, {d} zones, turned {d} degrees, frame {d}: {f}\n", .{ behind, zones, turn.degrees, k, diag });
        const reach = zones * tol.zone;
        const r = reach / (1 - behind);
        const half = r * @sqrt(1 - behind * behind);
        const angle = turn.degrees * std.math.pi / 180.0;
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{&.{
            .{ .a = .{ 0, -half }, .b = .{ 0, half }, .arc = .{ .c = .{ -behind * r, 0 }, .r = r, .ccw = true } },
            .{ .a = .{ 0, half }, .b = .{ 0, -half } },
        }}, &diag);
        defer profile.deinit();
        const made = revolvedInFrame(&profile, k, angle, &diag);
        if (turn.apart == .thin) {
            if (made) |m| {
                var solid = m;
                solid.deinit();
                return error.TestThinMade;
            } else |err| try testing.expectEqual(error.Degenerate, err);
            continue;
        }
        var solid = try made;
        defer solid.deinit();
        var report = try check.run(talloc.allocator(), &solid, .global);
        defer report.deinit(talloc.allocator());
        if (report.first()) |f| std.debug.print("checker: {f}\n", .{f});
        try testing.expect(report.ok());
        try overlap.check(talloc.allocator(), &solid, .{}, &diag);
        var index = try FaceIndex.build(talloc.allocator(), &solid, &diag);
        defer index.deinit(talloc.allocator());
        const near = try overlap.nearest(talloc.allocator(), &solid, &index, tol, 0, &diag);
        if (turn.apart == .sides) {
            try testing.expectEqual(null, near);
        } else try testing.expectApproxEqRel(reach * @abs(@sin(angle)), near.?.distance, 1e-6);
    };
}

test "revolve: a profile whose corners stand near the axis is made at every turn close to a half turn, either way, as anywhere: a long turn is split at its middle, never beside its far cap (find oe: refused edge_coedge_count, or made with the split's corner welded to the cap's)" {
    // Split a half turn from its start, a turn 0.1 to 10 zones past the half at its rim had
    // its split's corners that near its end's: within the zone one vertex, the rest of the
    // turn an edge of no length used by nothing else, and an inner corner so short of it welded
    // alone, the hole's wall between left out (0.5 % of the volume, valid at `.global`)
    for (HALF_PROFILES) |shape| for (HALF_RIMS) |zones| for (HALF_ZONES) |off| for ([_]f64{ -1, 1 }) |side| for (HALF_FRAMES, [_]f64{ 1, 1, -1, -1 }) |k, way| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const inner = shape.inner * tol.zone;
        const outer = inner + zones * tol.zone;
        const height = shape.height * (outer - inner);
        const angle = std.math.pi + side * off * tol.zone / outer;
        errdefer std.debug.print("from {d} zones, {d} across, {d} zones off a half turn {d}, frame {d}: {f}\n", .{ shape.inner, zones, side * off, way, k, diag });
        const corners = [_]vec.Vec2{ .{ inner, 0 }, .{ outer, 0 }, .{ outer, height }, .{ inner, height } };
        var outline: [4]primitives.OutlineEdge = undefined;
        // Started at another corner in each frame
        for (&outline, 0..) |*e, i| e.* = .{ .a = corners[(i + k) % 4], .b = corners[(i + k + 1) % 4] };
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer profile.deinit();
        var solid = try revolvedInFrame(&profile, k, way * angle, &diag);
        defer solid.deinit();
        try test_helpers.expectValidAt(&solid, .global);
        // Two caps, a floor and a roof, and a side a span: one within a half turn, two past it
        const walls: usize = if (inner > 0) 2 else 1;
        try testing.expectEqual(4 + walls * @as(usize, if (side > 0) 2 else 1), solid.counts().faces);
        const cap = (outer - inner) * height;
        try expectTurnedVolume(&solid, cap, cap * (outer + inner) / 2, angle, k, &diag);
    };
}

test "revolve: a long turn is split at its middle however large the profile and its tolerance are together (find pu's class: by the zone read as radians, one span at a zone of 1)" {
    for (TURN_SCALES) |k| for ([_]f64{ LONG_TURN, -LONG_TURN }) |angle| {
        errdefer std.debug.print("{d} times as large, turned {d}\n", .{ k, angle });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const corners = [_]vec.Vec2{ .{ k, 0 }, .{ 3 * k, 0 }, .{ 3 * k, 3 * k }, .{ k, 3 * k } };
        var outline: [4]primitives.OutlineEdge = undefined;
        for (&outline, 0..) |*e, i| e.* = .{ .a = corners[i], .b = corners[(i + 1) % 4] };
        var profile = try primitives.outlines(talloc.allocator(), Tolerance.fromZone(tol.zone * k), &.{&outline}, &diag);
        defer profile.deinit();
        var solid = try revolvedInFrame(&profile, 0, angle, &diag);
        defer solid.deinit();
        try test_helpers.expectValidAt(&solid, .global);
        // Two caps, a floor and a roof, and each side in halves
        try testing.expectEqual(8, solid.counts().faces);
        // The half itself, and a rounding past it, is one span
        for ([_]f64{ std.math.pi, std.math.nextAfter(f64, std.math.pi, 4) }) |half| {
            var one = try revolvedInFrame(&profile, 0, std.math.copysign(half, angle), &diag);
            defer one.deinit();
            try testing.expectEqual(6, one.counts().faces);
        }
    };
}

test "revolve: a full turn's two copies of an arc centred on the axis are on one circle, however far along the axis its origin is given (find nc's rule reads a dome's arc from rim to rim by it)" {
    for (HALF_FRAMES) |k| for ([_]f64{ 0, FAR_ORIGIN, -FAR_ORIGIN }) |along| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("origin {d} along, frame {d}: {f}\n", .{ along, k, diag });
        const frame = offAxisFrame(k);
        var drawn = try primitives.outlines(talloc.allocator(), tol, &.{&.{
            .{ .a = .{ 0, 0 }, .b = .{ 1, 0 } },
            .{ .a = .{ 1, 0 }, .b = .{ 0, 1 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } },
            .{ .a = .{ 0, 1 }, .b = .{ 0, 0 } },
        }}, &diag);
        defer drawn.deinit();
        var profile = try @import("transform.zig").transform(talloc.allocator(), &drawn, &frame.map, .{}, &diag);
        defer profile.deinit();
        const axis = frame.map.vector(vec.Y3);
        var solid = try sweep.revolve(talloc.allocator(), &profile, frame.map.point(.{ 0, along, 0 }), if (frame.mirrored) vec.neg(axis) else axis, 2 * std.math.pi, .{}, &diag);
        defer solid.deinit();
        try test_helpers.expectValidAt(&solid, .global);
        var upright: usize = 0;
        for (solid.geometry.circles.items) |c| upright += @intFromBool(c.r > 0 and @abs(vec.dot(c.normal(), axis)) < 0.5);
        try testing.expectEqual(@as(usize, 1), upright);
    };
}

test "revolve: a ball turned near a half turn has each cap's arcs on their own circle, a sphere's faces ending where its caps do: the volume its own, at any size (find og: 1.027 of it at 185 degrees and 10 zones, valid)" {
    // Every copy of an arc centred on the axis lies on one circle about its centre, turned.
    // The interner took two copies, their rims within the zone all round, for one circle, and
    // the far cap's arc lay on the near one's, up to the zone from where the sphere's faces
    // end and from its own vertex: by its centre a part of the zone off the axis, a ball a
    // whole turn too
    for (BALL_CENTRES) |off| for (BALL_ZONES) |zones| for (BALL_TURNS) |degrees| for (HALF_FRAMES) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} zones, its centre {d} behind the axis, turned {d} degrees, frame {d}: {f}\n", .{ zones, off, degrees, k, diag });
        const r = zones * tol.zone;
        const behind = off * tol.zone;
        const half = @sqrt(r * r - behind * behind);
        const arc = primitives.OutlineEdge{ .a = .{ 0, -half }, .b = .{ 0, half }, .arc = .{ .c = .{ -behind, 0 }, .r = r, .ccw = true } };
        const chord = primitives.OutlineEdge{ .a = .{ 0, half }, .b = .{ 0, -half } };
        // Started at either corner
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{&(if (k % 2 == 0) [_]primitives.OutlineEdge{ arc, chord } else .{ chord, arc })}, &diag);
        defer profile.deinit();
        const angle = degrees * std.math.pi / 180.0;
        var solid = try revolvedInFrame(&profile, k, angle, &diag);
        defer solid.deinit();
        try test_helpers.expectValidAt(&solid, .global);
        // Every arc runs from its vertex to its vertex
        for (solid.edges.items) |e| {
            if (e.flags.tombstone or e.flags.degenerate or e.curve.kind != .circle) continue;
            const circle = solid.geometry.curve(e.curve);
            for ([_]f64{ e.t0, e.t1 }, [_]@TypeOf(e.start){ e.start, e.end }) |t, v| {
                try testing.expect(vec.distance(circle.eval(t), solid.point(v)) <= BALL_ARC_END * tol.zone);
            }
        }
        // The arc's two pieces, split at its circle's seam, on one record at each angle it is
        // copied at: the caps', and a long turn's middle; a whole turn's two are one circle,
        // about a point of the axis wherever the arc's own centre was (`centreArcs`)
        const axis = offAxisFrame(k).map.vector(vec.Y3);
        var copies: usize = 0;
        for (solid.geometry.circles.items) |c| copies += @intFromBool(c.r > 0 and @abs(vec.dot(c.normal(), axis)) < 0.5);
        try testing.expectEqual(@as(usize, if (degrees > 180 and degrees < 360) 3 else if (degrees == 360) 1 else 2), copies);
        // The half disc less the strip behind the axis
        const segment = r * r * std.math.acos(behind / r) - behind * half;
        const moment = 2.0 / 3.0 * half * half * half - behind * segment;
        // A sphere stands about the axis, its centre put there from up to `behind` off it
        if (off == 0) try expectTurnedVolume(&solid, segment, moment, angle, k, &diag);
    };
}

/// `solid`, a profile of area `cap` and moment `moment` about the axis turned by `angle` in
/// frame `k`, encloses its exact volume (Pappus). Where the two caps are one plane, within the
/// zone of both of them (`Builder.decidePlanes`), it stands up to half the zone off each, and
/// the volume off by no more than the caps' area times that.
fn expectTurnedVolume(solid: *const Body, cap: f64, moment: f64, angle: f64, k: usize, diag: *Diagnostics) !void {
    const want = moment * angle;
    const welded = capsOnePlane(solid, offAxisFrame(k).map.vector(vec.Y3));
    const allowed = TURNED_RELATIVE * want + if (welded) cap * tol.zone else 0;
    try testing.expectApproxEqAbs(want, (try mass.mass(solid, .{}, diag)).volume, allowed);
}

/// Whether two of `solid`'s planar faces along `axis`, a partial turn's caps, are on one record.
fn capsOnePlane(solid: *const Body, axis: Vec3) bool {
    for (solid.faces.items, 0..) |f, i| {
        if (f.surface.kind != .plane or @abs(vec.dot(solid.geometry.planes.items[f.surface.index].frame.z, axis)) > 0.5) continue;
        for (solid.faces.items[i + 1 ..]) |other| if (other.surface.eql(f.surface)) return true;
    }
    return false;
}

test "sweep: a solid turned about an axis named far along it, extruded, or either moved far out, turned there and brought back, is valid at every place and keeps its volume (find sa's rule read an edge's ends by the rounding at the body's size, where they carry that of every place they were at)" {
    const transform = @import("transform.zig");
    const test_bodies = @import("test_bodies.zig");
    const mat = @import("../math/mat.zig");
    for (CARRIED_SIZES) |size| for (CARRIED_FAR) |far| for ([_]bool{ false, true }) |oval| for ([_]f64{ 0, 1, 2 * std.math.pi }) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("size {d}, {d} far, an ellipse {}, turned {d}: {f}\n", .{ size, far, oval, angle, diag });
        var profile = if (oval) try test_bodies.ellipseDisc(talloc.allocator(), tol, vec.X3, vec.Y3, size, 0.5 * size, 0.7, std.math.pi, &diag) else try primitives.circle(talloc.allocator(), tol, size, &diag);
        defer profile.deinit();
        const lean = vec.normalized(.{ 0.6, 0.8, 0 }).?;
        const beside: Vec3 = .{ -2 * size * lean[1], 2 * size * lean[0], 0 };
        var solid = if (angle == 0) try sweep.extrude(talloc.allocator(), &profile, .{ 0.2 * size, 0, size }, .{}, &diag) else try sweep.revolve(talloc.allocator(), &profile, vec.addScaled(beside, lean, far), lean, angle, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        const area = std.math.pi * size * size * @as(f64, if (oval) 0.5 else 1);
        const want = area * (if (angle == 0) size else 2 * size * angle);
        try testing.expectApproxEqRel(want, (try mass.mass(&solid, .{}, &diag)).volume, CARRIED_CLOSE);
        const away: Vec3 = .{ far, -0.7 * far, 0.3 * far };
        const moves = [_]mat.Affine{ mat.Affine.translate(away), mat.Affine.rotateAbout(away, vec.normalized(.{ 1, 2, -1 }).?, 1.1), mat.Affine.translate(vec.neg(away)), mat.Affine.mirror(vec.X3) };
        for (moves, 0..) |move, k| {
            errdefer std.debug.print("move {d}\n", .{k});
            const moved = try transform.transform(talloc.allocator(), &solid, &move, .{}, &diag);
            solid.deinit();
            solid = moved;
            try expectValid(&solid);
        }
        try testing.expectApproxEqRel(want, (try mass.mass(&solid, .{}, &diag)).volume, CARRIED_CLOSE);
    };
}

test "revolve: a ball's arc ending part of the zone beside the axis, its vertex put on the axis, ends at that vertex, on a cap's record and on a full turn's shared one (find sa's class: `cover.endsAtVertices`)" {
    const Edge = primitives.OutlineEdge;
    for (POLE_SHORT_RADII) |r| for (POLE_SHORT) |zones| for ([_]f64{ 1, 4, 2 * std.math.pi }) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("radius {d}, {d} zones, turned {d}: {f}\n", .{ r, zones, angle, diag });
        const beside = zones * tol.zone;
        const pole: vec.Vec2 = .{ beside, @sqrt((r - beside) * (r + beside)) };
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{&[_]Edge{
            .{ .a = .{ 0, 0 }, .b = .{ r, 0 } },
            .{ .a = .{ r, 0 }, .b = pole, .arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = true } },
            .{ .a = pole, .b = .{ 0, 0 } },
        }}, &diag);
        defer profile.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        const want = 2 * r * r * r / 3 * angle / 2;
        // The drawn arc stops short of the pole by a sliver of the zone's width squared
        try testing.expectApproxEqAbs(want, (try mass.mass(&solid, .{}, &diag)).volume, want * 1e-9 + r * tol.zone * tol.zone);
    };
}

test "revolve: an axis leaning from the profile's plane is in it by its height beside the profile, whichever point names it and wherever a circle's seam lies, and the profile is turned about that axis, no point farther off than the height (a disc with its seam's ends level was made and refused with them upright)" {
    const transform = @import("transform.zig").transform;
    // Discs with their seam's ends level and upright, and a square, each 2 along the axis
    for ([_]f64{ 0, 0.5, -1 }) |shape| for (LEAN_OUT) |out| for (LEAN_ZONES) |zones| for (LEAN_NAMED) |named| for ([_]f64{ 1, 4, 2 * std.math.pi }) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("shape {d}, {d} out, leaning {d} zones, named at {d}, turned {d}: {f}\n", .{ shape, out, zones, named, angle, diag });
        var drawn = if (shape < 0) try primitives.polygon(talloc.allocator(), tol, &.{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 } }, &diag) else try primitives.circle(talloc.allocator(), tol, 1, &diag);
        defer drawn.deinit();
        const place = Affine.translate(.{ out, 0, 0 }).compose(&Affine.rotate(vec.Z3, std.math.pi * @max(shape, 0)));
        var profile = try transform(talloc.allocator(), &drawn, &place, .{}, &diag);
        defer profile.deinit();
        const axis = vec.normalized(.{ 0, 1, zones * tol.zone }).?;
        const origin: Vec3 = .{ 0, named, named * zones * tol.zone };
        const turned = sweep.revolve(talloc.allocator(), &profile, origin, axis, angle, .{}, &diag);
        if (zones * tol.zone > tol.xsect) {
            try testing.expectError(error.InvalidInput, turned);
            continue;
        }
        var solid = try turned;
        defer solid.deinit();
        try expectValid(&solid);
        const area: f64 = if (shape < 0) 4 else std.math.pi;
        try testing.expectApproxEqRel(area * out * angle, (try mass.mass(&solid, .{}, &diag)).volume, 1e-9);
        // Every corner by one of the profile's, or by the seam of a disc's torus, turned to a cap
        // or to a split between them
        const seam: Vec3 = .{ out + 1, 0, 0 };
        for (solid.vertices.items) |v| {
            if (v.tombstone) continue;
            var nearest = std.math.inf(f64);
            for (0..profile.vertices.items.len + 1) |w| for ([_]f64{ 0, angle, angle / 2, std.math.pi }) |turn| {
                nearest = @min(nearest, vec.distance(solid.geometry.point(v.point), Affine.rotateAbout(origin, axis, turn).point(if (w == profile.vertices.items.len) seam else profile.point(.of(w)))));
            };
            try testing.expect(nearest <= 1.001 * zones * tol.zone);
        }
    };
}

test "revolve: a small square and its axis are held to the height a large one is, not to an angle, and an axis square to the profile's plane is in none of it" {
    for ([_]f64{ 1, 0.1, 0.02, 1e-3, 1e-4 }) |half| for ([_]f64{ 0, 0.3, 1.9, 2.1 }) |zones| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} either side, {d} zones: {f}\n", .{ half, zones, diag });
        var profile = try primitives.polygon(talloc.allocator(), tol, &.{ .{ half, -half }, .{ 2 * half, -half }, .{ 2 * half, half }, .{ half, half } }, &diag);
        defer profile.deinit();
        const turned = sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, .{ 0, 1, zones * tol.zone / half }, 1, .{}, &diag);
        if (zones * tol.zone > tol.xsect) {
            try testing.expectError(error.InvalidInput, turned);
            try testing.expectEqual(.not_positive, diag.findings.items[0].code);
            continue;
        }
        var solid = try turned;
        defer solid.deinit();
        try expectValid(&solid);
        // The square turned into the axis's plane, no point of it past its height there
        try testing.expectApproxEqRel(3 * half * half * half, (try mass.mass(&solid, .{}, &diag)).volume, 3 * tol.xsect / half);
        diag.clear();
        try testing.expectError(error.InvalidInput, sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Z3, 1, .{}, &diag));
        try testing.expectEqual(.not_positive, diag.findings.items[0].code);
    };
}

/// The sheet between the arc of `curve` from `t0` to `t1`, counter-clockwise, and the straight
/// way back to its start, by the corners of `way`, as a sheet read from outside may be.
pub fn arcSheet(curve: curves.Curve, t0: f64, t1: f64, way: []const Vec3, diag: *Diagnostics) !Body {
    const a = talloc.allocator();
    var b = try primitives.Builder.init(a, tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const ref = switch (curve) {
        .ellipse => |e| try b.body.geometry.addEllipse(a, e),
        .nurbs => |n| try b.body.geometry.addNurbsCurve(a, .{ .degree = n.degree, .knots = n.knots, .points = n.points }),
        .line, .circle => unreachable,
    };
    const count = 2 + way.len;
    var points: [ARC_SHEET_CORNERS]Vec3 = undefined;
    points[0..2].* = .{ curve.eval(t0), curve.eval(t1) };
    @memcpy(points[2..count], way);
    var at: [ARC_SHEET_CORNERS]types.VertexIndex = undefined;
    for (points[0..count], at[0..count]) |p, *v| v.* = try b.vertex(p);
    var edges: [ARC_SHEET_CORNERS]sew.EdgeSpec = undefined;
    edges[0] = .{ .start = at[0], .end = at[1], .curve = ref, .t0 = t0, .t1 = t1, .forward = true };
    for (1..count) |i| {
        const j = (i + 1) % count;
        const line = try b.line(points[i], points[j]);
        const from = b.body.geometry.curve(line).line.project(points[i]);
        const to = b.body.geometry.curve(line).line.project(points[j]);
        edges[i] = .{ .start = at[i], .end = at[j], .curve = line, .t0 = @min(from, to), .t1 = @max(from, to), .forward = from < to };
    }
    const plane = try b.plane(geometry.Frame.world, &.{});
    var box = geometry.Box2.empty;
    for (0..65) |k| {
        const p = curve.eval(t0 + (t1 - t0) * @as(f64, @floatFromInt(k)) / 64);
        box.grow(.{ p[0], p[1] });
    }
    for (points[0..count]) |p| box.grow(.{ p[0], p[1] });
    return b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = edges[0..count] }}, .uv_box = box }}, .sheet);
}

test "sweep: an ellipse's arc across its seam a zone or two from an end is extruded and turned, its two pieces one run (edge_too_short, smooth vertices known on circles alone)" {
    const transform = @import("transform.zig").transform;
    for ([_][2]f64{ .{ 1, 0.6 }, .{ 0.05, 0.075 } }) |axes| for (OVAL_PAST) |zones| for ([_]bool{ false, true }) |ending| for (0..OFF_AXIS_FRAMES) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("axes {any}, {d} zones past, the end {}, frame {d}: {f}\n", .{ axes, zones, ending, k, diag });
        const span: f64 = 2;
        const past = zones * tol.zone / axes[1];
        const from = 2 * std.math.pi + if (ending) past - span else past;
        const out: f64 = 3;
        const oval: curves.Curve = .{ .ellipse = .{ .c = .{ out, 0, 0 }, .x = vec.X3, .y = vec.Y3, .a = axes[0], .b = axes[1] } };
        var sheet = try arcSheet(oval, from, from + span, &.{}, &diag);
        defer sheet.deinit();
        const frame = offAxisFrame(k);
        var moved = try transform(talloc.allocator(), &sheet, &frame.map, .{}, &diag);
        defer moved.deinit();
        // The unit circle's segment and its centroid's distance, stretched
        const area = axes[0] * axes[1] * (span - @sin(span)) / 2;
        const centroid = out + axes[0] * 4 * std.math.pow(f64, @sin(span / 2), 3) / (3 * (span - @sin(span))) * @cos(from + span / 2);
        for ([_]f64{ 0, 1, 2 * std.math.pi }) |angle| {
            const along = frame.map.vector(vec.Y3);
            var solid = if (angle == 0) try sweep.extrude(talloc.allocator(), &moved, frame.map.vector(vec.Z3), .{}, &diag) else try sweep.revolve(talloc.allocator(), &moved, frame.map.point(vec.ZERO3), if (frame.mirrored) vec.neg(along) else along, angle, .{}, &diag);
            defer solid.deinit();
            try expectValid(&solid);
            const want = if (angle == 0) area else area * centroid * angle;
            try testing.expectApproxEqRel(want, (try mass.mass(&solid, .{}, &diag)).volume, 1e-7);
        }
    };
}

test "revolve: a spline ending part of the zone short of the axis or past it, on a slant, ends at its pole, whichever way it runs (one past it was cut back to its vertex's foot, up to a zone beside the pole, or refused edge_off_surface)" {
    const knots = [_]f64{ 0, 0, 0, 0, 1, 1, 1, 1 };
    for ([_]f64{ 1, -1 }) |side| for (POLE_SHORT) |zones| for ([_]f64{ -1.4, 0, 0.6 }) |slope| for ([_]bool{ false, true }) |back| for ([_]f64{ 1, 2 * std.math.pi }) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} zones, slope {d}, back {}, turned {d}: {f}\n", .{ side * zones, slope, back, angle, diag });
        var points: [4]vec.Vec4 = undefined;
        for (&points, [_]Vec3{ .{ 3, 0, 0 }, .{ 3.5, 2, 0 }, .{ 1.2, 4 - 1.2 * slope, 0 }, .{ side * zones * tol.zone, 4, 0 } }, [_]f64{ 1, 1.3, 0.8, 1 }) |*q, p, w| q.* = vec.weighted(p, w);
        const from = vec.project4(points[0]);
        const top = vec.project4(points[3]);
        if (back) std.mem.reverse(vec.Vec4, &points);
        var b = try primitives.Builder.init(talloc.allocator(), tol, .sheet, &diag);
        defer b.deinit();
        const v = [3]types.VertexIndex{ try b.vertex(from), try b.vertex(top), try b.vertex(vec.ZERO3) };
        const spline = try b.body.geometry.addNurbsCurve(talloc.allocator(), .{ .degree = 3, .knots = &knots, .points = &points });
        const down = try b.line(top, vec.ZERO3);
        const out = try b.line(vec.ZERO3, from);
        const edges = [_]sew.EdgeSpec{
            .{ .start = v[0], .end = v[1], .curve = spline, .t0 = 0, .t1 = 1, .forward = !back },
            lineEdge(b.body.geometry.curve(down).line, down, v[1], v[2], top, vec.ZERO3),
            lineEdge(b.body.geometry.curve(out).line, out, v[2], v[0], vec.ZERO3, from),
        };
        const plane = try b.plane(geometry.Frame.world, &.{});
        var profile = try b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ -1, -1 }, .max = .{ 4, 5 } } }}, .sheet);
        defer profile.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        for (solid.edges.items) |e| {
            if (e.flags.tombstone or e.flags.degenerate) continue;
            const curve = solid.geometry.curve(e.curve);
            try testing.expect(vec.distance(curve.eval(e.t0), solid.point(e.start)) <= 1e-12);
            try testing.expect(vec.distance(curve.eval(e.t1), solid.point(e.end)) <= 1e-12);
        }
    };
}

test "extrude and revolve: a spline with a cusp at the middle of its parameter is swept, whichever way it runs and is swept (find qo: refused edge_too_short)" {
    const knots = [_]f64{ 0, 0, 0, 0, 1, 1, 1, 1 };
    var volumes: [2]?f64 = .{ null, null };
    for ([_]f64{ 0.5, 0.45 }) |at| for ([_]bool{ false, true }) |back| for ([_]bool{ false, true }) |turned| for ([_]f64{ 1, -1 }) |way| {
        // A turn goes one way: the axis has the profile on its positive side
        if (turned and way < 0) continue;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("cusp at {d}, back {}, turned {}, way {d}: {f}\n", .{ at, back, turned, way, diag });
        // x = 1 + 4 (t - at)^2, y = 8 (t - at)^3, whose tangent is nothing at `at`, by its Bernstein
        // coefficients
        var points: [4]vec.Vec4 = undefined;
        for (&points, [_]f64{ 0, 1.0 / 3.0, 2.0 / 3.0, 1 }, [_]f64{ 0, 0, 1.0 / 3.0, 1 }, [_]f64{ 0, 0, 0, 1 }) |*q, first, second, third| {
            q.* = .{ 1 + 4 * (second - 2 * at * first + at * at), 8 * (third - 3 * at * second + 3 * at * at * first - at * at * at), 0, 1 };
        }
        const low = vec.project4(points[0]);
        const high = vec.project4(points[3]);
        if (back) std.mem.reverse(vec.Vec4, &points);
        var b = try primitives.Builder.init(talloc.allocator(), tol, .sheet, &diag);
        defer b.deinit();
        const v = [2]types.VertexIndex{ try b.vertex(low), try b.vertex(high) };
        const spline = try b.body.geometry.addNurbsCurve(talloc.allocator(), .{ .degree = 3, .knots = &knots, .points = &points });
        const chord = try b.line(low, high);
        // Up the chord, and back down the spline, its cusp toward the axis
        const edges = [_]sew.EdgeSpec{
            lineEdge(b.body.geometry.curve(chord).line, chord, v[0], v[1], low, high),
            .{ .start = v[1], .end = v[0], .curve = spline, .t0 = 0, .t1 = 1, .forward = back },
        };
        const plane = try b.plane(geometry.Frame.world, &.{});
        var profile = try b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ -3, -3 }, .max = .{ 3, 3 } } }}, .sheet);
        defer profile.deinit();
        var solid = if (turned) try sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, 1, .{}, &diag) else try sweep.extrude(talloc.allocator(), &profile, .{ 0, 0, 2 * way }, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        const volume = (try mass.mass(&solid, .{}, &diag)).volume;
        try testing.expect(volume > 0);
        if (at != 0.5) continue;
        const kept = &volumes[@intFromBool(turned)];
        if (kept.*) |other| try testing.expectApproxEqRel(other, volume, 1e-9) else kept.* = volume;
    };
}

test "extrude: a spline that turns back and on again between two samples of its span is swept, its edges on their own side (find qq: refused edge_off_surface)" {
    const knots = [_]f64{ 0, 0, 0, 0, 1, 1, 1, 1 };
    for (FOLD_BACK) |at| for (FOLD_REACH) |reach| for ([_]bool{ false, true }) |back| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("turned back at {d}, reach {d}, back {}: {f}\n", .{ at, reach, back, diag });
        // x' = reach (t - at) (t - at - FOLD_AFTER), y = t, by their Bernstein coefficients
        const on = at + FOLD_AFTER;
        var points: [4]vec.Vec4 = undefined;
        for (&points, [_]f64{ 0, 1.0 / 3.0, 2.0 / 3.0, 1 }, [_]f64{ 0, 0, 1.0 / 3.0, 1 }, [_]f64{ 0, 0, 0, 1 }) |*q, first, second, third| {
            q.* = .{ reach * (third / 3 - (at + on) * second / 2 + at * on * first), first, 0, 1 };
        }
        const low = vec.project4(points[0]);
        const high = vec.project4(points[3]);
        const left = -reach;
        if (back) std.mem.reverse(vec.Vec4, &points);
        var b = try primitives.Builder.init(talloc.allocator(), tol, .sheet, &diag);
        defer b.deinit();
        const v = [4]types.VertexIndex{ try b.vertex(low), try b.vertex(high), try b.vertex(.{ left, high[1], 0 }), try b.vertex(.{ left, low[1], 0 }) };
        const spline = try b.body.geometry.addNurbsCurve(talloc.allocator(), .{ .degree = 3, .knots = &knots, .points = &points });
        const first: sew.EdgeSpec = .{ .start = v[0], .end = v[1], .curve = spline, .t0 = 0, .t1 = 1, .forward = !back };
        const edges = [_]sew.EdgeSpec{ first, try b.straight(v[1], v[2]), try b.straight(v[2], v[3]), try b.straight(v[3], v[0]) };
        var profile = try b.finish(&.{.{ .surface = try b.plane(geometry.Frame.world, &.{}), .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ left, 0 }, .max = .{ reach, 1 } } }}, .sheet);
        defer profile.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &profile, .{ 0, 0, 2 }, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
    };
}

fn lineEdge(line: curves.Line, ref: geometry.CurveRef, start: types.VertexIndex, end: types.VertexIndex, p: Vec3, q: Vec3) sew.EdgeSpec {
    const t = line.project(p);
    const u = line.project(q);
    return .{ .start = start, .end = end, .curve = ref, .t0 = @min(t, u), .t1 = @max(t, u), .forward = t < u };
}

test "revolve: a rod's end domed or dished about a centre part of the zone beside the axis is made however large the sphere and however near the pole, in every placement (its centre on the axis was divided by the arc's rise, less than the rounding of a place: refused edge_coedge_count or gap_too_large turned one way)" {
    const transform = @import("transform.zig").transform;
    const Edge = primitives.OutlineEdge;
    for (ROD_SPHERES) |r| for (ROD_RADII) |wide| for (ROD_CENTRES) |centre| for (ROD_ENDS) |end| for ([_]f64{ 1, -1 }) |dome| {
        const rod = wide * tol.zone;
        // Past the sphere, or an arc shorter than any edge
        if (rod > 0.9 * r or wide - end < 2.05) continue;
        const c = centre * tol.zone;
        const inner = end * tol.zone;
        // How far each end of the arc lies from the rod's far end, a rod's radius or more off
        const long = @max(100 * tol.zone, 2 * rod);
        const rise = struct {
            fn of(x: f64, radius: f64) f64 {
                return x * x / (radius + @sqrt((radius - x) * (radius + x)));
            }
        }.of;
        const top: vec.Vec2 = .{ inner, -dome * rise(inner - c, r) };
        const side: vec.Vec2 = .{ rod, -dome * rise(rod - c, r) };
        const arc: primitives.OutlineArc = .{ .c = .{ c, -dome * r }, .r = r, .ccw = dome > 0 };
        var sphere: ?f64 = null;
        for (test_moves.MOVES) |move| {
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            errdefer std.debug.print("sphere {d}, rod {d}, centre {d}, end {d}, dome {d}, {s}: {f}\n", .{ r, wide, centre, end, dome, move.name, diag });
            var drawn = try primitives.outlines(talloc.allocator(), tol, &.{&[_]Edge{
                .{ .a = side, .b = top, .arc = arc },
                .{ .a = top, .b = .{ inner, -long } },
                .{ .a = .{ inner, -long }, .b = .{ rod, -long } },
                .{ .a = .{ rod, -long }, .b = side },
            }}, &diag);
            defer drawn.deinit();
            var profile = try transform(talloc.allocator(), &drawn, &move.affine, .{}, &diag);
            defer profile.deinit();
            for (LEVEL_TURNS) |angle| {
                var solid = try sweep.revolve(talloc.allocator(), &profile, move.affine.point(vec.ZERO3), vec.scale(move.affine.vector(vec.Y3), if (move.mirrored) -1 else 1), angle, .{}, &diag);
                defer solid.deinit();
                // The one sphere wherever the profile lies, not as its places round there
                const radius = solid.geometry.spheres.items[0].r;
                try testing.expectApproxEqRel(sphere orelse radius, radius, 1e-3);
                sphere = radius;
                const measured = try mass.mass(&solid, .{}, &diag);
                // The rod to the arc's mean height, r² falling as the height over the radius
                const want = @abs(angle) * rod * rod / 2 * (long - dome * rod * rod / (4 * r));
                try testing.expectApproxEqAbs(want, measured.volume, measured.area * tol.zone + want * (rod / r) * (rod / r));
            }
        }
    };
}

test "revolve: an arc about a centre part of the zone beside the axis, an end of it kept by the sheet part of the zone off its circle, sweeps the sphere through both its ends" {
    const Edge = primitives.OutlineEdge;
    for (test_moves.MOVES) |move| for ([_]f64{ 0.4, -0.4 }) |centre| for ([_]f64{ 0.4, -0.4 }) |beside| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{s}, centre {d}, end off {d}: {f}\n", .{ move.name, centre, beside, diag });
        const c = centre * tol.zone;
        // Between the pole and halfway to the equator, where the rise is read off the circle
        const low: vec.Vec2 = .{ c + 2 * @sin(1.0), 2 * @cos(1.0) };
        const high: vec.Vec2 = .{ c + (2 + beside * tol.zone) * @sin(0.3), (2 + beside * tol.zone) * @cos(0.3) };
        var drawn = try primitives.outlines(talloc.allocator(), tol, &.{&[_]Edge{
            .{ .a = low, .b = high, .arc = .{ .c = .{ c, 0 }, .r = 2, .ccw = true } },
            .{ .a = high, .b = .{ 0, high[1] } },
            .{ .a = .{ 0, high[1] }, .b = .{ 0, low[1] } },
            .{ .a = .{ 0, low[1] }, .b = low },
        }}, &diag);
        defer drawn.deinit();
        var profile = try @import("transform.zig").transform(talloc.allocator(), &drawn, &move.affine, .{}, &diag);
        defer profile.deinit();
        for (LEVEL_TURNS) |angle| {
            var solid = try sweep.revolve(talloc.allocator(), &profile, move.affine.point(vec.ZERO3), vec.scale(move.affine.vector(vec.Y3), if (move.mirrored) -1 else 1), angle, .{}, &diag);
            defer solid.deinit();
            try expectOnFaces(&solid);
        }
    };
}

test "revolve: an ellipse's or a spline's arc ending part of the zone beside the axis ends at its vertex put on it (splines refused vertex_off_curve since the checker holds an edge's ends to its vertices)" {
    // A spline at its own end, one weighted 3 throughout, one that runs on to the axis, its edge
    // ending inside it, and one that runs on half as far
    const Kind = enum { ellipse, spline, weighted_spline, longer_spline, trimmed_spline };
    for (std.enums.values(Kind)) |kind| for (POLE_SHORT) |zones| for ([_]f64{ 1, 4, 2 * std.math.pi }) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{t}, {d} zones, turned {d}: {f}\n", .{ kind, zones, angle, diag });
        // A quarter, its far end that short of the pole on the axis
        const spline = kind != .ellipse;
        const reach: f64 = if (spline) 1 else 1.5;
        const to = std.math.pi / 2.0 - zones * tol.zone / reach;
        const circle = try nurbs.circleArc(talloc.allocator(), vec.ZERO3, vec.X3, vec.Y3, 1, 0, switch (kind) {
            .longer_spline => std.math.pi / 2.0,
            .trimmed_spline => (to + std.math.pi / 2.0) / 2,
            else => to,
        });
        if (kind == .weighted_spline) for (circle.points) |*q| {
            q.* = @as(vec.Vec4, .{ 3 * q[0], 3 * q[1], 3 * q[2], 3 * q[3] });
        };
        defer talloc.allocator().free(circle.knots);
        defer talloc.allocator().free(circle.points);
        const curve: curves.Curve = if (spline) .{ .nurbs = .{ .degree = circle.degree, .knots = circle.knots, .points = circle.points } } else .{ .ellipse = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .a = reach, .b = 0.8 } };
        const range: [2]f64 = switch (kind) {
            .ellipse => .{ 0, to },
            .spline, .weighted_spline => .{ curve.domain().t0, curve.domain().t1 },
            .longer_spline, .trimmed_spline => .{ curve.domain().t0, curve.project(.{ @cos(to), @sin(to), 0 }, tol.approx, geometry.PROJECT_STEPS) },
        };
        var profile = try arcSheet(curve, range[0], range[1], &.{vec.ZERO3}, &diag);
        defer profile.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        const want = angle * reach * reach * @as(f64, if (spline) 1 else 0.8) / 3;
        // A spline's last control point, its end, goes with the vertex, and the curve near it
        const near: f64 = if (spline and kind != .longer_spline) zones * tol.zone else 1e-9;
        try testing.expectApproxEqRel(want, (try mass.mass(&solid, .{}, &diag)).volume, near);
    };
}

test "revolve: an ellipse or a spline whose first point is on the axis, or an ellipse's part past its middle, is turned in every frame (find pa: a place on the surface was sought in the half-plane of its generator's first point, any at all where that is on the axis, and most frames refused edge_off_surface)" {
    const allocator = talloc.allocator();
    const Kind = enum { half, lens, spline };
    const pi = std.math.pi;
    const centre: f64 = -0.4;
    for (std.enums.values(Kind)) |kind| for (test_moves.MOVES) |move| for ([_]f64{ 1, -4, 2 * pi }) |angle| {
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        errdefer std.debug.print("{t}, {s}, turned {d}: {f}\n", .{ kind, move.name, angle, diag });
        // Half an ellipse from pole to pole, about its long axis and its parameter 0 at a pole;
        // the part of one past the axis that is less than half; the lower quarter of a circle
        const quarter = try nurbs.circleArc(allocator, vec.ZERO3, vec.X3, vec.Y3, 1, -pi / 2.0, 0);
        defer allocator.free(quarter.knots);
        defer allocator.free(quarter.points);
        const across = std.math.acos(@as(f64, -centre));
        var profile = switch (kind) {
            .half => try arcSheet(.{ .ellipse = .{ .c = vec.ZERO3, .x = vec.Y3, .y = vec.neg(vec.X3), .a = 1.5, .b = 0.8 } }, pi, 2 * pi, &.{}, &diag),
            .lens => try arcSheet(.{ .ellipse = .{ .c = .{ centre, 0, 0 }, .x = vec.neg(vec.X3), .y = vec.neg(vec.Y3), .a = 1, .b = 0.6 } }, pi - across, pi + across, &.{}, &diag),
            .spline => try arcSheet(.{ .nurbs = .{ .degree = quarter.degree, .knots = quarter.knots, .points = quarter.points } }, quarter.knots[0], quarter.knots[quarter.knots.len - 1], &.{vec.ZERO3}, &diag),
        };
        defer profile.deinit();
        var placed = try @import("transform.zig").transform(allocator, &profile, &move.affine, .{}, &diag);
        defer placed.deinit();
        // Mirrored, the profile lies on the axis's other side
        const axis = vec.scale(vec.Y3, if (move.mirrored) -1 else 1);
        var solid = try sweep.revolve(allocator, &placed, move.affine.point(vec.ZERO3), move.affine.vector(axis), angle, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        // Half the integral of the radius squared along the axis, a radian
        const top = @sqrt(1 - centre * centre);
        const each: f64 = switch (kind) {
            .half => 2.0 / 3.0 * 1.5 * 0.8 * 0.8,
            // x = centre + √(1 − s²) for y = 0.6 s, s from −top to top
            .lens => 0.6 * (centre * centre * top + top - top * top * top / 3 + centre * (top * @sqrt(1 - top * top) + std.math.asin(top))),
            .spline => 1.0 / 3.0,
        };
        try testing.expectApproxEqRel(@abs(angle) * each, (try mass.mass(&solid, .{}, &diag)).volume, 1e-8);
    };
}

test "revolve: a rod a few zones thick, its end domed or dished, is turned about a half turn, near one and far from it, in every frame (find ps: its caps, each within reach of the other's plane, were not read there, not_implemented in some frames and made in others, by which an arc's end lay a rounding past the reach)" {
    const allocator = talloc.allocator();
    for ([_]f64{ 3, 4, 8 }) |zones| for ([_]f64{ 2, 1e3 }) |r| for ([_]f64{ 1, -1 }) |up| for ([_]f64{ 2.6, 3, 3.1415, -4 }) |angle| for (test_moves.MOVES) |move| {
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        errdefer std.debug.print("{d} zones thick, dome of radius {d}, way {d}, turned {d}, {s}: {f}\n", .{ zones, r, up, angle, move.name, diag });
        const x = zones * tol.zone;
        const centre: vec.Vec2 = .{ 0, 1 - up * r };
        const rim: vec.Vec2 = .{ x, centre[1] + up * @sqrt(r * r - x * x) };
        const outline = [_]primitives.OutlineEdge{ .{ .a = .{ 0, 0 }, .b = .{ x, 0 } }, .{ .a = .{ x, 0 }, .b = rim }, .{ .a = rim, .b = .{ 0, 1 }, .arc = .{ .c = centre, .r = r, .ccw = up > 0 } }, .{ .a = .{ 0, 1 }, .b = .{ 0, 0 } } };
        var profile = try primitives.outlines(allocator, tol, &.{&outline}, &diag);
        defer profile.deinit();
        var placed = try @import("transform.zig").transform(allocator, &profile, &move.affine, .{}, &diag);
        defer placed.deinit();
        const axis = vec.scale(vec.Y3, if (move.mirrored) -1 else 1);
        var solid = try sweep.revolve(allocator, &placed, move.affine.point(vec.ZERO3), move.affine.vector(axis), angle, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        try @import("../query/overlap.zig").check(allocator, &solid, .{}, &diag);
        // The dome's own rise over so narrow a rod is nothing beside its height, and a turn 1e-4
        // short of the half has both its caps on the plane between theirs
        try testing.expectApproxEqRel(@abs(angle) / 2 * x * x, (try mass.mass(&solid, .{}, &diag)).volume, 1e-4);
    };
}

test "extrude and revolve: a profile's spline is swept whole however many spans it has (253 and more overflowed a counter of the degree's type, 500 were refused edge_off_surface, a point of the spline not finding its place on it)" {
    const mat = @import("../math/mat.zig");
    const test_bodies = @import("test_bodies.zig");
    const turn: f64 = 1;
    for ([_]usize{ 252, 253, 300, 500 }) |spans| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var profile = try test_bodies.longSplineSheet(talloc.allocator(), tol, spans, &diag);
        defer profile.deinit();
        const drawn = profile.geometry.curve(.of(.nurbs, 0));
        const up: mat.Affine = .translate(.{ 0, 0, 2 });
        const about: mat.Affine = .rotate(vec.Y3, turn);
        for ([_]mat.Affine{ up, about }, 0..) |far, k| {
            var solid = if (k == 0) try sweep.extrude(talloc.allocator(), &profile, .{ 0, 0, 2 }, .{}, &diag) else try sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, turn, .{}, &diag);
            defer solid.deinit();
            try expectValid(&solid);
            // The spline and its copy at the far cap, as drawn in the middle of every span
            try testing.expectEqual(2, solid.geometry.nurbs_curves.items.len);
            for ([_]mat.Affine{ .identity, far }, 0..) |map, i| for (0..spans) |span| {
                const t = @as(f64, @floatFromInt(span)) + 0.5;
                try expectVec(map.point(drawn.eval(t)), solid.geometry.curve(.of(.nurbs, i)).eval(t), 1e-12);
            };
        }
    }
}

test "revolve: a cubic whose last leg is short and level ends at its pole (its projection ran away from its end, refused edge_off_surface)" {
    for ([_]f64{ 1, 4.6, 74 }) |size| for ([_]f64{ 0.01, 1, 100, 1e4 }) |leg| for ([_]f64{ -0.95, 0, 0.95 }) |short| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const x = short * tol.zone;
        const points = [_]vec.Vec4{ .{ size, 0, 0, 1 }, .{ 1.3 * size, size / 2, 0, 1 }, .{ x + leg * tol.zone, size, 0, 1 }, .{ x, size, 0, 1 } };
        var profile = try arcSheet(.{ .nurbs = .{ .degree = 3, .knots = &.{ 0, 0, 0, 0, 1, 1, 1, 1 }, .points = &points } }, 0, 1, &.{vec.ZERO3}, &diag);
        defer profile.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, geometry.TWO_PI, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
    };
}

/// How many surface records of each kind a turned profile has, a partial turn's caps not among
/// its planes.
const SideKinds = struct { planes: usize = 0, cylinders: usize = 0, cones: usize = 0 };

/// The straight outlines `loops`, drawn about the y axis, turned in every frame, fully and
/// partway: valid, every edge on the two faces it bounds (`expectOnFaces`), the sides' records as
/// `kinds` says, and the volume the drawn outlines' (Pappus) within the zone over its faces.
fn expectLevelSides(drawn: Tolerance, loops: []const []const vec.Vec2, kinds: SideKinds) !void {
    var volume: f64 = 0;
    var edges: [2][8]primitives.OutlineEdge = undefined;
    var contours: [2][]const primitives.OutlineEdge = undefined;
    for (loops, 0..) |loop, k| {
        volume += radianVolume(loop);
        for (loop, 0..) |a, i| edges[k][i] = .{ .a = a, .b = loop[(i + 1) % loop.len] };
        contours[k] = edges[k][0..loop.len];
    }
    try expectLevelOutlines(drawn, contours[0..loops.len], kinds, volume);
}

/// The sheet of `contours`, drawn at `drawn` and turned at the tests' tolerance: drawn at that
/// one, a corner within the zone of the line past it is no vertex, and two outlines' sides
/// within it are on one line's record.
fn levelSheet(drawn: Tolerance, contours: []const []const primitives.OutlineEdge, diag: *Diagnostics) !Body {
    var sheet = try primitives.outlines(talloc.allocator(), drawn, contours, diag);
    sheet.tol = tol;
    return sheet;
}

/// `expectLevelSides` for outlines of lines and arcs; `volume` a radian, null unasked.
fn expectLevelOutlines(drawn: Tolerance, contours: []const []const primitives.OutlineEdge, kinds: SideKinds, volume: ?f64) !void {
    for (LEVEL_TURNS) |angle| for (0..OFF_AXIS_FRAMES) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("angle {d}, frame {d}: {f}\n", .{ angle, k, diag });
        var profile = try levelSheet(drawn, contours, &diag);
        defer profile.deinit();
        var solid = try revolvedInFrame(&profile, k, angle, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        try expectOnFaces(&solid);
        const caps: usize = if (angle < 6) 2 else 0;
        try testing.expectEqual(kinds, SideKinds{ .planes = solid.geometry.planes.items.len - caps, .cylinders = solid.geometry.cylinders.items.len, .cones = solid.geometry.cones.items.len });
        const m = try mass.mass(&solid, .{}, &diag);
        if (volume) |v| try testing.expectApproxEqAbs(v * angle, m.volume, m.area * tol.zone);
    };
}

/// Every edge of `body` lies on both the faces it bounds, to the rounding at the largest
/// coordinate the tolerance takes.
fn expectOnFaces(body: *const Body) !void {
    const traverse = @import("../topology/traverse.zig");
    const g = &body.geometry;
    for (body.edges.items, 0..) |e, i| {
        if (e.flags.tombstone or e.flags.degenerate) continue;
        for (traverse.coedgesOfEdge(body, .of(i))) |c| {
            if (c == .none) continue;
            const coedge = body.coedge(c);
            const surface = g.surface(body.face(body.loop(coedge.loop).face).surface);
            for ([_]f64{ e.t0, (e.t0 + e.t1) / 2, e.t1 }) |t| {
                const p = g.curve(e.curve).eval(t);
                const uv = if (coedge.pcurve.isNone()) surface.project(p, tol.approx, geometry.PROJECT_STEPS) else g.pcurve(coedge.pcurve).eval(t);
                try testing.expect(vec.distance(surface.eval(uv[0], uv[1]), p) <= canonical.largestBand(tol));
            }
        }
    }
}

test "revolve: a generator on the line of another outline's part of the zone beside it is named by the checker, across the axis, along it and oblique (finds pl and oz put back: the line they shared was recorded as said)" {
    const E = primitives.OutlineEdge;
    // Under the approximation tolerance, past which a pcurve off its edge is named instead
    const d = 0.4 * tol.zone;
    // The first outline's corners, the second's far from it but for one line both have within the
    // zone: across the axis, along it, and oblique to it
    const cases = [_][2][4]vec.Vec2{
        .{ .{ .{ 2, 0 }, .{ 3, 0 }, .{ 3, 1 }, .{ 2, 1 } }, .{ .{ 4, d }, .{ 5, d }, .{ 5, 2 }, .{ 4, 2 } } },
        .{ .{ .{ 2, 0 }, .{ 3, 0 }, .{ 3, 1 }, .{ 2, 1 } }, .{ .{ 2 + d, 3 }, .{ 4, 3 }, .{ 4, 4 }, .{ 2 + d, 4 } } },
        .{ .{ .{ 4, 0 }, .{ 6, 0 }, .{ 6, 1 }, .{ 3.5, 1 } }, .{ .{ 3 + d, 2 }, .{ 5, 2 }, .{ 5, 3 }, .{ 2.5 + d, 3 } } },
    };
    for (cases, 0..) |outlines, which| for (LEVEL_TURNS) |angle| {
        errdefer std.debug.print("case {d}, turned {d}\n", .{ which, angle });
        // Whole rings on a plane have no line across them
        if (which == 0 and angle == 2 * std.math.pi) continue;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var edges: [2][4]E = undefined;
        for (outlines, &edges) |outline, *es| for (es, 0..) |*e, i| {
            e.* = .{ .a = outline[i], .b = outline[(i + 1) % 4] };
        };
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ &edges[0], &edges[1] }, &diag);
        defer sheet.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        // Each edge on another's line within the zone put on that line, its record as made
        const g = &solid.geometry;
        const made = g.lines.items.len;
        var moved: usize = 0;
        for (solid.edges.items) |*e| {
            if (e.flags.tombstone or e.curve.kind != .line) continue;
            const own = g.curve(e.curve).line;
            const ends = [2]Vec3{ solid.point(e.start), solid.point(e.end) };
            for (0..made) |k| {
                var l = g.lines.items[k];
                const off = @max(canonical.lineOffset(l, ends[0]), canonical.lineOffset(l, ends[1]));
                if (k == e.curve.index or off > tol.zone or off < 0.1 * tol.zone) continue;
                // Its parameter the edge's own line's, which its pcurves run by
                if (vec.dot(l.d, own.d) < 0) l.d = vec.neg(l.d);
                l.o = l.eval(l.project(own.o));
                e.curve = try g.addLine(talloc.allocator(), l);
                e.t0 = l.project(ends[0]);
                e.t1 = l.project(ends[1]);
                try testing.expectEqual(0, e.off_face);
                moved += 1;
                break;
            }
        }
        errdefer std.debug.print("{d} edges moved\n", .{moved});
        try testing.expect(moved > 0);
        var report = try @import("../topology/check.zig").run(talloc.allocator(), &solid, .geometric);
        defer report.deinit(talloc.allocator());
        var named = false;
        errdefer for (report.findings.items) |f| std.debug.print("{f}\n", .{f});
        for (report.findings.items) |f| named = named or f.code == .edge_off_surface;
        try testing.expect(named);
    };
}

test "revolve: lines level with the axis or across it within the zone are a run on one value, each rim on its cylinder or plane; a run past the zone from end to end is cones through its own rims, at it refused (find oz: the rims kept their own places, up to half the zone off the face)" {
    const Code = @import("../diagnostics.zig").Code;
    const z = tol.zone;
    // One side leaning, in or out, up to all but the zone
    for ([_]f64{ -0.99, -0.5, 0.01, 0.5, 0.99 }) |lean| {
        try expectLevelSides(level_fine, &.{&.{ .{ 10, 0 }, .{ 11, 0 }, .{ 11 + lean * z, 1 }, .{ 10, 1 } }}, .{ .planes = 2, .cylinders = 2 });
        try expectLevelSides(level_fine, &.{&.{ .{ 10, 0 }, .{ 11, lean * z }, .{ 11, 1 }, .{ 10, 1 } }}, .{ .planes = 2, .cylinders = 2 });
    }
    // A corner in the middle of a side, off its line: one cylinder, one plane
    try expectLevelSides(level_fine, &.{&.{ .{ 10, 0 }, .{ 11, 0 }, .{ 11 + 0.7 * z, 0.5 }, .{ 11, 1 }, .{ 10, 1 } }}, .{ .planes = 2, .cylinders = 2 });
    try expectLevelSides(level_fine, &.{&.{ .{ 10, 0 }, .{ 10.5, 0.7 * z }, .{ 11, 0 }, .{ 11, 1 }, .{ 10, 1 } }}, .{ .planes = 2, .cylinders = 2 });
    // Two lines each within the zone, past it together
    try expectLevelSides(level_fine, &.{&.{ .{ 10, 0 }, .{ 11, 0 }, .{ 11 + 0.95 * z, 0.1 }, .{ 11 + 1.1 * z, 1 }, .{ 10, 1 } }}, .{ .planes = 2, .cylinders = 1, .cones = 2 });
    try expectLevelSides(level_fine, &.{&.{ .{ 10, 0 }, .{ 10.1, 0.95 * z }, .{ 11, 1.1 * z }, .{ 11, 1 }, .{ 10, 1 } }}, .{ .planes = 1, .cylinders = 2, .cones = 2 });
    // The zone together, to rounding
    for ([_][5]vec.Vec2{
        .{ .{ 10, 0 }, .{ 11, 0 }, .{ 11 + 0.95 * z, 0.1 }, .{ 11 + z, 1 }, .{ 10, 1 } },
        .{ .{ 10, 0 }, .{ 10.1, 0.95 * z }, .{ 11, z }, .{ 11, 1 }, .{ 10, 1 } },
    }) |points| for (0..OFF_AXIS_FRAMES) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var edges: [points.len]primitives.OutlineEdge = undefined;
        for (&edges, points, 0..) |*e, a, i| e.* = .{ .a = a, .b = points[(i + 1) % points.len] };
        var profile = try levelSheet(level_fine, &.{&edges}, &diag);
        defer profile.deinit();
        try testing.expectEqual(points.len, profile.vertices.items.len);
        try testing.expectError(error.Degenerate, revolvedInFrame(&profile, k, 2, &diag));
        try testing.expectEqual(Code.at_tolerance, diag.first().?.code);
    };
}

test "revolve: a line's end that ends an arc gives its run the value, and between two such ends apart by part of the zone, or the zone, a line sweeps the cone through both (find oz)" {
    const E = primitives.OutlineEdge;
    const z = tol.zone;
    // An arch: its legs' tops end the half circle, one foot free and part of the zone off
    const arch: primitives.OutlineArc = .{ .c = .{ 10.5, 1 }, .r = 0.5, .ccw = true };
    for ([_]f64{ -0.9, 0.5, 0.9 }) |off| {
        const outline = [_]E{ .{ .a = .{ 10, 0 }, .b = .{ 11 + off * z, 0 } }, .{ .a = .{ 11 + off * z, 0 }, .b = .{ 11, 1 } }, .{ .a = .{ 11, 1 }, .b = .{ 10, 1 }, .arc = arch }, .{ .a = .{ 10, 1 }, .b = .{ 10, 0 } } };
        try expectLevelOutlines(level_fine, &.{&outline}, .{ .planes = 1, .cylinders = 2 }, null);
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var profile = try levelSheet(level_fine, &.{&outline}, &diag);
        defer profile.deinit();
        var solid = try revolvedInFrame(&profile, 0, 2, &diag);
        defer solid.deinit();
        var outer: f64 = 0;
        for (solid.geometry.cylinders.items) |c| outer = @max(outer, c.r);
        try testing.expectApproxEqAbs(11, outer, 1e-12);
    }
    // A stadium whose upper half circle stands part of the zone out from the lower one
    const under: primitives.OutlineArc = .{ .c = .{ 10.5, 0 }, .r = 0.5, .ccw = true };
    for ([_]f64{ 0.5, 1 }) |off| {
        const d = off * z;
        const over: primitives.OutlineArc = .{ .c = .{ 10.5 + d, 1 }, .r = 0.5, .ccw = true };
        const outline = [_]E{ .{ .a = .{ 10, 0 }, .b = .{ 11, 0 }, .arc = under }, .{ .a = .{ 11, 0 }, .b = .{ 11 + d, 1 } }, .{ .a = .{ 11 + d, 1 }, .b = .{ 10 + d, 1 }, .arc = over }, .{ .a = .{ 10 + d, 1 }, .b = .{ 10, 0 } } };
        try expectLevelOutlines(level_fine, &.{&outline}, .{ .cones = 2 }, null);
        // Lying: two cones all but flat, each with its generator's copy across the axis on
        // all but one line with it
        const left: primitives.OutlineArc = .{ .c = .{ 10.5, 0 }, .r = 0.5, .ccw = true };
        const right: primitives.OutlineArc = .{ .c = .{ 12, d }, .r = 0.5, .ccw = true };
        const lying = [_]E{ .{ .a = .{ 10.5, 0.5 }, .b = .{ 10.5, -0.5 }, .arc = left }, .{ .a = .{ 10.5, -0.5 }, .b = .{ 12, d - 0.5 } }, .{ .a = .{ 12, d - 0.5 }, .b = .{ 12, d + 0.5 }, .arc = right }, .{ .a = .{ 12, d + 0.5 }, .b = .{ 10.5, 0.5 } } };
        try expectLevelOutlines(level_fine, &.{&lying}, .{ .cones = 2 }, null);
    }
}

test "revolve: the ends of arcs keep their places to rounding, and a corner between two of them takes theirs only where they are one (find oz)" {
    // A stadium with a corner in the middle of its outer side, its upper half circle out by
    // rounding, and by part of the zone
    const E = primitives.OutlineEdge;
    const z = tol.zone;
    const corner = 11 + 0.5 * z;
    const under: primitives.OutlineArc = .{ .c = .{ 10.5, 0 }, .r = 0.5, .ccw = true };
    for ([_]f64{ 1e-3, 0.6 * check.offUnrecorded(tol) / z, 0.4 }) |off| {
        const d = off * z;
        const over: primitives.OutlineArc = .{ .c = .{ 10.5 + d, 1 }, .r = 0.5, .ccw = true };
        const outline = [_]E{ .{ .a = .{ 10, 0 }, .b = .{ 11, 0 }, .arc = under }, .{ .a = .{ 11, 0 }, .b = .{ corner, 0.5 } }, .{ .a = .{ corner, 0.5 }, .b = .{ 11 + d, 1 } }, .{ .a = .{ 11 + d, 1 }, .b = .{ 10 + d, 1 }, .arc = over }, .{ .a = .{ 10 + d, 1 }, .b = .{ 10, 0 } } };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var profile = try levelSheet(level_fine, &.{&outline}, &diag);
        defer profile.deinit();
        var solid = try revolvedInFrame(&profile, 0, 2, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        const between = if (off < 0.1) 11 + d / 2 else corner;
        for ([_]f64{ 10, 10 + d, 11, 11 + d, between }) |radius| {
            var nearest: f64 = std.math.inf(f64);
            for (solid.vertices.items) |v| {
                const p = solid.geometry.point(v.point);
                const axis = offAxisFrame(0).map.vector(vec.Y3);
                nearest = @min(nearest, @abs(vec.length(vec.cross(p, axis)) - radius));
            }
            try testing.expectApproxEqAbs(0, nearest, 1e-12);
        }
    }
}

test "revolve: two squares joined at a corner, their level sides one run gone along both ways, share its lines and are sound (find oz)" {
    const low = [_]vec.Vec2{ .{ 10, 0 }, .{ 11, 0 }, .{ 11, 1 }, .{ 10, 1 } };
    for ([_]Tolerance{ tol, level_fine }) |drawn| for ([_]f64{ 0, 0.5 }) |off| {
        const d = off * tol.zone;
        const high = [_]vec.Vec2{ .{ 11, 1 }, .{ 12, 1 + d }, .{ 12, 2 }, .{ 11 + d, 2 } };
        try expectLevelSides(drawn, &.{ &low, &high }, .{ .planes = 3, .cylinders = 3 });
    };
}

test "revolve: two outlines whose sides differ by part of the zone have surfaces of their own, on one line one (find oz: the second's rims off the first's surface)" {
    const z = tol.zone;
    // One over the other, their sides at radii `off` apart
    const low = [_]vec.Vec2{ .{ 10, 0 }, .{ 11, 0 }, .{ 11, 1 }, .{ 10, 1 } };
    // A side on a cone of one apex, `APART` radians from the next one's
    const APART = 1e-6;
    for ([_]Tolerance{ tol, level_fine }) |drawn| for ([_]f64{ 0, 0.5 }) |off| {
        const d = off * z;
        const records: usize = if (off == 0) 2 else 4;
        try expectLevelSides(drawn, &.{ &low, &.{ .{ 10 + d, 2 }, .{ 11 + d, 2 }, .{ 11 + d, 3 }, .{ 10 + d, 3 } } }, .{ .planes = 4, .cylinders = records });
        // One about the other, their sides across the axis `off` apart
        try expectLevelSides(drawn, &.{ &low, &.{ .{ 12, d }, .{ 13, d }, .{ 13, 1 + d }, .{ 12, 1 + d } } }, .{ .planes = records, .cylinders = 4 });
    };
    const slope = [2]vec.Vec2{ .{ @sin(0.7), @cos(0.7) }, .{ @sin(0.7 + APART), @cos(0.7 + APART) } };
    const near: [4]vec.Vec2 = .{ .{ 100 * slope[0][0], 100 * slope[0][1] }, .{ 102 * slope[0][0], 102 * slope[0][1] }, .{ 102 * slope[0][0], 102 * slope[0][1] + 1 }, .{ 100 * slope[0][0], 100 * slope[0][1] + 1 } };
    const far: [4]vec.Vec2 = .{ .{ 105 * slope[1][0], 105 * slope[1][1] }, .{ 107 * slope[1][0], 107 * slope[1][1] }, .{ 107 * slope[1][0], 107 * slope[1][1] + 1 }, .{ 105 * slope[1][0], 105 * slope[1][1] + 1 } };
    for ([_]Tolerance{ tol, level_fine }) |drawn| try expectLevelSides(drawn, &.{ &near, &far }, .{ .cylinders = 4, .cones = 4 });
}

test "revolve: a cone all but upright, its apex past the largest coordinate, and one all but flat have their rims on them (find oz: too_large_for_tolerance; the radius read off the height)" {
    const z = tol.zone;
    try expectLevelSides(level_fine, &.{&.{ .{ 1e4, 0 }, .{ 1e4 + 1, 0 }, .{ 1e4 + 1 + 3 * z, 0.1 }, .{ 1e4, 0.1 } }}, .{ .planes = 2, .cylinders = 1, .cones = 1 });
    try expectLevelSides(level_fine, &.{&.{ .{ 10, 0 }, .{ 1e4, 1.5 * z }, .{ 1e4, 1 }, .{ 10, 1 } }}, .{ .planes = 1, .cylinders = 2, .cones = 1 });
}

test "revolve: lines across the axis of two outlines part of the zone apart along it lie each on its own planes (find pl: one line for both, up to half the zone off a plane, by the rounding of how they lay)" {
    const z = tol.zone;
    for ([_]f64{ 0.2, 0.5, 0.9 }) |off| for ([_]f64{ 1e-2, 1, 100 }) |width| {
        const d = off * z;
        const h = width / 10;
        const r = 20 * width;
        const inner = [_]vec.Vec2{ .{ r, 0 }, .{ r + width, 0 }, .{ r + width, h }, .{ r, h } };
        const outer = [_]vec.Vec2{ .{ r + 2 * width, d }, .{ r + 3 * width, d }, .{ r + 3 * width, h + d }, .{ r + 2 * width, h + d } };
        try expectLevelSides(level_fine, &.{ &inner, &outer }, .{ .planes = 4, .cylinders = 4 });
    };
}

test "extrude: two outlines on circles part of the zone apart have a cylinder each, their edges on it, straight up and leaning (find pm: the second's arcs up to half the zone off the first's)" {
    const z = tol.zone;
    const E = primitives.OutlineEdge;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const half: primitives.OutlineArc = .{ .c = .{ 0, 0 }, .r = 2, .ccw = true };
    const over = [_]E{ .{ .a = .{ 2, 0 }, .b = .{ -2, 0 }, .arc = half }, .{ .a = .{ -2, 0 }, .b = .{ 2, 0 } } };
    for ([_]f64{ 0.2, 0.5, 0.9 }) |off| for (test_moves.MOVES) |move| for ([_]f64{ 0, 0.5 }) |lean| {
        errdefer std.debug.print("{d} zones apart, {s}, leaning {d}: {f}\n", .{ off, move.name, lean, diag });
        const r = 2 + off * z;
        const other: primitives.OutlineArc = .{ .c = .{ 0, 0 }, .r = r, .ccw = true };
        const under = [_]E{ .{ .a = .{ -r * @cos(0.5), -r * @sin(0.5) }, .b = .{ r * @cos(0.5), -r * @sin(0.5) }, .arc = other }, .{ .a = .{ r * @cos(0.5), -r * @sin(0.5) }, .b = .{ -r * @cos(0.5), -r * @sin(0.5) } } };
        var drawn = try levelSheet(level_fine, &.{ &over, &under }, &diag);
        defer drawn.deinit();
        var sheet = try @import("transform.zig").transform(talloc.allocator(), &drawn, &move.affine, .{}, &diag);
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, move.affine.vector(.{ lean, 0, 1 }), .{}, &diag);
        defer solid.deinit();
        try testing.expectEqual(0, try test_helpers.expectRecords(&solid));
        try expectOnFaces(&solid);
        if (lean == 0) try testing.expectEqual(2, solid.geometry.cylinders.items.len);
    };
}

/// How far off the axis, in zones, the centres of the arcs `centreArcs` puts on it lie.
const BESIDE = [_]f64{ -0.9, -0.3, 0.05, 0.5, 0.99 };

test "revolve: an arc about a centre part of the zone beside the axis sweeps a sphere about the axis its copies and rims lie on, between vertices that stay, from pole to pole, to one pole or neither (they lay up to the zone off it, nothing saying so)" {
    const z = tol.zone;
    const E = primitives.OutlineEdge;
    const Kind = enum { ball, dome, bore };
    for (BESIDE) |off| for ([_]f64{ 0.01, 1, 1000 }) |r| for ([_]Kind{ .ball, .dome, .bore }) |kind| for (LEVEL_TURNS ++ [_]f64{4}) |angle| for (HALF_FRAMES) |k| {
        errdefer std.debug.print("{t} of {d}, its centre {d} zones beside the axis, turned {d}, frame {d}\n", .{ kind, r, off, angle, k });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const x = off * z;
        // Where the circle crosses the axis, over and under its centre
        const pole = @sqrt(r * r - x * x);
        const low = vec.Vec2{ x + r * @cos(0.9), -r * @sin(0.9) };
        const high = vec.Vec2{ x + r * @cos(0.7), r * @sin(0.7) };
        const arc: primitives.OutlineArc = .{ .c = .{ x, 0 }, .r = r, .ccw = true };
        const ball = [_]E{ .{ .a = .{ 0, -pole }, .b = .{ 0, pole }, .arc = arc }, .{ .a = .{ 0, pole }, .b = .{ 0, -pole } } };
        const dome = [_]E{ .{ .a = low, .b = .{ 0, pole }, .arc = arc }, .{ .a = .{ 0, pole }, .b = .{ 0, low[1] } }, .{ .a = .{ 0, low[1] }, .b = low } };
        const bore = [_]E{ .{ .a = low, .b = high, .arc = arc }, .{ .a = high, .b = low } };
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{switch (kind) {
            .ball => &ball,
            .dome => &dome,
            .bore => &bore,
        }}, &diag);
        defer profile.deinit();
        var solid = try revolvedInFrame(&profile, k, angle, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        try expectOnFaces(&solid);
        // About the axis exactly, through the corners the profile gave it
        const frame = offAxisFrame(k).map;
        const axis = frame.vector(vec.Y3);
        const foot = frame.point(vec.ZERO3);
        for (solid.geometry.spheres.items) |s| {
            const c = vec.sub(s.frame.origin, foot);
            try testing.expect(vec.length(vec.sub(c, vec.scale(axis, vec.dot(c, axis)))) <= canonical.largestBand(tol));
            const corner = switch (kind) {
                .ball => vec.Vec2{ 0, pole },
                .dome, .bore => low,
            };
            const along = vec.dot(c, axis) * vec.dot(axis, frame.vector(vec.Y3));
            try testing.expectApproxEqAbs(s.r, std.math.hypot(corner[0], corner[1] - along), canonical.largestBand(tol));
        }
    };
}

test "revolve: a flat side level but for the rounding whose line is another outline's says both on its generators, the plane passing its rims and the line its ends" {
    const E = primitives.OutlineEdge;
    const traverse = @import("../topology/traverse.zig");
    const band = check.offUnrecorded(tol);
    // Two lying stadiums side by side, each climbing all but the rounding, the second's ends on
    // the first's line but for a share of it: how high each half circle's centre is, in roundings
    const heights = [2][2]f64{ .{ 0, 0.98 }, .{ 2.2, 3.04 } };
    var loops: [2][4]E = undefined;
    for (&loops, heights, [_]f64{ 10.5, 13.5 }) |*loop, height, x| {
        const low = height[0] * band;
        const high = height[1] * band;
        loop.* = .{
            .{ .a = .{ x, low + 0.5 }, .b = .{ x, low - 0.5 }, .arc = .{ .c = .{ x, low }, .r = 0.5, .ccw = true } },
            .{ .a = .{ x, low - 0.5 }, .b = .{ x + 1.5, high - 0.5 } },
            .{ .a = .{ x + 1.5, high - 0.5 }, .b = .{ x + 1.5, high + 0.5 }, .arc = .{ .c = .{ x + 1.5, high }, .r = 0.5, .ccw = true } },
            .{ .a = .{ x + 1.5, high + 0.5 }, .b = .{ x, low + 0.5 } },
        };
    }
    for (LEVEL_TURNS) |angle| for (0..OFF_AXIS_FRAMES) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("turned {d}, frame {d}: {f}\n", .{ angle, k, diag });
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{ &loops[0], &loops[1] }, &diag);
        defer profile.deinit();
        var solid = try revolvedInFrame(&profile, k, angle, &diag);
        defer solid.deinit();
        try testing.expectEqual(0, solid.geometry.cones.items.len);
        // A full turn's planes have no generator for an edge
        try testing.expectEqual(angle < 6, try test_helpers.expectRecords(&solid) > 0);
        for (solid.edges.items, 0..) |e, i| for (traverse.coedgesOfEdge(&solid, .of(i))) |c| {
            if (c != .none) try testing.expect(e.off_face > 0 or check.onFace(tol, check.offFace(&solid, c)));
        };
    };
}

test "revolve: a side free to move and past its share of the rounding from level is put level, not said to pass its rims" {
    for ([_]f64{ 0.3, 0.6, 0.98 }) |part| for (0..OFF_AXIS_FRAMES) |k| {
        const d = part * check.offUnrecorded(tol);
        const c = [_]vec.Vec2{ .{ 10, 0 }, .{ 11, 0 }, .{ 11 + d, 1 }, .{ 10, 1 } };
        var outline: [c.len]primitives.OutlineEdge = undefined;
        for (c, 0..) |p, i| outline[i] = .{ .a = p, .b = c[(i + 1) % c.len] };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer profile.deinit();
        var solid = try revolvedInFrame(&profile, k, 2, &diag);
        defer solid.deinit();
        const frame = offAxisFrame(k).map;
        const axis = frame.vector(vec.Y3);
        var outer: usize = 0;
        for (solid.vertices.items) |v| {
            const p = vec.sub(solid.geometry.point(v.point), frame.point(vec.ZERO3));
            const radius = vec.length(vec.cross(p, axis));
            if (radius < 10.5) continue;
            outer += 1;
            try testing.expectApproxEqAbs(11 + d / 2, radius, d / 20);
        }
        try testing.expect(outer >= 4);
    };
}

test "revolve: an arc about a centre past its share of the rounding beside the axis is drawn anew about it, its edges on the sphere to half of it, the rest a move's (held to the whole, the copies lay as far off as the checker lets pass)" {
    const E = primitives.OutlineEdge;
    const traverse = @import("../topology/traverse.zig");
    const band = check.offUnrecorded(tol);
    for ([_]f64{ 0.2, 0.3, 0.6, 0.98 }) |part| for ([_]f64{ -1, 1 }) |side| for (LEVEL_TURNS) |angle| for (HALF_FRAMES) |k| {
        errdefer std.debug.print("{d} of the rounding, turned {d}, frame {d}\n", .{ side * part, angle, k });
        const x = side * part * band;
        const arc: primitives.OutlineArc = .{ .c = .{ x, 0 }, .r = 1, .ccw = true };
        const low = vec.Vec2{ x + @cos(0.9), -@sin(0.9) };
        const high = vec.Vec2{ x + @cos(0.7), @sin(0.7) };
        const bore = [_]E{ .{ .a = low, .b = high, .arc = arc }, .{ .a = high, .b = low } };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var profile = try primitives.outlines(talloc.allocator(), tol, &.{&bore}, &diag);
        defer profile.deinit();
        var solid = try revolvedInFrame(&profile, k, angle, &diag);
        defer solid.deinit();
        try testing.expectEqual(0, try test_helpers.expectRecords(&solid));
        for (0..solid.edges.items.len) |e| for (traverse.coedgesOfEdge(&solid, .of(e))) |c| {
            if (c != .none) try testing.expect(check.onFace(tol, check.offFace(&solid, c)));
        };
    };
}

test "extrude and revolve: a corner a sheet keeps part of the zone beside its arc is recorded on the upright or the rim it sweeps" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const off = 0.4 * tol.zone;
    // The far corner that much out from the circle its arc is on
    const arc: primitives.OutlineArc = .{ .c = .{ 0, 0 }, .r = 2, .ccw = true };
    const edges = [_]primitives.OutlineEdge{ .{ .a = .{ 2, 0 }, .b = .{ 0, 2 + off }, .arc = arc }, .{ .a = .{ 0, 2 + off }, .b = .{ 0, 0 } }, .{ .a = .{ 0, 0 }, .b = .{ 2, 0 } } };
    for (test_moves.MOVES) |move| {
        errdefer std.debug.print("{s}: {f}\n", .{ move.name, diag });
        var drawn = try primitives.outlines(talloc.allocator(), tol, &.{&edges}, &diag);
        defer drawn.deinit();
        var sheet = try @import("transform.zig").transform(talloc.allocator(), &drawn, &move.affine, .{}, &diag);
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, move.affine.vector(vec.Z3), .{}, &diag);
        defer solid.deinit();
        try testing.expectEqual(1, try test_helpers.expectRecords(&solid));
        // About an axis five out, the profile on the side it turns from, fully and partway: the
        // corner's rims
        for (LEVEL_TURNS) |angle| {
            var ring = try sweep.revolve(talloc.allocator(), &sheet, move.affine.point(.{ -5, 0, 0 }), vec.scale(move.affine.vector(vec.Y3), if (move.mirrored) -1 else 1), angle, .{}, &diag);
            defer ring.deinit();
            try testing.expect(try test_helpers.expectRecords(&ring) > 0);
        }
    }
}

test "extrude and revolve: a side's line a sheet shares within the zone is recorded on what is swept from it" {
    // Two squares side by side, the second's lower side 0.6 zones over the first's: one line
    // of the sheet, up to half that off their corners
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const d = 0.6 * tol.zone;
    const E = primitives.OutlineEdge;
    const first = [_]E{ .{ .a = .{ 0, 0 }, .b = .{ 1, 0 } }, .{ .a = .{ 1, 0 }, .b = .{ 1, 1 } }, .{ .a = .{ 1, 1 }, .b = .{ 0, 1 } }, .{ .a = .{ 0, 1 }, .b = .{ 0, 0 } } };
    const second = [_]E{ .{ .a = .{ 2, d }, .b = .{ 3, d } }, .{ .a = .{ 3, d }, .b = .{ 3, 2 } }, .{ .a = .{ 3, 2 }, .b = .{ 2, 2 } }, .{ .a = .{ 2, 2 }, .b = .{ 2, d } } };
    for (test_moves.MOVES) |move| for ([_]f64{ 0, 0.5 }) |lean| {
        errdefer std.debug.print("{s}, leaning {d}: {f}\n", .{ move.name, lean, diag });
        var drawn = try primitives.outlines(talloc.allocator(), tol, &.{ &first, &second }, &diag);
        defer drawn.deinit();
        var sheet = try @import("transform.zig").transform(talloc.allocator(), &drawn, &move.affine, .{}, &diag);
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, move.affine.vector(.{ lean, lean, 1 }), .{}, &diag);
        defer solid.deinit();
        try testing.expect(try test_helpers.expectRecords(&solid) > 0);
        for (LEVEL_TURNS) |angle| {
            var ring = try sweep.revolve(talloc.allocator(), &sheet, move.affine.point(.{ -5, 0, 0 }), vec.scale(move.affine.vector(vec.Y3), if (move.mirrored) -1 else 1), angle, .{}, &diag);
            defer ring.deinit();
            _ = try test_helpers.expectRecords(&ring);
        }
    };
}

test "revolve: a neck a sheet holds is made at a coarser tolerance as long as that holds it too, and past it is refused by its corners" {
    const z = tol.zone;
    // Two squares joined at a corner by a neck 2.5 zones wide, the sides at it leaning
    const c = [_]vec.Vec2{ .{ 1 + 0.8 * z, 0 }, .{ 2, 0 }, .{ 2, 3 }, .{ 1 + 2.35 * z, 3 - 0.45 * z }, .{ 1 + 0.45 * z, 6 }, .{ 0.5, 6 }, .{ 0.5, 3 }, .{ 1 - 0.19 * z, 3 } };
    var outline: [c.len]primitives.OutlineEdge = undefined;
    for (c, 0..) |p, i| outline[i] = .{ .a = p, .b = c[(i + 1) % c.len] };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
    defer sheet.deinit();
    for ([_]f64{ 2 * std.math.pi, 1 }) |angle| {
        var solid = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, .{ 0, 1, 0 }, angle, .{}, &diag);
        solid.deinit();
        // 2.58 zones wide: over twice a zone and a quarter
        var coarse = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, .{ 0, 1, 0 }, angle, .{ .tolerance = .fromZone(1.25 * z) }, &diag);
        defer coarse.deinit();
        try expectValid(&coarse);
        try testing.expectError(error.Degenerate, sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, .{ 0, 1, 0 }, angle, .{ .tolerance = .fromZone(2 * z) }, &diag));
        try testing.expectEqual(@import("../diagnostics.zig").Code.vertices_too_close, diag.first().?.code);
        diag.clear();
    }
}

test "revolve: a neck 1.1 to 1.4 zones wide, which its two sides made level bring within the zone, is refused by its corners at the sheet's own tolerance" {
    const z = tol.zone;
    // Two squares joined at a corner by a neck, `x` across and `y` up
    for ([_]vec.Vec2{ .{ 0.79, 0.94 }, .{ 0.8, 0.8 }, .{ 0.95, 0.95 } }) |neck| for (TIED_TURNS) |angle| {
        const x = neck[0] * z;
        const y = neck[1] * z;
        const lean = 0.4 * z;
        const c = [_]vec.Vec2{ .{ 1, 1 + y }, .{ 0.5, 1 + y + lean }, .{ 0.5, 2 }, .{ 1 + x, 2 }, .{ 1 + x, 1 }, .{ 2, 1 + lean }, .{ 2, 0 }, .{ 1, 0 } };
        var outline: [c.len]primitives.OutlineEdge = undefined;
        for (c, 0..) |p, i| outline[i] = .{ .a = p, .b = c[(i + 1) % c.len] };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("neck {any}: {f}\n", .{ neck, diag });
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer sheet.deinit();
        try testing.expectError(error.Degenerate, sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, .{ 0, 1, 0 }, angle, .{}, &diag));
        try testing.expectEqual(@import("../diagnostics.zig").Code.vertices_too_close, diag.first().?.code);
    };
}

test "revolve: two outlines' corners 2.2 to 2.8 zones apart, each at the free end of a side fixed at the other, stay apart, and past the solid's least feature size once level they are put level; drawn within it they are refused (offface's third review: both under the fixed ends, 0.3 to 0.98 zones apart, refused vertices_too_close)" {
    const E = primitives.OutlineEdge;
    const z = tol.zone;
    const q = 0.1;
    // How far each corner leans out, how far apart the fixed ends' radii are, and whether the
    // sides are left cones
    for ([_]struct { lean: f64, gap: f64, oblique: ?bool }{
        // 1.3 and 1.9 zones apart
        .{ .lean = 0.5, .gap = 0.3, .oblique = null },
        .{ .lean = 0.5, .gap = 0.9, .oblique = null },
        .{ .lean = 0.95, .gap = 0.3, .oblique = true },
        .{ .lean = 0.95, .gap = 0.9, .oblique = true },
        .{ .lean = 0.95, .gap = 1.9, .oblique = true },
        .{ .lean = 0.95, .gap = 2.1, .oblique = false },
    }) |shape| for ([_]f64{ 0.05, 0.4 }) |up| for (LEVEL_TURNS) |angle| for (0..OFF_AXIS_FRAMES) |k| {
        errdefer std.debug.print("leaning {d}, {d} apart, {d} up, turned {d}, frame {d}\n", .{ shape.lean, shape.gap, up, angle, k });
        const y = 1 + up * z;
        const x = 1 + shape.gap * z;
        const a = shape.lean * z;
        const low = [_]E{
            .{ .a = .{ 0.4, 1 }, .b = .{ 0.4, 0 } },                                                      .{ .a = .{ 0.4, 0 }, .b = .{ 1 - q, 0 } },
            .{ .a = .{ 1 - q, 0 }, .b = .{ 1, q }, .arc = .{ .c = .{ 1 - q, q }, .r = q, .ccw = true } }, .{ .a = .{ 1, q }, .b = .{ 1 - a, 1 } },
            .{ .a = .{ 1 - a, 1 }, .b = .{ 0.4, 1 } },
        };
        const high = [_]E{
            .{ .a = .{ x + a, y }, .b = .{ 2, y } },     .{ .a = .{ 2, y }, .b = .{ 2, 2 } },
            .{ .a = .{ 2, 2 }, .b = .{ x + q, 2 } },     .{ .a = .{ x + q, 2 }, .b = .{ x, 2 - q }, .arc = .{ .c = .{ x + q, 2 - q }, .r = q, .ccw = true } },
            .{ .a = .{ x, 2 - q }, .b = .{ x + a, y } },
        };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{f}\n", .{diag});
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ &low, &high }, &diag);
        defer sheet.deinit();
        const oblique = shape.oblique orelse {
            try testing.expectError(error.Degenerate, revolvedInFrame(&sheet, k, angle, &diag));
            try testing.expectEqual(@import("../diagnostics.zig").Code.vertices_too_close, diag.first().?.code);
            continue;
        };
        var solid = try revolvedInFrame(&sheet, k, angle, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        try testing.expectEqual(@as(usize, if (oblique) 2 else 0), solid.geometry.cones.items.len);
    };
}

test "revolve: two rings stacked with the lower side of one leaning are refused where the gap is under a solid's least feature size once level, and are level past it, however the ends lie to it (review of m5-sweeps: left oblique, 1.9 zones at one end and 1.6 at the other were made)" {
    const z = tol.zone;
    // The gap at the rings' outer side and at their inner one, in zones, and whether it is made
    for ([_]struct { outer: f64, inner: f64, made: bool }{
        .{ .outer = 1.6, .inner = 1.6, .made = false },
        .{ .outer = 1.9, .inner = 1.6, .made = false },
        .{ .outer = 1.6, .inner = 1.95, .made = false },
        .{ .outer = 2.3, .inner = 1.6, .made = false },
        .{ .outer = 1.6, .inner = 2.38, .made = false },
        .{ .outer = 2.1, .inner = 1.85, .made = false },
        .{ .outer = 2.2, .inner = 1.9, .made = true },
        .{ .outer = 1.8, .inner = 2.4, .made = true },
        .{ .outer = 2.05, .inner = 2.05, .made = true },
        .{ .outer = 2.4, .inner = 2.1, .made = true },
        .{ .outer = 2.1, .inner = 2.4, .made = true },
    }) |gap| for (LEVEL_TURNS) |angle| for (0..OFF_AXIS_FRAMES) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} and {d} zones, turned {d}, frame {d}: {f}\n", .{ gap.outer, gap.inner, angle, k, diag });
        const low = [_]vec.Vec2{ .{ 1, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 } };
        const high = [_]vec.Vec2{ .{ 1, 1 + gap.inner * z }, .{ 2, 1 + gap.outer * z }, .{ 2, 2 }, .{ 1, 2 } };
        var edges: [2][4]primitives.OutlineEdge = undefined;
        for (&edges, [_][4]vec.Vec2{ low, high }) |*of, c| for (of, 0..) |*e, i| {
            e.* = .{ .a = c[i], .b = c[(i + 1) % 4] };
        };
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ &edges[0], &edges[1] }, &diag);
        defer sheet.deinit();
        if (!gap.made) {
            try testing.expectError(error.Degenerate, revolvedInFrame(&sheet, k, angle, &diag));
            try testing.expectEqual(@import("../diagnostics.zig").Code.below_feature_size, diag.first().?.code);
            continue;
        }
        var solid = try revolvedInFrame(&sheet, k, angle, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        try testing.expectEqual(0, solid.geometry.cones.items.len);
    };
}

/// An outline whose right side climbs from the end of a round corner at radius 1 to a corner free
/// to move, `lean` in from there at height 1.
fn leaningRight(lean: f64) [5]primitives.OutlineEdge {
    const q = 0.1;
    return .{
        .{ .a = .{ 0.4, 1 }, .b = .{ 0.4, 0 } },
        .{ .a = .{ 0.4, 0 }, .b = .{ 1 - q, 0 } },
        .{ .a = .{ 1 - q, 0 }, .b = .{ 1, q }, .arc = .{ .c = .{ 1 - q, q }, .r = q, .ccw = true } },
        .{ .a = .{ 1, q }, .b = .{ 1 - lean, 1 } },
        .{ .a = .{ 1 - lean, 1 }, .b = .{ 0.4, 1 } },
    };
}

/// An outline whose left side is an arc of radius 0.5 bulging to `crown`, 0.2 high.
fn bulgingLeft(crown: vec.Vec2) [4]primitives.OutlineEdge {
    const r = 0.5;
    const c = vec.Vec2{ crown[0] + r, crown[1] };
    const x = c[0] - r * @cos(0.2);
    const up = c[1] + r * @sin(0.2);
    const down = c[1] - r * @sin(0.2);
    return .{
        .{ .a = .{ x, up }, .b = .{ x, down }, .arc = .{ .c = c, .r = r, .ccw = true } },
        .{ .a = .{ x, down }, .b = .{ 1.6, down } },
        .{ .a = .{ 1.6, down }, .b = .{ 1.6, up } },
        .{ .a = .{ 1.6, up }, .b = .{ x, up } },
    };
}

/// The solid of `sheet` turned fully and partway, in every frame, has `cones` cones.
fn expectConesLeft(sheet: *const Body, cones: usize) !void {
    for (LEVEL_TURNS) |angle| for (0..OFF_AXIS_FRAMES) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("turned {d}, frame {d}: {f}\n", .{ angle, k, diag });
        var solid = try revolvedInFrame(sheet, k, angle, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        try testing.expectEqual(cones, solid.geometry.cones.items.len);
    };
}

/// `expectConesLeft` of the sheet of `outlines`.
fn expectOutlinesConesLeft(outlines: []const []const primitives.OutlineEdge, cones: usize) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try primitives.outlines(talloc.allocator(), tol, outlines, &diag);
    defer sheet.deinit();
    try expectConesLeft(&sheet, cones);
}

/// Every line of `body` runs the other way, and its edge with it, the loops as they were.
fn turnLinesRound(body: *Body) !void {
    for (body.edges.items) |*e| {
        if (e.flags.tombstone or e.curve.kind != .line) continue;
        const line = body.geometry.curve(e.curve).line;
        e.curve = try body.geometry.addLine(talloc.allocator(), .{ .o = line.o, .d = vec.neg(line.d), .known = if (line.known) |k| .{ -k[1], -k[0] } else null });
        const range = [2]f64{ -e.t1, -e.t0 };
        e.t0 = range[0];
        e.t1 = range[1];
        std.mem.swap(types.VertexIndex, &e.start, &e.end);
    }
    for (body.coedges.items) |*c| {
        if (body.edge(c.edge).curve.kind == .line) c.same_sense = !c.same_sense;
    }
}

test "revolve: a side stays oblique where level it would come within a solid's least feature size of a corner that keeps its place, or its own corner of an arc, and is level past it" {
    const z = tol.zone;
    const lean = 0.95 * z;
    const low = leaningRight(lean);
    // A corner beside the side's middle, which moves by half of what its free end does
    for ([_]struct { apart: f64, cones: usize }{ .{ .apart = 2.05, .cones = 1 }, .{ .apart = 2.4, .cones = 1 }, .{ .apart = 2 + 0.95 / 2.0, .cones = 1 }, .{ .apart = 2.55, .cones = 0 } }) |gap| {
        errdefer std.debug.print("a corner {d} zones apart\n", .{gap.apart});
        const x = 1 - lean / 2 + gap.apart * z;
        const tip = [_]primitives.OutlineEdge{ .{ .a = .{ x, 0.55 }, .b = .{ 1.5, 0.4 } }, .{ .a = .{ 1.5, 0.4 }, .b = .{ 1.6, 0.8 } }, .{ .a = .{ 1.6, 0.8 }, .b = .{ x, 0.55 } } };
        try expectOutlinesConesLeft(&.{ &low, &tip }, 3 + gap.cones);
    }
    // An arc whose crown is over the side's end, so the end alone comes near it: a crown a little
    // over it is nearer the line the side is on
    for ([_]f64{ 0.02, 0.002 }) |over| for ([_]struct { apart: f64, cones: usize }{ .{ .apart = 2.05, .cones = 1 }, .{ .apart = 2.9, .cones = 1 }, .{ .apart = 3, .cones = 0 } }) |gap| {
        errdefer std.debug.print("an arc {d} zones apart, {d} over\n", .{ gap.apart, over });
        const from = 0.5 + gap.apart * z;
        const bulge = bulgingLeft(.{ 1 - lean + @sqrt(from * from - over * over) - 0.5, 1 + over });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ &low, &bulge }, &diag);
        defer sheet.deinit();
        try expectConesLeft(&sheet, gap.cones);
        // Over the side's start, its line the other way
        try turnLinesRound(&sheet);
        try expectConesLeft(&sheet, gap.cones);
    };
}

test "revolve: a side stays oblique where another beside it does and it would come near that one alone, though not near it level" {
    const E = primitives.OutlineEdge;
    const z = tol.zone;
    const lean = 0.95 * z;
    const low = leaningRight(lean);
    // Its upper neighbour's free corner, 2.3 zones off, moves away as much as its own nears it,
    // but for a third outline's corner past that, 2.07 zones off, which keeps it
    const q = 0.1;
    const x = 1 - lean + 2.3 * z;
    const y = 1 + 0.05 * z;
    const high = [_]E{
        .{ .a = .{ x, y }, .b = .{ x + 0.4, y + 0.4 } },
        .{ .a = .{ x + 0.4, y + 0.4 }, .b = .{ x + 0.4, 2 } },
        .{ .a = .{ x + 0.4, 2 }, .b = .{ x + lean + q, 2 } },
        .{ .a = .{ x + lean + q, 2 }, .b = .{ x + lean, 2 - q }, .arc = .{ .c = .{ x + lean + q, 2 - q }, .r = q, .ccw = true } },
        .{ .a = .{ x + lean, 2 - q }, .b = .{ x, y } },
    };
    const tip = vec.Vec2{ x + 2.07 * z * @cos(0.87), y - 2.07 * z * @sin(0.87) };
    const third = [_]E{ .{ .a = tip, .b = .{ 1.2, 0.9 } }, .{ .a = .{ 1.2, 0.9 }, .b = .{ 1.2, 0.98 } }, .{ .a = .{ 1.2, 0.98 }, .b = tip } };
    // The upper one's slope and the third's two sides are cones in any case
    try expectOutlinesConesLeft(&.{ &low, &high }, 1);
    try expectOutlinesConesLeft(&.{ &low, &high, &third }, 3 + 2);
}

test "revolve: a side stays oblique where level it would come within a solid's least feature size of the crown of an arc or an ellipse beside its middle, and is level past it (review of m5-sweeps: drawn 2.05 zones apart, swept 1.2)" {
    const z = tol.zone;
    const lean = 0.95 * z;
    const low = leaningRight(lean);
    // Where the crown is beside the side, and how far that moves there: about its lower end, or
    // about its middle
    for ([_]bool{ false, true }) |ellipse| for ([_]f64{ 0.7, 0.85 }) |y| for ([_]bool{ false, true }) |clear| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const drawn = if (ellipse) 1 - lean * y else 1 - lean * (y - 0.1) / 0.9;
        const moved = if (ellipse) lean * (y - 0.5) else 1 - drawn;
        errdefer std.debug.print("{d} high, an ellipse {}, level past the least {}: {f}\n", .{ y, ellipse, clear, diag });
        const apart: f64 = if (clear) 2 * z + moved + 0.05 * z else 2.05 * z;
        const crown = vec.Vec2{ drawn + apart, y };
        const cones = @intFromBool(!clear);
        if (!ellipse) {
            try expectOutlinesConesLeft(&.{ &low, &bulgingLeft(crown) }, cones);
            continue;
        }
        // One outline of the two, a slot between them, both the side's ends free
        const oval: curves.Curve = .{ .ellipse = .{ .c = .{ crown[0] + 0.5, y, 0 }, .x = vec.X3, .y = vec.Y3, .a = 0.5, .b = 0.3 } };
        const from = std.math.pi - 0.7;
        const to = std.math.pi + 0.7;
        const x = oval.eval(to)[0];
        const up = oval.eval(from)[1];
        var sheet = try arcSheet(oval, from, to, &.{ .{ x, 0, 0 }, .{ 1, 0, 0 }, .{ 1 - lean, 1, 0 }, .{ 0.4, 1, 0 }, .{ 0.4, -0.5, 0 }, .{ 1.6, -0.5, 0 }, .{ 1.6, up, 0 } }, &diag);
        defer sheet.deinit();
        try expectConesLeft(&sheet, cones);
        // Its lines the other way round: which of the ellipse's two crowns it is, a line's way says
        try turnLinesRound(&sheet);
        try expectConesLeft(&sheet, cones);
    };
}

test "revolve: a side stays oblique where level the wall between it and a round pocket's bottom would be under a solid's least feature size, and is level past it" {
    const z = tol.zone;
    const lean = 0.95 * z;
    const r = 0.5;
    const q = 0.1;
    for ([_]f64{ 0.7, 0.85 }) |y| for ([_]bool{ false, true }) |clear| {
        errdefer std.debug.print("{d} high, level past the least {}\n", .{ y, clear });
        // The side leans out, and level it comes in by as much as it does there
        const moved = lean * (y - q) / (1 - q);
        const wall: f64 = if (clear) 2 * z + moved + 0.05 * z else 2.05 * z;
        const c = vec.Vec2{ 1 + moved - wall - r, y };
        const x = c[0] + r * @cos(0.2);
        const up = y + r * @sin(0.2);
        const down = y - r * @sin(0.2);
        const side = leaningRight(-lean);
        const outline = side[1..].* ++ [_]primitives.OutlineEdge{
            .{ .a = .{ 0.4, 1 }, .b = .{ 0.4, up } },
            .{ .a = .{ 0.4, up }, .b = .{ x, up } },
            .{ .a = .{ x, up }, .b = .{ x, down }, .arc = .{ .c = c, .r = r, .ccw = false } },
            .{ .a = .{ x, down }, .b = .{ 0.4, down } },
            .{ .a = .{ 0.4, down }, .b = .{ 0.4, 0 } },
        };
        try expectOutlinesConesLeft(&.{&outline}, @intFromBool(!clear));
    };
}

test "revolve: a side between two arcs whose ends are level but for the rounding is one cylinder or one plane, and says how far it passes them by; past it, cones (offface's third review: a cone past a quarter of the rounding, which no slice of the lying capsule took)" {
    const E = primitives.OutlineEdge;
    const traverse = @import("../topology/traverse.zig");
    const band = check.offUnrecorded(tol);
    for ([_]f64{ 0.2, 0.3, 0.6, 0.98, 1.1 }) |part| for ([_]bool{ false, true }) |lying| {
        const d = part * band;
        // A stadium standing or lying, one end's half circle out by `d`
        const standing = [_]E{
            .{ .a = .{ 10, 0 }, .b = .{ 11, 0 }, .arc = .{ .c = .{ 10.5, 0 }, .r = 0.5, .ccw = true } },
            .{ .a = .{ 11, 0 }, .b = .{ 11 + d, 1 } },
            .{ .a = .{ 11 + d, 1 }, .b = .{ 10 + d, 1 }, .arc = .{ .c = .{ 10.5 + d, 1 }, .r = 0.5, .ccw = true } },
            .{ .a = .{ 10 + d, 1 }, .b = .{ 10, 0 } },
        };
        const flat = [_]E{
            .{ .a = .{ 10.5, 0.5 }, .b = .{ 10.5, -0.5 }, .arc = .{ .c = .{ 10.5, 0 }, .r = 0.5, .ccw = true } },
            .{ .a = .{ 10.5, -0.5 }, .b = .{ 12, d - 0.5 } },
            .{ .a = .{ 12, d - 0.5 }, .b = .{ 12, d + 0.5 }, .arc = .{ .c = .{ 12, d }, .r = 0.5, .ccw = true } },
            .{ .a = .{ 12, d + 0.5 }, .b = .{ 10.5, 0.5 } },
        };
        const outline: []const E = if (lying) &flat else &standing;
        const level = part < 1;
        try expectLevelOutlines(level_fine, &.{outline}, .{ .planes = if (level and lying) 2 else 0, .cylinders = if (level and !lying) 2 else 0, .cones = if (level) 0 else 2 }, null);
        for (LEVEL_TURNS) |angle| for (0..OFF_AXIS_FRAMES) |k| {
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var profile = try levelSheet(level_fine, &.{outline}, &diag);
            defer profile.deinit();
            var solid = try revolvedInFrame(&profile, k, angle, &diag);
            defer solid.deinit();
            for (solid.edges.items, 0..) |e, i| for (traverse.coedgesOfEdge(&solid, .of(i))) |c| {
                if (c != .none) try testing.expect(e.off_face > 0 or check.onFace(tol, check.offFace(&solid, c)));
            };
        };
    };
}

test "revolve: outlines side by side whose sides lie parts of the rounding off one line are made, in every placement (a line and a surface each held to the whole of it added up, and the solid was refused edge_off_surface)" {
    const traverse = @import("../topology/traverse.zig");
    const transform = @import("transform.zig");
    const band = check.offUnrecorded(tol);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]bool{ false, true }) |along| for ([_]f64{ 0.24, 0.26, 0.4, 0.49, 0.6, 0.999, 1.4 }) |step| for ([_]usize{ 2, 3 }) |count| {
        var loops: [3][4]primitives.OutlineEdge = undefined;
        for (loops[0..count], 0..) |*loop, i| {
            // Each square's side climbs a step, from where the last one's ended
            const at = 2 * @as(f64, @floatFromInt(i));
            const low = @as(f64, @floatFromInt(i)) * step * band;
            const high = low + step * band;
            const c: [4]vec.Vec2 = if (along)
                .{ .{ 3 + low, at }, .{ 3 + high, at + 1 }, .{ 2, at + 1 }, .{ 2, at } }
            else
                .{ .{ 2 + at, low }, .{ 3 + at, high }, .{ 3 + at, 1 }, .{ 2 + at, 1 } };
            for (loop, 0..) |*e, k| e.* = .{ .a = c[k], .b = c[(k + 1) % 4] };
        }
        const outlines = [3][]const primitives.OutlineEdge{ &loops[0], &loops[1], &loops[2] };
        var sheet = try primitives.outlines(talloc.allocator(), tol, outlines[0..count], &diag);
        defer sheet.deinit();
        for (TIED_MOVES) |move| for (TIED_TURNS) |angle| {
            errdefer std.debug.print("along {}, steps of {d}, {d} outlines, {s}, turned {d}: {f}\n", .{ along, step, count, move.name, angle, diag });
            var moved = try transform.transform(talloc.allocator(), &sheet, &move.map, .{}, &diag);
            defer moved.deinit();
            var solid = try sweep.revolve(talloc.allocator(), &moved, move.map.point(vec.ZERO3), move.map.vector(.{ 0, if (move.mirrors) -1 else 1, 0 }), angle, .{}, &diag);
            defer solid.deinit();
            try testing.expectEqual(0, try test_helpers.expectRecords(&solid));
            // Each side a hair from level is level, no cone
            try testing.expectEqual(0, solid.geometry.cones.items.len);
            // All the choices together leave the other half of the rounding for a move
            for (0..solid.edges.items.len) |e| for (traverse.coedgesOfEdge(&solid, .of(e))) |c| {
                if (c != .none) try testing.expect(check.onFace(tol, check.offFace(&solid, c)));
            };
        };
    };
}

test "revolve: a line off the axis is said to pass nothing by whatever line it was given, one along the axis by as much as it does" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var b = try primitives.Builder.init(talloc.allocator(), tol, .solid, &diag);
    defer b.deinit();
    defer b.body.deinit();
    const off = 0.6 * tol.zone;
    const pieces = [_][2]Vec3{ .{ .{ 0, 0, 0 }, .{ 1, 0, 0 } }, .{ .{ 2, off, 0 }, .{ 3, off, 0 } } };
    // One line for both, which finds pl and oz took for two generators
    try b.decideLines(&pieces);
    var most: f64 = 0;
    for (pieces) |piece| {
        const turned = try sweep.turnedLine(&b, piece[0], piece[1]);
        const l = b.body.geometry.curve(turned.curve).line;
        for (piece) |p| most = @max(most, canonical.lineOffset(l, p));
        try testing.expectEqual([2]f64{ 0, 0 }, turned.off);
    }
    try testing.expect(most > 0.3 * off);
}

test "extrude: an arc swept part of the zone across its own normal has a cylinder for a side, its far rim off it and saying so; past the zone the oblique side it sweeps; at it to rounding refused" {
    const transform = @import("transform.zig");
    const arc: primitives.OutlineArc = .{ .c = .{ 1, 0 }, .r = 1, .ccw = true };
    const edges = [_]primitives.OutlineEdge{ .{ .a = .{ 1, 0 }, .b = .{ 2, 0 } }, .{ .a = .{ 2, 0 }, .b = .{ 1, 1 }, .arc = arc }, .{ .a = .{ 1, 1 }, .b = .{ 1, 0 } } };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&edges}, &diag);
    defer sheet.deinit();
    for ([_]f64{ 0.3, 1, 40 }) |height| for ([_]f64{ 0.005, 0.03, 0.5, 0.9, 1.5, 3 }) |zones| for (TIED_MOVES) |move| {
        errdefer std.debug.print("{d} up, {d} zones across, {s}: {f}\n", .{ height, zones, move.name, diag });
        var moved = try transform.transform(talloc.allocator(), &sheet, &move.map, .{}, &diag);
        defer moved.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &moved, move.map.vector(.{ zones * tol.zone, 0, height }), .{}, &diag);
        defer solid.deinit();
        const recorded = try test_helpers.expectRecords(&solid);
        try testing.expectEqual(zones > 0.01 and zones < 1, recorded > 0);
        try testing.expectEqual(@as(usize, if (zones < 1) 1 else 0), solid.geometry.cylinders.items.len);
        try testing.expectEqual(@as(usize, if (zones < 1) 0 else 1), solid.geometry.extrusions.items.len);
        // The volume of what is swept, but for the part of the zone a cylinder's rim is off by
        const props = try mass.mass(&solid, .{}, &diag);
        try testing.expectApproxEqAbs(std.math.pi / 4.0 * height, @abs(props.volume), tol.zone * height + 1e-9 * height);
    };
    try testing.expectError(error.Degenerate, sweep.extrude(talloc.allocator(), &sheet, .{ tol.zone, 0, 1 }, .{}, &diag));
    try testing.expectEqual(@import("../diagnostics.zig").Code.at_tolerance, diag.first().?.code);
}

test "revolve: a sheet whose edges lie off its plane by more than the rounding is turned into a solid whose caps' edges say so" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const arc: primitives.OutlineArc = .{ .c = .{ 1, 0 }, .r = 1, .ccw = true };
    const edges = [_]primitives.OutlineEdge{ .{ .a = .{ 1, 0 }, .b = .{ 2, 0 } }, .{ .a = .{ 2, 0 }, .b = .{ 1, 1 }, .arc = arc }, .{ .a = .{ 1, 1 }, .b = .{ 1, 0 } } };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&edges}, &diag);
    defer sheet.deinit();
    const lean = vec.normalized(Vec3{ 0.0071 * tol.zone, 0.0071 * tol.zone, 1 }).?;
    for (sheet.geometry.planes.items) |*plane| plane.frame = geometry.Frame.init(vec.ZERO3, vec.Y3, vec.scale(lean, if (plane.frame.z[2] > 0) 1 else -1));
    @import("../topology/cover.zig").tests.recordOff(&sheet);
    try testing.expect(try test_helpers.expectRecords(&sheet) > 0);
    var solid = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, .{ 0, 1, 0 }, 1, .{}, &diag);
    defer solid.deinit();
    try testing.expect(try test_helpers.expectRecords(&solid) > 0);
}

test "extrude: a sheet with an arc swept far along itself and less than the zone up is refused for its features, not for its upper cap's edges off the one plane both caps are on" {
    const arc: primitives.OutlineArc = .{ .c = .{ 1, 0 }, .r = 1, .ccw = true };
    const edges = [_]primitives.OutlineEdge{ .{ .a = .{ 1, 0 }, .b = .{ 2, 0 } }, .{ .a = .{ 2, 0 }, .b = .{ 1, 1 }, .arc = arc }, .{ .a = .{ 1, 1 }, .b = .{ 1, 0 } } };
    for ([_]f64{ 0.01, 0.007 }) |size| for ([_]f64{ 0.7, 0.99 }) |zones| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("size {d}, {d} zones up: {f}\n", .{ size, zones, diag });
        var scaled = edges;
        for (&scaled) |*e| {
            for ([_]*vec.Vec2{ &e.a, &e.b }) |p| p.* = .{ size * p[0], size * p[1] };
            if (e.arc) |*c| c.* = .{ .c = .{ size, 0 }, .r = size, .ccw = true };
        }
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&scaled}, &diag);
        defer sheet.deinit();
        try testing.expectError(error.Degenerate, sweep.extrude(talloc.allocator(), &sheet, .{ 5 * size, size, zones * tol.zone }, .{}, &diag));
        try testing.expectEqual(@import("../diagnostics.zig").Code.below_feature_size, diag.first().?.code);
    };
}

test "extrude: a sheet whose edges lie part of the zone off its plane, and say so, is swept into a solid whose caps' edges say so" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const arc: primitives.OutlineArc = .{ .c = .{ 0, 0 }, .r = 2, .ccw = true };
    const edges = [_]primitives.OutlineEdge{ .{ .a = .{ 2, 0 }, .b = .{ 0, 2 }, .arc = arc }, .{ .a = .{ 0, 2 }, .b = .{ 0, 0 } }, .{ .a = .{ 0, 0 }, .b = .{ 2, 0 } } };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&edges}, &diag);
    defer sheet.deinit();
    // The plane leaning from the corners at x = 0
    const lean = vec.normalized(Vec3{ 0.2 * tol.zone, 0, 1 }).?;
    for (sheet.geometry.planes.items) |*plane| plane.frame = geometry.Frame.init(vec.ZERO3, vec.Y3, vec.scale(lean, if (plane.frame.z[2] > 0) 1 else -1));
    @import("../topology/cover.zig").tests.recordOff(&sheet);
    try testing.expect(try test_helpers.expectRecords(&sheet) > 0);
    var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer solid.deinit();
    try testing.expect(try test_helpers.expectRecords(&solid) > 0);
}

/// A sweep at a limit: refused with `want`, or made where it is null.
fn expectAtLimit(made: diagnostics.Error!Body, want: ?diagnostics.Code, diag: *Diagnostics) !void {
    if (made) |solid| {
        var body = solid;
        defer body.deinit();
        try testing.expectEqual(want, null);
        try expectValid(&body);
    } else |_| try testing.expectEqual(want, diag.first().?.code);
}

test "extrude and revolve: a direction at the angular tolerance from the profile's plane to rounding is refused at the tolerance in every frame, and so is a face of the profile at it from the first's plane; under it and past it each has one outcome (find nw)" {
    const transform = @import("transform.zig");
    const wide = [_]vec.Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
    const beside = [_]vec.Vec2{ .{ 3, 0.2 }, .{ 4, 0.2 }, .{ 4, 1.2 }, .{ 3, 1.2 } };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var square = try primitives.polygon(talloc.allocator(), tol, &wide, &diag);
    defer square.deinit();
    for ([_]f64{ 1 - 1e-6, 1, 1 + 1e-6 }, 0..) |share, i| for (0..12) |k| {
        errdefer std.debug.print("{d} of the angular tolerance, frame {d}: {f}\n", .{ share, k, diag });
        const map = Affine.rotate(vec.normalized(.{ 0.2, 0.9, -0.4 }).?, 0.8 * @as(f64, @floatFromInt(k)));
        const sine = share * tol.angle * @as(f64, if (k % 2 == 0) 1 else -1);
        diag.clear();
        var flat = try transform.transform(talloc.allocator(), &square, &map, .{}, &diag);
        defer flat.deinit();
        try expectAtLimit(sweep.extrude(talloc.allocator(), &flat, vec.scale(map.vector(.{ @sqrt(1 - sine * sine), 0, sine }), 100), .{}, &diag), ([_]?diagnostics.Code{ .not_positive, .at_tolerance, null })[i], &diag);
        // Two squares, the second leaning about the axis they are turned about: under the limit,
        // a cosine's here, its edges leave the surfaces they sweep
        diag.clear();
        var loops: [2][4]primitives.OutlineEdge = undefined;
        for (&loops, [_][]const vec.Vec2{ &wide, &beside }) |*loop, p| for (loop, 0..) |*e, m| {
            e.* = .{ .a = p[m], .b = p[(m + 1) % 4] };
        };
        var pair = try primitives.outlines(talloc.allocator(), tol, &.{ &loops[0], &loops[1] }, &diag);
        defer pair.deinit();
        const lean = Affine.rotate(vec.Y3, std.math.acos(1 - share * tol.angle));
        for (pair.edges.items) |e| if (pair.point(e.start)[0] > 2) {
            const line = &pair.geometry.lines.items[e.curve.index];
            line.* = .{ .o = lean.point(line.o), .d = lean.vector(line.d) };
        };
        for (pair.geometry.points.items) |*p| if (p[0] > 2) {
            p.* = lean.point(p.*);
        };
        // The two faces share their plane's record
        const face = pair.face(types.FaceIndex.of(1));
        const own = pair.geometry.planes.items[face.surface.index].frame;
        face.surface = try pair.geometry.addPlane(pair.allocator, .{ .frame = .{ .origin = lean.point(own.origin), .x = lean.vector(own.x), .y = lean.vector(own.y), .z = lean.vector(own.z) } });
        var placed = try transform.transform(talloc.allocator(), &pair, &map, .{}, &diag);
        defer placed.deinit();
        try expectAtLimit(sweep.revolve(talloc.allocator(), &placed, map.point(vec.ZERO3), map.vector(vec.Y3), 2, .{}, &diag), ([_]?diagnostics.Code{ .gap_too_large, .at_tolerance, .not_positive })[i], &diag);
    };
}

/// The outline of lines through `points`.
fn lined(comptime n: usize, points: [n]vec.Vec2) [n]primitives.OutlineEdge {
    var out: [n]primitives.OutlineEdge = undefined;
    for (&out, points, 0..) |*e, p, i| e.* = .{ .a = p, .b = points[(i + 1) % n] };
    return out;
}

test "revolve: an arc whose circle comes the zone from the axis, to rounding, where the arc is not is made: only the arc's own places are asked" {
    // The half of a disc away from the axis, the circle's nearest point on the other
    const c = 1 + tol.zone;
    const half = [_]primitives.OutlineEdge{ .{ .a = .{ c, -1 }, .b = .{ c, 1 }, .arc = .{ .c = .{ c, 0 }, .r = 1, .ccw = true } }, .{ .a = .{ c, 1 }, .b = .{ c, -1 } } };
    try expectTurned(&half, null, 2 * std.math.pi * (c * std.math.pi / 2.0 + 2.0 / 3.0));
}

test "revolve: a disc touching the axis has a vertex at the touch, its own vertex on the axis far along it or one beside the touch off the axis being none" {
    const Code = diagnostics.Code;
    // A vertex within the zone of the axis, 75 shortest edges from the touch; and on a disc six
    // zones across one under two shortest edges from it, 2.6 zones off the axis
    for ([_]struct { r: f64, chord: f64 }{ .{ .r = 1, .chord = 1.5e-3 }, .{ .r = 3e-5, .chord = 3.95e-5 } }) |case| for ([_]usize{ 0, 4, 11, 20 }) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("radius {e}, frame {d}: {f}\n", .{ case.r, k, diag });
        const at = std.math.pi + 2 * std.math.asin(case.chord / (2 * case.r));
        const halves = circleHalves(.{ case.r, 0 }, case.r, at, true);
        var profile = try drawnSheet(tol, &.{&halves}, &diag);
        defer profile.deinit();
        try testing.expectError(error.Degenerate, revolvedInFrame(&profile, k, 2 * std.math.pi, &diag));
        try testing.expectEqual(Code.pinched, diag.first().?.code);
        diag.clear();
        var solid = try revolvedInFrame(&profile, k, 2.7, &diag);
        defer solid.deinit();
        try test_helpers.expectValidAt(&solid, .global);
        const touch = offAxisFrame(k).map.point(vec.ZERO3);
        var nearest = std.math.inf(f64);
        for (solid.vertices.items) |v| {
            if (!v.tombstone) nearest = @min(nearest, vec.distance(solid.geometry.point(v.point), touch));
        }
        try testing.expect(nearest < 1e-3 * tol.zone);
    };
}

/// `body`'s face `f` and all that bounds it unlinked, as a topological edit leaves it.
fn unlinkFace(body: *Body, f: usize) void {
    const face = types.FaceIndex.of(f);
    const shell = body.face(face).shell;
    body.removeFace(shell, face);
    body.face(face).flags.tombstone = true;
    if (body.shell(shell).first_face == .none) {
        body.removeShell(shell);
        body.shell(shell).tombstone = true;
    }
    for (body.loops.items, 0..) |*l, i| {
        if (l.face != face) continue;
        l.tombstone = true;
        for (body.coedges.items) |*c| {
            if (c.loop != types.LoopIndex.of(i)) continue;
            c.tombstone = true;
            const e = body.edge(c.edge);
            e.flags.tombstone = true;
            body.vertex(e.start).tombstone = true;
            body.vertex(e.end).tombstone = true;
        }
    }
}

test "sweep: what an edit unlinked from a sheet decides nothing, wherever it lay: past the axis, beside a side that leans, on its run" {
    const z = tol.zone;
    const lean = 0.95 * z;
    const q = 0.1;
    // The sheet's own outline, a side of it leaning by part of the zone and level once turned,
    // its bottom too
    var kept = leaningRight(lean);
    kept[0].a[1] = 1 + 0.3 * z;
    kept[4].b[1] = 1 + 0.3 * z;
    // A half disc past the axis, its arc over three quarters of a turn and its line level
    const past = [_]primitives.OutlineEdge{ .{ .a = .{ -2, 0 }, .b = .{ -1, 0.4 * z }, .arc = .{ .c = .{ -1.5, 0.2 * z }, .r = 0.5, .ccw = true } }, .{ .a = .{ -1, 0.4 * z }, .b = .{ -2, 0 } } };
    // A corner that would keep the side oblique, and a round one
    const x = 1 - lean / 2 + 2.2 * z;
    const beside = [_]primitives.OutlineEdge{ .{ .a = .{ x, 0.55 }, .b = .{ 1.5, 0.4 } }, .{ .a = .{ 1.5, 0.4 }, .b = .{ 1.5, 0.8 }, .arc = .{ .c = .{ 1.5 - q, 0.6 }, .r = std.math.hypot(q, 0.2), .ccw = true } }, .{ .a = .{ 1.5, 0.8 }, .b = .{ x, 0.55 } } };
    // A corner the zone from the axis, to rounding, and a line whose ends are the zone apart along it
    const tied = lined(4, .{ .{ -3, 5 }, .{ -z, 5 + z }, .{ -1, 7 }, .{ -3, 7 } });
    for ([_][]const primitives.OutlineEdge{ &past, &beside, &tied }) |gone| for ([_]bool{ false, true }) |first| for ([_]?f64{ null, 2 * std.math.pi, 2, 4 }) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} edges gone, first {}, turned {?d}: {f}\n", .{ gone.len, first, angle, diag });
        const both = [2][]const primitives.OutlineEdge{ if (first) gone else &kept, if (first) &kept else gone };
        var alone = try primitives.outlines(talloc.allocator(), tol, &.{&kept}, &diag);
        defer alone.deinit();
        var edited = try primitives.outlines(talloc.allocator(), tol, &both, &diag);
        defer edited.deinit();
        // Which of the two faces is the one gone: the one with a corner of it
        const f: usize = for (edited.faces.items, 0..) |_, i| {
            var loops = @import("../topology/traverse.zig").Loops.init(&edited, .of(i));
            const l = (try loops.next()).?;
            var it = @import("../topology/traverse.zig").Coedges.init(&edited, l);
            const here = while (try it.next()) |c| {
                if (vec.distance(edited.point(edited.coedgeStart(c)), .{ gone[0].a[0], gone[0].a[1], 0 }) < 1e-6) break true;
            } else false;
            if (here) break i;
        } else unreachable;
        unlinkFace(&edited, f);
        try expectValid(&edited);
        var volumes: [2]f64 = undefined;
        var corners: [2]usize = undefined;
        for ([2]*const Body{ &alone, &edited }, &volumes, &corners) |sheet, *volume, *count| {
            var solid = if (angle) |turn| try sweep.revolve(talloc.allocator(), sheet, vec.ZERO3, vec.Y3, turn, .{}, &diag) else try sweep.extrude(talloc.allocator(), sheet, .{ 0.2, 0, 1 }, .{}, &diag);
            defer solid.deinit();
            try expectValid(&solid);
            try testing.expectEqual(0, solid.geometry.cones.items.len);
            volume.* = (try mass.mass(&solid, .{}, &diag)).volume;
            count.* = solid.vertices.items.len;
        }
        try testing.expectEqual(volumes[0], volumes[1]);
        try testing.expectEqual(corners[0], corners[1]);
    };
}

test "extrude: a sheet of two circles, each run across its seam, is split at both" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ &circleHalves(.{ 0, 0 }, 1, 0, true), &circleHalves(.{ 4, 0 }, 1, 0, true) }, &diag);
    defer sheet.deinit();
    for (sheet.geometry.circles.items) |*c| {
        const turned = Affine.rotate(vec.Z3, 1);
        c.x = turned.vector(c.x);
        c.y = turned.vector(c.y);
    }
    for (sheet.edges.items) |*e| {
        e.t0 -= 1;
        e.t1 -= 1;
    }
    try expectValid(&sheet);
    var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 3 }, .{}, &diag);
    defer solid.deinit();
    try expectValid(&solid);
    try testing.expectApproxEqRel(6 * std.math.pi, (try mass.mass(&solid, .{}, &diag)).volume, 1e-9);
}

test "revolve: one line of a sheet sweeps a plane where it is level and a cone where two arcs hold it past the rounding, however near the two are" {
    const E = primitives.OutlineEdge;
    const band = check.offUnrecorded(tol);
    const d = 1.1 * band;
    const r = 0.05;
    // A bar between two round corners, its bottom up by `d` from one to the other, and a block
    // beside it, level where that line has come to, both bottoms on the sheet's one line
    const bar = [_]E{
        .{ .a = .{ 1, r }, .b = .{ 1 + r, 0 }, .arc = .{ .c = .{ 1 + r, r }, .r = r, .ccw = true } },
        .{ .a = .{ 1 + r, 0 }, .b = .{ 2 + r, d } },
        .{ .a = .{ 2 + r, d }, .b = .{ 2 + 2 * r, d + r }, .arc = .{ .c = .{ 2 + r, d + r }, .r = r, .ccw = true } },
        .{ .a = .{ 2 + 2 * r, d + r }, .b = .{ 2 + 2 * r, 1 } },
        .{ .a = .{ 2 + 2 * r, 1 }, .b = .{ 1, 1 } },
        .{ .a = .{ 1, 1 }, .b = .{ 1, r } },
    };
    const on = d * 1.2;
    const block = lined(4, .{ .{ 2.2, on }, .{ 2.3, on }, .{ 2.3, 1 }, .{ 2.2, 1 } });
    for ([_]bool{ false, true }) |first| for ([_]f64{ 2 * std.math.pi, 2 }) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("the block first {}, angle {d}: {f}\n", .{ first, angle, diag });
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ if (first) &block else &bar, if (first) &bar else &block }, &diag);
        defer sheet.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        try testing.expectEqual(1, solid.geometry.cones.items.len);
    };
}

test "revolve: a corner put level is computed at what the runs that moved it were, and no other corner is" {
    const z = tol.zone;
    const low: f64 = 4e4;
    const high: f64 = 2e4;
    // A block whose bottom leans, in two, and its right side, in two; the bottom's left corner
    // computed far off and the side's top half as far, as those each is put level with then are.
    // `even`: the bottom's right corner is where the bottom is put, and the side alone moves it
    for ([_]bool{ false, true }) |even| for ([_]bool{ false, true }) |kept| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("even {}, kept {}: {f}\n", .{ even, kept, diag });
        const end = 0.4 * z;
        const block = lined(6, .{ .{ 1, 0 }, .{ 1.5, if (even) end else end / 2.0 }, .{ 2, if (even) end / 2.0 else end }, .{ 2 - 0.2 * z, 0.5 }, .{ 2 - 0.5 * z, 1 }, .{ 1, 1 } });
        // A corner 2.05 zones from the right side's top keeps that side oblique, the bottom level
        const tip = lined(3, .{ .{ 2 + 1.55 * z, 1 }, .{ 2.5, 1.2 }, .{ 2.4, 1.4 } });
        var sheet = try levelSheet(level_fine, if (kept) &.{ &block, &tip } else &.{&block}, &diag);
        defer sheet.deinit();
        for ([2]vec.Vec2{ block[0].a, block[4].a }, [2]f64{ low, high }) |corner, at| {
            for (sheet.vertices.items) |*v| {
                if (vec.distance(sheet.geometry.point(v.point), .{ corner[0], corner[1], 0 }) < 0.1 * z) v.computed_at = at;
            }
        }
        var solid = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, 2, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        const side: f64 = if (kept) 0 else high;
        for (solid.vertices.items) |v| {
            const p = solid.geometry.point(v.point);
            const radius = std.math.hypot(p[0], p[2]);
            if (v.tombstone or radius > 2 + 1.2 * z) continue;
            // The bottom from its left corner to its right, and the top's two ends
            const bottom: f64 = if (radius < 1.2) low else if ((radius < 1.8) == even) low else 0;
            const moved: f64 = if (radius < 1.8) 0 else side;
            const want: f64 = if (p[1] < 0.4) @max(bottom, moved) else if (radius < 1.2) 0 else if (p[1] < 0.7) side else high;
            errdefer std.debug.print("{any} computed at {d}, not {d}\n", .{ p, v.computed_at, want });
            try testing.expect(if (want == 0) v.computed_at < 100 else v.computed_at >= want and v.computed_at < 1.5 * want);
        }
    };
}

test "revolve: a side kept oblique by a corner beside it keeps that one alone so: what is level where the corner stands stays level" {
    const z = tol.zone;
    const lean = 0.95 * z;
    const low = leaningRight(lean);
    const x = 1 - lean / 2 + 2.2 * z;
    // The corner an arc's end, and its bottom, half a zone up at the other end, put level with it
    const beside = [_]primitives.OutlineEdge{ .{ .a = .{ x, 0.55 }, .b = .{ 1.5, 0.55 + 0.5 * z } }, .{ .a = .{ 1.5, 0.55 + 0.5 * z }, .b = .{ 1.5, 0.8 } }, bulgingArc(.{ 1.5, 0.8 }, .{ x, 0.55 }, 0.05) };
    try expectOutlinesConesLeft(&.{ &low, &beside }, 1);
}

test "revolve: two places of a profile nearer than a solid's least feature size that nothing moves do not put a side level that comes near another" {
    const z = tol.zone;
    const lean = 0.95 * z;
    const low = leaningRight(lean);
    const x = 1 - lean / 2 + 2.2 * z;
    const tip = lined(3, .{ .{ x, 0.55 }, .{ 1.5, 0.4 }, .{ 1.6, 0.8 } });
    // A sharp corner one of whose sides is 2.2 zones long, so its far end 1.7 from the other
    const short = 2.2 * z;
    const sharp = lined(4, .{ .{ 2, 0.5 }, .{ 2.4, 0.5 }, .{ 1.7, 0.9 }, .{ 2 + short * @cos(0.87), 0.5 + short * @sin(0.87) } });
    try expectOutlinesConesLeft(&.{ &low, &tip }, 4);
    try expectOutlinesConesLeft(&.{ &low, &tip, &sharp }, 4 + 3);
}

test "revolve: a side is level beside an arc whose circle would come too near it only past the arc's end" {
    const z = tol.zone;
    const lean = 0.95 * z;
    const low = leaningRight(lean);
    const r = 0.5;
    const c = vec.Vec2{ 1 - lean * (0.7 - 0.1) / 0.9 + 2.05 * z + r, 0.7 };
    // Begun where it is 0.85 zones farther from the side than where its circle is nearest
    const from = std.math.acos(1 - 0.85 * z / r);
    for ([_]f64{ 1, -1 }) |way| {
        const near = vec.Vec2{ c[0] - r * @cos(from), c[1] - way * r * @sin(from) };
        const far = vec.Vec2{ c[0] - r * @cos(0.7), c[1] - way * r * @sin(0.7) };
        const arc: primitives.OutlineArc = .{ .c = c, .r = r, .ccw = true };
        const outline = if (way > 0)
            [_]primitives.OutlineEdge{ .{ .a = near, .b = far, .arc = arc }, .{ .a = far, .b = .{ 1.6, far[1] } }, .{ .a = .{ 1.6, far[1] }, .b = .{ 1.6, 0.8 } }, .{ .a = .{ 1.6, 0.8 }, .b = near } }
        else
            [_]primitives.OutlineEdge{ .{ .a = far, .b = near, .arc = arc }, .{ .a = near, .b = .{ 1.6, 0.6 } }, .{ .a = .{ 1.6, 0.6 }, .b = .{ 1.6, far[1] } }, .{ .a = .{ 1.6, far[1] }, .b = far } };
        errdefer std.debug.print("way {d}\n", .{way});
        try expectOutlinesConesLeft(&.{ &low, &outline }, 1);
    }
}

test "revolve: the arc of a D stays one where its chord, split at a vertex part of the zone off it, is put level" {
    const arc: primitives.OutlineArc = .{ .c = .{ 2, 0 }, .r = 1, .ccw = true };
    const split: vec.Vec2 = .{ 2 + 0.5 * tol.zone, 0.2 };
    const d = [_]primitives.OutlineEdge{ .{ .a = .{ 2, -1 }, .b = .{ 2, 1 }, .arc = arc }, .{ .a = .{ 2, 1 }, .b = split }, .{ .a = split, .b = .{ 2, -1 } } };
    try expectLevelOutlines(level_fine, &.{&d}, .{ .cylinders = 1 }, std.math.pi + 2.0 / 3.0);
}

test "revolve: every line of a run is the run's one line, though neither end of it is moved, and a line one end of which is moved is drawn between its ends" {
    const E = primitives.OutlineEdge;
    const z = tol.zone;
    const q = 0.1;
    // Up from a round corner, a vertex level with it, and the top half a zone out
    const run = [_]E{
        .{ .a = .{ 1, 1 }, .b = .{ 1, 0 } },
        .{ .a = .{ 1, 0 }, .b = .{ 2 - q, 0 } },
        .{ .a = .{ 2 - q, 0 }, .b = .{ 2, q }, .arc = .{ .c = .{ 2 - q, q }, .r = q, .ccw = true } },
        .{ .a = .{ 2, q }, .b = .{ 2, 0.5 } },
        .{ .a = .{ 2, 0.5 }, .b = .{ 2 + 0.5 * z, 1 } },
        .{ .a = .{ 2 + 0.5 * z, 1 }, .b = .{ 1, 1 } },
    };
    try expectLevelOutlines(level_fine, &.{&run}, .{ .planes = 2, .cylinders = 2 }, null);
    // Slanted sides up and down from a bottom put level, their other ends where they were drawn
    const cup = lined(4, .{ .{ 2, 0 }, .{ 3, 0.8 * z }, .{ 3.3, 1 }, .{ 1.8, 1 } });
    try expectLevelSides(level_fine, &.{&.{ cup[0].a, cup[1].a, cup[2].a, cup[3].a }}, .{ .planes = 2, .cones = 2 });
    for (0..OFF_AXIS_FRAMES) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = try levelSheet(level_fine, &.{&cup}, &diag);
        defer sheet.deinit();
        var solid = try revolvedInFrame(&sheet, k, 2, &diag);
        defer solid.deinit();
        for (solid.edges.items) |e| {
            if (e.flags.tombstone or e.curve.kind != .line) continue;
            for ([2]types.VertexIndex{ e.start, e.end }) |v| try testing.expect(canonical.lineOffset(solid.geometry.curve(e.curve).line, solid.point(v)) <= 1e-9);
        }
    }
}

test "revolve: a profile's passages through a vertex are one too many on the axis alone, and the refusal there names the profile's vertex" {
    // A square hole whose corner is the outline's: on the axis, and off it
    for ([_]bool{ true, false }) |on_axis| for ([_]f64{ 2 * std.math.pi, 2 }) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const x: f64 = if (on_axis) 0 else 1;
        const outer = lined(4, .{ .{ x, 0 }, .{ x + 2, -2 }, .{ x + 4, 0 }, .{ x + 2, 2 } });
        const hole = lined(4, .{ .{ x, 0 }, .{ x + 1, 0.5 }, .{ x + 2, 0 }, .{ x + 1, -0.5 } });
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ &outer, &hole }, &diag);
        defer sheet.deinit();
        errdefer std.debug.print("on the axis {}, angle {d}: {f}\n", .{ on_axis, angle, diag });
        try testing.expectError(error.Degenerate, sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, angle, .{}, &diag));
        const found = diag.first().?;
        try testing.expectEqual(.pinched, found.code);
        const named = std.mem.indexOf(u8, found.label, "the profile touching the axis") != null;
        try testing.expectEqual(on_axis, named);
        if (on_axis) try testing.expectEqual(.vertex, found.entity.kind);
    };
}

test "revolve: an ellipse touching the axis is pinched turned fully with vertices either side of the touch, the piece between its own" {
    const transform = @import("transform.zig");
    const test_bodies = @import("test_bodies.zig");
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]f64{ 1e-3, 3e-3 }) |beside| {
        var drawn = try test_bodies.ellipseDisc(talloc.allocator(), tol, vec.X3, vec.Y3, 2, 1, std.math.pi - beside, 2 * beside, &diag);
        defer drawn.deinit();
        var sheet = try transform.transform(talloc.allocator(), &drawn, &Affine.translate(.{ 2, 0, 0 }), .{}, &diag);
        defer sheet.deinit();
        for ([_]usize{ 0, 4, 20 }) |k| {
            diag.clear();
            errdefer std.debug.print("{d} beside, frame {d}: {f}\n", .{ beside, k, diag });
            try testing.expectError(error.Degenerate, revolvedInFrame(&sheet, k, 2 * std.math.pi, &diag));
            try testing.expectEqual(.pinched, diag.first().?.code);
        }
    }
}

test "revolve: a flat arc along the axis beside one that leaves it is a side of its own: made, no touch" {
    // A disc's segment whose chord is an arc within the zone of the axis, of a circle 1e5 times as large
    const half = 0.3;
    const sag = 0.5 * tol.zone;
    const edges = [_]primitives.OutlineEdge{ bulgingArc(.{ 0, -half }, .{ 0, half }, 0.1), bulgingArc(.{ 0, half }, .{ 0, -half }, -sag) };
    var profile = profile: {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        break :profile try drawnSheet(tol, &.{&edges}, &diag);
    };
    defer profile.deinit();
    // The lens the one arc sweeps, a spherical spindle about its chord: ∫ x² dy, over the segment
    const r = (half * half + 0.01) / 0.2;
    const c = 0.1 - r;
    const steps: f64 = 2000;
    var sum: f64 = 0;
    for (0..@intFromFloat(steps + 1)) |i| {
        const y = -half + 2 * half * @as(f64, @floatFromInt(i)) / steps;
        const x = c + @sqrt(r * r - y * y);
        sum += x * x * @as(f64, if (i == 0 or i == @as(usize, @intFromFloat(steps))) 1 else if (i % 2 == 1) 4 else 2);
    }
    const volume = std.math.pi * sum * (2 * half / steps) / 3.0;
    for ([_]usize{ 0, 4, 20 }) |k| for ([_]f64{ 2 * std.math.pi, 2 }) |angle| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("frame {d}, angle {d}: {f}\n", .{ k, angle, diag });
        var solid = try revolvedInFrame(&profile, k, angle, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        try testing.expectApproxEqAbs(volume * angle / (2 * std.math.pi), (try mass.mass(&solid, .{}, &diag)).volume, 2 * tol.zone);
    };
}

test "revolve: a flat arc along the axis that goes on where a flank's line would is no piece of it: made, the line in its place a touch" {
    const z = tol.zone;
    const lean = 1e-3;
    // A bore narrowing to the axis, 0.9 zones of its line on past where it first is on it
    const low: vec.Vec2 = .{ 0.5 * z, 0 };
    const high: vec.Vec2 = .{ -0.4 * z, 0.9 * z / lean };
    const bore: vec.Vec2 = .{ low[0] + lean, -1 };
    for ([_]bool{ false, true }) |flat| for ([_]usize{ 0, 4, 20 }) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("flat {}, frame {d}: {f}\n", .{ flat, k, diag });
        const between: primitives.OutlineEdge = if (flat) bulgingArc(high, low, 0.05 * z) else .{ .a = high, .b = low };
        const outline = [_]primitives.OutlineEdge{ .{ .a = bore, .b = .{ 1, -1 } }, .{ .a = .{ 1, -1 }, .b = .{ 1, 0.5 } }, .{ .a = .{ 1, 0.5 }, .b = high }, between, .{ .a = low, .b = bore } };
        var profile = try drawnSheet(tol, &.{&outline}, &diag);
        defer profile.deinit();
        if (!flat) {
            try testing.expectError(error.Degenerate, revolvedInFrame(&profile, k, 2 * std.math.pi, &diag));
            try testing.expectEqual(.pinched, diag.first().?.code);
            continue;
        }
        var solid = try revolvedInFrame(&profile, k, 2 * std.math.pi, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        // A cylinder less the cone over it, and the bore, a thousandth of its radius
        const top = 0.5 - high[1];
        try testing.expectApproxEqAbs(std.math.pi * (1.5 - top / 3.0 - lean * lean / 3.0), (try mass.mass(&solid, .{}, &diag)).volume, 20 * z);
    };
}

test "extrude: a disc swept at a lean past the angle is on no cylinder about its normal, however low: its side is the extrusion's own" {
    for ([_]f64{ 0.9, 1.1 }) |part| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var disc = try primitives.circle(talloc.allocator(), tol, 1, &diag);
        defer disc.deinit();
        // 9.9e-9 and 1.2e-8 across, both far inside the zone
        const height = 1e-4;
        var solid = try sweep.extrude(talloc.allocator(), &disc, .{ part * tol.angle * height, 0, height }, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        try testing.expectEqual(@as(usize, @intFromBool(part < 1)), solid.geometry.cylinders.items.len);
    }
}

test "sweep: an edge off its line's record by part of the zone says so, its faces as far off it" {
    // Two squares side by side whose bottoms lie half a zone apart, one line of the sheet
    const at = 0.5 * tol.zone;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const a = lined(4, .{ .{ 1, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 } });
    const b = lined(4, .{ .{ 3, at }, .{ 4, at }, .{ 4, 1 }, .{ 3, 1 } });
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ &a, &b }, &diag);
    defer sheet.deinit();
    for ([_]Vec3{ .{ 0, 0, 1 }, .{ 0.3, 0.2, 1 } }) |direction| {
        var solid = try sweep.extrude(talloc.allocator(), &sheet, direction, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        for (solid.edges.items, 0..) |e, i| {
            if (e.flags.tombstone or e.curve.kind != .line) continue;
            const line = solid.geometry.curve(e.curve).line;
            const off = @max(canonical.lineOffset(line, solid.point(e.start)), canonical.lineOffset(line, solid.point(e.end)));
            errdefer std.debug.print("edge {d}, off {e}, said {e}\n", .{ i, off, e.off_face });
            if (!check.unsaid(tol, off)) try testing.expect(e.off_face >= off * (1 - 1e-9));
        }
    }
}

test "revolve: an arc drawn anew about the axis keeps the vertices it ends at where they were drawn" {
    for ([_]f64{ 0.3, 0.9, -0.9 }) |zones| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} zones off: {f}\n", .{ zones, diag });
        // A wedge of a disc about a centre part of the zone beside the axis, its arc in two
        const c: vec.Vec2 = .{ zones * tol.zone, 0 };
        const arc: primitives.OutlineArc = .{ .c = c, .r = 1.3, .ccw = true };
        const from: vec.Vec2 = .{ c[0] + 1.3 * @cos(-0.7), 1.3 * @sin(-0.7) };
        const mid: vec.Vec2 = .{ c[0] + 1.3 * @cos(0.1), 1.3 * @sin(0.1) };
        const to: vec.Vec2 = .{ c[0] + 1.3 * @cos(0.6), 1.3 * @sin(0.6) };
        const wedge = [_]primitives.OutlineEdge{ .{ .a = from, .b = mid, .arc = arc }, .{ .a = mid, .b = to, .arc = arc }, .{ .a = to, .b = .{ 0.2, 0 } }, .{ .a = .{ 0.2, 0 }, .b = from } };
        var sheet = try drawnSheet(tol, &.{&wedge}, &diag);
        defer sheet.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, 2, .{}, &diag);
        defer solid.deinit();
        try expectValid(&solid);
        for ([_]vec.Vec2{ from, to }) |p| {
            var kept = false;
            for (solid.vertices.items) |v| kept = kept or std.meta.eql(solid.geometry.point(v.point), .{ p[0], p[1], 0 });
            try testing.expect(kept);
        }
    }
}
