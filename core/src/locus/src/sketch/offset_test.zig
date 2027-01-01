//! Offsets against closed forms: a square grown with each join, shrunk, shrunk to nothing;
//! a circle; a plate with a hole, whose hole shrinks as the plate grows; a sliver shrunk
//! past its width; a U whose slot is narrower than the offset, shrunk with each join and
//! grown shut; a square less a quarter disc, whose two cusps get each join, grown and as
//! a hole shrunk.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const Code = @import("../diagnostics.zig").Code;
const Body = @import("../topology/body.zig").Body;
const primitives = @import("../construct/primitives.zig");
const transform = @import("../construct/transform.zig");
const mass = @import("../measure/mass.zig");
const query = @import("query.zig");
const boolean = @import("boolean.zig");
const offset = @import("offset.zig");
const hull = @import("hull.zig");
const test_bodies = @import("../construct/test_bodies.zig");
const check = @import("../topology/check.zig");
const overlap = @import("overlap.zig");
const oracle = @import("../boolean/oracle_test.zig");
const test_helpers = @import("../test_helpers.zig");
const test_moves = @import("../test_moves.zig");
const areaOf = test_helpers.areaOf;
const movedPoint = test_helpers.movedPoint;

const InputEdge = @import("overlay.zig").InputEdge;
const tol = Tolerance.fromZone(1e-5);
const PI = std.math.pi;
const Vec2 = vec.Vec2;

/// The seam family (the test of a segment of a disc grown twice): the disc's radius about
/// the origin and the angle its arc runs through; how far short of its circle's seam (the
/// point to +x of the centre, where an arc across it is two edges, D7) the arc starts, or
/// past it ends, each but the last (a control) leaving a piece of the grown arc within the
/// zone of its chord (`√(8·zone/r)`, 4e-3 at the grown radius, is the most), the second
/// the find's (the nightly of 2026-11-20, bm); the two offsets; and the side of the square
/// plate the segment is a hole of.
const SEGMENT_RADIUS: f64 = 4;
const SEGMENT_ANGLE: f64 = 2;
const SEAM_GAPS = [_]f64{ 3e-4, 1.2e-3, 3e-3, 0.3 };
const SEAM_OFFSETS = [2]f64{ 1, 1.5 };
const SEAM_PLATE: f64 = 40;
/// How near a twice-offset sheet's area is to its closed form, and to the control's.
const SEAM_AREA_CLOSE: f64 = 1e-9;
/// The cusp family (the spandrel's cusps grown with miters, turned and moved out): the
/// offsets (the find's 2e-5 leaves the spandrel's bands under the sheet's size rules and is
/// refused; the miter's reach, δ over the tangents' cross, goes by the cross at any δ);
/// the miter limits, the least and past any cusp's reach (the 2D chain fuzzer's
/// find dh drew `floatMax`); the moves, as the chain fuzzer moves a sheet whole (a turn
/// about z, then a shift), the find's first; and how near each area is to the closed form.
const CUSP_OFFSETS = [_]f64{ 1e-3, 0.5 };
const CUSP_LIMITS = [_]f64{ 2, 1e3, std.math.floatMax(f64) };
/// The miter tip's family (`offset.miterPoint`, the audit of 2026-12-07): turns from a hair
/// to just short of a cusp (the angular tolerance, `1 − cos` 1e-4, is 0.014 short of a half
/// turn), offsets grown and shrunk, small and large, and the corners' places: near the
/// origin and far, each mirrored in the plane and turned.
const MITER_TURNS = [_]f64{ 1e-8, 1e-6, 1e-4, 1e-2, 0.5, 1, 2, 3, PI - 0.02 };
const MITER_DELTAS = [_]f64{ 0.5, -0.5, 50, -50 };
const MITER_CORNERS = [_]Vec2{ .{ 1.25, -0.75 }, .{ 3e5, -2e5 } };
const MITER_HEADINGS = [_]f64{ 0, 0.3, 2 };
const CUSP_MOVES = [_]struct { angle: f64, shift: Vec2 }{
    .{ .angle = 0.014142253477512098, .shift = .{ 1e5, -2e5 } },
    .{ .angle = 0, .shift = .{ 0, 0 } },
    .{ .angle = 0, .shift = .{ 1e5, -2e5 } },
    .{ .angle = 0.3, .shift = .{ 0, 0 } },
    .{ .angle = 0.3, .shift = .{ 1e5, -2e5 } },
};
const CUSP_AREA_CLOSE: f64 = 1e-9;
/// The short bevels' family (find lu): how far a pentagon is grown and shrunk, in zones, its bevels
/// 1.1 to 1.6 zones long, each held by a side; its corners' angles about its middle and its radii;
/// and how it is laid.
const SHORT_BEVELS = [_]f64{ 1.04, 1.07, 1.11, 1.19 };
const SHORT_BEVEL_CORNERS = [_][5]f64{ .{ 0, 1.2566, 2.5133, 3.7699, 5.0265 }, .{ 0.1, 1.3, 2.7, 3.8, 5.1 }, .{ 0, 1.1, 2.4, 3.9, 5.2 } };
const SHORT_BEVEL_RADII = [_]f64{ 3, 40, 500 };
const SHORT_BEVEL_TURNS = [_]f64{ 0, 0.3, 2.1 };
const SHORT_BEVEL_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 30, -20 }, .{ 1e4, 2e4 }, .{ 1e5, -2e5 } };
/// The teeth's family (find sa): a star's points, its tips' and roots' radii, and how far it is
/// moved: past several of its teeth.
const TEETH_POINTS = [_]usize{ 200, 600 };
const TEETH_TIPS: f64 = 10;
/// How many teeth a star has that is shrunk to its middle, and how far its roots are from it.
const COVER_TEETH = 41;
const COVER_ROOTS: f64 = 6;
const TEETH_ROOTS: f64 = 7;
const TEETH_BY: f64 = 0.5;
/// The small teeth's family: a hundred slots about a circle, the teeth between them ending in half
/// discs 1.3e-3 across, their corners off the circles by up to `SMALL_OFF`, grown over three of
/// them; and how many such are drawn.
const SMALL_TEETH = 100;
const SMALL_TIPS: f64 = 0.06;
const SMALL_ROOTS: f64 = 0.0428;
const SMALL_OFF: f64 = 6e-5;
const SMALL_BY: f64 = 0.0045;
const SMALL_DRAWN = 12;
/// How many of them, each drawn mirrored too, are made at least.
const SMALL_MADE: usize = 8;
/// Two outlines asked about together (find sa): `ASKED_ONCE`'s corners, the side from
/// `ASKED_ARC_AT` an arc, clockwise, about `ASKED_CENTRE`, whose band is made with its cuts and refused below the
/// feature size with every region whole; and `ASKED_OFTEN`'s, far beside it, whose cuts are asked
/// after more than eight times until all are clear. Every digit counts: rounded, the first is
/// made either way.
const ASKED_ONCE = [_]Vec2{
    .{ 0.056151812305962785, 0.0013184005947017574 },
    .{ 0.06053183248414036, 0.021082910023138324 },
    .{ 0.053404130462530515, 0.02260542039364116 },
    .{ 0.04495699402717909, 0.023719524030539913 },
    .{ 0.044290130981288145, -0.043507165726597796 },
    .{ 0.048658821661789774, -0.03955874081460353 },
    .{ 0.05521351052735456, -0.04142852029510725 },
    .{ 0.04378096535704392, -0.0034748556110554157 },
    .{ 0.05286923004776574, -0.0012352868559176416 },
};
const ASKED_ARC_AT = 4;
const ASKED_CENTRE: Vec2 = .{ 0.05834697270147797, -0.05466914439627458 };
const ASKED_RADIUS: f64 = 0.017949500465717385;
const ASKED_OFTEN = [_]Vec2{
    .{ 0.007500842768079891, 0.004500505660847935 },
    .{ 0.0062507023067332424, 0.0037504213840399447 },
    .{ 0.0249528036084791, -0.010031127061845509 },
    .{ 0.005000561845386594, 0.003000337107231956 },
    .{ 0.023727665956359386, -0.010766209653117337 },
    .{ 0.07750870860349221, 0.021502415935162354 },
    .{ 0.055006180299252534, 0.03300370817955152 },
    .{ 0.038754354301746105, -0.001750196645885307 },
    .{ 0.018752106920199726, 0.011251264152119834 },
    .{ 0.01750196645885308, 0.010501179875311848 },
    .{ 0.03625407337905281, -0.003250365199501286 },
    .{ 0.016251825997506433, 0.009751095598503859 },
    .{ 0.03500393291770616, -0.004000449476309272 },
    .{ 0.015001685536159782, 0.00900101132169587 },
    .{ 0.03372878964713258, -0.004765535438653423 },
    .{ 0.013751545074813134, 0.00825092704488788 },
    .{ 0.032453646376558995, -0.005530621400997571 },
    .{ 0.012501404613466485, 0.007500842768079889 },
    .{ 0.03125351153366621, -0.0062507023067332424 },
    .{ 0.011251264152119838, 0.006750758491271902 },
    .{ 0.030003371072319564, -0.00700078658354123 },
    .{ 0.010001123690773188, 0.006000674214463912 },
    .{ 0.028753230610972912, -0.0077508708603492215 },
    .{ 0.00875098322942654, 0.005250589937655924 },
    .{ 0.027503090149626267, -0.00850095513715721 },
};
const ASKED_BESIDE: f64 = 50;
const ASKED_BY: f64 = -0.046880267300499316;
const ASKED_MITER: f64 = 5;
/// A pit in a plate, its bottom a dome of `DOME_RADIUS` that ends `DOME_ANGLE` either side of its top,
/// where the pit's walls stand straight up `PIT_HIGH`; how far the plate is shrunk, past the dome's
/// centre (0, 0); and how far below the centre, within that of the dome, the sheet is asked.
const DOME_RADIUS: f64 = 1;
const DOME_ANGLE: f64 = 1;
const PIT_HIGH: f64 = 5;
const DOME_PLATE: f64 = 20;
const DOME_SHRUNK: f64 = 2.5;
const DOME_BELOW = [_]f64{ 0.1, 0.5, 1, 1.4 };
/// The fine circle's family (find se): a regular polygon's sides about `ROUND_RADIUS` and how far
/// it is shrunk, each corner of whose band has two vertices within the zone of the corner's other
/// side. The last's pairs lie a third of a side apart, and the other pairing of its vertices,
/// across a side, is within the zone too. The outline's first point, and where it is.
const ROUND_RADIUS: f64 = 20;
const ROUND_SHRUNK = [_]struct { sides: usize, by: f64 }{ .{ .sides = 1200, .by = 0.5 }, .{ .sides = 1600, .by = 1 }, .{ .sides = 2000, .by = 2 }, .{ .sides = 3200, .by = 5 } };
const ROUND_STARTS = [_]usize{ 0, 1, 777 };
const ROUND_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 1e3, -2e3 } };
/// The miter-limit family (a triangle whose apex miter, grown by 1 with the limit 2, reaches
/// the limit, the zone and `MITER_STEPS` steps of `MITER_STEP` more): from far inside the
/// band at 3e5 (4e-9) to past the band in place (2.8e-14); the places it is drawn at (a
/// turn, then a mirror in x when set, then a shift).
const MITER_STEP: f64 = 5e-12;
const MITER_STEPS: i32 = 40;
const MITER_PLACES = [_]struct { angle: f64, mirrored: bool, shift: Vec2 }{
    .{ .angle = 0, .mirrored = false, .shift = .{ 0, 0 } },
    .{ .angle = 0, .mirrored = false, .shift = .{ 3e5, -2e5 } },
    .{ .angle = 0, .mirrored = true, .shift = .{ 0, 0 } },
    .{ .angle = 0.3, .mirrored = false, .shift = .{ 0, 0 } },
    .{ .angle = 0.3, .mirrored = true, .shift = .{ 3e5, -2e5 } },
};
/// The radius of the rounded corner of the square whose arc's end is given off its
/// circle, and how far inside the circle the end is given, in zones (the overlay welds an
/// end within the zone; an outline is taken with one).
const OFF_CIRCLE_RADIUS: f64 = 5e-5;
const OFF_CIRCLE_INSIDE = [_]f64{ 0, 0.5, 0.9, -0.9 };
/// How far that square is grown, and how close its grown area comes to the closed form of
/// the square's (the corner's rounding and the end's shift are within the zone times the
/// perimeter).
const OFF_CIRCLE_GROWTHS = [_]f64{ 1, 5 };
const OFF_CIRCLE_CLOSE: f64 = 1e-3;
/// The touch family (the test of a hole touching itself where its side is tangent to a
/// disc, shrunk with caps, find fi): the plate; the hole, a band across which the disc
/// reaches, less the disc, its left side a line or a circle's arc about a centre to its
/// right (its leftmost point the touch); the touch, the disc's radius, the band's right
/// end, half height and left end beyond the circle's arc, and that circle's radius; how far
/// the disc's centre is moved off the touch across the side (none: tangent; into the side
/// by less than its crossings' welding needs, one vertex, or clear of it, two; away within
/// the zone, a touch, D26); the shrinks and joins; the moves (a turn about z, then a
/// shift, as the 2D chain fuzzer moves a sheet whole, the find's among them), where a
/// rounding sets the line or arc crossing the disc 2e-5 apart or touching it; and how near
/// a moved area comes to the one in place.
const TOUCH_PLATE = [2]Vec2{ .{ -2, -4 }, .{ 16, 12 } };
const TOUCH_POINT: Vec2 = .{ 4.5, 4 };
const TOUCH_DISC_RADIUS: f64 = 0.5;
const TOUCH_BAND_RIGHT: f64 = 7;
const TOUCH_BAND_HALF: f64 = 0.4;
const TOUCH_BAND_PAST: f64 = 1;
const TOUCH_SIDE_RADIUS: f64 = 3;
const TOUCH_GAPS = [_]f64{ 0, -2e-11, -1e-7, 1e-6 };
const TOUCH_SHRINKS = [_]f64{ 0.7, 1, 1.5 };
const TOUCH_JOINS = [_]offset.Join{ .square, .miter };
const TOUCH_MOVES = [_]struct { angle: f64, shift: Vec2 }{
    .{ .angle = 0, .shift = .{ 0, 0 } },
    .{ .angle = PI / 2.0, .shift = .{ 0, 0 } },
    .{ .angle = 0.3, .shift = .{ 1e5, -2e5 } },
    .{ .angle = PI / 4.0, .shift = .{ 2e6, -3e6 } },
    .{ .angle = 1e-6, .shift = .{ 2e6, -3e6 } },
    .{ .angle = PI / 4.0, .shift = .{ -3e6, 2e6 } },
    .{ .angle = 0.7, .shift = .{ 3e6, 3e6 } },
    .{ .angle = 2.1, .shift = .{ -2.5e6, -2.5e6 } },
};
const TOUCH_AREA_CLOSE: f64 = 1e-4;
/// The face-down family (find la): a square plate of side `DOWN_SIDE` with a round hole of
/// `DOWN_HOLE` at its middle, and a disc of `DOWN_SIDE`'s half, each moved whole and offset
/// by each of `DOWN_OFFSETS`; how near each area is to its closed form (3e5 out a
/// coordinate rounds by 6e-11).
const DOWN_SIDE: f64 = 10;
const DOWN_HOLE: f64 = 2;
const DOWN_OFFSETS = [_]f64{ 1, 1e-2, 5e-5, -5e-5, -1e-2, -1 };
const DOWN_JOINS = [_]offset.Join{ .round, .miter, .bevel, .square };
const DOWN_MITER: f64 = 2;
const DOWN_AREA_CLOSE: f64 = 1e-8;
/// The end-touch family (the test of a segment of a disc touching another sheet's side where
/// an arc is tangent to it, united and grown, find fs): the circle, about
/// `END_TOUCH_CENTRE` through `END_TOUCH_POINT`, at 45° from it, the touch; the segment's
/// arc ending at the touch, its chord from `END_TOUCH_CHORD` (the find's), or running on
/// through it to the point opposite that, its chord a diameter. The other sheet's side
/// there is the circle's tangent, a square's side through the touch or a triangle's from its
/// corner there, or the circle mirrored in the touch, a half disc's arc running through it
/// (from `END_TOUCH_FAR` round to the point opposite) or starting there (round to the
/// point opposite the touch): an end on the other curve, a T-junction, each way round, a line's and
/// an arc's. The growths and joins (the find's 1.5 with miters, and each join's corner at
/// the touch); the miter limit (the find's); the moves (a turn about z, then a shift, as
/// the 2D chain fuzzer moves a sheet whole, the find's second), where a rounding sets the
/// curves across each other, crossing at the touch and 3.6e-5 on; and how near a moved area
/// comes to the one in place (the rounding of the sheet's coordinates along its perimeter
/// at 3.6e6, 2e-8, many times).
const END_TOUCH_CENTRE: Vec2 = .{ 3, -1 };
const END_TOUCH_POINT: Vec2 = .{ 5, 1 };
const END_TOUCH_CHORD: Vec2 = .{ 1, 1 };
const END_TOUCH_SQUARE = [4]Vec2{ .{ 4, 2 }, .{ 6, 0 }, .{ 8, 2 }, .{ 6, 4 } };
const END_TOUCH_TRIANGLE = [3]Vec2{ .{ 5, 1 }, .{ 7, -1 }, .{ 8, 3 } };
const END_TOUCH_FAR: Vec2 = .{ 5, 5 };
const END_TOUCH_GROWTHS = [_]f64{ 0.5, 1.5, 2.5 };
const END_TOUCH_JOINS = [_]offset.Join{ .miter, .square, .bevel, .round };
const END_TOUCH_LIMIT: f64 = 4;
const END_TOUCH_MOVES = [_]struct { angle: f64, shift: Vec2 }{
    .{ .angle = 0, .shift = .{ 0, 0 } },
    .{ .angle = 0.014142253476507214, .shift = .{ 2e6, -3e6 } },
    .{ .angle = PI / 2.0, .shift = .{ 0, 0 } },
    .{ .angle = 0.3, .shift = .{ 1e5, -2e5 } },
    .{ .angle = PI / 4.0, .shift = .{ 2e6, -3e6 } },
    .{ .angle = 1e-6, .shift = .{ 3.6e6, 0 } },
    .{ .angle = PI / 4.0, .shift = .{ -3e6, 2e6 } },
    .{ .angle = 0.7, .shift = .{ 3e6, 3e6 } },
    .{ .angle = 0.014142253476507214, .shift = .{ -2.5e6, -2.5e6 } },
};
const END_TOUCH_AREA_CLOSE: f64 = 1e-6;
/// The cap family (find if): the 2D chain fuzzer's quadrilateral, whose corner at (1, 6)
/// turns 101°, grown square by `CAP_GROWTHS` (each cap's end `δ·tan(θ/4)` past its
/// offset's: the find's 2e-5 puts it 9.5e-6 past, within the zone; 3e-5 puts it 1.4e-5
/// past, a control), then bevelled `CAP_BEVEL` out, which turns the short edge the cap
/// leaves into 0.5 of reach; the loop started at each vertex, turned (the find's turn
/// among them), mirrored in x and y and moved near and far (the find's shift among them);
/// the areas alike to the rounding far out.
const CAP_SHEET = [4]Vec2{ .{ 1, 5 }, .{ 2, 0 }, .{ 6, 5 }, .{ 1, 6 } };
const CAP_GROWTHS = [_]f64{ 2e-5, 3e-5 };
const CAP_BEVEL: f64 = 1.5;
const CAP_TURNS = [_]f64{ 0, 1e-9, PI / 2.0, 0.3 };
const CAP_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 }, .{ 2e6, -3e6 } };
const CAP_AREA_CLOSE: f64 = 1e-5;
/// The multiplicity family (find ij): the 2D chain fuzzer's ring touching itself at (5, 0),
/// its edge from (0, 2) to (5, 0) an arc bulging −1 clockwise, a lens between that arc and
/// the line to (2, 4) touching a triangle at (5, 0). Grown by `WELD_GROWTHS` with bevels,
/// the triangle's side's offset end, the arc's moved end and the bevel's end there lie
/// within the zone of each other (`δ·0.38`, within it below 2.64e-5; 3e-5 a control), the
/// arc's end computed twice, then bevelled `WELD_BEVEL` out (limit `WELD_LIMIT`), which
/// turns the 3.8e-5 edge the weld leaves into 1.5 of reach; the ring started at each
/// point, turned, mirrored in x and y and moved near and far (the find's turn and shift
/// among them); the areas alike to the rounding far out.
const WELD_RING = [8]Vec2{ .{ 2, 4 }, .{ 5, 6 }, .{ 3, 4 }, .{ 0, 2 }, .{ 5, 0 }, .{ 3, 2 }, .{ 1, 2 }, .{ 5, 0 } };
/// The ring's arc: its edge from point `WELD_ARC`, the centre `WELD_BULGE` of the
/// half-chord off the chord's middle (the fuzzer's `BULGES`), clockwise.
const WELD_ARC = 3;
const WELD_BULGE: f64 = -1;
const WELD_GROWTHS = [_]f64{ 1.52e-5, 2e-5, 2.5e-5, 3e-5 };
const WELD_BEVEL: f64 = 1.5;
const WELD_LIMIT: f64 = 4;
const WELD_STARTS = [_]usize{ 0, 3, 4, 7 };
/// The turns and shifts a fuzz find's family is moved by, near and far (the finds' own
/// among them), and how near the areas come.
const FIND_TURNS = [_]f64{ 0, PI / 2.0, PI, 0.3, 0.014142253477512098 };
const FIND_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 1e3, -2e3 }, .{ 1e5, -2e5 }, .{ 2e6, -3e6 } };
const FIND_AREA_CLOSE: f64 = 1e-5;
/// The tie family (find ik): the 2D chain fuzzer's triangle grown 2e-5 bevelled, then by
/// `TIE_GROWTHS` square, each 45° corner of the bevel capped with ends within the zone
/// past its offsets' (`Band.capEnd`): two ways as few merge each cap's pieces, one keeping
/// the cap's first end, one its second, whose strays differ by 6.5e-11 through the runs
/// on to the far ends of the offset lines; then bevelled `WELD_BEVEL` out (limit
/// `WELD_LIMIT`); the loop started at each vertex, turned, mirrored and moved near and far.
const TIE_TRIANGLE = [3]Vec2{ .{ 5, 3 }, .{ 2, 6 }, .{ 4, 2 } };
const TIE_BEVEL: f64 = 2e-5;
const TIE_GROWTHS = [_]f64{ 1.5e-5, 2e-5, 2.5e-5 };
/// The family of a hole's ray under an arc's end off its circle (find jz): the 2D chain fuzzer's sheet of three rings (the
/// fuzzer's points, `~bulge` an arc, `c` clockwise), grown by `NEAREST_GROWTHS` with
/// `NEAREST_JOINS` (the find's 2e-5 round, which leaves an arc's end welded 9.3e-6 off its
/// circle at a cluster of vertices a hole's ray passes); each reordered by
/// `NEAREST_SEEDS` (the find's first) as well as its own seed, turned, mirrored and moved
/// near and far.
const NEAREST_RINGS = [_][]const RingPoint{
    &.{ .{ .p = .{ 0, 4 } }, .{ .p = .{ 4, 6 } }, .{ .p = .{ 0, 0 } }, .{ .p = .{ 4, 2 } }, .{ .p = .{ 1, 2 }, .bulge = -1, .ccw = false }, .{ .p = .{ 5, 6 }, .bulge = 0.5 }, .{ .p = .{ 0, 6 } } },
    &.{ .{ .p = .{ 3, 2 }, .bulge = -0.5, .ccw = false }, .{ .p = .{ 1, 3 } }, .{ .p = .{ 3, 3 } }, .{ .p = .{ 1, 1 } }, .{ .p = .{ 4, 6 }, .bulge = -0.5 } },
    &.{ .{ .p = .{ 1, 5 } }, .{ .p = .{ 5, 2 }, .bulge = -0.5 }, .{ .p = .{ 3, 1 }, .bulge = -0.5, .ccw = false }, .{ .p = .{ 6, 4 } } },
};
const NEAREST_EDGES = 16;
const NEAREST_GROWTHS = [_]f64{ 2e-5, 3e-5 };
/// The shifts it is moved by (`FIND_SHIFTS`' nearest two: farther out the sheet's
/// features are under the minimum feature size at its coordinates).
const NEAREST_SHIFTS = FIND_SHIFTS[0..2];
const NEAREST_JOINS = [_]offset.Join{ .round, .bevel };
/// The sheet's area and the length of its loops, by which it grows.
const NEAREST_AREA: f64 = 14.2046037735;
const NEAREST_PERIMETER: f64 = 76.8700800622;
const NEAREST_SEEDS = [_]u64{ 2302457853240212298, 1, 2 };

