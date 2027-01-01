//! The hull's own refusals and its repairs (construct/hull.zig): a point the hull passed
//! by at the zone of a face to rounding (`Quickhull.passedAtBand`), a point of the hull on
//! the line of its neighbours to rounding (`straightThrough`), a point on a straight run
//! of the boundary dropped from both its faces, and a corner just out of two faces along
//! their edge, which neither folds a face along the edge nor leaves a corner of the hull
//! over a face's plane (`Quickhull.seenFrom`, `hull_faces.merge`), and a face of the hull
//! whose middle triangle lies within the zone of a neighbour's plane, which once took that
//! neighbour's plane record and left the face two triangles meeting at a point. The two
//! other refusals, "a face of the hull touching itself" (`singular_vertex`) and a cycle that
//! does not close (`loop_not_closed`), are guards no input was found to reach since: a face's
//! triangles meet a point in one fan on a convex hull and take one plane record, asked for
//! once. A face no wider than the tolerance may lose all its points but two (`NARROW`), and is
//! none then. A point
//! within the zone of the hull of the others is a corner only as one of the initial
//! tetrahedron's (quickhull keeps those whatever their height), which is how the tests
//! below put a point on an edge.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const Affine = @import("../math/mat.zig").Affine;
const canonical = @import("../geometry/canonical.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const check = @import("../topology/check.zig");
const mass = @import("../measure/mass.zig");
const hull = @import("hull.zig");
const overlap = @import("../query/overlap.zig");
const pipeline = @import("../boolean/pipeline.zig");
const talloc = @import("../test_alloc.zig");
const moves = @import("../test_moves.zig");
const Body = @import("../topology/body.zig").Body;
const Vec3 = vec.Vec3;

/// Sets of points some of whose triangles lie in one plane to the zone and rounding when first asked,
/// and are parts of other faces by the end.
const SETTLED = [_][]const Vec3{ &.{
    .{ 2357640.3242037157, -4721311.0416624015, 1181255.340314538 },
    .{ 2359189.8060815204, -4718821.823059738, 1178739.6333013435 },
    .{ 2359225.5628028023, -4721227.227307771, 1177427.514702916 },
    .{ 2359349.8346659467, -4720088.848134953, 1177703.7485902347 },
    .{ 2359067.0089232163, -4718755.465651197, 1179073.2423761026 },
    .{ 2357806.374305941, -4722564.166621877, 1180211.8313472325 },
    .{ 2359096.363259927, -4721600.8928237, 1177552.6991382712 },
    .{ 2358635.1725844312, -4719293.054163142, 1179853.8734783593 },
    .{ 2360733.498208796, -4721395.952209009, 1180003.1555255803 },
}, &.{
    .{ -4905.500649933222, 4884.315013622092, 2289.0669243559746 },
    .{ -4245.306288025098, 4767.025678911242, 381.28280516046493 },
    .{ -4303.865070705988, -2352.5195516392564, 2942.180516841844 },
    .{ -1320.388684993671, 234.57864124400368, 3815.5682818537753 },
    .{ 0.0000015170996856456948, 0.000001315483042563522, 0.0000004439413908618922 },
    .{ -1980.5830205648192, 351.8679359294793, 5723.3523833366735 },
} };

/// Five points, one the zone to rounding from the hull of the others.
const AT_ZONE = [_][5]Vec3{ .{
    .{ 0.000008967810092724646, -0.00001796212820789838, 0.00017546966428115922 },
    .{ 0.00006900757029275235, -0.00006824362883478319, 0.0001250465922745511 },
    .{ -0.00006402520068808832, -0.00006326174942455447, 0.000182934221770861 },
    .{ 0.00003904897134756938, -0.0000032334506926959264, 0.0001588124190170939 },
    .{ 0.000004545186201193203, 0.00003088836372469566, 0.00009628912287981835 },
}, .{
    .{ 0.09216885769363466, -0.18435809775340994, 0.04613110375333311 },
    .{ 0.09217207940558812, -0.18429686163104028, 0.04602322169925021 },
    .{ 0.09221466202151045, -0.1843194354820689, 0.046133056216748625 },
    .{ 0.09214740155533874, -0.18434353700888667, 0.04614940888627777 },
    .{ 0.09211300490741407, -0.18429368936110474, 0.04616599536376667 },
} };

const tol = Tolerance.fromZone(1e-5);
/// Shallow cones: how many sides, the radius and the height, 500 to 5,000 zones. Two facets about
/// the rim lie within the zone of one plane, their three corners on the base 16 to 79 zones off one
/// line (find oa).
const SHALLOW = [_]Shallow{ .{ .sides = 200, .r = 10, .height = 0.005 }, .{ .sides = 500, .r = 10, .height = 0.02 }, .{ .sides = 500, .r = 10, .height = 0.05 } };
const Shallow = struct { sides: usize, r: f64, height: f64 };
/// How many of the moves a shallow solid of more sides than 200 is made in.
const SHALLOW_MOVES = 3;
/// Hulls refused `below_feature_size` where a pair of facets was let join over a third in pieces: a
/// wedge a million long whose floor has four corners on one line to rounding, and a thin one of 1e-1,
/// both as a turn and a move far out left them (the f128 judge's hulls of 2026-12-31).
const OVER_PIECES = [_][]const Vec3{
    &.{ .{ 0, 0, 0 }, .{ -22505.603788219938, -282617.2495914226, -175305.7304899594 }, .{ -45011.20763252631, -565234.4991855259, -350611.46096839686 }, .{ -67516.8115, -847851.7488000001, -525917.1914390438 }, .{ -978472.6, -46765.6, 201008.2 }, .{ -705204.9, -287039.9, -17150.1 } },
    &.{ .{ 147684.0514, -191538.51152000003, 100000.013945 }, .{ 147683.9915, -191538.484962, 100000.019146 }, .{ 147683.988, -191538.486865, 100000.018393 }, .{ 147683.987845, -191538.572984, 99999.99530926402 }, .{ 147683.94977, -191538.549944, 100000.000278 }, .{ 147684.0209, -191538.592783, 99999.99106 }, .{ 147684.06488, -191538.5293, 100000.00959 }, .{ 147684.0312, -191538.58126, 99999.99447 } },
};
/// A roof's front of two faces meeting the floor along two lines, `BENT_LOW` high at its back: how
/// far the front's middle corner is off the line of the other two, in intersection tolerances, and
/// what the hull makes: both one face, a face each, or neither to rounding.
const BENT = [_]struct { off: f64, faces: ?usize }{ .{ .off = 0.7, .faces = 5 }, .{ .off = 0.98, .faces = 5 }, .{ .off = 1, .faces = null }, .{ .off = 1.02, .faces = 6 }, .{ .off = 2, .faces = 6 }, .{ .off = 10, .faces = 6 } };
const BENT_LOW = 0.01;
/// Points whose facets are one face or another by which neighbours are joined first: about a long
/// line, where a facet narrower than the zone is a sliver unless it is joined before the pairs
/// nearer one plane, a cone 4.5 zones high over five points, where a base joined as listed takes a
/// side in, and two boxes' edges, where the plane that holds a face and the next is not the nearest
/// to the face alone, or is one the smaller of two brought, for the larger's neighbours too.
const FIRST = [_][]const Vec3{
    &.{ .{ 7731.155613, 2.9e-5, 6e-6 }, .{ 8729.766431, -1, 0 }, .{ 0, -1, 0 }, .{ 8423.091735, 1.7e-5, 1.2e-5 }, .{ 8729.766431, -1, -1 }, .{ 6355.178823, 2.9e-5, 1.9e-5 } },
    &.{ .{ 0, 0, 4.5e-5 }, .{ -0.019323, -0.00664, 0 }, .{ 0.019899, 0.004637, 0 }, .{ 0.020024, 0.004064, 0 }, .{ 0.020281, 0.002484, 0 }, .{ 0.020197, 0.003092, 0 } },
    &.{ .{ 4.545577, 0, -1 }, .{ 0, 0, -1 }, .{ 0.771711, 2.8e-5, 2.8e-5 }, .{ 0, -1, -1 }, .{ 3.733285, 2.6e-5, 1e-6 }, .{ 3.581628, 1.8e-5, 2.8e-5 } },
    &.{ .{ 1.115123, 2.6e-5, 1.8e-5 }, .{ 0.844538, 8e-6, 2.6e-5 }, .{ 1.544828, 0, 0 }, .{ 1.544828, -1, 0 }, .{ 0.193545, 2.5e-5, 2e-5 }, .{ 0, -1, 0 }, .{ 0, -1, -1 } },
};
/// Points of two flats a few zones thick, in zones: a triangle under it by its rim lies within the
/// zone of the plane of the one over it, facing the other way. The first with the faces joined in
/// the order they were made, the second the nearest to one plane first.
const UNDER = [_][]const Vec3{ &.{ .{ 202.3, 37.4, 1.6 }, .{ 143.2, -31, 2.2 }, .{ 177, 119.1, 1.1 }, .{ -247.7, 12.7, 0.6 }, .{ 46.4, -112.1, 2.6 }, .{ 49.8, -80.4, 3 }, .{ 55.1, 216.6, 1.1 } }, &.{ .{ 95.6, 263.8, 1.6 }, .{ -340.6, -195.1, 1.3 }, .{ -420.8, 127.7, 1.1 }, .{ -385.7, -77, 1.5 }, .{ -137.9, -101.7, 2.3 }, .{ 34.4, -410.1, 1 } } };
/// The box whose corners the tests take: [0, BOX]³.
const BOX = 10.0;
const FAR: Vec3 = .{ 3e5, -3e5, 3e5 };
/// The moves of the point-on-an-edge tests: in place, turned about x (twice), mirrored in
/// x, y and z, far out, and far out turned and mirrored. The turns are about x, and a mirror
/// in x makes the least x the most, so the point listed first stays alone at the least or
/// the most x: one of the initial tetrahedron's, a corner of the hull whatever its height.
const EDGE_MOVES = [_]Affine{
    Affine.identity,
    Affine.rotate(vec.X3, 0.3),
    Affine.rotate(vec.X3, std.math.pi / 2.0),
    Affine.mirror(vec.X3),
    Affine.mirror(vec.Y3),
    Affine.mirror(vec.Z3),
    Affine.translate(FAR),
    Affine.translate(FAR).compose(&Affine.rotate(vec.X3, 0.3).compose(&Affine.mirror(vec.Y3))),
};
/// The moves of the point-over-a-face test: the shared list (`test_moves.AFFINES`) and a
/// turn of 0.7 about (1, 2, 3). Turned a quarter about z, and far out turned and mirrored,
/// the first tetrahedron's corners are every other corner of the box, and the point was
/// measured against its face along the top's diagonal alone, within the zone: passed by,
/// the box made, where elsewhere it was refused (the audit of 2026-12-06, batch 8a).
const FACE_MOVES = moves.AFFINES ++ [_]Affine{Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.7)};
/// Where the point over the top's middle is, in bands under the zone: half a band under
/// and half over (the zone to rounding either side, refused), three under (clear, passed
/// by). Half a band over, quickhull took it for a corner, a ninth vertex, made (batch 8a).
const FACE_BANDS = [_]f64{ 0.5, -0.5, 3 };
/// How far a point off the middle of the box's bottom edge along x, out along the bisector
/// of its two faces, lies from the edge's line, in zones: within the zone (dropped), and
/// the zone (to rounding, refused).
const EDGE_WITHIN = 0.5;
/// How far points off the middle of the box's bottom edge lie from its line, in zones, all
/// within the zone of both its faces but the last: within the zone (passed by or dropped,
/// the box), and past it (a corner of the hull on the edge, 9 vertices, 13 edges and 6
/// faces), and clearly out of both faces (9 vertices, 17 edges, 10 faces). Past the zone,
/// the point was a corner as one of the first tetrahedron's and passed by otherwise, by its
/// heights over the faces (0.78 and 0.85 zones): 8 vertices turned a quarter about z, 9 in
/// place (2026-12-09).
const OFF_EDGE = [_]f64{ 0.5, 0.9, 1.1, 1.2, 2 };
/// A box's corner cut off by a facet 1.5 zones wide between two corners of its long side, each
/// within the zone of the line between its ends (eq.zig's `box_run`, 2026-12-31), and a needle
/// whose three faces are all so narrow: refused as a loop that did not close, the first is made.
const NARROW = [_]Vec3{
    .{ 0, 0, 0 },
    .{ 0.0093578314227401, -0.0007028170721996806, -0.0034550020588420363 },
    .{ -0.0016626657763407732, 0.007761613420487641, -0.006082178855236937 },
    .{ 0.0023131437236110068, 0.004681746735230346, 0.005359846857353748 },
    .{ 0.00038175358306392134, 0.0007969173820494521, 0.0009201865986730964 },
    .{ 0.0001026270230001141, 0.00019811191666773342, 0.00025277429011857065 },
    .{ 0.000021603388376101942, 0.00004986958091340257, 0.00007611471843106866 },
};
const NARROW_ALL = [_]Vec3{
    .{ 4.945606050839555, 0.000015941489460542086, 0.000011012483417234137 },
    .{ 1.8753316653903171, 0.0000036456799219423906, 0.000008763603891922394 },
    .{ 0.3256159882538448, 0.000015142241889701772, 0.0000014381356208779535 },
    .{ 0.43037886009034737, 0.0000074234809732616015, 0.000010129389436784088 },
    .{ 1.1724544077489814, 0.000016794078096495256, 0.00001555645177331559 },
};
/// A needle none of whose faces is left, which came out an empty body, a success, without the count
/// of faces (the review of 2026-12-31).
const NARROW_NONE = [_]Vec3{
    .{ -0.00001745782090283912, 4.610701501930123, 0.000011974477925570317 },
    .{ -0.00002707693062745131, 1.0248705628907113, 0.000006593574421040556 },
    .{ -0.00002851285617724877, 0.04328803834439256, 0.000004840842853967643 },
    .{ -0.000020596385526492584, 4.963208975321212, 0.0000014529790466818472 },
    .{ -0.00002430688593649564, 1.9687096767221108, 0.00000536203390254529 },
    .{ -0.000028595462062904807, 2.89497369097999, 0.000015142214617128951 },
};
/// A thin triangle, a few faces of it left, folded over one another.
const NARROW_FOLDED = [_]Vec3{
    .{ 0, 0, 0 },
    .{ 0.00012278103118007553, -0.0004039874272490666, 0.0009288289381349277 },
    .{ 0.0010165211940177776, 0.00002855733717358779, -0.0007217748262766595 },
    .{ 0.00025800349385314054, -0.00022718279043985952, 0.0003905155857838425 },
    .{ 0.000013148928321713476, -0.000003601574851142275, 0.000012728464501192236 },
    .{ 0.000009410593261240585, -0.000010805807013851545, 0.0000018312346653973315 },
    .{ 0.000007583834920761068, -0.0000060433769096088325, 0.00002723338173321857 },
    .{ 0.0000019280935306423646, -0.0000072144172309783645, 0.000004364323968444354 },
    .{ -0.000003241511572149936, -0.00001543010897142408, 0.000020593527005041983 },
};
/// The moves of the points-off-an-edge family: the shared list, and turned about each
/// axis, a quarter and 0.3, in place and far out.
const TURNS = moves.AFFINES ++ [_]Affine{
    Affine.rotate(vec.X3, std.math.pi / 2.0),
    Affine.rotate(vec.Y3, std.math.pi / 2.0),
    Affine.rotate(vec.X3, 0.3),
    Affine.rotate(vec.Y3, 0.3),
    Affine.rotate(vec.Z3, 0.3),
    Affine.translate(FAR).compose(&Affine.rotate(vec.Y3, 0.3)),
};
/// How far the point by the box's bottom edge lies out from the face it is clearly out of,
/// in zones: a corner of the hull whatever the other face.
const RUN_OUT = 3.5;
/// How far it lies out from the edge's other face, in zones: within the zone, a corner of
/// that face as the hull has it (8 faces), and past it, the face's own corner, the face in
/// three (10 faces). Within the zone, quickhull took the face for not seen from the point,
/// and the triangle of the edge and the point, its own face, leant up to 9° off it and was
/// folded out along the edge, the face's far corners 1.6 over its plane (2026-12-07).
const RUN_WITHIN = [_]f64{ 0.25, 0.6, 0.9, 0.99 };
const RUN_PAST = [_]f64{ 1.01, 1.1, 1.5, 3 };
/// The points of a run along the box's bottom edge, out into the quadrant of its two faces
/// by a few zones, that made such a fold, moved far out turned and mirrored: the random
/// runs' case 89 of seed 9 (2026-12-07).
const RUN_FOLDED = [_]Vec3{
    .{ -3.2384367333296444e-5, 5.277912524060978e0, -1.0191360884429117e-5 },
    .{ -3.079987719404524e-5, 4.517732698549895e0, -9.719641046573119e-6 },
    .{ -2.9619833305690183e-5, 4.104785391271232e0, -1.3945482666241693e-5 },
    .{ -1.0645683007596189e-5, 8.909325796057985e0, -9.657671435690593e-6 },
    .{ -9.735475952210966e-6, 7.193587859405047e-1, -7.853946958373099e-6 },
    .{ -6.381939162726766e-6, 9.025414992613099e0, -1.0918545643154475e-5 },
    .{ -3.4584385366974334e-5, 5.623094172366913e0, -5.676579232652054e-6 },
    .{ -4.4089477338860325e-6, 9.63422401952377e0, -7.676293786688638e-6 },
};
/// Points by the box's bottom edge, one 1.5 zones out of the bottom and two within the
/// zone of both its faces, of which quickhull passed by the one out of the bottom against
/// a face of the moment and made the box, the point 1.5 zones outside it, far out turned
/// and mirrored: the random runs' case 1430 of seed 9 (2026-12-07).
const PASSED_OUT = [_]Vec3{
    .{ -2.3689756606490656e-6, 4.201660442213948e0, -1.501801087598773e-5 },
    .{ -8.301115376818899e-6, 5.676877014919092e0, -3.297537757414316e-6 },
    .{ -2.639107113543226e-6, 1.0737248640122419e0, -6.282424259503787e-7 },
};
/// The family about it: the point within the zone of both faces moved along the edge
/// (`PASSED_ALONG`) and out of the bottom (`PASSED_UNDER`, in zones).
const PASSED_ALONG = [_]f64{ 4.7, 5.68, 6.5, 8 };
const PASSED_UNDER = [_]f64{ 0.33, 0.6, 0.9 };
/// Points by the box's bottom edge, about 5.8 zones out of the side and within the zone of
/// the bottom, whose hull has two faces under the bottom: the one through the second
/// point, of three triangles whose two outer ones have a corner 1.07 and 1.29 zones under
/// the other's plane, and the middle one's corners within the zone of it. Each triangle
/// asking the interner for its own plane, the middle one took the other face's record, and
/// the face was two triangles meeting at the last point, refused as touching itself. A
/// random run of points by the edge, in place and in every move (2026-12-09).
const TOUCHING = [_]Vec3{
    .{ -5.8468664291307187e-5, 2.040157027282928e0, -6.151647797447752e-7 },
    .{ -5.849271843129882e-5, 3.7693091663423917e0, -9.922888213112705e-6 },
    .{ -4.961365746497838e-5, 7.852092187347987e0, -6.739039440537464e-6 },
    .{ -2.872653853886588e-5, 5.353608874901951e-1, -4.049135088749995e-6 },
};
/// The family about it: the last point's depth under the bottom scaled
/// (`TOUCHING_DEEPER`) and the first point moved along the edge (`TOUCHING_ALONG`), each
/// a face touching itself before.
const TOUCHING_DEEPER = [_]f64{ 1, 1.25, 1.5 };
const TOUCHING_ALONG = [_]f64{ -0.1, 0, 0.1 };
/// How far a point lies out of the box's front (y = 0), over the middle of its top edge, in
/// model units: the face of the hull through the edge and the point leans off the top by
/// the point's depth under the top's plane over this.
const LID_OUT = [_]f64{ 0.5, 5 };
/// Where the point is under the top's plane, in bands past the zone: three under it
/// (within the zone, the face merged into the top, 8 faces), half a band either side and
/// none (the zone to rounding, refused), three over it (a face of its own, 9 faces). The
/// edge matrix's plates nudged with a lid 0.5 thick reached this refusal (`hull_faces.merge`)
/// with a corner exactly the zone over a face's plane, and no test did.
const LID_BANDS = [_]f64{ -3, -0.5, 0, 0.5, 3 };
/// Points beyond the box's top far corner, out along x (in zones, the zone `tol.zone`): the
/// first within the zone of the corner, the second within it of the first and past it of
/// the corner, the hull's corner the farthest whatever order they come in
/// (`NEAR_CORNER`); and the family's other spacings, along x, along y and out along the
/// diagonal of the top.
const NEAR_CORNER = [2]f64{ 0.6, 1.2 };
const NEAR_SPACINGS = [_][2]f64{ NEAR_CORNER, .{ 0.3, 0.9 }, .{ 0.5, 1.5 }, .{ 0.9, 1.8 } };
const NEAR_WAYS = [_]Vec3{ vec.X3, vec.Y3, .{ std.math.sqrt1_2, std.math.sqrt1_2, 0 } };
/// How near a mirrored hull's corner, mapped back, must be to its base's: the rounding of
/// the coordinates far out (6e-11) and well under the points' spacing.
const NEAR_SAME: f64 = 1e-9;
/// The orders the box's corner and the two points beyond it are listed in, among the box's
/// other corners (indices into the corner, the first point and the second), and whether
/// the three go first in the list or last.
const NEAR_ORDERS = [_][3]usize{ .{ 0, 1, 2 }, .{ 0, 2, 1 }, .{ 1, 0, 2 }, .{ 1, 2, 0 }, .{ 2, 0, 1 }, .{ 2, 1, 0 } };
/// Five points along a line 7e4 long, a few thousandths about it: the hull took heights
/// from thin triangles' normals and indexed a face that was not there, a panic (the
/// rounding audit of 2026-12-27, D1).
const LONG_THIN = [_]Vec3{
    .{ 64231.68565332868, -25990.399511651005, -16846.160678077813 },
    .{ 71588.98243473606, -28967.422079600998, -18775.7722643602 },
    .{ 15989.276673062164, -6469.8245725936995, -4193.537025732267 },
    .{ 7850.753096833473, -3176.6904637963003, -2059.0316357065713 },
    .{ -0.0002108324657655855, -0.0004398093696273429, -0.00045491195194393417 },
};
/// The family about it: points about a line `long` long within `wide` of it, every third
/// on one side of the box and every third on another, turned anyhow, some at one end; how
/// many points, and the draws of each. A few zones wide, a hull may be refused for its
/// sizes, and no more.
const THIN_LONG = [_]f64{ 1e2, 1e4, 1e5, 1e6 };
const THIN_WIDE = [_]f64{ 1e-4, 1e-3, 1e-2, 1 };
const THIN_COUNT = [_]usize{ 5, 8, 12, 40 };
const THIN_CASES = 4;
/// Points about the two ends of a bar 1e4 long, within ten zones of them: how many, and
/// the draws. Which of those passed by at first were corners hung on the order they were
/// listed in, one set in five (`Quickhull.passedOutside`).
const ENDS_LONG = 1e4;
const ENDS_WIDE = 1e-4;
const ENDS_COUNT = 40;
const ENDS_CASES = 40;
/// The points of a grid of 21 by 21 by 7, turned: more than half of them on the hull's
/// faces to rounding. The hull took a point within rounding of a face for over it or under
/// it by its rounded height, and was refused with a surface it could not close.
const GRID = [3]usize{ 21, 21, 7 };
/// The labels of the hull's two `at_tolerance` refusals (hull.zig).
const ON_LINE_LABEL = "a point of the hull on the line of its neighbours or not, the tolerance to rounding";
const OVER_FACE_LABEL = "a point within the zone of a face of the hull or outside it, the zone to rounding";
/// The union's 18 vertices and a point beyond them, of the edge matrix's "box at an edge off
/// its top's plane" case 51948628d58d (zone 1e-4), whose hull was a face wound backwards
/// (find ks, 2026-12-19): points 4 and 5 lie 6.3e-6 off the line of points 3 and 0, on an
/// edge of the hull. Quickhull passed them by, then asked them again (`passedOutside`) by
/// the sign of their rounded height over each face: 2.2e-16 over a face they lie exactly
/// under, their distance from the hull measured from that face alone, more than the zone,
/// they were eyes; the face, not seen from them, was replaced all the same, and the
/// triangle of 5, the far point and 4 faced inward. They are passed by now, 13 corners.
const KS_TOL = Tolerance.fromZone(1e-4);
const KS = [_]Vec3{
    .{ @bitCast(@as(u64, 0x4008000a7c5ac4f2)), @bitCast(@as(u64, 0x4010020c49ba5e35)), @bitCast(@as(u64, 0x3fffffeb074a771d)) }, // 3.000020000000057 4.002 1.99998 zone 1e-4
    .{ @bitCast(@as(u64, 0x400bffdb4cc250f2)), @bitCast(@as(u64, 0x40080476f2a5a469)), @bitCast(@as(u64, 0x3ff000a7c5ac471b)) }, // 3.499930000000057 3.0021799999999996 1.00016 zone 1e-4
    .{ @bitCast(@as(u64, 0x3ffffe9b7bf1e9e7)), @bitCast(@as(u64, 0x40040447c30d306a)), @bitCast(@as(u64, 0x3ff000a7c5ac471b)) }, // 1.999660000000057 2.50209 1.00016 zone 1e-4
    .{ @bitCast(@as(u64, 0x3ef4f8b589e368f1)), @bitCast(@as(u64, 0x400804189374bc6a)), @bitCast(@as(u64, 0x3fffffeb074a771d)) }, // 0.00002000000005684342 3.002 1.99998 zone 1e-4
    .{ @bitCast(@as(u64, 0x3ff0692db3da6e7e)), @bitCast(@as(u64, 0x400ac0475d5037d9)), @bitCast(@as(u64, 0x3fffffeb074a771d)) }, // 1.0256783509748 3.343886116991581 1.99998 zone 1e-4
    .{ @bitCast(@as(u64, 0x3fff96fc3d90a548)), @bitCast(@as(u64, 0x400d47e9c99940fb)), @bitCast(@as(u64, 0x3fffffeb074a771d)) }, // 1.9743616490253135 3.660113883008419 1.99998 zone 1e-4
    .{ @bitCast(@as(u64, 0x3ff00014f8b589e3)), @bitCast(@as(u64, 0x3ff0083126e978d5)), @bitCast(@as(u64, 0x3fefffd60e94ee39)) }, // 1.0000200000000568 1.002 0.99998 zone 1e-4
    .{ @bitCast(@as(u64, 0x4009ffc3b4f616f2)), @bitCast(@as(u64, 0x3ff807d2c7b890d5)), @bitCast(@as(u64, 0x3ff000a7c5ac471c)) }, // 3.2498850000000568 1.5019099999999999 1.0001600000000002 zone 1e-4
    .{ @bitCast(@as(u64, 0x4003ffc3b4f616f2)), @bitCast(@as(u64, 0x3ff007d2c7b890d4)), @bitCast(@as(u64, 0x40000053e2d6238e)) }, // 2.4998850000000568 1.0019099999999996 2.00016 zone 1e-4
    .{ @bitCast(@as(u64, 0x3ff00014f8b589e3)), @bitCast(@as(u64, 0x3fe56539cee711aa)), @bitCast(@as(u64, 0x40000053e2d6238e)) }, // 1.0000200000000568 0.6686066666666666 2.00016 zone 1e-4
    .{ @bitCast(@as(u64, 0x4007ffdb4cc250f2)), @bitCast(@as(u64, 0x3ff80801f75104d4)), @bitCast(@as(u64, 0x40000053e2d6238e)) }, // 2.999930000000057 1.5019549999999997 2.00016 zone 1e-4
    .{ @bitCast(@as(u64, 0x400bffdb4cc250f2)), @bitCast(@as(u64, 0x3ffc0801f75104d4)), @bitCast(@as(u64, 0x3ff000a7c5ac471c)) }, // 3.499930000000057 1.7519549999999997 1.0001600000000002 zone 1e-4
    .{ @bitCast(@as(u64, 0x400253208b115bc6)), @bitCast(@as(u64, 0x4005b10284be2596)), @bitCast(@as(u64, 0x3fffffeb074a771d)) }, // 2.2905894150421515 2.7114305849579052 1.99998 zone 1e-4
    .{ @bitCast(@as(u64, 0x3ff578728c6c80c2)), @bitCast(@as(u64, 0x4003296018751c74)), @bitCast(@as(u64, 0x3fffffeb074a771d)) }, // 1.341906116991638 2.3952028189410672 1.99998 zone 1e-4
    .{ @bitCast(@as(u64, 0x3ff578728c6c80c2)), @bitCast(@as(u64, 0x4003296018751c74)), @bitCast(@as(u64, 0x4008000000000000)) }, // 1.341906116991638 2.3952028189410672 3 zone 1e-4
    .{ @bitCast(@as(u64, 0x400253208b115bc6)), @bitCast(@as(u64, 0x4005b10284be2596)), @bitCast(@as(u64, 0x4008000000000000)) }, // 2.2905894150421515 2.7114305849579052 3 zone 1e-4
    .{ @bitCast(@as(u64, 0x3fff96fc3d90a548)), @bitCast(@as(u64, 0x400d47e9c99940fb)), @bitCast(@as(u64, 0x4008000000000000)) }, // 1.9743616490253135 3.660113883008419 3 zone 1e-4
    .{ @bitCast(@as(u64, 0x3ff0692db3da6e7e)), @bitCast(@as(u64, 0x400ac0475d5037d9)), @bitCast(@as(u64, 0x4008000000000000)) }, // 1.0256783509748 3.343886116991581 3 zone 1e-4
    .{ @bitCast(@as(u64, 0x40117fe7c06e19f9)), @bitCast(@as(u64, 0x4013820663c74fb5)), @bitCast(@as(u64, 0x400efff43419e300)) }, // 4.374907500000057 4.8769775 3.8749775 zone 1e-4
};
/// The points of `KS` on the edge of the hull, nudged by the family.
const KS_ON_EDGE = [_]usize{ 4, 5 };
/// How far the family nudges them, in ulps of each coordinate, toward +∞ or −∞.
const KS_NUDGES = [_]i32{ -4, -1, 0, 1, 4 };
/// The orders the family lists the points in: as given, reversed, the edge's points
/// first, and every seventh point (19 is prime).
const KS_ORDERS = 4;
/// What every nudge, move and order of the family gives: the hull made, its 13 corners,
/// the edge's points passed by.
const KS_MADE: KsOutcome = .{ .vertices = 13, .edges = 29, .faces = 18 };