/// Distances past the scale guard's at this zone (1e7), and past every sheet's here and under it.
const PAST_GUARD = [_]f64{ 1.0000001e7, 1e8, 1e9, 1e150, 1e308, std.math.floatMax(f64) };
const PAST_SHEET = [_]f64{ 60, 1e4, 9.99e6 };
const JOINS = [_]offset.Join{ .round, .miter, .bevel, .square };
/// A disc, a triangle with a hole and a bent quadrilateral, given in every order.
const ORDER_RINGS = 4;
const ORDERS = [_][ORDER_RINGS]usize{ .{ 0, 1, 2, 3 }, .{ 3, 2, 1, 0 }, .{ 1, 3, 0, 2 }, .{ 2, 0, 3, 1 } };
/// Three arms about the origin between three cusps this far from it, each side of an arm an arc of
/// `ARM_RADIUS` that leaves its cusp straight out: a triangle through the cusps no bevel covers.
const CUSP_AT: f64 = 1;
const ARM_RADIUS: f64 = 5;
const CUSP_LEFT: f64 = 3 * @sqrt(3.0) * CUSP_AT * CUSP_AT;

/// `sheet` offset by `delta` with `join` (a miter's limit 2), ending alike with the sheet
/// reordered (`oracle.expectReorderedEnded`).
fn grown(sheet: *const Body, delta: f64, join: offset.Join, diag: *Diagnostics) !Body {
    const mark = diag.findings.items.len;
    var ended = offset.offset(talloc.allocator(), sheet, delta, join, 2, .{}, diag);
    errdefer if (ended) |*m| m.deinit() else |_| {};
    try oracle.expectReorderedEnded(&.{sheet}, .{ .offset = .{ .delta = delta, .join = join, .limit = 2 } }, &ended, diag, mark);
    return ended;
}

const RingPoint = test_bodies.RingPoint;

fn bulged(rings: []const []const RingPoint, diag: *Diagnostics) !Body {
    return test_bodies.ringSheet(talloc.allocator(), tol, rings, diag);
}

test "offset: a square by one, with each join; shrunk; shrunk to nothing" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sq = try primitives.square(talloc.allocator(), tol, 4, 4, false, &diag);
    defer sq.deinit();

    var round = try grown(&sq, 1, .round, &diag);
    defer round.deinit();
    try testing.expectApproxEqRel(16 + 16 + PI, try areaOf(&round), 1e-12);
    try testing.expectEqual(@as(usize, 8), round.counts().edges);

    var miter = try grown(&sq, 1, .miter, &diag);
    defer miter.deinit();
    try testing.expectApproxEqRel(@as(f64, 36), try areaOf(&miter), 1e-12);
    try testing.expectEqual(@as(usize, 4), miter.counts().edges);

    var bevel = try grown(&sq, 1, .bevel, &diag);
    defer bevel.deinit();
    try testing.expectApproxEqRel(@as(f64, 34), try areaOf(&bevel), 1e-12);

    // The cap is a chord at distance one from the corner: each corner loses (2 − √2)²/2
    var square = try grown(&sq, 1, .square, &diag);
    defer square.deinit();
    try testing.expectApproxEqRel(36 - 2 * (2 - @sqrt(2.0)) * (2 - @sqrt(2.0)), try areaOf(&square), 1e-12);

    var shrunk = try grown(&sq, -1, .round, &diag);
    defer shrunk.deinit();
    try testing.expectApproxEqRel(@as(f64, 4), try areaOf(&shrunk), 1e-12);
    try testing.expectEqual(@as(usize, 4), shrunk.counts().edges);

    var gone = try grown(&sq, -3, .round, &diag);
    defer gone.deinit();
    try testing.expect(gone.isEmpty());
}

test "offset: a round join at a vertex three faces share is one arc, not three on one circle" {
    // Three rings through (0, 3) (the fuzzer's): each face's round join about it is
    // computed by its own arithmetic, a bit apart; the overlay welds the centres, so
    // the joins' overlapping pieces are one edge each, and no two edges share their ends
    // and circle
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const a0 = [_]Vec2{ .{ 0, 3 }, .{ 1, 2 }, .{ 2, 3 } };
    const a1 = [_]Vec2{ .{ 0, 3 }, .{ 3, 6 }, .{ 0, 2 } };
    const a2 = [_]Vec2{ .{ 4, 4 }, .{ 0, 3 }, .{ 6, 2 }, .{ 3, 0 }, .{ 6, 1 } };
    var sheet = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &a0, &a1, &a2 }, &diag);
    defer sheet.deinit();
    var rounded = try offset.offset(talloc.allocator(), &sheet, 1.5, .round, 3, .{}, &diag);
    defer rounded.deinit();
    for (rounded.edges.items, 0..) |e, i| {
        if (e.flags.tombstone) continue;
        for (rounded.edges.items[0..i]) |other| {
            if (other.flags.tombstone) continue;
            const same_ends = (other.start == e.start and other.end == e.end) or (other.start == e.end and other.end == e.start);
            try testing.expect(!(same_ends and other.curve.kind == e.curve.kind and e.curve.kind == .circle));
        }
    }
    try testing.expectEqual(@as(usize, 1), rounded.counts().faces);
}

test "offset: a circle keeps its centre; a plate with a round hole grows as its hole shrinks; a miter past its limit is squared" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var disc = try primitives.circle(talloc.allocator(), tol, 2, &diag);
    defer disc.deinit();
    var bigger = try grown(&disc, 1, .miter, &diag);
    defer bigger.deinit();
    try testing.expectApproxEqRel(PI * 9, try areaOf(&bigger), 1e-12);
    try testing.expectEqual(@as(usize, 2), bigger.counts().edges);
    var smaller = try grown(&disc, -1, .round, &diag);
    defer smaller.deinit();
    try testing.expectApproxEqRel(PI, try areaOf(&smaller), 1e-12);

    var plate = try primitives.square(talloc.allocator(), tol, 10, 10, false, &diag);
    defer plate.deinit();
    var hole = try transform.transform(talloc.allocator(), &disc, &mat.Affine.translate(.{ 5, 5, 0 }), .{}, &diag);
    defer hole.deinit();
    var pierced = try boolean.boolean(talloc.allocator(), &.{ &plate, &hole }, .difference, .{}, &diag);
    defer pierced.deinit();
    var thicker = try grown(&pierced, 1, .round, &diag);
    defer thicker.deinit();
    try testing.expectApproxEqRel(100 + 40 + PI - PI, try areaOf(&thicker), 1e-12);
    try testing.expectEqual(@as(usize, 2), thicker.counts().loops);
    // Shrunk by two, the hole is gone and the plate is 6 by 6, the hole having grown to
    // radius 4: a 6 × 6 square less what a circle of radius 4 about its centre takes
    var thinner = try grown(&pierced, -2, .round, &diag);
    defer thinner.deinit();
    try testing.expect(try areaOf(&thinner) < 36);
    try testing.expect(try areaOf(&thinner) > 0);

    // A sharp corner: the miter of a thin triangle's point reaches past the limit and is
    // squared off, so the grown triangle has less area than a miter of twice the limit
    // would give it
    const spike = [_]vec.Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 0, 1 } };
    var tri = try primitives.polygon(talloc.allocator(), tol, &spike, &diag);
    defer tri.deinit();
    var capped = try grown(&tri, 1, .miter, &diag);
    defer capped.deinit();
    var reaching = try offset.offset(talloc.allocator(), &tri, 1, .miter, 30, .{}, &diag);
    defer reaching.deinit();
    try testing.expect(try areaOf(&capped) < try areaOf(&reaching));
    try testing.expectEqual(@as(usize, 3), reaching.counts().edges);
}

test "offset: a sliver shrunk past its width is gone; grown, it is the sliver, its perimeter's band and a disc" {
    // The fuzzer's find (2026-11-08): the raw outline of a sliver shrunk past its width
    // turns inside out with positive winding, which the classic recipe kept as a region
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const sliver = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 5, 0.1 } };
    var tri = try primitives.polygon(talloc.allocator(), tol, &sliver, &diag);
    defer tri.deinit();
    var gone = try grown(&tri, -1, .round, &diag);
    defer gone.deinit();
    try testing.expect(gone.isEmpty());
    // A convex region grown by d (round): its area, its perimeter times d, and πd²
    var fat = try grown(&tri, 1, .round, &diag);
    defer fat.deinit();
    const perimeter = 10 + 2 * @sqrt(25.0 + 0.01);
    try testing.expectApproxEqRel(0.5 + perimeter + PI, try areaOf(&fat), 1e-12);
    // The fuzzer's own sliver, of area 0.0019, and the whole of its chain's first offset
    const tiny = [_]Vec2{ .{ 2.5, 2 }, .{ 2.6, 2 }, .{ 2.5926, 2.037 } };
    var small = try primitives.polygon(talloc.allocator(), tol, &tiny, &diag);
    defer small.deinit();
    var nothing = try grown(&small, -1, .round, &diag);
    defer nothing.deinit();
    try testing.expect(nothing.isEmpty());
    // A disc shrunk past its radius: the arcs' sweeps pass the centre
    var disc = try primitives.circle(talloc.allocator(), tol, 2, &diag);
    defer disc.deinit();
    var no_disc = try grown(&disc, -3, .round, &diag);
    defer no_disc.deinit();
    try testing.expect(no_disc.isEmpty());
    // A plate's hole narrower than the growth fills: the hole's arcs swept past their centre
    var plate = try primitives.square(talloc.allocator(), tol, 10, 10, false, &diag);
    defer plate.deinit();
    var hole = try transform.transform(talloc.allocator(), &disc, &mat.Affine.translate(.{ 5, 5, 0 }), .{}, &diag);
    defer hole.deinit();
    var pierced = try boolean.boolean(talloc.allocator(), &.{ &plate, &hole }, .difference, .{}, &diag);
    defer pierced.deinit();
    var filled = try grown(&pierced, 3, .round, &diag);
    defer filled.deinit();
    try testing.expectApproxEqRel(100 + 120 + 9 * PI, try areaOf(&filled), 1e-12);
    try testing.expectEqual(@as(usize, 1), filled.counts().loops);
}

test "offset: a U with a slot narrower than the offset, shrunk with each join and grown shut" {
    // A 6 by 7 plate with a slot one wide and four deep from its top: shrunk by one, a U
    // again (legs half wide, base one high, area 8) whose inner corners the join shapes:
    // round leaves the square between the sweeps less a quarter disc at each, bevel half
    // of it, miter nothing
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const outline = [_]Vec2{ .{ 0, 0 }, .{ 6, 0 }, .{ 6, 7 }, .{ 3.5, 7 }, .{ 3.5, 3 }, .{ 2.5, 3 }, .{ 2.5, 7 }, .{ 0, 7 } };
    var u = try primitives.polygon(talloc.allocator(), tol, &outline, &diag);
    defer u.deinit();
    var round = try grown(&u, -1, .round, &diag);
    defer round.deinit();
    try testing.expectApproxEqRel(8 + 2 * (1 - PI / 4.0), try areaOf(&round), 1e-12);
    try testing.expectEqual(@as(usize, 1), round.counts().faces);
    var bevel = try grown(&u, -1, .bevel, &diag);
    defer bevel.deinit();
    try testing.expectApproxEqRel(@as(f64, 9), try areaOf(&bevel), 1e-12);
    var miter = try grown(&u, -1, .miter, &diag);
    defer miter.deinit();
    try testing.expectApproxEqRel(@as(f64, 8), try areaOf(&miter), 1e-12);
    try testing.expectEqual(@as(usize, 8), miter.counts().edges);
    // Grown by one, the slot closes (every point of it is within half of a wall) but
    // for the notch at its mouth beyond the reach of the two corners' discs: the grown
    // plate, 68 + π, less 2∫₀^½ (1 − √(1 − u²)) du = 1 − √3/4 − π/6
    var shut = try grown(&u, 1, .round, &diag);
    defer shut.deinit();
    const notch = 1 - @sqrt(3.0) / 4.0 - PI / 6.0;
    try testing.expectApproxEqRel(68 + PI - notch, try areaOf(&shut), 1e-12);
    try testing.expectEqual(@as(usize, 1), shut.counts().loops);
}

test "offset: a grown sheet holds its sheet (the fuzzer's chain whose grown sheet was nothing)" {
    talloc.begin();
    defer talloc.end();
    // A union of two three-ring sheets grown by one: 1,063 input edges, 3,929 faces of
    // the overlay. A ray-crossing rule that counted a vertex differently on its line and
    // its arc nested the outer boundary in a face of no area and labelled nothing
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const a1 = [_]Vec2{ .{ 1, 3 }, .{ 3, 5 }, .{ 0, 2 }, .{ 6, 2 }, .{ 4, 0 }, .{ 1, 0 }, .{ 2, 1 }, .{ 6, 5 } };
    const a2 = [_]Vec2{ .{ 3, 1 }, .{ 1, 4 }, .{ 2, 2 }, .{ 0, 1 }, .{ 6, 1 }, .{ 2, 5 }, .{ 3, 0 } };
    const a3 = [_]Vec2{ .{ 4, 4 }, .{ 4, 6 }, .{ 4, 1 }, .{ 5, 1 }, .{ 1, 3 }, .{ 6, 5 }, .{ 2, 0 }, .{ 1, 6 } };
    var a = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &a1, &a2, &a3 }, &diag);
    defer a.deinit();
    const b1 = [_]Vec2{ .{ 3, 2 }, .{ 2, 1 }, .{ 0, 3 }, .{ 3, 6 }, .{ 2, 0 }, .{ 4, 2 }, .{ 0, 1 }, .{ 6, 4 } };
    const b2 = [_]Vec2{ .{ 6, 4 }, .{ 2, 3 }, .{ 3, 6 }, .{ 2, 5 }, .{ 3, 4 }, .{ 0, 3 }, .{ 0, 3 } };
    const b3 = [_]Vec2{ .{ 6, 4 }, .{ 4, 4 }, .{ 6, 6 }, .{ 6, 1 }, .{ 1, 5 }, .{ 2, 5 }, .{ 0, 2 }, .{ 1, 1 } };
    var b = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &b1, &b2, &b3 }, &diag);
    defer b.deinit();
    var u = try boolean.boolean(talloc.allocator(), &.{ &a, &b }, .@"union", .{}, &diag);
    defer u.deinit();
    var g = try offset.offset(talloc.allocator(), &u, 1, .round, 3, .{}, &diag);
    defer g.deinit();
    var both = try boolean.boolean(talloc.allocator(), &.{ &u, &g }, .intersection, .{}, &diag);
    defer both.deinit();
    try testing.expectApproxEqRel(try areaOf(&u), try areaOf(&both), 1e-9);
    try testing.expect(try areaOf(&g) > try areaOf(&u) + 20);
}

test "offset: a shrunk sheet lies within its sheet (the fuzzer's chain of 12,899 overlay edges)" {
    talloc.begin();
    defer talloc.end();
    // Three edges within a degree of one another at one vertex had no order in the
    // overlay's angular sort, and two lines through one vertex a fraction of a degree
    // apart were interned as one: the shrunk sheet came out as 43 slivers outside the
    // sheet
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const a1 = [_]Vec2{ .{ 1, 3 }, .{ 3, 5 }, .{ 0, 1 }, .{ 6, 5 }, .{ 4, 0 }, .{ 1, 4 }, .{ 2, 6 }, .{ 6, 1 } };
    const a2 = [_]Vec2{ .{ 3, 1 }, .{ 1, 3 }, .{ 2, 5 }, .{ 0, 0 }, .{ 6, 6 }, .{ 2, 2 }, .{ 3, 1 } };
    const a3 = [_]Vec2{ .{ 4, 3 }, .{ 4, 6 }, .{ 4, 0 }, .{ 5, 2 }, .{ 1, 1 }, .{ 6, 4 }, .{ 2, 5 }, .{ 1, 3 } };
    var a = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &a1, &a2, &a3 }, &diag);
    defer a.deinit();
    const b1 = [_]Vec2{ .{ 3, 6 }, .{ 4, 2 }, .{ 0, 4 }, .{ 3, 3 }, .{ 2, 3 }, .{ 4, 4 }, .{ 0, 4 }, .{ 4, 6 } };
    const b2 = [_]Vec2{ .{ 3, 1 }, .{ 0, 5 }, .{ 2, 5 }, .{ 1, 6 }, .{ 4, 1 }, .{ 2, 1 }, .{ 1, 5 } };
    const b3 = [_]Vec2{ .{ 5, 6 }, .{ 3, 3 }, .{ 6, 6 }, .{ 1, 5 }, .{ 2, 6 }, .{ 2, 1 }, .{ 2, 6 }, .{ 2, 2 } };
    var b = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &b1, &b2, &b3 }, &diag);
    defer b.deinit();
    var u = try boolean.boolean(talloc.allocator(), &.{ &a, &b }, .@"union", .{}, &diag);
    defer u.deinit();
    var s = try offset.offset(talloc.allocator(), &u, -1, .round, 3, .{}, &diag);
    defer s.deinit();
    var both = try boolean.boolean(talloc.allocator(), &.{ &u, &s }, .intersection, .{}, &diag);
    defer both.deinit();
    try testing.expectApproxEqRel(try areaOf(&s), try areaOf(&both), 1e-9);
    try testing.expect(try areaOf(&s) < try areaOf(&u));
}

test "offset: a grown sheet holds its sheet where a join arc is tangent to a neighbour's edge" {
    // The fuzzer's find (2026-11-09): a triangle's join arc about (2.5, 3.5) of radius
    // one half touches the other triangle's edge along y = 3 at (2.5, 3). The sheet's
    // edge and the band's coincident copy of it, measured from either end, put the
    // tangency's discriminant a rounding either side of zero: one was cut there and the
    // other not, and the map was not planar. Every vertex within the zone of an edge is
    // now a cut on it, whichever pair made the vertex
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const lower = [_]Vec2{ .{ 2.8, 3 }, .{ 2.6285714285714286, 3.2857142857142856 }, .{ 2.4, 3 } };
    const upper = [_]Vec2{ .{ 2.5, 3.5 }, .{ 2.647058823529412, 3.5294117647058822 }, .{ 2.3333333333333335, 4 } };
    var two = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &lower, &upper }, &diag);
    defer two.deinit();
    var fat = try offset.offset(talloc.allocator(), &two, 0.5, .round, 3, .{}, &diag);
    defer fat.deinit();
    try testing.expectEqual(@as(usize, 1), fat.counts().faces);
    var both = try boolean.boolean(talloc.allocator(), &.{ &two, &fat }, .intersection, .{}, &diag);
    defer both.deinit();
    try testing.expectApproxEqRel(try areaOf(&two), try areaOf(&both), 1e-9);
    // The whole chain: a difference of two three-ring sheets, grown by one half
    const a1 = [_]Vec2{ .{ 1, 3 }, .{ 3, 2 }, .{ 0, 2 }, .{ 3, 2 } };
    const a2 = [_]Vec2{ .{ 4, 1 }, .{ 1, 6 }, .{ 2, 1 }, .{ 2, 5 }, .{ 0, 1 }, .{ 2, 4 }, .{ 5, 4 }, .{ 0, 3 } };
    const a3 = [_]Vec2{ .{ 2, 1 }, .{ 0, 5 }, .{ 0, 2 }, .{ 0, 4 } };
    var a = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &a1, &a2, &a3 }, &diag);
    defer a.deinit();
    const b1 = [_]Vec2{ .{ 0, 4 }, .{ 6, 1 }, .{ 6, 1 }, .{ 0, 2 }, .{ 6, 5 }, .{ 5, 3 }, .{ 5, 5 }, .{ 1, 4 } };
    const b2 = [_]Vec2{ .{ 0, 3 }, .{ 5, 3 }, .{ 4, 5 }, .{ 0, 0 }, .{ 3, 3 }, .{ 1, 6 } };
    var b = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &b1, &b2 }, &diag);
    defer b.deinit();
    var d = try boolean.boolean(talloc.allocator(), &.{ &a, &b }, .difference, .{}, &diag);
    defer d.deinit();
    var g = try offset.offset(talloc.allocator(), &d, 0.5, .round, 3, .{}, &diag);
    defer g.deinit();
    var held = try boolean.boolean(talloc.allocator(), &.{ &d, &g }, .intersection, .{}, &diag);
    defer held.deinit();
    try testing.expectApproxEqRel(try areaOf(&d), try areaOf(&held), 1e-9);
}

test "offset: a shrunk sheet lies within its sheet where the nesting ray passes a rounding below a vertex" {
    // The fuzzer's find (2026-11-09): a hull less a sheet, shrunk by one half with square
    // joins. One shrunk face's leftmost vertex is (2.7071, 0.9999999999999999), and the
    // ray from it to −x passes one rounding below the sheet's vertex (2, 1), where two
    // edges come down through the ray to that vertex at the same computed x; the most
    // clockwise of them was taken as nearer, as for a vertex on the ray, and the face was
    // nested in the plane, outside its sheet
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const a1 = [_]Vec2{ .{ 3, 3 }, .{ 2, 0 }, .{ 1, 1 }, .{ 0, 1 }, .{ 2, 0 }, .{ 6, 2 } };
    const a2 = [_]Vec2{ .{ 6, 2 }, .{ 6, 1 }, .{ 5, 4 }, .{ 6, 1 }, .{ 1, 6 }, .{ 6, 4 } };
    const a3 = [_]Vec2{ .{ 2, 5 }, .{ 1, 4 }, .{ 0, 6 }, .{ 4, 3 }, .{ 5, 6 } };
    var a = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &a1, &a2, &a3 }, &diag);
    defer a.deinit();
    var h = try hull.hull(talloc.allocator(), &.{&a}, .{}, &diag);
    defer h.deinit();
    const b1 = [_]Vec2{ .{ 3, 4 }, .{ 5, 1 }, .{ 3, 5 }, .{ 6, 5 }, .{ 3, 0 }, .{ 2, 1 } };
    const b2 = [_]Vec2{ .{ 5, 3 }, .{ 1, 4 }, .{ 0, 4 }, .{ 0, 0 }, .{ 5, 0 }, .{ 0, 6 }, .{ 6, 1 }, .{ 1, 5 } };
    const b3 = [_]Vec2{ .{ 4, 6 }, .{ 0, 0 }, .{ 3, 4 }, .{ 1, 6 }, .{ 6, 5 }, .{ 1, 0 } };
    var b = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &b1, &b2, &b3 }, &diag);
    defer b.deinit();
    var d = try boolean.boolean(talloc.allocator(), &.{ &h, &b }, .difference, .{}, &diag);
    defer d.deinit();
    var s = try offset.offset(talloc.allocator(), &d, -0.5, .square, 4, .{}, &diag);
    defer s.deinit();
    var both = try boolean.boolean(talloc.allocator(), &.{ &d, &s }, .intersection, .{}, &diag);
    defer both.deinit();
    try testing.expectApproxEqRel(try areaOf(&s), try areaOf(&both), 1e-9);
}

test "offset: pieces smaller than the shrink are gone (the fuzzer's chain whose band line was tangent to a join)" {
    // A union of two three-ring sheets shrunk by a half leaves three pieces under a unit
    // across; shrunk by one and a half they are gone. A band line of the second shrink was
    // tangent to a join's circle: floating point said it missed, the arc's end was within
    // the zone of the line, and the cut there bent the line's piece across the arc with
    // no vertex at the crossing (overlay_test.zig has the geometry alone); the result was
    // eleven faces of area three, outside the sheet
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const a1 = [_]Vec2{ .{ 0, 3 }, .{ 6, 3 }, .{ 1, 5 }, .{ 0, 2 }, .{ 0, 6 } };
    const a2 = [_]Vec2{ .{ 2, 5 }, .{ 6, 1 }, .{ 5, 5 }, .{ 5, 0 }, .{ 3, 3 }, .{ 1, 3 } };
    const a3 = [_]Vec2{ .{ 1, 6 }, .{ 3, 5 }, .{ 4, 2 }, .{ 1, 5 }, .{ 1, 0 }, .{ 5, 4 }, .{ 0, 0 } };
    var a = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &a1, &a2, &a3 }, &diag);
    defer a.deinit();
    const b1 = [_]Vec2{ .{ 3, 2 }, .{ 0, 2 }, .{ 4, 4 }, .{ 5, 3 }, .{ 0, 1 }, .{ 6, 4 }, .{ 4, 0 }, .{ 3, 6 } };
    const b2 = [_]Vec2{ .{ 2, 6 }, .{ 0, 5 }, .{ 3, 1 }, .{ 0, 4 }, .{ 0, 1 }, .{ 0, 2 }, .{ 5, 4 }, .{ 0, 4 } };
    const b3 = [_]Vec2{ .{ 0, 2 }, .{ 0, 5 }, .{ 3, 0 }, .{ 4, 0 }, .{ 1, 0 }, .{ 4, 6 }, .{ 2, 3 }, .{ 6, 0 } };
    var b = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &b1, &b2, &b3 }, &diag);
    defer b.deinit();
    var u = try boolean.boolean(talloc.allocator(), &.{ &a, &b }, .@"union", .{}, &diag);
    defer u.deinit();
    var s1 = try offset.offset(talloc.allocator(), &u, -0.5, .round, 4, .{}, &diag);
    defer s1.deinit();
    try testing.expectEqual(@as(usize, 3), s1.counts().faces);
    try testing.expect(try areaOf(&s1) < 0.3);
    var s2 = try offset.offset(talloc.allocator(), &s1, -1.5, .round, 4, .{}, &diag);
    defer s2.deinit();
    try testing.expect(s2.isEmpty());
    // The one piece with arcs, alone, the same
    var window = try primitives.polygon(talloc.allocator(), tol, &.{ .{ 4, 1.5 }, .{ 4.7, 1.5 }, .{ 4.7, 2.4 }, .{ 4, 2.4 } }, &diag);
    defer window.deinit();
    var piece = try boolean.boolean(talloc.allocator(), &.{ &s1, &window }, .intersection, .{}, &diag);
    defer piece.deinit();
    try testing.expectEqual(@as(usize, 1), piece.counts().faces);
    var gone = try offset.offset(talloc.allocator(), &piece, -1.5, .round, 4, .{}, &diag);
    defer gone.deinit();
    try testing.expect(gone.isEmpty());
}

test "offset: a shrunk sheet lies within its sheet where two arcs meet a rounding above the nesting ray" {
    // The fuzzer's find (2026-11-12): the intersection of two three-ring sheets of lines
    // and arcs, united with a third, shrunk by one half with miter joins. The sheet's arcs
    // about (1.5, 0.5) and (1.5, −1.5) meet at a vertex a rounding above y = −0.5, where
    // their circles cross, and a sliver's arcs on the same circles meet there too; the
    // ray from the shrunk sheet's largest face, its leftmost vertex at y = −0.5, met the
    // two at one exact x, and the tie taken as a fan up from the ray put the face (of
    // area 16.9) in the plane, outside its sheet (overlay_test.zig has the geometry alone)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var s1 = try bulged(&.{
        &.{ .{ .p = .{ 0, 0 } }, .{ .p = .{ 0, 4 }, .bulge = 0.5 }, .{ .p = .{ 0, 2 } } },
        &.{ .{ .p = .{ 4, 0 } }, .{ .p = .{ 0, 4 }, .bulge = 0.5 }, .{ .p = .{ 4, 0 } }, .{ .p = .{ 6, 1 } }, .{ .p = .{ 3, 4 } }, .{ .p = .{ 5, 0 } } },
        &.{ .{ .p = .{ 2, 1 } }, .{ .p = .{ 0, 5 } }, .{ .p = .{ 0, 2 } }, .{ .p = .{ 6, 4 } }, .{ .p = .{ 2, 3 } }, .{ .p = .{ 0, 3 } }, .{ .p = .{ 1, 6 }, .bulge = 0.5 }, .{ .p = .{ 6, 0 }, .bulge = 0.5 } },
    }, &diag);
    defer s1.deinit();
    var s2 = try bulged(&.{
        &.{ .{ .p = .{ 4, 5 }, .bulge = 0.5, .ccw = false }, .{ .p = .{ 5, 1 } }, .{ .p = .{ 0, 6 } }, .{ .p = .{ 5, 4 } } },
        &.{ .{ .p = .{ 1, 0 }, .bulge = 1 }, .{ .p = .{ 3, 4 } }, .{ .p = .{ 2, 5 }, .bulge = -1, .ccw = false }, .{ .p = .{ 1, 2 }, .bulge = -0.5 }, .{ .p = .{ 0, 4 } } },
        &.{ .{ .p = .{ 4, 6 }, .bulge = 1 }, .{ .p = .{ 1, 4 } }, .{ .p = .{ 4, 5 }, .bulge = 0.5, .ccw = false } },
    }, &diag);
    defer s2.deinit();
    var s3 = try bulged(&.{
        &.{ .{ .p = .{ 3, 2 }, .bulge = 1 }, .{ .p = .{ 1, 5 } }, .{ .p = .{ 0, 0 }, .bulge = -1 }, .{ .p = .{ 3, 0 }, .bulge = -1 }, .{ .p = .{ 5, 4 } }, .{ .p = .{ 0, 2 }, .bulge = -1 } },
        &.{ .{ .p = .{ 2, 4 } }, .{ .p = .{ 2, 5 } }, .{ .p = .{ 6, 0 } }, .{ .p = .{ 2, 1 } }, .{ .p = .{ 6, 0 } }, .{ .p = .{ 3, 3 } }, .{ .p = .{ 2, 2 } }, .{ .p = .{ 1, 1 } } },
    }, &diag);
    defer s3.deinit();
    var common = try boolean.boolean(talloc.allocator(), &.{ &s1, &s2 }, .intersection, .{}, &diag);
    defer common.deinit();
    var sheet = try boolean.boolean(talloc.allocator(), &.{ &common, &s3 }, .@"union", .{}, &diag);
    defer sheet.deinit();
    var s = try offset.offset(talloc.allocator(), &sheet, -0.5, .miter, 3, .{}, &diag);
    defer s.deinit();
    try testing.expect(try areaOf(&s) > 19);
    for ([_][2]*const Body{ .{ &s, &sheet }, .{ &sheet, &s } }) |pair| {
        var both = try boolean.boolean(talloc.allocator(), &pair, .intersection, .{}, &diag);
        defer both.deinit();
        try testing.expectApproxEqRel(try areaOf(&s), try areaOf(&both), 1e-9);
    }
    var outside = try boolean.boolean(talloc.allocator(), &.{ &s, &sheet }, .difference, .{}, &diag);
    defer outside.deinit();
    try testing.expectEqual(@as(usize, 0), outside.counts().faces);
}