/// The box's corners after `extra`, every point moved by `move`.
fn boxAnd(extra: Vec3, move: *const Affine) [9]Vec3 {
    var pts: [9]Vec3 = undefined;
    pts[0] = move.point(extra);
    var n: usize = 1;
    for ([_]f64{ 0, BOX }) |x| for ([_]f64{ 0, BOX }) |y| for ([_]f64{ 0, BOX }) |z| {
        pts[n] = move.point(.{ x, y, z });
        n += 1;
    };
    return pts;
}

/// The point off the middle of the box's bottom edge along y (x = z = 0), `zones` zones
/// out from its line along the bisector of the faces x = 0 and z = 0.
fn offEdge(zones: f64) Vec3 {
    const out = zones * tol.zone / @sqrt(2.0);
    return .{ -out, BOX / 2, -out };
}

/// Every vertex of `made` under the plane of each of its faces, or over it by no more than
/// the zone: the hull convex, a face's plane under the hull's corners.
fn expectConvex(made: *const Body) !void {
    for (made.faces.items, 0..) |f, fi| {
        const plane = made.geometry.planes.items[f.surface.index];
        const outward = plane.outward(f.same_sense);
        for (0..made.vertices.items.len) |v| {
            const over = vec.dot(vec.sub(made.point(@fromBackingInt(@intCast(v))), plane.frame.origin), outward);
            if (over > tol.zone) {
                std.debug.print("vertex {d} {d} over face {d}'s plane\n", .{ v, over, fi });
                return error.TestUnexpectedResult;
            }
        }
    }
}

/// Every point of `pts` under the plane of each face of `made`, or over it by no more than
/// the zone: the hull holds its points.
fn expectHolds(made: *const Body, pts: []const Vec3) !void {
    for (made.faces.items, 0..) |f, fi| {
        const plane = made.geometry.planes.items[f.surface.index];
        const outward = plane.outward(f.same_sense);
        for (pts, 0..) |p, i| {
            const over = vec.dot(vec.sub(p, plane.frame.origin), outward);
            if (over > tol.zone) {
                std.debug.print("point {d} {d} over face {d}'s plane\n", .{ i, over, fi });
                return error.TestUnexpectedResult;
            }
        }
    }
}

/// The hull of `pts` made, valid and convex, holding every one of them.
fn expectHolding(pts: []const Vec3) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var made = try hull.hull(talloc.allocator(), tol, pts, &diag);
    defer made.deinit();
    var report = try check.run(talloc.allocator(), &made, .geometric);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    try expectConvex(&made);
    try expectHolds(&made, pts);
}

/// The box's corners and `extra`, every point moved by `move`.
fn boxWith(comptime n: usize, extra: [n]Vec3, move: *const Affine) [8 + n]Vec3 {
    var pts: [8 + n]Vec3 = undefined;
    var k: usize = 0;
    for ([_]f64{ 0, BOX }) |x| for ([_]f64{ 0, BOX }) |y| for ([_]f64{ 0, BOX }) |z| {
        pts[k] = move.point(.{ x, y, z });
        k += 1;
    };
    for (extra) |p| {
        pts[k] = move.point(p);
        k += 1;
    }
    return pts;
}