test "offset: a cusp turns a half turn to its face's side, joined with each join (a square less a quarter disc)" {
    // The square [0, 2]² less the quarter disc about (0, 2) of radius 2: the arc ends
    // tangent to the bottom at (0, 0) and to the right side at (2, 2), two cusps where the
    // tangents oppose and their cross is exactly 0. Grown by one half, the region is the
    // sheet, the bands along its sides and its arc, and the joins: at each cusp a half
    // disc for round (with the quarter disc at (2, 0), Steiner's A + Pδ + πδ² in all),
    // a δ by 2δ cap for square and miter (the offset lines are parallel), nothing for
    // bevel. The plate [−2, 4]² with the sheet as a hole, shrunk by one half, loses the
    // same about the hole, whose cusps turn the other way
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const spandrel = [_]RingPoint{ .{ .p = .{ 0, 0 } }, .{ .p = .{ 2, 0 } }, .{ .p = .{ 2, 2 }, .bulge = -1, .ccw = false } };
    var sheet = try bulged(&.{&spandrel}, &diag);
    defer sheet.deinit();
    const plate = [_]RingPoint{ .{ .p = .{ -2, -2 } }, .{ .p = .{ 4, -2 } }, .{ .p = .{ 4, 4 } }, .{ .p = .{ -2, 4 } } };
    var holed = try bulged(&.{ &plate, &spandrel }, &diag);
    defer holed.deinit();
    // The sheet, its sides' bands and its arc's annular sector between radii 2 and 1.5
    const banded: f64 = 4 - PI + 2 + PI / 4.0 * (4 - 1.5 * 1.5);
    const joins = [_]struct { join: offset.Join, corners: f64 }{
        .{ .join = .round, .corners = PI / 16.0 + PI / 4.0 },
        .{ .join = .square, .corners = 0.25 * (2 * @sqrt(2.0) - 2) + 1 },
        .{ .join = .miter, .corners = 0.25 + 1 },
        .{ .join = .bevel, .corners = 0.125 },
    };
    for (joins) |j| {
        errdefer std.debug.print("the join: {s}\n", .{@tagName(j.join)});
        var g = try grown(&sheet, 0.5, j.join, &diag);
        defer g.deinit();
        try testing.expectApproxEqRel(banded + j.corners, try areaOf(&g), 1e-12);
        var s = try grown(&holed, -0.5, j.join, &diag);
        defer s.deinit();
        try testing.expectApproxEqRel(25 - banded - j.corners, try areaOf(&s), 1e-12);
    }
}

test "offset: a grown sheet holds the disc about its cusp, turned or not (the fuzzer's chain whose join came and went)" {
    // The fuzzer's find (2026-11-14, run 43585380964): a triangle whose side from (0, 3)
    // to (2, 1) is an arc about (0, 1) of radius 2, which crosses the side from (2, 2) at
    // (1.6, 2.2) and ends at (2, 1) tangent to the side x = 2 (the fuzzer's sheet had a
    // second ring, a spur that fills nothing). Grown by 1.5 with round joins: the tangents'
    // cross at the cusp was exactly 0 and the half disc below it was left out (13.81); on
    // the sheet turned 0.3 about z and moved far out the cross was a rounding above 0 and
    // it was put in (16.98; a fine grid of distances to the sheet gives 16.979)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try bulged(&.{&.{ .{ .p = .{ 2, 2 } }, .{ .p = .{ 0, 3 }, .bulge = -1, .ccw = false }, .{ .p = .{ 2, 1 } } }}, &diag);
    defer sheet.deinit();
    var g = try offset.offset(talloc.allocator(), &sheet, 1.5, .round, 3, .{}, &diag);
    defer g.deinit();
    try testing.expect(try query.contains(&g, .{ 2, -0.4 }, tol.zone, &diag));
    try testing.expect(try areaOf(&g) > 16.97);
    const move = mat.Affine.translate(.{ 1e5, -2e5, 0 }).compose(&mat.Affine.rotate(vec.Z3, 0.3));
    var moved = try transform.transform(talloc.allocator(), &sheet, &move, .{}, &diag);
    defer moved.deinit();
    var gm = try offset.offset(talloc.allocator(), &moved, 1.5, .round, 3, .{}, &diag);
    defer gm.deinit();
    try testing.expectApproxEqRel(try areaOf(&g), try areaOf(&gm), 1e-9);
}

test "offset: a miter reaching the limit is a miter, turned any way (the fuzzer's corner at exactly the limit)" {
    // The fuzzer's find (nightly 2026-11-18, run 44297393647): a corner whose miter reached
    // exactly twice the offset, the limit, was squared off on the sheet as drawn (the reach
    // a rounding past it) and mitered on the sheet turned 0.014 about z (a rounding short),
    // 124.04 against 124.48. Each corner of an equilateral triangle turns a third of a
    // turn, so its miter reaches 1 / cos 60° = 2 offsets: grown by 1 with the limit 2, it
    // is the equilateral triangle of inradius 1 / √3 + 1 whichever way it is turned
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const s3: f64 = @sqrt(3.0);
    const corners = [_]Vec2{ .{ 0, 0 }, .{ 2, 0 }, .{ 1, s3 } };
    var tri = try primitives.polygon(talloc.allocator(), tol, &corners, &diag);
    defer tri.deinit();
    const inradius = 1 / s3 + 1;
    for (0..64) |k| {
        const turn = mat.Affine.rotate(vec.Z3, @as(f64, @floatFromInt(k)) * 0.1);
        var turned = try transform.transform(talloc.allocator(), &tri, &turn, .{}, &diag);
        defer turned.deinit();
        var g = try grown(&turned, 1, .miter, &diag);
        defer g.deinit();
        try testing.expectApproxEqRel(3 * s3 * inradius * inradius, try areaOf(&g), 1e-9);
        try testing.expectEqual(@as(usize, 3), g.counts().edges);
    }
}

/// The seam family's segment as an outline: the arc from `start` through `SEGMENT_ANGLE`
/// counter-clockwise about the origin, and its chord back.
fn segmentOutline(start: f64) [2]primitives.OutlineEdge {
    const a: Vec2 = .{ SEGMENT_RADIUS * @cos(start), SEGMENT_RADIUS * @sin(start) };
    const b: Vec2 = .{ SEGMENT_RADIUS * @cos(start + SEGMENT_ANGLE), SEGMENT_RADIUS * @sin(start + SEGMENT_ANGLE) };
    return .{ .{ .a = a, .b = b, .arc = .{ .c = .{ 0, 0 }, .r = SEGMENT_RADIUS, .ccw = true } }, .{ .a = b, .b = a } };
}

test "offset: a segment of a disc grown with bevels, then with each join, is the same wherever its arc ends by its circle's seam, a sheet or a hole" {
    // The nightly's find (2026-11-20, bm; run 44729658253): the first offset's arc had a
    // vertex to +x of its centre, where the sweeps of the sheet's arc, two edges there
    // (D7), met; the piece from the arc's end to it, 0.0012 rad, was within the zone of
    // its chord and was made a line, 6e-4 rad off the circle's tangent; the second
    // offset's bevel at that end went by the line and came 9e-4 short at 1.5 (82.93347; on
    // the sheet turned, the vertex elsewhere on the arc, 82.93419).
    //
    // A segment under the angle Δ is convex, so grown by d with bevels it gains its
    // perimeter times d, the arc's turn Δ as a sector, ½·d²·Δ, and at each of its two
    // corners, which turn τ = π − Δ/2, the triangle ½·d²·sin τ; its corners are then four,
    // each turning τ/2, about bevels 2·d·sin(τ/2) long, and grown again it gains the same
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const r = SEGMENT_RADIUS;
    const angle = SEGMENT_ANGLE;
    const d1 = SEAM_OFFSETS[0];
    const d2 = SEAM_OFFSETS[1];
    const turn = PI - angle / 2.0;
    const chord = 2 * r * @sin(angle / 2.0);
    const once = r * r * (angle - @sin(angle)) / 2.0 + (r * angle + chord) * d1 + d1 * d1 * angle / 2.0 + d1 * d1 * @sin(turn);
    const perimeter_once = (r + d1) * angle + chord + 4 * d1 * @sin(turn / 2.0);
    const twice = once + perimeter_once * d2 + d2 * d2 * angle / 2.0 + 2 * d2 * d2 * @sin(turn / 2.0);
    const plate_left = (SEAM_PLATE - 2 * (d1 + d2)) * (SEAM_PLATE - 2 * (d1 + d2));
    const half = SEAM_PLATE / 2.0;
    const plate = [_]primitives.OutlineEdge{
        .{ .a = .{ -half, -half }, .b = .{ half, -half } },
        .{ .a = .{ half, -half }, .b = .{ half, half } },
        .{ .a = .{ half, half }, .b = .{ -half, half } },
        .{ .a = .{ -half, half }, .b = .{ -half, -half } },
    };
    for ([_]bool{ false, true }) |hole| {
        const sign: f64 = if (hole) -1 else 1;
        for (std.enums.values(offset.Join)) |join| {
            if (join == .round) continue;
            // The control's area, the last gap's: what the others must come to
            var control: [2]f64 = undefined;
            var gap_at = SEAM_GAPS.len;
            while (gap_at > 0) {
                gap_at -= 1;
                const gap = SEAM_GAPS[gap_at];
                for ([_]bool{ false, true }, 0..) |past, which| {
                    errdefer std.debug.print("the arc {s} the seam by {d}, the second join {s}, as a {s}\n", .{ if (past) "ending past" else "starting short of", gap, @tagName(join), if (hole) "hole" else "sheet" });
                    const segment = segmentOutline(if (past) gap - SEGMENT_ANGLE else -gap);
                    var sheet = try primitives.outlines(talloc.allocator(), tol, if (hole) &.{ &plate, &segment } else &.{&segment}, &diag);
                    defer sheet.deinit();
                    var first = try offset.offset(talloc.allocator(), &sheet, sign * d1, .bevel, 2, .{}, &diag);
                    defer first.deinit();
                    try testing.expectApproxEqRel(if (hole) (SEAM_PLATE - 2 * d1) * (SEAM_PLATE - 2 * d1) - once else once, try areaOf(&first), SEAM_AREA_CLOSE);
                    var second = try offset.offset(talloc.allocator(), &first, sign * d2, join, 2, .{}, &diag);
                    defer second.deinit();
                    const area = try areaOf(&second);
                    if (gap_at == SEAM_GAPS.len - 1) control[which] = area;
                    try testing.expectApproxEqRel(control[which], area, SEAM_AREA_CLOSE);
                    if (join == .bevel) try testing.expectApproxEqRel(if (hole) plate_left - twice else twice, area, SEAM_AREA_CLOSE);
                }
            }
        }
    }
}

test "offset: a cusp's miter is a cap however the sheet is turned, mirrored or moved, whatever the limit (the find dh)" {
    talloc.begin();
    defer talloc.end();
    // The 2D chain fuzzer's find dh (2026-11-22): at a cusp, an arc arriving tangent to the
    // line it leaves by, the offset lines are parallel and the miter is capped; moved 2e5
    // out and turned 0.014, the tangents' cross was a rounding of 1e-11, the lines met
    // 4.1e6 away, and with no limit to speak of that was the miter. The spandrel's two
    // cusps (the cusp test's square less a quarter disc), grown by δ: the sheet, its sides'
    // bands, the annular sector inside its arc, δ² at the square corner and 2δ² at each
    // cusp, wherever it is and whichever way round
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const spandrel = [_]RingPoint{ .{ .p = .{ 0, 0 } }, .{ .p = .{ 2, 0 } }, .{ .p = .{ 2, 2 }, .bulge = -1, .ccw = false } };
    var sheet = try bulged(&.{&spandrel}, &diag);
    defer sheet.deinit();
    for (CUSP_MOVES) |move| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        const turn = mat.Affine.rotate(vec.Z3, move.angle + @as(f64, @floatFromInt(quarter)) * PI / 2);
        const mirror = if (mirrored) mat.Affine.mirror(vec.X3) else mat.Affine.translate(.{ 0, 0, 0 });
        const place = mat.Affine.translate(.{ move.shift[0], move.shift[1], 0 }).compose(&turn).compose(&mirror);
        var moved = try transform.transform(talloc.allocator(), &sheet, &place, .{}, &diag);
        defer moved.deinit();
        for (CUSP_OFFSETS) |delta| for (CUSP_LIMITS) |limit| {
            errdefer std.debug.print("turned {d} and {d} quarters, mirrored {}, shifted {any}; grown {d} with the limit {e}\n", .{ move.angle, quarter, mirrored, move.shift, delta, limit });
            var g = try offset.offset(talloc.allocator(), &moved, delta, .miter, limit, .{}, &diag);
            defer g.deinit();
            const want = 4 - PI + 4 * delta + PI / 4.0 * (4 - (2 - delta) * (2 - delta)) + 5 * delta * delta;
            try testing.expectApproxEqRel(want, try areaOf(&g), CUSP_AREA_CLOSE);
        };
    };
}

test "offset: an arc whose end lies off its circle within the zone moves to the moved circle, not by the circle's growth times its error" {
    // The audit of 2026-11-22 (kind 8, C3): an arc's moved ends were its ends scaled about
    // the centre by the moved radius over the radius. An end 9e-6 inside a circle of
    // radius 5e-5, grown by 1, landed 0.18 inside the moved circle, and the band's region
    // was drawn with an arc that far off its end. The moved end is the moved circle's
    // point on the ray through the end
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const r = OFF_CIRCLE_RADIUS;
    for (OFF_CIRCLE_INSIDE) |inside| for (OFF_CIRCLE_GROWTHS) |delta| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("{d} zones inside, grown {d}, mirrored {}\n", .{ inside, delta, mirrored });
        const end: Vec2 = .{ 1 - inside * tol.zone, r };
        var edges = [_]primitives.OutlineEdge{
            .{ .a = .{ 0, 0 }, .b = .{ 1 - r, 0 } },
            .{ .a = .{ 1 - r, 0 }, .b = end, .arc = .{ .c = .{ 1 - r, r }, .r = r, .ccw = true } },
            .{ .a = end, .b = .{ 1, 1 } },
            .{ .a = .{ 1, 1 }, .b = .{ 0, 1 } },
            .{ .a = .{ 0, 1 }, .b = .{ 0, 0 } },
        };
        if (mirrored) {
            // Mirrored in the y axis and run the other way round, a region still
            var turned: [edges.len]primitives.OutlineEdge = undefined;
            for (edges, 0..) |e, k| {
                turned[edges.len - 1 - k] = .{ .a = .{ -e.b[0], e.b[1] }, .b = .{ -e.a[0], e.a[1] } };
                if (e.arc) |arc| turned[edges.len - 1 - k].arc = .{ .c = .{ -arc.c[0], arc.c[1] }, .r = arc.r, .ccw = true };
            }
            edges = turned;
        }
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&edges}, &diag);
        defer sheet.deinit();
        var round = try grown(&sheet, delta, .round, &diag);
        defer round.deinit();
        try testing.expectApproxEqAbs(1 + 4 * delta + PI * delta * delta, try areaOf(&round), OFF_CIRCLE_CLOSE);
        var back = try grown(&round, -delta, .round, &diag);
        defer back.deinit();
        try testing.expectApproxEqAbs(@as(f64, 1), try areaOf(&back), OFF_CIRCLE_CLOSE);
    };
}

test "offset: a 60° corner bevelled at twice the zone, its bevel's end the zone from the other leg, refused at the tolerance, in place, turned and moved whole" {
    talloc.begin();
    defer talloc.end();
    // The audit of 2026-11-22 (kind 6, item 14): the bevel's end is `delta·cos 60°`, the
    // zone to rounding, from the other leg's line, which the overlay measured by the turn
    // for a crossing and by the foot for a cut. In place 14 of 24 were refused for an edge
    // a rounding shorter than the least, moved whole all made; one measure, refused at the
    // tolerance everywhere
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const h = 5 * @sqrt(3.0);
    const delta = 2e-5;
    for ([_]f64{ 10, 7, 3 }) |side| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for ([_]Vec2{ .{ 0, 0 }, .{ 3e5, 0 }, .{ 0, 3e5 }, .{ 3e5, 3e5 } }) |shift| {
        var pts = [_]Vec2{ .{ 0, 0 }, .{ side, 0 }, .{ side / 2, h * side / 10 } };
        for (&pts) |*p| {
            var q: Vec2 = if (mirrored) .{ -p[0], p[1] } else p.*;
            for (0..quarter) |_| {
                const turned: Vec2 = .{ -q[1], q[0] };
                q = turned;
            }
            p.* = vec.add2(q, shift);
        }
        if (mirrored) std.mem.reverse(Vec2, &pts);
        var sheet = try primitives.polygon(talloc.allocator(), tol, &pts, &diag);
        defer sheet.deinit();
        errdefer std.debug.print("side {d}, quarter turns {d}, mirrored {}, moved {any}: {f}\n", .{ side, quarter, mirrored, shift, &diag });
        try testing.expectError(error.Degenerate, offset.offset(talloc.allocator(), &sheet, delta, .bevel, 2, .{}, &diag));
        try testing.expectEqual(.at_tolerance, diag.first().?.code);
        diag.deinit();
        diag = Diagnostics.init(talloc.allocator());
        // Its end clear of the zone either way: made alike, the bevels' area added
        for ([_]f64{ 1.6e-5, 2.4e-5, 3e-5 }) |clear| {
            var made = try offset.offset(talloc.allocator(), &sheet, clear, .bevel, 2, .{}, &diag);
            defer made.deinit();
            const area = side * side * @sqrt(3.0) / 4 + 3 * side * clear + 3 * clear * clear * @sin(2.0 * PI / 3.0) / 2.0;
            try testing.expectApproxEqAbs(area, (try mass.mass(&made, .{}, &diag)).area, 1e-7);
            try testing.expectEqual(@as(usize, 6), made.counts().edges);
        }
    };
}