/// The hull of `pts` made: valid, convex, with `vertices`, `edges` and `faces`.
fn expectHull(pts: []const Vec3, vertices: usize, edges: usize, faces: usize) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var made = try hull.hull(talloc.allocator(), tol, pts, &diag);
    defer made.deinit();
    var report = try check.run(talloc.allocator(), &made, .geometric);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    try expectConvex(&made);
    const c = made.counts();
    try testing.expectEqual(vertices, c.vertices);
    try testing.expectEqual(edges, c.edges);
    try testing.expectEqual(faces, c.faces);
}

/// The hull of `pts` made: valid, convex, the box's eight corners, twelve edges and six faces, its
/// volume to the zone over its area (a face's plane may be the record of a triangle through
/// a point the hull passed by or dropped, within the zone of the box's).
fn expectBox(pts: []const Vec3) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var made = try hull.hull(talloc.allocator(), tol, pts, &diag);
    defer made.deinit();
    var report = try check.run(talloc.allocator(), &made, .geometric);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    try expectConvex(&made);
    const c = made.counts();
    try testing.expectEqual(@as(usize, 8), c.vertices);
    try testing.expectEqual(@as(usize, 12), c.edges);
    try testing.expectEqual(@as(usize, 6), c.faces);
    try testing.expectApproxEqAbs(BOX * BOX * BOX, (try mass.mass(&made, .{}, &diag)).volume, tol.zone * 6 * BOX * BOX);
}

/// The hull of `pts` refused `at_tolerance` with `label`.
fn expectAtTolerance(pts: []const Vec3, label: []const u8) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    if (hull.hull(talloc.allocator(), tol, pts, &diag)) |made| {
        var body = made;
        body.deinit();
        std.debug.print("made, not refused\n", .{});
        return error.TestExpectedError;
    } else |err| try testing.expectEqual(error.Degenerate, err);
    const finding = diag.first().?;
    try testing.expectEqual(.at_tolerance, finding.code);
    try testing.expectEqualStrings(label, finding.label);
}

test "hull: a corner of the hull on a straight run of its boundary, within the tolerance of its neighbours' line, is dropped from both its faces, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    for (EDGE_MOVES, 0..) |move, m| {
        errdefer std.debug.print("move {d}\n", .{m});
        try expectBox(&boxAnd(offEdge(EDGE_WITHIN), &move));
    }
}

test "hull: a corner of the hull the tolerance from its neighbours' line to rounding is refused at_tolerance, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    for (EDGE_MOVES, 0..) |move, m| {
        errdefer std.debug.print("move {d}\n", .{m});
        try expectAtTolerance(&boxAnd(offEdge(1), &move), ON_LINE_LABEL);
    }
}

test "hull: a point at the zone over a face to rounding, under it or over it, is refused at_tolerance, and clear of the band under it passed by, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    for (FACE_MOVES, 0..) |move, m| {
        // The band where the point is
        const top = move.point(.{ BOX / 2, BOX / 2, BOX });
        const band = canonical.Comparison.distance(0, tol.zone, canonical.magnitude(&.{top})).band;
        for (FACE_BANDS) |bands| {
            errdefer std.debug.print("move {d}, {d} bands under the zone\n", .{ m, bands });
            const pts = boxAnd(.{ BOX / 2, BOX / 2, BOX + tol.zone - bands * band }, &move);
            if (bands < 1) try expectAtTolerance(&pts, OVER_FACE_LABEL) else try expectBox(&pts);
        }
    }
}

test "hull: a point by a box's bottom edge clearly out of one face and within the zone of the other is a corner of that other, not a face folded along the edge, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    for ([_]bool{ false, true }) |bottom_out| for (RUN_WITHIN ++ RUN_PAST) |zones| for (moves.AFFINES, 0..) |move, m| {
        errdefer std.debug.print("out of the {s}, {d} zones out of the other, move {d}\n", .{ if (bottom_out) "bottom" else "side", zones, m });
        const out = RUN_OUT * tol.zone;
        const other = zones * tol.zone;
        const p: Vec3 = if (bottom_out) .{ -other, BOX / 2, -out } else .{ -out, BOX / 2, -other };
        // The face out of which it is within the zone one face with it, its corner;
        // past the zone, three
        if (zones < 1) try expectHull(&boxAnd(p, &move), 9, 15, 8) else try expectHull(&boxAnd(p, &move), 9, 17, 10);
    };
}