/// The touch family's sheet: the plate less the hole, the band (cut by the side's circle,
/// when the side is an arc) less the disc, the disc's centre `gap` off the touch across
/// the side; each shape drawn mirrored in the y axis (when asked), turned by `angle` and
/// shifted, and the booleans run there, so the overlay that makes the sheet meets the
/// touch where the sheet is.
fn touchSheet(rect: bool, gap: f64, angle: f64, shift: Vec2, mirrored: bool, diag: *Diagnostics) !Body {
    const r = TOUCH_DISC_RADIUS;
    const left = if (rect) TOUCH_POINT[0] else TOUCH_POINT[0] - TOUCH_BAND_PAST;
    const plate = boxOutline(TOUCH_PLATE[0], TOUCH_PLATE[1]);
    const band = boxOutline(.{ left, TOUCH_POINT[1] - TOUCH_BAND_HALF }, .{ TOUCH_BAND_RIGHT, TOUCH_POINT[1] + TOUCH_BAND_HALF });
    const side = circleOutline(.{ TOUCH_POINT[0] + TOUCH_SIDE_RADIUS, TOUCH_POINT[1] }, TOUCH_SIDE_RADIUS);
    const disc = circleOutline(.{ TOUCH_POINT[0] + r + gap, TOUCH_POINT[1] }, r);
    const turn: Vec2 = .{ @cos(angle), @sin(angle) };
    var plate_sheet = try placedOutline(&plate, turn, shift, mirrored, diag);
    defer plate_sheet.deinit();
    var band_sheet = try placedOutline(&band, turn, shift, mirrored, diag);
    defer band_sheet.deinit();
    var disc_sheet = try placedOutline(&disc, turn, shift, mirrored, diag);
    defer disc_sheet.deinit();
    var cut = if (rect) try band_sheet.clone(talloc.allocator()) else blk: {
        var side_sheet = try placedOutline(&side, turn, shift, mirrored, diag);
        defer side_sheet.deinit();
        break :blk try boolean.boolean(talloc.allocator(), &.{ &band_sheet, &side_sheet }, .intersection, .{}, diag);
    };
    defer cut.deinit();
    var hole = try boolean.boolean(talloc.allocator(), &.{ &cut, &disc_sheet }, .difference, .{}, diag);
    defer hole.deinit();
    return boolean.boolean(talloc.allocator(), &.{ &plate_sheet, &hole }, .difference, .{}, diag);
}

/// One outline as a sheet, each point mirrored in the y axis (when asked), turned and
/// shifted.
fn placedOutline(edges: []const primitives.OutlineEdge, turn: Vec2, shift: Vec2, mirrored: bool, diag: *Diagnostics) !Body {
    var placed: [5]primitives.OutlineEdge = undefined;
    for (edges, 0..) |e, k| {
        var m = e;
        if (mirrored) {
            m = .{ .a = .{ -e.a[0], e.a[1] }, .b = .{ -e.b[0], e.b[1] } };
            if (e.arc) |arc| m.arc = .{ .c = .{ -arc.c[0], arc.c[1] }, .r = arc.r, .ccw = !arc.ccw };
        }
        placed[k] = .{ .a = movedPoint(m.a, turn, shift), .b = movedPoint(m.b, turn, shift) };
        if (m.arc) |arc| placed[k].arc = .{ .c = movedPoint(arc.c, turn, shift), .r = arc.r, .ccw = arc.ccw };
    }
    return primitives.outlines(talloc.allocator(), tol, &.{placed[0..edges.len]}, diag);
}

/// The box from `lo` to `hi` as an outline.
fn boxOutline(lo: Vec2, hi: Vec2) [4]primitives.OutlineEdge {
    return .{
        .{ .a = lo, .b = .{ hi[0], lo[1] } }, .{ .a = .{ hi[0], lo[1] }, .b = hi },
        .{ .a = hi, .b = .{ lo[0], hi[1] } }, .{ .a = .{ lo[0], hi[1] }, .b = lo },
    };
}

/// A whole circle as two half arcs, counter-clockwise, split at its top and bottom: no
/// vertex where the disc touches the side, as none was where the find's round join did.
fn circleOutline(c: Vec2, r: f64) [2]primitives.OutlineEdge {
    const top: Vec2 = .{ c[0], c[1] + r };
    const bottom: Vec2 = .{ c[0], c[1] - r };
    return .{
        .{ .a = bottom, .b = top, .arc = .{ .c = c, .r = r, .ccw = true } },
        .{ .a = top, .b = bottom, .arc = .{ .c = c, .r = r, .ccw = true } },
    };
}

test "offset: a hole touching itself where its side is tangent to a disc, shrunk with caps, is as large wherever it is, mirrored or not (the find fi)" {
    talloc.begin();
    defer talloc.end();
    // The 2D chain fuzzer's find fi on 3b5e72da: a hole touched itself where a line was
    // tangent to a round join, and shrunk 1.5 square it took no cap there, the loop running
    // on along the line and along the circle; moved 3.6e6 out the line crossed the circle by
    // a rounding, two cusps 1.76e-5 apart (D26), each tip took its cap, and the area was
    // 4.85e-4 less. A shrunk sheet is its complement grown: at a vertex the boundary passes
    // twice the joins go at the complement's corners, the tips (`offset.corners`). The
    // hole's side a line or an arc, the disc tangent to it, crossing it by a hair or clear
    // of the zone, or missing it within the zone; each shrink and join, each move, mirrored
    // or not: sound, and the area the one in place, or moved, refused cleanly (the 2D chain
    // oracle's rule; 4 of 768, the overlay's cut passes, `LimitExceeded`, before this too)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]bool{ true, false }) |rect| for (TOUCH_GAPS) |gap| for (TOUCH_SHRINKS) |delta| for (TOUCH_JOINS) |join| for ([_]bool{ false, true }) |mirrored| {
        var in_place: f64 = 0;
        for (TOUCH_MOVES, 0..) |move, m| {
            errdefer std.debug.print("the side {s}, the disc {e} off, shrunk {d} {s}, mirrored {}, move {d}: {f}\n", .{ if (rect) "a line" else "an arc", gap, delta, @tagName(join), mirrored, m, &diag });
            const area = touchShrunk(rect, gap, delta, join, move.angle, move.shift, mirrored, &diag) catch |err| {
                // Moved, a clean refusal is the oracle's too (`oracle.clean`)
                if (m == 0) return err;
                try oracle.clean(err);
                diag.deinit();
                diag = Diagnostics.init(talloc.allocator());
                continue;
            };
            if (m == 0) in_place = area;
            try testing.expectApproxEqAbs(in_place, area, TOUCH_AREA_CLOSE);
        }
    };
}

/// The touch family's sheet moved and shrunk: sound, its area.
fn touchShrunk(rect: bool, gap: f64, delta: f64, join: offset.Join, angle: f64, shift: Vec2, mirrored: bool, diag: *Diagnostics) !f64 {
    var sheet = try touchSheet(rect, gap, angle, shift, mirrored, diag);
    defer sheet.deinit();
    var s = try offset.offset(talloc.allocator(), &sheet, -delta, join, 2, .{}, diag);
    defer s.deinit();
    var report = try check.run(talloc.allocator(), &s, .global);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    try overlap.check(talloc.allocator(), &s, diag);
    return (try mass.mass(&s, .{}, diag)).area;
}

test "offset: a segment of a disc touching a side its arc is tangent to, united and grown, is as large wherever it is, mirrored or not (the find fs)" {
    talloc.begin();
    defer talloc.end();
    // The 2D chain fuzzer's find fs on 634fd16f: a segment's arc ended on another sheet's
    // side, tangent to it there, a T-junction. United and grown 1.5 with miters, the
    // segment's corner at the touch took its miter in place; moved 3.6e6 out the line
    // crossed the circle by a rounding, at the touch and 3.55e-5 on, the stretch between
    // merged, and the union's touch was a cusp and a corner turning in, no miter, the area
    // 0.27 less. A vertex of one curve on the other is their meeting there (`sameMeeting`).
    // The arc ending at the touch or running on through it, the side a line or an arc
    // there, each growth and join, each move, mirrored or not: the union and the grown
    // sheet sound, and their areas the ones in place
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]bool{ true, false }) |arc_ends| for ([_]bool{ false, true }) |round_side| for (END_TOUCH_GROWTHS) |delta| for (END_TOUCH_JOINS) |join| for ([_]bool{ false, true }) |mirrored| {
        var in_place: [2]f64 = undefined;
        for (END_TOUCH_MOVES, 0..) |move, m| {
            errdefer std.debug.print("the arc ending at the touch {}, the side an arc {}, grown {d} {s}, mirrored {}, move {d}: {f}\n", .{ arc_ends, round_side, delta, @tagName(join), mirrored, m, &diag });
            const areas = endTouchGrown(arc_ends, round_side, delta, join, move.angle, move.shift, mirrored, &diag) catch |err| {
                // Moved, a clean refusal is the oracle's too (`oracle.clean`)
                if (m == 0) return err;
                try oracle.clean(err);
                diag.deinit();
                diag = Diagnostics.init(talloc.allocator());
                continue;
            };
            if (m == 0) in_place = areas;
            try testing.expectApproxEqAbs(in_place[0], areas[0], END_TOUCH_AREA_CLOSE);
            try testing.expectApproxEqAbs(in_place[1], areas[1], END_TOUCH_AREA_CLOSE);
        }
    };
}

/// The end-touch family's union and its growth, each shape mirrored in the y axis (when
/// asked), turned and shifted, and the boolean run there: both sound (the checker and the
/// overlap rule), their areas.
fn endTouchGrown(arc_ends: bool, round_side: bool, delta: f64, join: offset.Join, angle: f64, shift: Vec2, mirrored: bool, diag: *Diagnostics) ![2]f64 {
    const c = END_TOUCH_CENTRE;
    const r = vec.distance2(END_TOUCH_POINT, c);
    const turn: Vec2 = .{ @cos(angle), @sin(angle) };
    // The segment: its chord, then its arc back counter-clockwise through the touch
    const from: Vec2 = if (arc_ends) END_TOUCH_POINT else opposite(c, END_TOUCH_CHORD);
    const segment = [2]primitives.OutlineEdge{
        .{ .a = END_TOUCH_CHORD, .b = from },
        .{ .a = from, .b = END_TOUCH_CHORD, .arc = .{ .c = c, .r = r, .ccw = true } },
    };
    // The other sheet: an arc of the circle mirrored in the touch, the other way round from
    // the segment's (an end at the touch where the segment's runs through it), then its
    // chord back; or a polygon with a side along the tangent
    var side: [4]primitives.OutlineEdge = undefined;
    var sides: usize = 0;
    if (round_side) {
        const far_c = opposite(END_TOUCH_POINT, c);
        const ends: [2]Vec2 = if (arc_ends) .{ END_TOUCH_FAR, opposite(far_c, END_TOUCH_FAR) } else .{ END_TOUCH_POINT, opposite(far_c, END_TOUCH_POINT) };
        side[0] = .{ .a = ends[0], .b = ends[1], .arc = .{ .c = far_c, .r = r, .ccw = true } };
        side[1] = .{ .a = ends[1], .b = ends[0] };
        sides = 2;
    } else {
        const corners: []const Vec2 = if (arc_ends) &END_TOUCH_SQUARE else &END_TOUCH_TRIANGLE;
        for (corners, 0..) |p, k| side[k] = .{ .a = p, .b = corners[(k + 1) % corners.len] };
        sides = corners.len;
    }
    var segment_sheet = try placedOutline(&segment, turn, shift, mirrored, diag);
    defer segment_sheet.deinit();
    var side_sheet = try placedOutline(side[0..sides], turn, shift, mirrored, diag);
    defer side_sheet.deinit();
    var united = try boolean.boolean(talloc.allocator(), &.{ &segment_sheet, &side_sheet }, .@"union", .{}, diag);
    defer united.deinit();
    try expectSoundSheet(&united, diag);
    var grown_sheet = try offset.offset(talloc.allocator(), &united, delta, join, END_TOUCH_LIMIT, .{}, diag);
    defer grown_sheet.deinit();
    try expectSoundSheet(&grown_sheet, diag);
    return .{ (try mass.mass(&united, .{}, diag)).area, (try mass.mass(&grown_sheet, .{}, diag)).area };
}

/// The point opposite `p` through `c`.
fn opposite(c: Vec2, p: Vec2) Vec2 {
    return vec.sub2(vec.scale2(c, 2), p);
}

/// The sheet passes the checker and the overlap rule.
fn expectSoundSheet(s: *const Body, diag: *Diagnostics) !void {
    var report = try check.run(talloc.allocator(), s, .global);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    try overlap.check(talloc.allocator(), s, diag);
}

test "offset: a miter reaching the limit and the zone to rounding is refused, else mitered or capped alike, turned, mirrored and moved whole" {
    talloc.begin();
    defer talloc.end();
    // The audit of 2026-12-06, D3: the miter's reach was measured to the offset lines'
    // meeting point, rounded at the sheet's coordinates, and compared with the limit and
    // the zone with no band: an apex reaching them less 3e-11 was mitered in place and
    // capped moved to (3e5, -2e5), 78.4972 against 77.9199. The reach is the tangents',
    // refused `at_tolerance` within D27's band at the corner's coordinates (as the cusp
    // and the no-join tests are): made alike wherever made
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var k: i32 = -MITER_STEPS;
    while (k <= MITER_STEPS) : (k += 1) {
        const eps = @as(f64, @floatFromInt(k)) * MITER_STEP;
        const reach = 2 + tol.zone + eps;
        const half = std.math.asin(1 / reach);
        const drawn = [_]Vec2{ .{ 0, 0 }, .{ 10 * @cos(half), -10 * @sin(half) }, .{ 10 * @cos(half), 10 * @sin(half) } };
        var made: ?f64 = null;
        for (MITER_PLACES, 0..) |place, m| {
            var ring: [drawn.len]Vec2 = undefined;
            for (drawn, &ring) |p, *q| {
                const c = @cos(place.angle);
                const sn = @sin(place.angle);
                const turned: Vec2 = .{ c * p[0] - sn * p[1], sn * p[0] + c * p[1] };
                q.* = vec.add2(if (place.mirrored) .{ -turned[0], turned[1] } else turned, place.shift);
            }
            if (place.mirrored) std.mem.reverse(Vec2, &ring);
            var sheet = try primitives.polygon(talloc.allocator(), tol, &ring, &diag);
            defer sheet.deinit();
            errdefer std.debug.print("the reach the limit and the zone and {e}, place {d}: {f}\n", .{ eps, m, &diag });
            if (offset.offset(talloc.allocator(), &sheet, 1, .miter, 2, .{}, &diag)) |g| {
                var g_ = g;
                defer g_.deinit();
                const area = try areaOf(&g_);
                if (made) |want| try testing.expectApproxEqRel(want, area, 1e-9) else made = area;
            } else |err| {
                if (err != error.Degenerate and err != error.IntersectionFailed) return err;
                try testing.expectEqual(.at_tolerance, diag.first().?.code);
                diag.deinit();
                diag = Diagnostics.init(talloc.allocator());
            }
        }
    }
}

test "offset: a square cap whose ends lie within the zone past its offsets' ends ends at them, wherever the loop starts, turned, mirrored and moved whole (the find if)" {
    talloc.begin();
    defer talloc.end();
    // The 2D chain fuzzer's find if (2026-12-07): grown 2e-5 square, the cap at the 101°
    // corner ran 9.5e-6 past each offset's end, and the welding kept whichever point came
    // first: the cap's end where the next sweep came after the corner, the sweep's where it
    // came before, as the loop's first vertex fell. The edge between, 3 zones long, turned
    // 16° by that, and grown 1.5 with bevels the sheet was 47.023 in place and 47.093 turned
    // 1e-9 and moved to (2e6, -3e6). A cap's end within the zone of its offset's end is that
    // end, decided in the join (`Band.capEnd`), as two ends the zone apart are no join
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (CAP_GROWTHS) |growth| {
        var want: ?f64 = null;
        for (0..CAP_SHEET.len) |first| for (CAP_TURNS) |angle| for (test_moves.PLANE_MIRRORS, 0..) |mirror, side| for (CAP_SHIFTS) |shift| {
            errdefer std.debug.print("grown {e}, first vertex {d}, turned {d}, mirror {d}, shifted {any}\n", .{ growth, first, angle, side, shift });
            const turn: Vec2 = .{ @cos(angle), @sin(angle) };
            var ring: [CAP_SHEET.len]Vec2 = undefined;
            for (&ring, 0..) |*q, k| {
                const p = mirror.point(.{ CAP_SHEET[(first + k) % CAP_SHEET.len][0], CAP_SHEET[(first + k) % CAP_SHEET.len][1], 0 });
                q.* = movedPoint(.{ p[0], p[1] }, turn, shift);
            }
            if (side != 0) std.mem.reverse(Vec2, &ring);
            var sheet = try primitives.polygon(talloc.allocator(), tol, &ring, &diag);
            defer sheet.deinit();
            var capped = try offset.offset(talloc.allocator(), &sheet, growth, .square, 2, .{}, &diag);
            defer capped.deinit();
            try expectSoundSheet(&capped, &diag);
            var bevelled = try offset.offset(talloc.allocator(), &capped, CAP_BEVEL, .bevel, 2, .{}, &diag);
            defer bevelled.deinit();
            try expectSoundSheet(&bevelled, &diag);
            const area = try areaOf(&bevelled);
            if (want) |w| try testing.expectApproxEqAbs(w, area, CAP_AREA_CLOSE) else want = area;
        };
    }
}

test "offset: a miter's tip is the offset lines' crossing to the rounding of the corner and the reach, from a hair's turn to just short of a cusp, grown and shrunk, mirrored, turned and far (the audit of 2026-12-07)" {
    // From the corner along the normals' sum, the tip is rounded at the corner's
    // coordinates and the reach (and, near a half turn, the reach over `1 + cos`, the tip's
    // own sensitivity to the tangents' rounding); the lines' crossing in f64 was off by
    // the coordinates' rounding over the turn's sine, 1e-3 for a turn of 1e-8 at 3e5. The
    // reference: the two offset lines crossed in f128 from the same f64 tangents, made unit
    var crossing_off = false;
    for (MITER_CORNERS) |corner| for (test_moves.PLANE_MIRRORS) |mirror| for (MITER_HEADINGS) |heading| for (MITER_TURNS) |turn| for (MITER_DELTAS) |delta| {
        const at = mirror.point(.{ corner[0], corner[1], 0 });
        const v: Vec2 = .{ at[0], at[1] };
        const flip: f64 = if (mirror.point(.{ 1, 1, 0 })[0] * mirror.point(.{ 1, 1, 0 })[1] < 0) -1 else 1;
        const t1: Vec2 = .{ @cos(heading), flip * @sin(heading) };
        const t2: Vec2 = .{ @cos(heading + turn), flip * @sin(heading + turn) };
        const across = 1 + vec.dot2(t1, t2);
        const tip = offset.miterPoint(v, t1, t2, delta, across);
        const exact = crossingWide(v, t1, t2, delta);
        const size = @max(@abs(v[0]), @abs(v[1]));
        const reach = @abs(delta) / @sqrt(across / 2);
        const eps = std.math.floatEps(f64);
        const bound = 16 * eps * (size + reach + reach / across);
        try testing.expect(@abs(tip[0] - exact[0]) <= bound and @abs(tip[1] - exact[1]) <= bound);
        // The lines' crossing in f64, as the miter took it before (`linesMeet`)
        const end1 = vec.addScaled2(v, .{ t1[1], -t1[0] }, delta);
        const start2 = vec.addScaled2(v, .{ t2[1], -t2[0] }, delta);
        const s = vec.cross2(vec.sub2(start2, end1), t2) / vec.cross2(t1, t2);
        const old = vec.addScaled2(end1, t1, s);
        if (@abs(old[0] - exact[0]) > bound or @abs(old[1] - exact[1]) > bound) crossing_off = true;
    };
    try testing.expect(crossing_off);
}