test "hull: a run of points along a box's bottom edge a few zones out, which folded a face of the hull along the edge, is made convex, far out turned and mirrored" {
    talloc.begin();
    defer talloc.end();
    const pts = boxWith(RUN_FOLDED.len, RUN_FOLDED, &moves.AFFINES[moves.AFFINES.len - 1]);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var made = try hull.hull(talloc.allocator(), tol, &pts, &diag);
    defer made.deinit();
    var report = try check.run(talloc.allocator(), &made, .geometric);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    try expectConvex(&made);
}

test "hull: a point 1.5 zones out of a box's bottom by its edge, by two within the zone of both its faces, is held by the hull, far out turned and mirrored" {
    talloc.begin();
    defer talloc.end();
    try expectHolding(&boxWith(PASSED_OUT.len, PASSED_OUT, &moves.AFFINES[moves.AFFINES.len - 1]));
}

test "hull: points within the zone of a box's bottom and side by their edge, which quickhull places again as the faces they lie over are replaced, are held by the hull, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    for (PASSED_ALONG) |along| for (PASSED_UNDER) |under| for (moves.AFFINES, 0..) |move, m| {
        errdefer std.debug.print("along {d}, {d} zones under, move {d}\n", .{ along, under, m });
        const z = tol.zone;
        const extra = [_]Vec3{ .{ -0.237 * z, 4.2, -1.502 * z }, .{ -0.83 * z, along, -under * z }, .{ -0.264 * z, 1.07, -0.063 * z } };
        try expectHolding(&boxWith(extra.len, extra, &move));
    };
}

test "hull: a face of three triangles whose middle one lies within the zone of a neighbour's plane takes one plane record, not touching itself, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    for (TOUCHING_DEEPER) |deeper| for (TOUCHING_ALONG) |along| for (moves.AFFINES, 0..) |move, m| {
        errdefer std.debug.print("{d} as deep, {d} along, move {d}\n", .{ deeper, along, m });
        var extra = TOUCHING;
        extra[3][2] *= deeper;
        extra[0][1] += along;
        try expectHolding(&boxWith(extra.len, extra, &move));
    };
}

test "hull: a face whose corner lies the zone from a neighbour's plane to rounding is refused at_tolerance, within the zone merged into it and past it a face of its own, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    for (LID_OUT) |out| for (moves.AFFINES, 0..) |move, m| {
        // The band where the point is
        const corner = move.point(.{ BOX, 0, BOX });
        const band = canonical.Comparison.distance(0, tol.zone, canonical.magnitude(&.{corner})).band;
        for (LID_BANDS) |bands| {
            errdefer std.debug.print("{d} out, {d} bands past the zone, move {d}\n", .{ out, bands, m });
            const pts = boxAnd(.{ BOX / 2, -out, BOX - tol.zone - bands * band }, &move);
            if (@abs(bands) < 1) {
                try expectAtTolerance(&pts, OVER_FACE_LABEL);
            } else if (bands < 0) {
                try expectHull(&pts, 9, 15, 8);
            } else try expectHull(&pts, 9, 16, 9);
        }
    };
}

test "hull: a point off a box's edge is a corner of the hull by its distance from the hull of the others, whichever point the hull starts from, turned about every axis" {
    talloc.begin();
    defer talloc.end();
    for (OFF_EDGE) |zones| for ([_]bool{ true, false }) |first| for (TURNS, 0..) |move, m| {
        errdefer std.debug.print("{d} zones off, {s}, move {d}\n", .{ zones, if (first) "first" else "last", m });
        var pts = boxAnd(offEdge(zones), &move);
        // Listed first, the point is the least x in place, one of the first tetrahedron's
        if (!first) std.mem.swap(Vec3, &pts[0], &pts[8]);
        if (zones < 1) {
            try expectBox(&pts);
        } else if (zones < std.math.sqrt2) {
            try expectHull(&pts, 9, 13, 6);
        } else try expectHull(&pts, 9, 17, 10);
    };
}

test "hull: a box's corner and two points beyond it within the zone of each other make one hull whatever order they are listed in" {
    // The audit of order and direction (2026-12-10): the points were welded one at a time
    // before the hull was found, each to the first kept within the zone, so the corner
    // listed first took the one 0.6 zones out, and the one 1.2 zones out was a record of
    // its own or not by the order: the hull's corner stood at 1 + 1.2e-5 or 1 + 6e-6. The
    // points are the hull's as given, its corners taken by quickhull, the farthest
    talloc.begin();
    defer talloc.end();
    var first: ?NearHull = null;
    defer if (first) |*h| h.deinit();
    for (NEAR_ORDERS) |order| for ([_]bool{ false, true }) |leading| {
        errdefer std.debug.print("order {any}, {s}\n", .{ order, if (leading) "first" else "last" });
        var got = try nearHull(NEAR_CORNER, vec.X3, order, leading, &Affine.identity);
        if (first) |*h| {
            defer got.deinit();
            try h.expectSame(&got);
        } else first = got;
    };
    try testing.expectEqual(@as(usize, 8), first.?.points.len);
    try testing.expect(first.?.has(.{ BOX + NEAR_CORNER[1] * tol.zone, BOX, BOX }));
}

test "hull: points within the zone of each other beyond a box's corner make one hull in every order, along each way out, turned, mirrored and far" {
    // The family of the test above: each of `NEAR_SPACINGS` along each of `NEAR_WAYS`,
    // listed in each of `NEAR_ORDERS` first or last, under every move: alike in every order
    // within a move, and mirrored as in place exactly
    talloc.begin();
    defer talloc.end();
    for (NEAR_SPACINGS) |spacing| for (NEAR_WAYS) |way| {
        var placed: [moves.MOVES.len]?NearHull = @splat(null);
        defer for (&placed) |*h| if (h.*) |*x| x.deinit();
        for (moves.MOVES, 0..) |move, m| {
            for (NEAR_ORDERS) |order| for ([_]bool{ false, true }) |leading| {
                errdefer std.debug.print("spacing {any}, way {any}, {s}, order {any}, {s}\n", .{ spacing, way, move.name, order, if (leading) "first" else "last" });
                var got = try nearHull(spacing, way, order, leading, &move.affine);
                if (placed[m]) |*h| {
                    defer got.deinit();
                    try h.expectSame(&got);
                } else placed[m] = got;
            };
            if (!move.mirrored or move.turned) continue;
            errdefer std.debug.print("spacing {any}, way {any}, {s} against its base\n", .{ spacing, way, move.name });
            // The base's hull, mirrored back to the base's place: a mirror rounds nothing,
            // far out the shift's rounding of the coordinates (`NEAR_SAME`)
            const back = moves.MOVES[move.base].affine.compose(&move.affine.inverse().?);
            const base = &placed[move.base].?;
            const mirrored = &placed[m].?;
            try testing.expectEqual(base.code, mirrored.code);
            try testing.expectEqual(base.points.len, mirrored.points.len);
            for (mirrored.points) |p| try testing.expect(base.near(back.point(p)));
        }
    };
}

/// A hull of `nearHull`'s: refused with a code, or made with its corners.
const NearHull = struct {
    code: ?diagnostics.Code = null,
    points: []Vec3 = &.{},

    fn deinit(self: *NearHull) void {
        talloc.allocator().free(self.points);
    }

    fn has(self: *const NearHull, p: Vec3) bool {
        for (self.points) |q| if (std.meta.eql(p, q)) return true;
        return false;
    }

    /// Whether a corner lies within `NEAR_SAME` of `p`.
    fn near(self: *const NearHull, p: Vec3) bool {
        for (self.points) |q| if (vec.distance(p, q) <= NEAR_SAME) return true;
        return false;
    }

    /// `other` the same hull exactly: one refusal, or the same corners.
    fn expectSame(self: *const NearHull, other: *const NearHull) !void {
        try testing.expectEqual(self.code, other.code);
        try testing.expectEqual(self.points.len, other.points.len);
        for (other.points) |p| try testing.expect(self.has(p));
    }
};

/// The hull of the box's corners and two points beyond its top far corner along `way`,
/// `spacing` zones out, every point moved by `move`: the corner and the two listed in
/// `order` (0 the corner, 1 and 2 the points), first in the list or last.
fn nearHull(spacing: [2]f64, way: Vec3, order: [3]usize, leading: bool, move: *const Affine) !NearHull {
    const corner: Vec3 = .{ BOX, BOX, BOX };
    const near = [3]Vec3{ corner, vec.addScaled(corner, way, spacing[0] * tol.zone), vec.addScaled(corner, way, spacing[1] * tol.zone) };
    var pts: [10]Vec3 = undefined;
    var n: usize = 0;
    if (leading) for (order) |k| {
        pts[n] = near[k];
        n += 1;
    };
    for (0..8) |i| {
        const c: Vec3 = .{ if (i & 1 != 0) BOX else 0, if (i & 2 != 0) BOX else 0, if (i & 4 != 0) BOX else 0 };
        if (std.meta.eql(c, corner)) continue;
        pts[n] = c;
        n += 1;
    }
    if (!leading) for (order) |k| {
        pts[n] = near[k];
        n += 1;
    };
    for (&pts) |*p| p.* = move.point(p.*);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var made = hull.hull(talloc.allocator(), tol, &pts, &diag) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return .{ .code = diag.first().?.code },
    };
    defer made.deinit();
    var points: std.ArrayList(Vec3) = .empty;
    errdefer points.deinit(talloc.allocator());
    for (made.vertices.items, 0..) |v, i| if (!v.tombstone) try points.append(talloc.allocator(), made.point(.of(i)));
    return .{ .points = try points.toOwnedSlice(talloc.allocator()) };
}