/// The crossing of the offsets by `delta` of the lines through `v` along `t1` and `t2`
/// (by their right unit normals), in f128 from the same numbers.
fn crossingWide(v: Vec2, t1: Vec2, t2: Vec2, delta: f64) Vec2 {
    const W = f128;
    const vx: W = v[0];
    const vy: W = v[1];
    const d: W = delta;
    // The tangents' directions, to unit length: a length 1 + ε offsets by `delta·ε`
    // more, which over a hair's turn moves the crossing by that over the sine
    const l1 = @sqrt(@as(W, t1[0]) * t1[0] + @as(W, t1[1]) * t1[1]);
    const l2 = @sqrt(@as(W, t2[0]) * t2[0] + @as(W, t2[1]) * t2[1]);
    const a1: W = t1[0] / l1;
    const b1: W = t1[1] / l1;
    const a2: W = t2[0] / l2;
    const b2: W = t2[1] / l2;
    const e1x = vx + d * b1;
    const e1y = vy - d * a1;
    const s2x = vx + d * b2;
    const s2y = vy - d * a2;
    const s = ((s2x - e1x) * b2 - (s2y - e1y) * a2) / (a1 * b2 - b1 * a2);
    return .{ @floatCast(e1x + s * a1), @floatCast(e1y + s * b1) };
}

test "offset: points one to rounding weld as one, a bevel's end and an arc's moved end where a lens touches a triangle, grown and bevelled alike wherever the ring starts, turned, mirrored and moved whole (the find ij)" {
    talloc.begin();
    defer talloc.end();
    // The 2D chain fuzzer's find ij (2026-12-09): grown 2e-5 with bevels, the triangle's
    // side's offset end and the arc's moved end at (5, 0), 7.6e-6 apart, welded with the
    // bevel's end, the arc's end computed a second way, 2e-17 off it in place and the same
    // bits 2e5 out. The weld stood at the centroid, a third of the way to the side's end in
    // place and halfway moved, 1.3e-6 apart; the 3.8e-5 edge from it to the bevel turned
    // 0.03 rad, and bevelled 1.5 out the sheet was 40.59741 in place and 40.59998 turned π
    // and moved to (1e5, −2e5). A weld stands at the centre of the smallest circle holding
    // its points, which copies do not move (`weld_set.standing`)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (WELD_GROWTHS) |growth| {
        var want: ?f64 = null;
        for (WELD_STARTS) |first| for (FIND_TURNS) |angle| for (test_moves.PLANE_MIRRORS, 0..) |mirror, side| for (FIND_SHIFTS) |shift| {
            errdefer std.debug.print("grown {e}, first point {d}, turned {d}, mirror {d}, shifted {any}: {f}\n", .{ growth, first, angle, side, shift, &diag });
            var sheet = try weldRing(first, angle, mirror, side != 0, shift, &diag);
            defer sheet.deinit();
            var welded = try offset.offset(talloc.allocator(), &sheet, growth, .bevel, 2, .{}, &diag);
            defer welded.deinit();
            try expectSoundSheet(&welded, &diag);
            var bevelled = try offset.offset(talloc.allocator(), &welded, WELD_BEVEL, .bevel, WELD_LIMIT, .{}, &diag);
            defer bevelled.deinit();
            try expectSoundSheet(&bevelled, &diag);
            const area = try areaOf(&bevelled);
            if (want) |w| try testing.expectApproxEqAbs(w, area, FIND_AREA_CLOSE) else want = area;
        };
    }
}

/// The multiplicity family's ring, started at point `first`, mirrored (`mirror`, which
/// turns the arc the other way when `flips`), turned and shifted.
fn weldRing(first: usize, angle: f64, mirror: mat.Affine, flips: bool, shift: Vec2, diag: *Diagnostics) !Body {
    const turn: Vec2 = .{ @cos(angle), @sin(angle) };
    const n = WELD_RING.len;
    var ring: [n]primitives.OutlineEdge = undefined;
    for (&ring, 0..) |*e, j| {
        const k = (first + j) % n;
        const a = WELD_RING[k];
        const b = WELD_RING[(k + 1) % n];
        e.* = .{ .a = placedPoint(a, turn, mirror, shift), .b = placedPoint(b, turn, mirror, shift) };
        if (k == WELD_ARC) {
            const half = vec.scale2(vec.sub2(b, a), 0.5);
            const c = vec.add2(vec.add2(a, half), vec.scale2(vec.perp2(half), WELD_BULGE));
            e.arc = .{ .c = placedPoint(c, turn, mirror, shift), .r = vec.distance2(a, c), .ccw = flips };
        }
    }
    return primitives.outlines(talloc.allocator(), tol, &.{&ring}, diag);
}

/// A point mirrored, turned and shifted.
fn placedPoint(p: Vec2, turn: Vec2, mirror: mat.Affine, shift: Vec2) Vec2 {
    const m = mirror.point(.{ p[0], p[1], 0 });
    return movedPoint(.{ m[0], m[1] }, turn, shift);
}

test "offset: two ways of merging a cap's pieces as near their lines to the rounding far out take their middles in every placement, grown, capped and bevelled alike, turned, mirrored and moved whole (the find ik)" {
    talloc.begin();
    defer talloc.end();
    // The 2D chain fuzzer's find ik (2026-12-09): a triangle grown 2e-5 bevelled, then 2e-5
    // square: each cap's pieces merge as few two ways, keeping the cap's first end or its
    // second, the strays 6.5e-11 apart through the runs on to the offset lines' far ends.
    // At this placement's band two ways in place (the band 1.4e-13 at (5, 3)), one tie at
    // (1000, −2000), taking the middles: bevelled 1.5 out the sheet was 24.4855 in place and
    // 24.5265 turned 0.014 and moved. Ways tie to the rounding at the largest coordinate
    // the tolerance takes (`runs.Stray.tiesWith`, `canonical.tieToRounding`)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (TIE_GROWTHS) |growth| {
        var want: ?f64 = null;
        for (0..TIE_TRIANGLE.len) |first| for (FIND_TURNS) |angle| for (test_moves.PLANE_MIRRORS, 0..) |mirror, side| for (FIND_SHIFTS) |shift| {
            errdefer std.debug.print("capped {e}, first vertex {d}, turned {d}, mirror {d}, shifted {any}: {f}\n", .{ growth, first, angle, side, shift, &diag });
            const turn: Vec2 = .{ @cos(angle), @sin(angle) };
            var ring: [TIE_TRIANGLE.len]Vec2 = undefined;
            for (&ring, 0..) |*q, k| q.* = placedPoint(TIE_TRIANGLE[(first + k) % TIE_TRIANGLE.len], turn, mirror, shift);
            if (side != 0) std.mem.reverse(Vec2, &ring);
            var sheet = try primitives.polygon(talloc.allocator(), tol, &ring, &diag);
            defer sheet.deinit();
            var bevelled = try offset.offset(talloc.allocator(), &sheet, TIE_BEVEL, .bevel, 2, .{}, &diag);
            defer bevelled.deinit();
            var capped = try offset.offset(talloc.allocator(), &bevelled, growth, .square, 2, .{}, &diag);
            defer capped.deinit();
            try expectSoundSheet(&capped, &diag);
            var grown_out = try offset.offset(talloc.allocator(), &capped, WELD_BEVEL, .bevel, WELD_LIMIT, .{}, &diag);
            defer grown_out.deinit();
            try expectSoundSheet(&grown_out, &diag);
            const area = try areaOf(&grown_out);
            if (want) |w| try testing.expectApproxEqAbs(w, area, FIND_AREA_CLOSE) else want = area;
        };
    }
}

test "offset: a hole's ray passing under an arc's end that stands off its circle ends alike, the sheet in any order, turned, mirrored and moved whole (the find jz)" {
    talloc.begin();
    defer talloc.end();
    // The 2D chain fuzzer's find jz on 385173b3: grown 2e-5 round, an arc's end welded
    // 9.3e-6 off its circle at a cluster of three vertices 1.1e-5 across; a hole's ray
    // passed 5.9e-6 below that end, where by its circle the arc crossed 1.9e-11 west of a
    // line two vertices along the cluster and about the end east of the line between. The
    // three hits had no nearest, the hole was nested by whichever the fold met last:
    // refused `edge_too_short` as stored, `hole_outside_outer` reordered. With no nearest
    // every order was refused at the tolerance (`overlay.nearestOf`), in 3 of the 15 frames
    // near the origin. The arc's piece meets the ray no farther than its end
    // (`overlay.pieceCrossing`, find ln), so the hits have one order and the hole one face.
    // Every frame near the origin was then refused for an edge the offset left, 1.09e-5 long
    // in the 5 unmirrored frames and 1.19e-5 in the 10 mirrored ones, while arcs merged
    // were redrawn through their own two vertices. They keep one arc's circle now
    // (`overlay.keptCircle`), and every such frame is made, its area the sheet's grown.
    // Moved to (1e3, -2e3) every frame is refused at the tolerance, whichever way arcs
    // merge: a distance is at the zone to what the coordinates round by there
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (NEAREST_GROWTHS) |growth| for (NEAREST_JOINS) |join| for (FIND_TURNS) |angle| for (test_moves.PLANE_MIRRORS, 0..) |mirror, side| for (NEAREST_SHIFTS) |shift| {
        errdefer std.debug.print("grown {e} {t}, turned {d}, mirror {d}, shifted {any}: {f}\n", .{ growth, join, angle, side, shift, &diag });
        var sheet = try nearestSheet(angle, mirror, side != 0, shift, &diag);
        defer sheet.deinit();
        const mark = diag.findings.items.len;
        var ended = offset.offset(talloc.allocator(), &sheet, growth, join, 2, .{}, &diag);
        defer if (ended) |*m| m.deinit() else |_| {};
        const op: oracle.SheetOp = .{ .offset = .{ .delta = growth, .join = join, .limit = 2 } };
        try oracle.expectReorderedEnded(&.{&sheet}, op, &ended, &diag, mark);
        const made: ?*const Body = if (ended) |*m| m else |_| null;
        const refused: ?Code = if (made == null) oracle.failureSince(&diag, mark) else null;
        for (NEAREST_SEEDS) |seed| try oracle.expectReordered(&.{&sheet}, op, made, refused, seed);
        if (made) |m| try expectSoundSheet(m, &diag);
        if (growth == 2e-5 and join == .round and (shift[0] != 0 or shift[1] != 0)) {
            try testing.expectEqual(.at_tolerance, refused);
        } else if (growth == 2e-5 and join == .round) {
            try testing.expectEqual(null, refused);
            try testing.expectApproxEqAbs(NEAREST_AREA + growth * NEAREST_PERIMETER, try areaOf(made.?), FIND_AREA_CLOSE);
        }
    };
}

/// The no-nearest family's sheet, mirrored (`mirror`, which turns each arc the other way
/// when `flips`), turned and shifted.
fn nearestSheet(angle: f64, mirror: mat.Affine, flips: bool, shift: Vec2, diag: *Diagnostics) !Body {
    const turn: Vec2 = .{ @cos(angle), @sin(angle) };
    var edges: [NEAREST_EDGES]primitives.OutlineEdge = undefined;
    var rings: [NEAREST_RINGS.len][]const primitives.OutlineEdge = undefined;
    var at: usize = 0;
    for (NEAREST_RINGS, &rings) |ring, *out| {
        for (ring, 0..) |pt, k| {
            const a = pt.p;
            const b = ring[(k + 1) % ring.len].p;
            const e = &edges[at + k];
            e.* = .{ .a = placedPoint(a, turn, mirror, shift), .b = placedPoint(b, turn, mirror, shift) };
            if (pt.bulge) |bulge| {
                const half = vec.scale2(vec.sub2(b, a), 0.5);
                const c = vec.add2(vec.add2(a, half), vec.scale2(vec.perp2(half), bulge));
                e.arc = .{ .c = placedPoint(c, turn, mirror, shift), .r = vec.distance2(a, c), .ccw = pt.ccw != flips };
            }
        }
        out.* = edges[at..][0..ring.len];
        at += ring.len;
    }
    return primitives.outlines(talloc.allocator(), tol, &rings, diag);
}

test "offset: a sheet that faces down (mirrored in z, turned over) grows outward and shrinks inward as one that faces up, with each join, its hole and a disc too (find la)" {
    // The band's rules have the sheet on its loops' left, seen from above; a sheet mirrored
    // in z has it on their right. Grown, such a plate kept its area; shrunk by 1e-2, too
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const half = DOWN_SIDE / 2;
    const hole = circleOutline(.{ 0, 0 }, DOWN_HOLE);
    var plate = try primitives.outlines(talloc.allocator(), tol, &.{ &boxOutline(.{ -half, -half }, .{ half, half }), &hole }, &diag);
    defer plate.deinit();
    var disc = try primitives.circle(talloc.allocator(), tol, half, &diag);
    defer disc.deinit();
    const over = [_]mat.Affine{ mat.Affine.rotate(vec.X3, PI), mat.Affine.rotate(vec.Y3, PI).compose(&mat.Affine.rotate(vec.Z3, 0.3)) };
    for (test_moves.AFFINES ++ over, 0..) |affine, m| {
        var plate_moved = try transform.transform(talloc.allocator(), &plate, &affine, .{}, &diag);
        defer plate_moved.deinit();
        var disc_moved = try transform.transform(talloc.allocator(), &disc, &affine, .{}, &diag);
        defer disc_moved.deinit();
        for (DOWN_OFFSETS) |delta| for (DOWN_JOINS) |join| {
            errdefer std.debug.print("move {d}, offset {e} {t}: {f}\n", .{ m, delta, join, &diag });
            // The plate's corners by the join, none where it shrinks; its hole the other way
            const corners: f64 = if (delta < 0) 4 else switch (join) {
                .round => PI,
                .miter => 4,
                .bevel => 2,
                // Cut square at δ from the corner: the two legs' ends to the cap's, δ·tan(π/8)
                .square => 8 * @tan(PI / 8.0),
            };
            const square = DOWN_SIDE * DOWN_SIDE + 4 * DOWN_SIDE * delta + corners * delta * delta;
            const hole_area = PI * (DOWN_HOLE - delta) * (DOWN_HOLE - delta);
            var plate_offset = try offset.offset(talloc.allocator(), &plate_moved, delta, join, DOWN_MITER, .{}, &diag);
            defer plate_offset.deinit();
            try expectSoundSheet(&plate_offset, &diag);
            try testing.expectApproxEqAbs(square - hole_area, try areaOf(&plate_offset), DOWN_AREA_CLOSE);
            var disc_offset = try offset.offset(talloc.allocator(), &disc_moved, delta, join, DOWN_MITER, .{}, &diag);
            defer disc_offset.deinit();
            try expectSoundSheet(&disc_offset, &diag);
            try testing.expectApproxEqAbs(PI * (half + delta) * (half + delta), try areaOf(&disc_offset), DOWN_AREA_CLOSE);
        };
    }
}

/// The sheet of three arms between three cusps (`CUSP_AT`).
fn cuspedArms(diag: *Diagnostics) !Body {
    // The upper side of the cusp on the x axis runs from it along the circle over it to where
    // the arm's middle, 60 degrees on, crosses that: the arm's tip
    const c: Vec2 = .{ CUSP_AT, ARM_RADIUS };
    const middle: Vec2 = .{ @cos(PI / 3.0), @sin(PI / 3.0) };
    const along = vec.dot2(c, middle);
    const tip = vec.scale2(middle, along + @sqrt(along * along - CUSP_AT * CUSP_AT));
    var edges: [6]primitives.OutlineEdge = undefined;
    for (0..3) |k| {
        const angle = 2 * PI * @as(f64, @floatFromInt(k)) / 3;
        const next = angle + 2 * PI / 3.0;
        const at = struct {
            fn at(p: Vec2, t: f64) Vec2 {
                return .{ p[0] * @cos(t) - p[1] * @sin(t), p[0] * @sin(t) + p[1] * @cos(t) };
            }
        }.at;
        const cusp = at(.{ CUSP_AT, 0 }, angle);
        const top = at(tip, angle);
        edges[2 * k] = .{ .a = cusp, .b = top, .arc = .{ .c = at(c, angle), .r = ARM_RADIUS, .ccw = true } };
        edges[2 * k + 1] = .{ .a = top, .b = at(.{ CUSP_AT, 0 }, next), .arc = .{ .c = at(.{ c[0], -c[1] }, next), .r = ARM_RADIUS, .ccw = true } };
    }
    return primitives.outlines(talloc.allocator(), tol, &.{&edges}, diag);
}

test "offset: grown past the scale guard's distance a sheet is refused as too large, and shrunk past its reach it is nothing, its rings in any order, with each join" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const disc = circleOutline(.{ 5.75, 5 }, 1);
    const line = struct {
        fn line(a: Vec2, b: Vec2) primitives.OutlineEdge {
            return .{ .a = a, .b = b };
        }
    }.line;
    const triangle = [_]primitives.OutlineEdge{ line(.{ 10, 0 }, .{ 19, 1 }), line(.{ 19, 1 }, .{ 12, 9 }), line(.{ 12, 9 }, .{ 10, 0 }) };
    const hole = circleOutline(.{ 13, 3 }, 0.5);
    const bent = [_]primitives.OutlineEdge{ line(.{ 20, 4 }, .{ 24, 2 }), line(.{ 24, 2 }, .{ 22, 4 }), line(.{ 22, 4 }, .{ 24, 6 }), line(.{ 24, 6 }, .{ 20, 4 }) };
    const rings = [ORDER_RINGS][]const primitives.OutlineEdge{ &disc, &triangle, &hole, &bent };
    for (ORDERS, 0..) |order, o| {
        var given: [ORDER_RINGS][]const primitives.OutlineEdge = undefined;
        for (&given, order) |*ring, k| ring.* = rings[k];
        var sheet = try boolean.evenOddEdges(talloc.allocator(), tol, &given, &diag);
        defer sheet.deinit();
        for (JOINS) |join| {
            errdefer std.debug.print("order {d}, {t}: {f}\n", .{ o, join, &diag });
            for (PAST_GUARD) |distance| {
                diag.clear();
                try testing.expectError(error.InvalidInput, grown(&sheet, distance, join, &diag));
                try testing.expectEqual(Code.too_large_for_tolerance, diag.first().?.code);
                diag.clear();
                if (join == .bevel) {
                    try testing.expectError(error.InvalidInput, grown(&sheet, -distance, join, &diag));
                    try testing.expectEqual(Code.too_large_for_tolerance, diag.first().?.code);
                    continue;
                }
                var gone = try grown(&sheet, -distance, join, &diag);
                defer gone.deinit();
                try testing.expect(gone.isEmpty() and gone.kind == .sheet);
            }
            diag.clear();
            for (PAST_SHEET) |distance| {
                var gone = try grown(&sheet, -distance, join, &diag);
                defer gone.deinit();
                try testing.expect(gone.isEmpty() and gone.kind == .sheet);
            }
        }
    }
    // An empty sheet is empty at any distance
    var empty = Body.empty(talloc.allocator(), tol);
    defer empty.deinit();
    empty.kind = .sheet;
    for (JOINS) |join| for ([_]f64{ 1, 1e300, -1e300 }) |distance| {
        var gone = try grown(&empty, distance, join, &diag);
        defer gone.deinit();
        try testing.expect(gone.isEmpty() and gone.kind == .sheet);
    };
    // A distance that is no number is refused before all
    for ([_]f64{ std.math.inf(f64), -std.math.inf(f64), std.math.nan(f64) }) |distance| {
        diag.clear();
        try testing.expectError(error.InvalidInput, grown(&empty, distance, .miter, &diag));
        try testing.expectEqual(Code.not_finite, diag.first().?.code);
    }
}