/// What a hull of `ksHull`'s gave: its refusal's code, or its counts.
const KsOutcome = struct {
    code: ?diagnostics.Code = null,
    vertices: usize = 0,
    edges: usize = 0,
    faces: usize = 0,
};

/// The hull of `pts` at `KS_TOL`: refused cleanly (`Degenerate`, a code), or made valid
/// and convex, holding every point.
fn ksHull(pts: []const Vec3) !KsOutcome {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var made = hull.hull(talloc.allocator(), KS_TOL, pts, &diag) catch |err| switch (err) {
        error.Degenerate => return .{ .code = diag.first().?.code },
        else => return err,
    };
    defer made.deinit();
    var report = try check.run(talloc.allocator(), &made, .geometric);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    for (made.faces.items) |f| {
        const plane = made.geometry.planes.items[f.surface.index];
        const outward = plane.outward(f.same_sense);
        for (pts) |p| try testing.expect(vec.dot(vec.sub(p, plane.frame.origin), outward) <= KS_TOL.zone);
    }
    const c = made.counts();
    return .{ .vertices = c.vertices, .edges = c.edges, .faces = c.faces };
}

/// `KS` with the edge's points nudged `ulps` along every coordinate, the second the other
/// way, moved by `move` and listed in order `order`.
fn ksPoints(ulps: i32, move: *const Affine, order: usize) [KS.len]Vec3 {
    var nudged = KS;
    for (KS_ON_EDGE, 0..) |k, j| for (&nudged[k]) |*c| {
        const n = if (j == 0) ulps else -ulps;
        for (0..@abs(n)) |_| c.* = std.math.nextAfter(f64, c.*, if (n > 0) std.math.inf(f64) else -std.math.inf(f64));
    };
    var pts: [KS.len]Vec3 = undefined;
    for (&pts, 0..) |*p, i| {
        const from = switch (order) {
            0 => i,
            1 => KS.len - 1 - i,
            2 => if (i < KS_ON_EDGE.len) KS_ON_EDGE[i] else blk: {
                // The rest in their order, the edge's points passed over
                var r = i - KS_ON_EDGE.len;
                for (KS_ON_EDGE) |k| {
                    if (r >= k) r += 1;
                }
                break :blk r;
            },
            else => (7 * i) % KS.len,
        };
        p.* = move.point(nudged[from]);
    }
    return pts;
}

test "hull: points on a hull's edge within the zone of its line, over a face by rounding and exactly under it, are passed by, not eyes replacing that face, nudged, mirrored, turned, far and in every order" {
    talloc.begin();
    defer talloc.end();
    // The find itself: the hull made, the edge's points passed by
    try testing.expectEqual(KS_MADE, try ksHull(&KS));
    // Every nudge, move and order: made, never refused, with the same corners, edges and faces
    for (KS_NUDGES) |ulps| for (moves.MOVES) |move| for (0..KS_ORDERS) |order| {
        errdefer std.debug.print("{d} ulps, {s}, order {d}\n", .{ ulps, move.name, order });
        const pts = ksPoints(ulps, &move.affine, order);
        try testing.expectEqual(KS_MADE, try ksHull(&pts));
    };
}

/// What the hull of a family's points came to: its counts, or the code it was refused by.
const Came = union(enum) { made: [3]usize, refused: diagnostics.Code };

/// The hull of `pts`, made, valid and holding each of them, or refused for a size of
/// theirs: never a fault of its own, `error.NotValid`.
fn thinHull(pts: []const Vec3) !Came {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var made = hull.hull(talloc.allocator(), tol, pts, &diag) catch |err| switch (err) {
        error.Degenerate => return .{ .refused = diag.first().?.code },
        else => return err,
    };
    defer made.deinit();
    var report = try check.run(talloc.allocator(), &made, .geometric);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    try expectHolds(&made, pts);
    return .{ .made = .{ made.vertices.items.len, made.edges.items.len, made.faces.items.len } };
}

test "hull: points about a long line, which panicked, make a hull that holds them, turned, mirrored and far and in every order (find D1)" {
    for (moves.AFFINES) |move| {
        var pts = LONG_THIN;
        for (&pts) |*p| p.* = move.point(p.*);
        const came = try thinHull(&pts);
        try testing.expect(came == .made);
        std.mem.reverse(Vec3, &pts);
        try testing.expectEqual(came, try thinHull(&pts));
    }
}

test "hull: long thin sets of points make hulls that hold them within the zone or are refused for their sizes, whatever order they are listed in (find D1)" {
    var prng = std.Random.DefaultPrng.init(0xd1);
    const random = prng.random();
    var made: usize = 0;
    var buffer: [THIN_COUNT[THIN_COUNT.len - 1]]Vec3 = undefined;
    for (THIN_LONG) |long| for (THIN_WIDE) |wide| for (THIN_COUNT) |count| for (0..THIN_CASES) |_| {
        const axis = vec.normalized(.{ random.floatNorm(f64), random.floatNorm(f64), random.floatNorm(f64) }).?;
        const m = Affine.rotate(axis, 3 * random.float(f64));
        const pts = buffer[0..count];
        for (pts, 0..) |*p, i| {
            const along = random.float(f64) * if (i >= 4 and i < 8) 1e-3 else long;
            p.* = m.point(.{ along, if (i % 3 == 0) 0 else wide * random.float(f64), if (i % 3 == 1) 0 else wide * random.float(f64) });
        }
        const came = try thinHull(pts);
        made += @intFromBool(came == .made);
        for (0..2) |_| {
            random.shuffle(Vec3, pts);
            try testing.expectEqual(came, try thinHull(pts));
        }
    };
    // Most are wide enough
    try testing.expect(4 * made > 3 * THIN_LONG.len * THIN_WIDE.len * THIN_COUNT.len * THIN_CASES);
}

test "hull: points about the two ends of a long bar, many within the zone of its hull, make one hull whatever order they are listed in" {
    var prng = std.Random.DefaultPrng.init(0xe7d);
    const random = prng.random();
    for (0..ENDS_CASES) |_| {
        const axis = vec.normalized(.{ random.floatNorm(f64), random.floatNorm(f64), random.floatNorm(f64) }).?;
        const m = Affine.rotate(axis, 3 * random.float(f64));
        var pts: [ENDS_COUNT]Vec3 = undefined;
        for (&pts, 0..) |*p, i| {
            const in = ENDS_WIDE * random.float(f64);
            p.* = m.point(.{ if (i % 2 == 0) in else ENDS_LONG - in, ENDS_WIDE * random.float(f64), ENDS_WIDE * random.float(f64) });
        }
        const came = try thinHull(&pts);
        for (0..3) |_| {
            random.shuffle(Vec3, &pts);
            try testing.expectEqual(came, try thinHull(&pts));
        }
    }
}

test "hull: of two points as far over a box's top, or as far off a roof's ridge, each within the zone of the hull with the other, one is a corner whichever is listed first" {
    const off = 1.2 * tol.zone;
    // The ridge's two are 0.85 of the zone over each slope, no face's outside points
    for ([_][]const Vec3{
        &.{ .{ -5, -5, 0 }, .{ 5, -5, 0 }, .{ -5, 5, 0 }, .{ 5, 5, 0 }, .{ -5, -5, 10 }, .{ 5, -5, 10 }, .{ -5, 5, 10 }, .{ 5, 5, 10 } },
        &.{ .{ -10, -5, 0 }, .{ 10, -5, 0 }, .{ 0, -5, 10 }, .{ -10, 5, 0 }, .{ 10, 5, 0 }, .{ 0, 5, 10 } },
    }) |corners| {
        const pair = [2]Vec3{ .{ 0, -2, 10 + off }, .{ 0, 2, 10 + off } };
        var taken: [2]Vec3 = undefined;
        for (&taken, 0..) |*t, order| {
            var buffer: [10]Vec3 = undefined;
            const pts = buffer[0 .. corners.len + 2];
            @memcpy(pts[0..corners.len], corners);
            pts[corners.len] = pair[order];
            pts[corners.len + 1] = pair[1 - order];
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var made = try hull.hull(talloc.allocator(), tol, pts, &diag);
            defer made.deinit();
            var count: usize = 0;
            for (0..made.vertices.items.len) |v| for (pair) |p| {
                if (!std.meta.eql(made.point(.of(@intCast(v))), p)) continue;
                t.* = p;
                count += 1;
            };
            try testing.expectEqual(1, count);
        }
        try testing.expectEqual(taken[0], taken[1]);
    }
}

test "hull: a point the zone off a roof's ridge to rounding is refused alone, and held when another clearly off the ridge is a corner, not off another, whichever is listed first" {
    const pair = [2]Vec3{ .{ 0, -2, 10 + tol.zone }, .{ 0, 2, 10 + 1.2 * tol.zone } };
    var pts = [8]Vec3{ .{ -10, -5, 0 }, .{ 10, -5, 0 }, .{ 0, -5, 10 }, .{ -10, 5, 0 }, .{ 10, 5, 0 }, .{ 0, 5, 10 }, pair[0], undefined };
    try testing.expectEqual(Came{ .refused = .at_tolerance }, try thinHull(pts[0..7]));
    for (0..2) |order| {
        pts[6] = pair[order];
        pts[7] = pair[1 - order];
        try testing.expect(try thinHull(&pts) == .made);
    }
    // One the zone off another ridge, which that corner does not reach, is refused still
    const ridges = [8]Vec3{ .{ -10, -5, 0 }, .{ 10, -5, 0 }, .{ 0, -5, 10 }, .{ 0, -5, -10 }, .{ -10, 5, 0 }, .{ 10, 5, 0 }, .{ 0, 5, 10 }, .{ 0, 5, -10 } };
    for ([_]f64{ 0, 2, 4 }) |along| {
        const off = [2]Vec3{ .{ 0, 2, 10 + 1.2 * tol.zone }, .{ 0, along, -10 - tol.zone } };
        try testing.expectEqual(Came{ .refused = .at_tolerance }, try thinHull(&(ridges ++ off)));
        try testing.expectEqual(Came{ .refused = .at_tolerance }, try thinHull(&(ridges ++ [2]Vec3{ off[1], off[0] })));
    }
}

test "hull: a point within the zone of a face, passed by, is placed again when the face is replaced: a corner taken in its turn, whichever is listed first" {
    // Seven points each, of a lens's rim and of a line and points off it (the review of
    // 2026-12-27): left to `passedOutside` alone, which takes a point by its distance after
    // every other, the first had 7 corners and 8 faces, the second 6 and 6
    const lens = [_]Vec3{ .{ 7.178755, -1.979903, -6.640644 }, .{ 4.19643, -1.402383, -3.497347 }, .{ -0.569051, 5.410671, -7.725678 }, .{ 6.785363, -1.40766, -7.005164 }, .{ -4.091664, -1.921558, 8.575683 }, .{ 0.087023, -2.125304, 3.220448 }, .{ 5.140951, -1.505717, -4.617847 } };
    const line = [_]Vec3{ .{ 4.442722, 5.139161, -1.962459 }, .{ 6.945824, -0.713656, 1.116342 }, .{ 8.128767, 0.469197, -5.716847 }, .{ 2.026268, 0.116946, -1.42504 }, .{ 1.919933, 0.110816, -1.350274 }, .{ 0.407522, 0.023526, -0.286607 }, .{ 7.235042, 0.4176, -5.088308 } };
    for ([_][7]Vec3{ lens, line }, [_]Came{ .{ .made = .{ 6, 11, 7 } }, .{ .made = .{ 7, 11, 6 } } }) |set, want| {
        for (0..7) |turn| {
            var pts = set;
            std.mem.rotate(Vec3, &pts, turn);
            try testing.expectEqual(want, try thinHull(&pts));
            std.mem.reverse(Vec3, &pts);
            try testing.expectEqual(want, try thinHull(&pts));
        }
    }
}

test "hull: of points passed by over a sharp ridge, the next corner is the one farthest from the hull as it has grown, not as it was" {
    // Over a ridge from y = −5 to 5, by 6 zones at 0, 5.9 at 1 and 5 at 2, each under the
    // zone over either slope. The first a corner, the ridge is 4.8 and 3.6 zones up under
    // the others: the third, 1.4 off, is next, and holds the second, 1.1 off, within the
    // zone, as the second taken would hold the third
    const first: Vec3 = .{ 0, 0, 10 + 6 * tol.zone };
    const second: Vec3 = .{ 0, 1, 10 + 5.9 * tol.zone };
    const third: Vec3 = .{ 0, 2, 10 + 5 * tol.zone };
    for ([_][3]Vec3{ .{ first, second, third }, .{ second, third, first }, .{ third, second, first } }) |over| {
        const pts = [6]Vec3{ .{ -1, -5, 0 }, .{ 1, -5, 0 }, .{ 0, -5, 10 }, .{ -1, 5, 0 }, .{ 1, 5, 0 }, .{ 0, 5, 10 } } ++ over;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var made = try hull.hull(talloc.allocator(), tol, &pts, &diag);
        defer made.deinit();
        var corners: [3]bool = @splat(false);
        for (0..made.vertices.items.len) |v| for ([_]Vec3{ first, second, third }, &corners) |p, *is| {
            if (std.meta.eql(made.point(.of(@intCast(v))), p)) is.* = true;
        };
        try testing.expectEqual([3]bool{ true, false, true }, corners);
    }
}

test "hull: a top bowed by the zone, two of its faces on one plane meeting at a point alone, is a face for each, whatever order its points are listed in" {
    // Points about a drum's rims, turned (the review of 2026-12-27): the two were taken as
    // one face, which touched itself at that point (`singular_vertex`)
    var pts = [_]Vec3{
        .{ -47.19846973, -1.96553938, -16.38417256 }, .{ 45.7825345, 11.41653299, 19.32931217 },   .{ 42.49840954, 22.31046607, -17.2083785 },
        .{ -24.25030647, 19.53077362, -40.37909753 }, .{ -48.61440495, 7.48545422, -13.43903294 }, .{ -45.33027998, -3.40847886, 23.09865772 },
        .{ 44.14047971, 16.86350934, 1.06046907 },    .{ 27.9941377, 23.99099174, -29.57439869 },  .{ -46.97235246, 2.03849486, 4.82981543 },
        .{ -30.82601067, -5.08898761, 35.46468318 },  .{ 2.5483538, -3.69914097, 47.0500451 },     .{ 33.60049086, 5.39388098, 32.79935296 },
    };
    const came = try thinHull(&pts);
    try testing.expect(came == .made);
    try testing.expectEqual(pts.len, came.made[0]);
    var prng = std.Random.DefaultPrng.init(0x5e1f);
    for (0..10) |_| {
        prng.random().shuffle(Vec3, &pts);
        try testing.expectEqual(came, try thinHull(&pts));
    }
}

test "hull: a turned grid of points, most on its faces to rounding, makes its box" {
    const m = Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.7);
    var pts: [GRID[0] * GRID[1] * GRID[2]]Vec3 = undefined;
    for (&pts, 0..) |*p, i| p.* = m.point(.{ @floatFromInt(i % GRID[0]), @floatFromInt(i / GRID[0] % GRID[1]), @floatFromInt(i / (GRID[0] * GRID[1])) });
    try testing.expectEqual(Came{ .made = .{ 8, 12, 6 } }, try thinHull(&pts));
}

test "hull: points past the scale guard are refused as too large, not by what their products come to" {
    for ([_]f64{ 1e8, 1e200 }) |size| {
        const pts = [_]Vec3{ .{ size, 0, 0 }, .{ 0, size, 0 }, .{ 0, 0, size }, .{ 0, 0, 0 }, .{ size, size, size } };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        try testing.expectError(error.InvalidInput, hull.hull(talloc.allocator(), tol, &pts, &diag));
        try testing.expectEqual(diagnostics.Code.too_large_for_tolerance, diag.first().?.code);
    }
    // The guard holds coordinates, not distances from the origin: a cube's far corner √3 of
    // the guard away is inside it
    const g = tol.zone / diagnostics.SCALE_GUARD;
    var pts: [8]Vec3 = undefined;
    for (&pts, 0..) |*p, i| {
        for (0..3) |k| p[k] = if (i >> @intCast(k) & 1 == 0) 0 else g;
    }
    try testing.expectEqual(Came{ .made = .{ 8, 12, 6 } }, try thinHull(&pts));
}

/// The corners of `shape`, its base's in turn, then its tip and, of a lens, the tip under it.
fn shallowPoints(allocator: std.mem.Allocator, shape: Shallow, lens: bool) ![]Vec3 {
    const pts = try allocator.alloc(Vec3, shape.sides + 1 + @intFromBool(lens));
    for (pts[0..shape.sides], 0..) |*p, i| {
        const a = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(shape.sides));
        p.* = .{ shape.r * @cos(a), shape.r * @sin(a), 0 };
    }
    pts[shape.sides] = .{ 0, 0, shape.height };
    if (lens) pts[shape.sides + 1] = .{ 0, 0, -shape.height };
    return pts;
}

/// The hull of `pts` made, valid, no feature of it on another, holding every point.
fn soundHull(pts: []const Vec3, diag: *Diagnostics) !Body {
    var made = try hull.hull(talloc.allocator(), tol, pts, diag);
    errdefer made.deinit();
    try expectSound(&made, diag);
    try expectHolds(&made, pts);
    return made;
}

fn expectSound(body: *const Body, diag: *Diagnostics) !void {
    var report = try check.run(talloc.allocator(), body, .geometric);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    try overlap.check(talloc.allocator(), body, .{}, diag);
}

fn volumeOf(body: *const Body, diag: *Diagnostics) !f64 {
    return (try mass.mass(body, .{}, diag)).volume;
}

test "hull: shallow cones and lenses of many sides, whose neighbouring facets lie within the zone of one plane with corners on the base off one line, are made, their facets apart, whatever order the points are listed in, turned, mirrored and far (find oa)" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(0x0a);
    for (SHALLOW) |shape| for ([_]bool{ false, true }) |lens| {
        const given = try shallowPoints(talloc.allocator(), shape, lens);
        defer talloc.allocator().free(given);
        // The cone's own volume, of a regular polygon's base
        const sides: f64 = @floatFromInt(shape.sides);
        const base = sides / 2 * shape.r * shape.r * @sin(2 * std.math.pi / sides);
        const volume = base * shape.height / 3 * @as(f64, if (lens) 2 else 1);
        for (moves.MOVES[0..if (shape.sides > 200) SHALLOW_MOVES else moves.MOVES.len]) |move| {
            errdefer std.debug.print("{any}, a lens {}, {s}\n", .{ shape, lens, move.name });
            const pts = try talloc.allocator().dupe(Vec3, given);
            defer talloc.allocator().free(pts);
            for (pts) |*p| p.* = move.affine.point(p.*);
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var made = try soundHull(pts, &diag);
            defer made.deinit();
            const counts = made.counts();
            try testing.expectEqual(given.len, counts.vertices);
            // Any two facets of the cone share three corners with its base; of a lens some may be
            // one, those under them each a face
            if (!lens) try testing.expectEqual(shape.sides + 1, counts.faces);
            try testing.expectApproxEqAbs(volume, try volumeOf(&made, &diag), 2 * base * tol.zone);
            for (0..2) |_| {
                prng.random().shuffle(Vec3, pts);
                var again = try soundHull(pts, &diag);
                defer again.deinit();
                try testing.expectEqual(counts, again.counts());
            }
        }
    };
}