test "offset: a sheet near the scale guard's coordinate shrinks as any other and grows up to it, a bevel held to its corner's reach, and a disc is as large as its circle" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const outline = boxOutline(.{ 1e7 - 10, 0 }, .{ 1e7, 10 });
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
    defer sheet.deinit();
    for (JOINS) |join| {
        errdefer std.debug.print("{t}: {f}\n", .{ join, &diag });
        var smaller = try grown(&sheet, -1, join, &diag);
        defer smaller.deinit();
        try testing.expectApproxEqAbs(64, try areaOf(&smaller), 1e-6);
        var gone = try grown(&sheet, -20, join, &diag);
        defer gone.deinit();
        try testing.expect(gone.isEmpty());
        // Grown it passes the guard
        diag.clear();
        try testing.expectError(error.InvalidInput, grown(&sheet, 1, join, &diag));
        try testing.expectEqual(Code.too_large_for_tolerance, diag.first().?.code);
        diag.clear();
    }
    // A square on its corner, its tip 1 under the guard: a bevel by 1.2 comes to 0.35 under it
    const tip: f64 = 1e7 - 1;
    var turned = try primitives.polygon(talloc.allocator(), tol, &.{ .{ tip, 0 }, .{ tip - 5, 5 }, .{ tip - 10, 0 }, .{ tip - 5, -5 } }, &diag);
    defer turned.deinit();
    try testing.expectError(error.InvalidInput, grown(&turned, 1.2, .bevel, &diag));
    try testing.expectEqual(Code.too_large_for_tolerance, diag.first().?.code);
    try testing.expectEqual(tip + 1.2, diag.first().?.measured);
    diag.clear();
    // A disc with a sliver off by the origin, its two corners there and its far side 6 out
    const c: Vec2 = .{ 3, 0 };
    const corner: Vec2 = .{ 0.05, @sqrt(9 - 2.95 * 2.95) };
    const below: Vec2 = .{ corner[0], -corner[1] };
    var disc = try primitives.outlines(talloc.allocator(), tol, &.{&.{ .{ .a = below, .b = corner, .arc = .{ .c = c, .r = 3, .ccw = true } }, .{ .a = corner, .b = below } }}, &diag);
    defer disc.deinit();
    for (JOINS) |join| {
        var smaller = try grown(&disc, -1, join, &diag);
        defer smaller.deinit();
        // A disc of radius 2 less the segment past its chord 1.95 from the middle
        const half = std.math.atan2(@sqrt(4 - 1.95 * 1.95), @as(f64, 1.95));
        try testing.expectApproxEqAbs(4 * (PI - half + @sin(half) * @cos(half)), try areaOf(&smaller), 1e-6);
    }
}

test "offset: a bevel leaves the triangle between a sheet's cusps however far it is shrunk, up to the scale guard, and refused past it; the other joins leave nothing" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try cuspedArms(&diag);
    defer sheet.deinit();
    for (JOINS) |join| for (PAST_SHEET ++ PAST_GUARD) |distance| {
        errdefer std.debug.print("{t} by {e}: {f}\n", .{ join, distance, &diag });
        diag.clear();
        if (join == .bevel and distance > 1e7) {
            try testing.expectError(error.InvalidInput, grown(&sheet, -distance, join, &diag));
            try testing.expectEqual(Code.too_large_for_tolerance, diag.first().?.code);
            continue;
        }
        var left = try grown(&sheet, -distance, join, &diag);
        defer left.deinit();
        try testing.expectApproxEqAbs(if (join == .bevel) CUSP_LEFT else 0, try areaOf(&left), 1e-4);
    };
}

test "offset: a circle of many sides shrinks to one of as many, wherever its outline starts, mirrored and moved whole (find se)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    for (ROUND_SHRUNK) |case| for (ROUND_STARTS) |start| for ([_]bool{ false, true }) |mirrored| for (ROUND_SHIFTS) |shift| {
        errdefer std.debug.print("{d} sides, by {d}, start {d}, mirrored {}, shifted {any}\n", .{ case.sides, case.by, start, mirrored, shift });
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        const n: f64 = @floatFromInt(case.sides);
        const pts = try allocator.alloc(Vec2, case.sides);
        defer allocator.free(pts);
        for (pts, 0..) |*p, i| {
            const t = @as(f64, @floatFromInt((start + i) % case.sides)) * 2 * PI / n;
            const x = ROUND_RADIUS * @cos(t);
            p.* = .{ shift[0] + if (mirrored) -x else x, shift[1] + ROUND_RADIUS * @sin(t) };
        }
        var sheet = try boolean.evenOdd(allocator, tol, &.{pts}, &diag);
        defer sheet.deinit();
        var shrunk = try offset.offset(allocator, &sheet, -case.by, .round, 2, .{}, &diag);
        defer shrunk.deinit();
        try testing.expectEqual(case.sides, shrunk.counts().edges);
        // The same polygon, its sides nearer the centre by the offset, each within the zone
        const inner = ROUND_RADIUS * @cos(PI / n) - case.by;
        const around = 2 * n * inner * @tan(PI / n);
        try testing.expectApproxEqAbs(inner * around / 2, try areaOf(&shrunk), around * tol.zone);
    };
}

test "offset: a star moved past several of its teeth is the discs about its tips joined, or its roots' polygon less those about them, wherever its outline starts, mirrored, moved whole or a hole (find sa)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    for (TEETH_POINTS) |n| for ([_]usize{ 0, 7 }) |start| for ([_]bool{ false, true }) |mirrored| for (ROUND_SHIFTS) |shift| for ([_]bool{ false, true }) |hole| {
        errdefer std.debug.print("{d} points, start {d}, mirrored {}, shifted {any}, a hole {}\n", .{ n, start, mirrored, shift, hole });
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        const pts = try allocator.alloc(Vec2, n);
        defer allocator.free(pts);
        for (pts, 0..) |*p, i| {
            const k = (start + i) % n;
            const t = @as(f64, @floatFromInt(k)) * 2 * PI / @as(f64, @floatFromInt(n));
            const r = if (k % 2 == 0) TEETH_TIPS else TEETH_ROOTS;
            p.* = .{ shift[0] + if (mirrored) -r * @cos(t) else r * @cos(t), shift[1] + r * @sin(t) };
        }
        const plate = boxOutline(.{ shift[0] - 20, shift[1] - 20 }, .{ shift[0] + 20, shift[1] + 20 });
        var corners: [4]Vec2 = undefined;
        for (&corners, plate) |*c, e| c.* = e.a;
        var sheet = try boolean.evenOdd(allocator, tol, if (hole) &.{ &corners, pts } else &.{pts}, &diag);
        defer sheet.deinit();
        for ([_]f64{ TEETH_BY, -TEETH_BY }) |outward| {
            // The star's outline moved outward by `outward`, about the star or the hole
            const by = if (hole) -outward else outward;
            var moved = try offset.offset(allocator, &sheet, by, .round, 2, .{}, &diag);
            defer moved.deinit();
            // `m` discs of the offset's radius about a regular polygon's corners, each meeting the
            // next: the polygon, and by each side a triangle and by each corner a sector; inside
            // the polygon they leave it less those
            const m: f64 = @floatFromInt(n / 2);
            const r = if (outward > 0) TEETH_TIPS else TEETH_ROOTS;
            const side = 2 * r * @sin(PI / m);
            const lean = std.math.atan2(@sqrt(TEETH_BY * TEETH_BY - side * side / 4), side / 2);
            const turn = if (outward > 0) 2 * PI / m else -2 * PI / m;
            const beside = side / 2 * @sqrt(TEETH_BY * TEETH_BY - side * side / 4) + TEETH_BY * TEETH_BY / 2 * (PI + turn - 2 * lean);
            const polygon = m * r * r * @sin(2 * PI / m) / 2;
            const star = if (outward > 0) polygon + m * beside else polygon - m * beside;
            const around: f64 = if (by > 0) 1600 + 160 * by + PI * by * by else (40 + 2 * by) * (40 + 2 * by);
            try testing.expectApproxEqAbs(if (hole) around - star else star, try areaOf(&moved), 1e-6);
            try testing.expectEqual(@as(usize, if (hole) 2 else 1), moved.counts().loops);
            try test_helpers.expectValid(&moved);
        }
    };
}

test "offset: a round outline shrunk to its middle or past it is nothing, and as a hole grown shut leaves its plate whole, sharp or toothed, by every join (the review of find sa)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    // Each side is cut to a tip about the middle, a hundred tips within a few zones of each other
    for ([_]usize{ 60, 100 }) |n| for ([_]f64{ 1, 0.9, 0.7 }) |roots| for ([_]offset.Join{ .round, .miter, .square }) |join| for ([_]f64{ 1.01, 1.1 }) |by| for ([_]bool{ false, true }) |hole| {
        errdefer std.debug.print("{d} points, roots {d}, {t}, by {d}, a hole {}\n", .{ n, roots, join, by, hole });
        const pts = try allocator.alloc(Vec2, n);
        defer allocator.free(pts);
        for (pts, 0..) |*p, i| {
            const t = @as(f64, @floatFromInt(i)) * 2 * PI / @as(f64, @floatFromInt(n));
            const r = if (i % 2 == 0) TEETH_TIPS else TEETH_TIPS * roots;
            p.* = .{ r * @cos(t), r * @sin(t) };
        }
        const plate = [_]Vec2{ .{ -20, -20 }, .{ 20, -20 }, .{ 20, 20 }, .{ -20, 20 } };
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        var sheet = try boolean.evenOdd(allocator, tol, if (hole) &.{ &plate, pts } else &.{pts}, &diag);
        defer sheet.deinit();
        const delta = TEETH_TIPS * roots * by;
        var moved = try offset.offset(allocator, &sheet, if (hole) delta else -delta, join, 4, .{}, &diag);
        defer moved.deinit();
        if (!hole) {
            try testing.expect(moved.isEmpty());
            continue;
        }
        const side = 40 + 2 * delta;
        const corners = switch (join) {
            .round => (4 - PI) * delta * delta,
            // Each corner less the triangle past the cap
            .square => 4 * delta * delta * (3 - 2 * @sqrt(2.0)),
            else => 0,
        };
        try testing.expectApproxEqAbs(side * side - corners, try areaOf(&moved), 1e-6);
        try test_helpers.expectValid(&moved);
    };
}

test "offset: a thin zigzag strip shrunk by more than it is thick is nothing, no sliver left at its nearly straight corners (the review of find sa)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const n = 16;
    var pts: [2 * (n + 1)]Vec2 = undefined;
    for ([_]bool{ false, true }) |mirrored| for ([_]f64{ 0.99, 1, 1.01 }) |share| {
        errdefer std.debug.print("mirrored {}, share {d}\n", .{ mirrored, share });
        for (0..n + 1) |i| {
            const x = 0.0025 * @as(f64, @floatFromInt(i));
            const bent: f64 = if (i % 2 == 0) 3.665923e-5 else 0;
            const y: f64 = if (mirrored) -1 else 1;
            pts[i] = .{ x, y * bent };
            pts[pts.len - 1 - i] = .{ x, y * (bent + 4.4032331e-4) };
        }
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        errdefer std.debug.print("{f}\n", .{&diag});
        var sheet = try primitives.polygon(allocator, tol, &pts, &diag);
        defer sheet.deinit();
        var moved = try offset.offset(allocator, &sheet, -8.77292587e-4 * share, .round, 2, .{}, &diag);
        defer moved.deinit();
        try testing.expect(moved.isEmpty());
    };
}

test "offset: a comb moved by more than its teeth and slots are wide keeps the bar and a scallop for each, whichever way it is laid (the review of find sa)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    // Teeth on a bar, their feet on one line and their tips on another, along which every side's
    // band runs across all the rest
    const n = 60;
    const w: f64 = 0.2;
    const high: f64 = 3;
    const deep: f64 = 10;
    const beside: f64 = 2;
    const by: f64 = 0.5;
    const row = (2 * n - 1) * w;
    const wide = row + 2 * beside;
    // What two discs of the offset's radius a tooth or a slot apart leave of the strip under them
    const scallop = w * by - (w / 2.0 * @sqrt(by * by - w * w / 4.0) + by * by * std.math.asin(w / (2 * by)));
    const off_corner = by * by * (1 - PI / 4.0);
    const smaller = (wide - 2 * by) * (deep - 2 * by) + n * scallop;
    const larger = (wide + 2 * by) * (deep + 2 * by) - 4 * off_corner + (row + 2 * by) * high - 2 * off_corner - (n - 1) * scallop;
    for ([_]f64{ 0, 0.5 * PI, 0.3 }) |angle| for ([_]bool{ false, true }) |mirrored| for (ROUND_SHIFTS) |shift| for ([_]f64{ -by, by }) |delta| {
        errdefer std.debug.print("turned {d}, mirrored {}, shifted {any}, by {d}\n", .{ angle, mirrored, shift, delta });
        var pts: [4 + 4 * n]Vec2 = undefined;
        pts[0..3].* = .{ .{ 0, 0 }, .{ 0, -deep }, .{ wide, -deep } };
        pts[3] = .{ wide, 0 };
        for (0..n) |i| {
            const x = wide - beside - 2 * w * @as(f64, @floatFromInt(i));
            pts[4 + 4 * i ..][0..4].* = .{ .{ x, 0 }, .{ x, high }, .{ x - w, high }, .{ x - w, 0 } };
        }
        for (&pts) |*p| {
            const x = if (mirrored) -p[0] else p[0];
            p.* = .{ shift[0] + x * @cos(angle) - p[1] * @sin(angle), shift[1] + x * @sin(angle) + p[1] * @cos(angle) };
        }
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        errdefer std.debug.print("{f}\n", .{&diag});
        var sheet = try primitives.polygon(allocator, tol, &pts, &diag);
        defer sheet.deinit();
        var moved = try offset.offset(allocator, &sheet, delta, .round, 2, .{}, &diag);
        defer moved.deinit();
        try testing.expectApproxEqAbs(if (delta < 0) smaller else larger, try areaOf(&moved), 1e-6);
        try test_helpers.expectValid(&moved);
    };
}

test "offset: a toothed outline is nothing just where its middle is reached, alone, as a hole, and beside or within another (find un)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    // Its roots, `COVER_ROOTS` from its middle, are what the middle is nearest to
    var star: [2 * COVER_TEETH]Vec2 = undefined;
    var far: [2 * COVER_TEETH]Vec2 = undefined;
    for (&star, &far, 0..) |*p, *q, k| {
        const t = PI * @as(f64, @floatFromInt(k)) / COVER_TEETH;
        const r: f64 = if (k % 2 == 0) TEETH_TIPS else COVER_ROOTS;
        p.* = .{ r * @cos(t), r * @sin(t) };
        q.* = .{ p[0] + 40, p[1] };
    }
    const box = [_]Vec2{ .{ -15, -15 }, .{ 15, -15 }, .{ 15, 15 }, .{ -15, 15 } };
    for ([_]f64{ 0.1, 0.01, -0.01, -0.1 }) |left| for ([_]offset.Join{ .round, .miter, .square }) |join| {
        errdefer std.debug.print("left {d}, {t}\n", .{ left, join });
        const by = COVER_ROOTS - left;
        // What is left is a polygon of as many sides as roots, its sides bowed in a little
        const middle = if (left > 0) COVER_TEETH * left * left * @tan(PI / @as(f64, COVER_TEETH)) else 0;
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        const Ask = struct { rings: []const []const Vec2, by: f64, want: f64, round_only: bool = false };
        const side = 30 - 2 * by;
        const rounded = 900 + 120 * by + PI * by * by;
        for ([_]Ask{
            .{ .rings = &.{&star}, .by = -by, .want = middle },
            .{ .rings = &.{ &box, &far }, .by = -by, .want = side * side + middle },
            .{ .rings = &.{ &box, &star }, .by = by, .want = rounded - middle, .round_only = true },
        }) |ask| {
            if (ask.round_only and join != .round) continue;
            var sheet = try boolean.evenOdd(allocator, tol, ask.rings, &diag);
            defer sheet.deinit();
            var moved = try offset.offset(allocator, &sheet, ask.by, join, 4, .{}, &diag);
            defer moved.deinit();
            const area = if (moved.isEmpty()) 0 else try areaOf(&moved);
            try testing.expectApproxEqAbs(ask.want, area, 1e-9 * ask.want + middle * 0.01);
            if (!moved.isEmpty()) try expectSoundSheet(&moved, &diag);
        }
    };
}

test "offset: a strip shrunk to nothing still takes from its neighbour what its notch's miter reaches (find un)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    // A strip 1 high over a plate 0.3 below it, a notch of 40° in its top and its bottom rough
    const half_angle = 20.0 * PI / 180.0;
    const steps = 20;
    var strip: [steps + 6]Vec2 = undefined;
    for (strip[0 .. steps + 1], 0..) |*p, k| p.* = .{ @as(f64, @floatFromInt(k)) * 0.5 - 5, if (k % 2 == 0) 0 else 0.01 };
    const mouth = 0.5 * @tan(half_angle);
    strip[steps + 1 ..].* = .{ .{ 5, 1 }, .{ mouth, 1 }, .{ 0, 0.5 }, .{ -mouth, 1 }, .{ -5, 1 } };
    const plate = [_]Vec2{ .{ -10, -20 }, .{ 10, -20 }, .{ 10, -0.3 }, .{ -10, -0.3 } };
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var sheet = try boolean.evenOdd(allocator, tol, &.{ &strip, &plate }, &diag);
    defer sheet.deinit();
    const tip: f64 = 1.0 / @sin(half_angle) - 0.5 - 1.3;
    for ([_]offset.Join{ .round, .miter }) |join| {
        var moved = try offset.offset(allocator, &sheet, -1, join, 4, .{}, &diag);
        defer moved.deinit();
        const taken = if (join == .miter) tip * tip * @tan(half_angle) else 0;
        try testing.expectApproxEqAbs(18 * 17.7 - taken, try areaOf(&moved), 1e-9);
    }
}