test "hull: a shallow cone of 64 and of 500 sides joined with a post through it, cut by it and met with it is sound, the volumes adding up (find oa)" {
    talloc.begin();
    defer talloc.end();
    for ([_]usize{ 64, 500 }) |sides| {
        errdefer std.debug.print("{d} sides\n", .{sides});
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const pts = try shallowPoints(talloc.allocator(), .{ .sides = sides, .r = 10, .height = 0.05 }, false);
        defer talloc.allocator().free(pts);
        var cone = try soundHull(pts, &diag);
        defer cone.deinit();
        var corners: [8]Vec3 = undefined;
        for (&corners, 0..) |*p, i| p.* = .{ if (i & 1 == 0) 2 else 5, if (i & 2 == 0) -2 else 2, if (i & 4 == 0) -1 else 1 };
        var post = try soundHull(&corners, &diag);
        defer post.deinit();
        var volumes: [3]f64 = undefined;
        for ([_]pipeline.Op{ .@"union", .difference, .intersection }, &volumes) |op, *volume| {
            var made = try pipeline.boolean(talloc.allocator(), &cone, &post, op, .{}, &diag, null);
            defer made.deinit();
            try expectSound(&made, &diag);
            volume.* = try volumeOf(&made, &diag);
        }
        const own = try volumeOf(&cone, &diag);
        try testing.expectApproxEqAbs(own + 24, volumes[0] + volumes[2], 1e-6);
        try testing.expectApproxEqAbs(own, volumes[1] + volumes[2], 1e-6);
    }
}

test "hull: a roof's front bent along the floor is one face while its middle corner is within the tolerance of the others' line, two past it, and refused at it to rounding, in every order, turned, mirrored and far (find oa's limit)" {
    talloc.begin();
    defer talloc.end();
    for (BENT) |case| for (moves.MOVES) |move| {
        errdefer std.debug.print("{any}, {s}\n", .{ case, move.name });
        var pts = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, -case.off * tol.xsect, 0 }, .{ 2, 0, 0 }, .{ 2, 1, 0 }, .{ 0, 1, 0 }, .{ 1, 0.7, BENT_LOW } };
        for (&pts) |*p| p.* = move.affine.point(p.*);
        for (0..pts.len) |_| {
            std.mem.rotate(Vec3, &pts, 1);
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            const faces = case.faces orelse {
                try testing.expectError(error.Degenerate, hull.hull(talloc.allocator(), tol, &pts, &diag));
                try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
                continue;
            };
            var made = try soundHull(&pts, &diag);
            defer made.deinit();
            try testing.expectEqual(faces, made.counts().faces);
        }
    };
}

test "hull: a face too narrow to stand alone is joined first, then the pair nearest one plane, whatever order the points are listed in, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    for (FIRST) |given| for (moves.MOVES) |move| {
        errdefer std.debug.print("{d} points, {s}\n", .{ given.len, move.name });
        const pts = try talloc.allocator().dupe(Vec3, given);
        defer talloc.allocator().free(pts);
        for (pts) |*p| p.* = move.affine.point(p.*);
        for (0..pts.len) |_| {
            std.mem.rotate(Vec3, pts, 1);
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var made = try soundHull(pts, &diag);
            made.deinit();
        }
    };
}

test "hull: a triangle under a flat's rim, within the zone of the plane over it and facing the other way, is no part of the face there, which ran backwards, turned, mirrored and far and in every order" {
    talloc.begin();
    defer talloc.end();
    for (UNDER) |given| for (moves.MOVES) |move| {
        errdefer std.debug.print("{d} points, {s}\n", .{ given.len, move.name });
        const pts = try talloc.allocator().dupe(Vec3, given);
        defer talloc.allocator().free(pts);
        for (pts) |*p| p.* = move.affine.point(vec.scale(p.*, tol.zone));
        const came = try thinHull(pts);
        for (0..pts.len) |_| {
            std.mem.rotate(Vec3, pts, 1);
            try testing.expectEqual(came, try thinHull(pts));
        }
    };
}

test "hull: whether two facets are one is read at the size their corners were computed at" {
    talloc.begin();
    defer talloc.end();
    // The middle corner past the tolerance by more than rounding at the roof's own size, by less at 1e6
    const pts = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, -(1 + 1e-5) * tol.xsect, 0 }, .{ 2, 0, 0 }, .{ 2, 1, 0 }, .{ 0, 1, 0 }, .{ 1, 0.7, BENT_LOW } };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var made = try soundHull(&pts, &diag);
    defer made.deinit();
    try testing.expectEqual(6, made.counts().faces);
    try testing.expectError(error.Degenerate, hull.hullOf(talloc.allocator(), tol, &pts, &@as([pts.len]f64, @splat(1e6)), &diag));
    try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
}

test "hull: a face between two corners alone, the others each on their line, is no face, its neighbours meeting in that edge, in every order, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    for (moves.MOVES) |move| {
        errdefer std.debug.print("{s}\n", .{move.name});
        var pts = NARROW;
        for (&pts) |*p| p.* = move.affine.point(p.*);
        for (0..pts.len) |_| {
            std.mem.rotate(Vec3, &pts, 1);
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var made = try soundHull(&pts, &diag);
            defer made.deinit();
            try testing.expectEqual(5, made.counts().vertices);
            try testing.expectEqual(6, made.counts().faces);
        }
        var thin = NARROW_ALL;
        for (&thin) |*p| p.* = move.affine.point(p.*);
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        try testing.expectError(error.Degenerate, hull.hull(talloc.allocator(), tol, &thin, &diag));
        try testing.expectEqual(diagnostics.Code.sliver_face, diag.first().?.code);
    }
    // Fewer than four faces left: none, and a few
    for ([_][]const Vec3{ &NARROW_NONE, &NARROW_FOLDED }) |thin| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        try testing.expectError(error.Degenerate, hull.hull(talloc.allocator(), tol, thin, &diag));
        try testing.expectEqual(diagnostics.Code.sliver_face, diag.first().?.code);
    }
}

test "hull: facets are kept apart over a floor that is still in triangles, whose inner edges are no boundary of it (the review of finds oa and ui)" {
    talloc.begin();
    defer talloc.end();
    for (OVER_PIECES) |given| {
        errdefer std.debug.print("{d} points\n", .{given.len});
        const pts = try talloc.allocator().dupe(Vec3, given);
        defer talloc.allocator().free(pts);
        for (0..pts.len) |_| {
            std.mem.rotate(Vec3, pts, 1);
            for ([_]f64{ 1, -1 }) |side| {
                for (pts) |*p| p.*[0] *= side;
                defer for (pts) |*p| {
                    p.*[0] *= side;
                };
                var diag = Diagnostics.init(talloc.allocator());
                defer diag.deinit();
                var made = try soundHull(pts, &diag);
                made.deinit();
            }
        }
    }
}

test "hull: two faces whose one plane was the zone from a corner to rounding, and that another joining settled, leave no tie, and the hull is made (the sweep of the conditions)" {
    for (SETTLED) |pts| try expectHolding(pts);
}

test "hull: a point the zone to rounding from the hull of the rest is refused in every order, a corner or passed by (the sweep of the conditions)" {
    for (AT_ZONE) |five| for (0..five.len) |turn| {
        var pts = five;
        std.mem.rotate(Vec3, &pts, turn);
        errdefer std.debug.print("turned {d}\n", .{turn});
        try expectAtTolerance(&pts, OVER_FACE_LABEL);
    };
}

test "hull: a point beyond a box's edge, the zone to rounding over one face there and clearly farther from the edge, is a corner however the box is turned, and over the face alone is refused (the sweep of the conditions: refused at_tolerance three turns in four, by its height over the face it was found outside of)" {
    var prng = std.Random.DefaultPrng.init(0xedfe);
    const random = prng.random();
    for ([_]f64{ 1e-3, 1, 10 }) |size| for ([_]f64{ 0, 0.3, 0.9, 1, 1.5 }) |up| for (0..40) |k| {
        const axis = vec.normalized(.{ random.floatNorm(f64), random.floatNorm(f64), random.floatNorm(f64) }).?;
        const turn = Affine.rotate(axis, 3 * random.float(f64));
        const move = if (k % 4 == 0) turn.compose(&Affine.mirror(vec.X3)) else if (k % 4 == 1) Affine.translate(.{ 3 * size, -5 * size, size }).compose(&turn) else turn;
        var pts: [9]Vec3 = undefined;
        for (pts[0..8], 0..) |*p, i| p.* = .{ size * @as(f64, @floatFromInt(i & 1)), size * @as(f64, @floatFromInt(i >> 1 & 1)), size * @as(f64, @floatFromInt(i >> 2)) };
        pts[8] = .{ 0.27 * size, size + tol.zone, size + up * tol.zone };
        for (&pts) |*p| p.* = move.point(p.*);
        random.shuffle(Vec3, &pts);
        const came = try thinHull(&pts);
        errdefer std.debug.print("box of {e}, {d} zones up, turn {d}: {any}\n", .{ size, up, k, came });
        if (up == 0) {
            try testing.expectEqual(Came{ .refused = .at_tolerance }, came);
            continue;
        }
        try testing.expect(came == .made);
        try testing.expectEqual(9, came.made[0]);
    };
}