test "offset: a sharp star bevelled past its middle keeps what its corners' chords do not reach (the review of find sa)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    // A bevel's band is not all within the offset: a side behind the one across from it was once
    // left out where no nearer corner's chord reached
    const n = 200;
    var pts: [n]Vec2 = undefined;
    for (&pts, 0..) |*p, i| {
        const t = @as(f64, @floatFromInt(i)) * 2 * PI / n;
        const r: f64 = if (i % 2 == 0) TEETH_TIPS else 4;
        p.* = .{ r * @cos(t), r * @sin(t) };
    }
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var sheet = try primitives.polygon(allocator, tol, &pts, &diag);
    defer sheet.deinit();
    var moved = try offset.offset(allocator, &sheet, -4.04, .bevel, 4, .{}, &diag);
    defer moved.deinit();
    // By integrating along rays from the middle; at this zone the welds may move it by 1e-5
    try testing.expectApproxEqAbs(45.108058304343, try areaOf(&moved), 2e-5);
}

test "offset: small round teeth grown over several of them leave no hole between a side's band and its corner's join, turned and mirrored" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    // Some are refused, though each one's true outline has no edge under 300 zones: edges inside the
    // band cross a few zones from each other, with every region whole too (2026-12-31). A limit of
    // the overlay, not of the drawing: more of them made is better
    var made: usize = 0;
    for (0..SMALL_DRAWN) |seed| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("drawn {d}, mirrored {}\n", .{ seed, mirrored });
        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();
        var tips: [2 * SMALL_TEETH]Vec2 = undefined;
        for (&tips, 0..) |*p, i| {
            const t = @as(f64, @floatFromInt(i)) * PI / SMALL_TEETH;
            const r = SMALL_TIPS + SMALL_OFF * (2 * random.float(f64) - 1);
            p.* = .{ r * @cos(t), r * @sin(t) };
            if (mirrored) p[0] = -p[0];
        }
        var edges: [4 * SMALL_TEETH]primitives.OutlineEdge = undefined;
        for (0..SMALL_TEETH) |i| {
            const p = tips[2 * i];
            const q = tips[2 * i + 1];
            const next = tips[(2 * i + 2) % tips.len];
            const in = SMALL_ROOTS / SMALL_TIPS;
            const c = vec.lerp2(p, q, 0.5);
            edges[4 * i ..][0..4].* = .{
                .{ .a = vec.scale2(p, in), .b = p },
                .{ .a = p, .b = q, .arc = .{ .c = c, .r = vec.distance2(p, q) / 2, .ccw = !mirrored } },
                .{ .a = q, .b = vec.scale2(q, in) },
                .{ .a = vec.scale2(q, in), .b = vec.scale2(next, in) },
            };
        }
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        errdefer std.debug.print("{f}\n", .{&diag});
        var sheet = try primitives.outlines(allocator, tol, &.{&edges}, &diag);
        defer sheet.deinit();
        var moved = offset.offset(allocator, &sheet, SMALL_BY, .round, 2, .{}, &diag) catch |e| {
            try testing.expectEqual(error.Degenerate, e);
            try testing.expectEqual(.below_feature_size, diag.findings.items[0].code);
            continue;
        };
        defer moved.deinit();
        try testing.expectEqual(1, moved.counts().loops);
        made += 1;
    };
    try testing.expect(made >= SMALL_MADE);
}

test "offset: a plate shrunk past the centre of a dome in it is gone as far beyond the centre as it is near the dome, with every join" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const right: Vec2 = .{ DOME_RADIUS * @sin(DOME_ANGLE), DOME_RADIUS * @cos(DOME_ANGLE) };
    const left: Vec2 = .{ -right[0], right[1] };
    const pit = [_]primitives.OutlineEdge{
        .{ .a = right, .b = left, .arc = .{ .c = .{ 0, 0 }, .r = DOME_RADIUS, .ccw = true } },
        .{ .a = left, .b = .{ left[0], PIT_HIGH } },
        .{ .a = .{ left[0], PIT_HIGH }, .b = .{ right[0], PIT_HIGH } },
        .{ .a = .{ right[0], PIT_HIGH }, .b = right },
    };
    const plate = boxOutline(.{ -DOME_PLATE, -DOME_PLATE }, .{ DOME_PLATE, DOME_PLATE });
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ &plate, &pit }, &diag);
    defer sheet.deinit();
    for (JOINS) |join| {
        errdefer std.debug.print("{t}: {f}\n", .{ join, &diag });
        var moved = try grown(&sheet, -DOME_SHRUNK, join, &diag);
        defer moved.deinit();
        for (DOME_BELOW) |below| try testing.expect(!try query.contains(&moved, .{ 0, -below }, tol.zone, &diag));
        try testing.expect(try query.contains(&moved, .{ 0, -3 * DOME_SHRUNK }, tol.zone, &diag));
        try testing.expectEqual(@as(usize, 2), moved.counts().loops);
    }
}

test "offset: how often one outline's cuts are asked after decides nothing about another's, far beside it (find sa: past eight times every region went in whole, and the sheet was refused)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var once: [ASKED_ONCE.len]primitives.OutlineEdge = undefined;
    for (&once, 0..) |*e, i| e.* = .{ .a = ASKED_ONCE[i], .b = ASKED_ONCE[(i + 1) % ASKED_ONCE.len] };
    once[ASKED_ARC_AT].arc = .{ .c = ASKED_CENTRE, .r = ASKED_RADIUS, .ccw = false };
    var often: [ASKED_OFTEN.len]primitives.OutlineEdge = undefined;
    for (&often, 0..) |*e, i| {
        const beside: Vec2 = .{ ASKED_BESIDE, 0 };
        e.* = .{ .a = vec.add2(ASKED_OFTEN[i], beside), .b = vec.add2(ASKED_OFTEN[(i + 1) % ASKED_OFTEN.len], beside) };
    }
    for ([_][]const []const primitives.OutlineEdge{ &.{&once}, &.{&often}, &.{ &once, &often } }) |outlines| {
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        errdefer std.debug.print("{d} outlines: {f}\n", .{ outlines.len, &diag });
        var sheet = try primitives.outlines(allocator, tol, outlines, &diag);
        defer sheet.deinit();
        var moved = try offset.offset(allocator, &sheet, ASKED_BY, .miter, ASKED_MITER, .{}, &diag);
        defer moved.deinit();
    }
}

test "offset: a bevel as short as a zone or two is held by its side wherever the sheet lies, turned and mirrored (find lu)" {
    talloc.begin();
    defer talloc.end();
    for (SHORT_BEVEL_CORNERS) |angles| for (SHORT_BEVEL_RADII) |radius| for (SHORT_BEVELS) |zones| for ([_]f64{ 1, -1 }) |sign| {
        var corners: [angles.len]Vec2 = undefined;
        for (&corners, angles) |*p, angle| p.* = .{ radius * @cos(angle), radius * @sin(angle) };
        var outline: [corners.len]primitives.OutlineEdge = undefined;
        for (&outline, corners, 0..) |*e, a, i| e.* = .{ .a = a, .b = corners[(i + 1) % corners.len] };
        for (SHORT_BEVEL_SHIFTS) |shift| for (SHORT_BEVEL_TURNS) |angle| for ([_]bool{ false, true }) |mirrored| {
            errdefer std.debug.print("corners at {any}, radius {d}, {d} zones, shift {any}, turn {d}, mirrored {}\n", .{ angles, radius, sign * zones, shift, angle, mirrored });
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var sheet = try placedOutline(&outline, .{ @cos(angle), @sin(angle) }, shift, mirrored, &diag);
            defer sheet.deinit();
            var grown_or_shrunk = offset.offset(talloc.allocator(), &sheet, sign * zones * tol.zone, .bevel, 2, .{}, &diag) catch |e| {
                // Far out a bevel's two ends are the zone from a side to the coarser rounding there (D27)
                try testing.expectEqual(error.Degenerate, e);
                try testing.expectEqual(Code.at_tolerance, diag.first().?.code);
                try testing.expect(shift[0] != 0);
                continue;
            };
            defer grown_or_shrunk.deinit();
            try testing.expectEqual(corners.len, grown_or_shrunk.edges.items.len);
        };
    };
}

/// Triangles shrunk to nothing: their corners, and how deep their middle is, by area over half the way
/// round.
const GONE = [_][3]Vec2{
    .{ .{ 0, 0 }, .{ 4.70271, 9 }, .{ 0, 9 } },
    .{ .{ 0, 0 }, .{ 3, 0 }, .{ 0, 4 } },
    .{ .{ -2, 0 }, .{ 2, 0 }, .{ 0, 5 } },
};
/// By how much of its depth more than its depth each is shrunk; and by a side's length, and the zone
/// less or more, half of one, and a height, where the joins of its corners touch or meet at a limit.
const GONE_PAST = [_]f64{ 0.001, 0.1, 0.5, 1, 2, 5 };
const GONE_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -2e5 } };
const GONE_SIZES = [_]f64{ 1e-2, 1, 1e4 };

/// The sheet `edges` bound, grown round by `by`.
fn drawnGrown(edges: []const InputEdge, by: f64, diag: *Diagnostics) !Body {
    var sheet = try boolean.evenOddEdges(testing.allocator, tol, &.{edges}, diag);
    defer sheet.deinit();
    return offset.offset(testing.allocator, &sheet, by, .round, 2, .{}, diag);
}

test "offset: a strip a few zones wide whose end is cut by an arc of a radius of the zone is grown round by every distance with the join at each of its corners, turned, mirrored and far out" {
    const allocator = testing.allocator;
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    // The strip's end, in zones from its far corner: a convex arc of two zones, a corner of 96
    // degrees, and a hollow one of a little over the zone, near half its circle, its chord straight on
    const first: Vec2 = .{ 0, 2.8769243523133277 };
    const corner: Vec2 = .{ -1.9238462722539, 4.800770234919869 };
    const last: Vec2 = .{ -3.9937741160393, 5.1896755474168174 };
    const long = 366.7630438092653;
    var made: usize = 0;
    for ([_]f64{ 0.5, 20, 87, 174.18092508012188, 900 }) |by| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for ([_]Vec2{ .{ 0, 0 }, .{ 2e3, -1e3 } }) |far| {
        errdefer std.debug.print("grown by {d}, {d} quarters, mirrored {}, moved by {any}: {f}\n", .{ by, quarter, mirrored, far, diag });
        const Move = struct {
            quarter: usize,
            mirrored: bool,
            far: Vec2,
            fn at(self: @This(), p: Vec2) Vec2 {
                var q: Vec2 = .{ if (self.mirrored) -p[0] else p[0], p[1] };
                for (0..self.quarter) |_| q = .{ -q[1], q[0] };
                return vec.add2(q, self.far);
            }
        };
        const move: Move = .{ .quarter = quarter, .mirrored = mirrored, .far = far };
        const Place = struct {
            fn of(p: Vec2) Vec2 {
                return .{ long + p[0] * tol.zone, p[1] * tol.zone };
            }
        };
        const points = [_]Vec2{ .{ 0, 0 }, .{ long, 0 }, Place.of(first), Place.of(corner), Place.of(last), .{ 0, 5 * tol.zone } };
        const centres = [_]?struct { Vec2, f64 }{ null, null, .{ Place.of(.{ -2.7727686, 2.8769243523133277 }), 1 }, .{ Place.of(.{ -2.9337, 5.128927 }), -1 }, null, null };
        var edges: [points.len]InputEdge = undefined;
        for (&edges, centres, 0..) |*e, centre, i| {
            e.* = .{ .a = move.at(points[i]), .b = move.at(points[(i + 1) % points.len]) };
            if (centre) |c| {
                const at = move.at(c[0]);
                e.arc = .{ .c = at, .r = (vec.distance2(at, e.a) + vec.distance2(at, e.b)) / 2, .ccw = (c[1] > 0) != mirrored };
            }
        }
        // What lies about the zone from another part there may be refused, the sides moved by a rounding
        var out = drawnGrown(&edges, by, &diag) catch |err| {
            if (diag.first() == null) return err;
            diag.clear();
            continue;
        };
        defer out.deinit();
        made += 1;
        // A segment's, but for ten zones either way
        try testing.expectApproxEqAbs(2 * long * by + PI * by * by, try areaOf(&out), 10 * tol.zone * (2 * long + 2 * PI * by));
    };
    try testing.expect(made >= 15);
}

test "offset: a drop shrunk by less than its middle is deep keeps its middle, which lies near its arc's level chord" {
    const allocator = testing.allocator;
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    // Half a circle of radius 3 and two flanks up to a tip 5 over its centre, each in as many pieces
    // and bent outward a little: 2.72 deep. A place on the arc's own chord, read as outside of it, let the
    // squares that hold the middle pass for empty (`cells.coversAll`)
    for ([_]usize{ 1, 8 }) |pieces| for ([_]f64{ 1, -1 }) |up| for ([_]f64{ 2, 2.25, 2.4, 2.6 }) |by| {
        errdefer std.debug.print("{d} pieces a flank, up {d}, shrunk by {d}: {f}\n", .{ pieces, up, by, diag });
        var edges: [17]InputEdge = undefined;
        edges[0] = .{ .a = .{ -3, 0 }, .b = .{ 3, 0 }, .arc = .{ .c = .{ 0, 0 }, .r = 3, .ccw = up > 0 } };
        for (edges[1 .. 2 * pieces + 1], 0..) |*e, i| {
            var ends: [2]Vec2 = undefined;
            for (&ends, i..) |*p, k| {
                const x = 3 - 3 * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(pieces));
                p.* = .{ x, up * (5 - @abs(x) * 5 / 3 + 0.01 * @abs(x) * (3 - @abs(x))) };
            }
            e.* = .{ .a = ends[0], .b = ends[1] };
        }
        var sheet = try boolean.evenOddEdges(allocator, tol, &.{edges[0 .. 2 * pieces + 1]}, &diag);
        defer sheet.deinit();
        var shrunk = try offset.offset(allocator, &sheet, -by, .round, 2, .{}, &diag);
        defer shrunk.deinit();
        try testing.expectEqual(1, shrunk.counts().faces);
    };
}

test "offset: a ring shrunk past its middle beside two slivers of its square is nothing, each measured to its arcs where they run" {
    const allocator = testing.allocator;
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    // Even-odd: a disc, two smaller about its centre, and a square from the left end of the middle
    // one to just past the centre, the outer disc's arc within the zone of 60 degrees at its corner.
    // Shrunk by how far the arc's own point at 30 degrees is from the square
    const middle: f64 = 0.5 * 32.961672007917414;
    const radii = [_]f64{ 2 * middle, middle, middle / 4 };
    const delta = 28.545645310066902;
    for ([_]f64{ 1, -1 }) |way| for ([_]f64{ 0, 1 }) |turned| {
        var arcs: [3][3]InputEdge = undefined;
        for (radii, &arcs) |r, *its| for (its, 0..) |*e, i| {
            var ends: [2]Vec2 = undefined;
            for (&ends, i..) |*p, k| {
                const angle = (2 * PI * @as(f64, @floatFromInt(k % 3)) + turned) / 3;
                p.* = .{ r * @cos(angle), r * @sin(angle) };
            }
            e.* = .{ .a = ends[0], .b = ends[1], .arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = true } };
        };
        const corners = [4]Vec2{ .{ -way * middle, 2 * middle }, .{ -way * middle, 0 }, .{ way * 2 * tol.zone, 0 }, .{ way * 2 * tol.zone, 2 * middle } };
        var square: [4]InputEdge = undefined;
        for (&square, 0..) |*e, i| e.* = .{ .a = corners[i], .b = corners[(i + 1) % 4] };
        var sheet = try boolean.evenOddEdges(allocator, tol, &.{ &arcs[0], &arcs[1], &arcs[2], &square }, &diag);
        defer sheet.deinit();
        for ([_]f64{ delta, delta + 1, 40 }) |by| {
            errdefer std.debug.print("way {d}, turned {d}, by {d}\n", .{ way, turned, by });
            var gone = try offset.offset(allocator, &sheet, -by, .round, 2, .{}, &diag);
            defer gone.deinit();
            try testing.expectEqual(0, gone.counts().faces);
        }
    };
}

test "offset: a triangle shrunk by more than its middle is deep is nothing, by a side's length and the zone less too, where the joins of its corners meet at a limit" {
    const allocator = testing.allocator;
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    for (GONE, 0..) |corners, t| for (GONE_SIZES) |size| for (GONE_SHIFTS) |shift| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("triangle {d} of size {e} moved by {any}, mirrored {}: {f}\n", .{ t, size, shift, mirrored, diag });
        var points: [3]Vec2 = undefined;
        for (corners, 0..) |p, i| points[if (mirrored) 2 - i else i] = .{ shift[0] + size * (if (mirrored) -p[0] else p[0]), shift[1] + size * p[1] };
        var lengths: [3]f64 = undefined;
        for (&lengths, 0..) |*l, i| l.* = vec.distance2(points[i], points[(i + 1) % 3]);
        const twice = @abs(vec.cross2(vec.sub2(points[1], points[0]), vec.sub2(points[2], points[0])));
        const depth = twice / (lengths[0] + lengths[1] + lengths[2]);
        var by: [GONE_PAST.len + 15]f64 = undefined;
        for (GONE_PAST, by[0..GONE_PAST.len]) |past, *d| d.* = depth * (1 + past);
        for (lengths, 0..) |l, i| by[GONE_PAST.len + 5 * i ..][0..5].* = .{ l, l - tol.zone, l + tol.zone, l / 2, twice / l };
        var sheet = try primitives.polygon(allocator, tol, &points, &diag);
        defer sheet.deinit();
        for (by) |d| {
            // Within a few zones of its depth the last of it is under the minimum feature size
            if (d < depth + 10 * tol.zone) continue;
            errdefer std.debug.print("shrunk by {d}, its depth {d}\n", .{ d, depth });
            var gone = try offset.offset(allocator, &sheet, -d, .round, 2, .{}, &diag);
            defer gone.deinit();
            try testing.expectEqual(0, gone.counts().faces);
        }
    };
}
