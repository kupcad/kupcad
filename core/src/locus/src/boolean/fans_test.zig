//! Solids about one line: wedges that share an edge, two or three to an operand, sides of
//! them apart by less than the angular tolerance. Each result is judged by the areas of the
//! wedges' triangles in common, cut in the plane by this file alone.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const transform = @import("../construct/transform.zig");
const pipeline = @import("pipeline.zig");
const helpers = @import("pipeline_test.zig");
const degeneracy = @import("degeneracy_test.zig");
const test_moves = @import("../test_moves.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;

const tol = Tolerance.fromZone(1e-5);

/// A wedge about the z axis: its triangle from the axis to `p` and `q`, counterclockwise,
/// from height `lo` to `hi`.
const Wedge = struct { p: Vec2, q: Vec2, lo: f64, hi: f64 };
const Fans = struct { first: []const Wedge, second: []const Wedge };

/// A wedge no wider than the angular tolerance along a side of another solid's, some of its
/// own sides dropped from the result; the faces about the axis that are kept all along one
/// another in some.
const KNIVES = [_]Fans{
    .{
        .first = &.{.{ .p = .{ 0.7892, 0.5526 }, .q = .{ 0.3885, 0.2785 }, .lo = 0, .hi = 2 }},
        .second = &.{ .{ .p = .{ 1.8925, 1.3252 }, .q = .{ 1.4813, 1.0652 }, .lo = 0, .hi = 2 }, .{ .p = .{ -1.3688, 1.5544 }, .q = .{ -0.847, 0.9187 }, .lo = 0, .hi = 2 } },
    },
    .{
        .first = &.{.{ .p = .{ 0.8699, 0.0023 }, .q = .{ 0.8849, 0.0059 }, .lo = 0, .hi = 2 }},
        .second = &.{ .{ .p = .{ 2.4277, 0.0027 }, .q = .{ 2.4094, 0.0076 }, .lo = 1, .hi = 3 }, .{ .p = .{ -0.3686, -0.0705 }, .q = .{ 0.4891, -0.4198 }, .lo = 1, .hi = 2 } },
    },
    .{
        .first = &.{ .{ .p = .{ 0.699, 0.0018 }, .q = .{ -1.3587, 2.6463 }, .lo = 0, .hi = 1 }, .{ .p = .{ -0.1959, 0.3785 }, .q = .{ -0.6422, 1.2225 }, .lo = 0, .hi = 1 } },
        .second = &.{.{ .p = .{ -0.2333, 0.4587 }, .q = .{ -0.8243, 1.5416 }, .lo = 0, .hi = 1 }},
    },
    .{
        .first = &.{ .{ .p = .{ -0.0389, 0.5649 }, .q = .{ -0.063, 0.8679 }, .lo = 1, .hi = 3 }, .{ .p = .{ 0.5057, 0.0025 }, .q = .{ 0.2313, 0.4546 }, .lo = 0, .hi = 2 } },
        .second = &.{.{ .p = .{ -0.2101, 2.9157 }, .q = .{ -0.032, 0.4073 }, .lo = 1, .hi = 2 }},
    },
    .{
        .first = &.{ .{ .p = .{ -0.848, 0.1805 }, .q = .{ 0.5164, -1.5445 }, .lo = 0, .hi = 2 }, .{ .p = .{ 0.0997, -0.2975 }, .q = .{ 0.631, 0 }, .lo = 0, .hi = 2 } },
        .second = &.{.{ .p = .{ 0.1594, -0.4773 }, .q = .{ 0.1582, -0.4613 }, .lo = 0, .hi = 2 }},
    },
    .{
        .first = &.{.{ .p = .{ 0.548, 0 }, .q = .{ 1.0923, 0.0175 }, .lo = 0, .hi = 2 }},
        .second = &.{ .{ .p = .{ 1.937, -1.6438 }, .q = .{ 1.8047, -1.4863 }, .lo = 0, .hi = 2 }, .{ .p = .{ 0.4337, 0.0004 }, .q = .{ 2.0548, 0.0147 }, .lo = 0, .hi = 2 } },
    },
    .{
        .first = &.{.{ .p = .{ -0.1173, -0.2864 }, .q = .{ -0.6042, -1.4852 }, .lo = 1, .hi = 2 }},
        .second = &.{ .{ .p = .{ -0.9881, -2.4186 }, .q = .{ 0.9818, 0.0127 }, .lo = 0, .hi = 2 }, .{ .p = .{ -0.184, 1.1586 }, .q = .{ -0.165, -0.403 }, .lo = 1, .hi = 3 } },
    },
    .{
        .first = &.{ .{ .p = .{ -0.0324, 0.4603 }, .q = .{ -0.0537, 0.7388 }, .lo = 1, .hi = 3 }, .{ .p = .{ -0.8, 0.0933 }, .q = .{ 0.3031, -0.0799 }, .lo = 1, .hi = 2 } },
        .second = &.{ .{ .p = .{ 1.7436, 0.0101 }, .q = .{ -0.1126, 1.5827 }, .lo = 1, .hi = 2 }, .{ .p = .{ -0.0685, 0.9337 }, .q = .{ -1.6118, 0.1941 }, .lo = 1, .hi = 3 } },
    },
};

/// Two knives of one solid side by side about the line, a knife of the other's over the sides
/// between them.
const TWO_KNIVES = [_]Fans{
    .{
        .first = &.{.{ .p = .{ 0.4488345479913553, 0.05312484147416415 }, .q = .{ 1.1591629154912337, 0.1472972922903916 }, .lo = 0, .hi = 2 }},
        .second = &.{ .{ .p = .{ 1.9006772247035058, 0.2248697312334308 }, .q = .{ 0.5039559270667185, 0.06071278414623757 }, .lo = 0, .hi = 2 }, .{ .p = .{ 0.6138052268970533, 0.07490479822857203 }, .q = .{ 0.3618353144358997, 0.047013169115852065 }, .lo = 0, .hi = 2 } },
    },
    .{
        .first = &.{ .{ .p = .{ 1.5152689200814928, 0.20862954890296004 }, .q = .{ 1.4623965056223789, 0.20727052366771728 }, .lo = 0, .hi = 1 }, .{ .p = .{ 0.4488345479913553, 0.05312484147416415 }, .q = .{ 1.1591629154912337, 0.1472972922903916 }, .lo = 0, .hi = 2 } },
        .second = &.{ .{ .p = .{ 1.9006772247035058, 0.2248697312334308 }, .q = .{ 0.5039559270667185, 0.06071278414623757 }, .lo = 0, .hi = 2 }, .{ .p = .{ 0.6138052268970533, 0.07490479822857203 }, .q = .{ 0.3618353144358997, 0.047013169115852065 }, .lo = 0, .hi = 2 } },
    },
    .{
        .first = &.{ .{ .p = .{ 0.360752077935393, 0.7081372543442235 }, .q = .{ -0.9460924369486269, 0.0002691359434017857 }, .lo = 1, .hi = 3 }, .{ .p = .{ 0.2915655394059588, -0.18857996639986663 }, .q = .{ 1.8626075672374343, -1.1879850713158497 }, .lo = 1, .hi = 2 } },
        .second = &.{ .{ .p = .{ 0.8450430561393897, -0.5401873720679435 }, .q = .{ 0.3619728171960048, -0.22943933385916596 }, .lo = 1, .hi = 3 }, .{ .p = .{ 0.49134947640332904, 0.9845458870816868 }, .q = .{ -0.7760016772887233, 0.2758320691717746 }, .lo = 0, .hi = 1 }, .{ .p = .{ 0.7548553772350229, -0.48896832982440797 }, .q = .{ 0.9043042106018744, -0.5790545101318081 }, .lo = 0, .hi = 2 } },
    },
};

/// A side of the second's between two wedges of the first, its line `moved` from theirs by less
/// than the tolerance.
const MOVED = [_]struct { fans: Fans, moved: Vec2 }{
    .{
        .fans = .{
            .first = &.{ .{ .p = .{ -1.0583184173644082, -2.295404830983913 }, .q = .{ -0.7274836717430272, -1.6192994478892726 }, .lo = 1, .hi = 2 }, .{ .p = .{ -1.1109742505713558, -2.4830888695100723 }, .q = .{ 0.2836079361778062, -0.20893822700431328 }, .lo = 1, .hi = 3 } },
            .second = &.{.{ .p = .{ -0.8524244412231391, -1.9001583491051925 }, .q = .{ -0.8554636116372453, -1.927878096125055 }, .lo = 1, .hi = 3 }},
        },
        .moved = .{ -0.000004566256276042651, 0.0000035401189888935842 },
    },
    .{
        .fans = .{
            .first = &.{.{ .p = .{ -0.5923715629081835, 0.07490308413437824 }, .q = .{ -2.13918594906296, 0.2548990670257211 }, .lo = 1, .hi = 3 }},
            .second = &.{ .{ .p = .{ -0.7592490836769312, 0.08667417770195979 }, .q = .{ 0.43390298707168024, -0.11322729006495502 }, .lo = 1, .hi = 2 }, .{ .p = .{ -2.6644882345128926, 0.3473184311796408 }, .q = .{ -1.1123577203253285, 0.13649009671553625 }, .lo = 1, .hi = 3 } },
        },
        .moved = .{ -0.0000022201536903132403, 0.000009101415947672757 },
    },
};

/// Two wedges of one solid with a space between them no wider than the angular tolerance,
/// and a side of the other solid's near it.
const CRACKS = [_]Fans{
    .{
        .first = &.{.{ .p = .{ -1.5098, -1.0893 }, .q = .{ -0.5328, -0.3891 }, .lo = 1, .hi = 2 }},
        .second = &.{ .{ .p = .{ -0.6033, -0.4388 }, .q = .{ -0.4853, -0.3657 }, .lo = 1, .hi = 2 }, .{ .p = .{ 2.0838, 2.0425 }, .q = .{ -0.7339, -0.5284 }, .lo = 1, .hi = 2 } },
    },
    .{
        .first = &.{ .{ .p = .{ 0.8129, 0.8776 }, .q = .{ -0.4452, 1.6048 }, .lo = 0, .hi = 2 }, .{ .p = .{ 0.6029, 0.6458 }, .q = .{ 1.4185, 1.5263 }, .lo = 0, .hi = 1 } },
        .second = &.{ .{ .p = .{ 1.6765, 1.796 }, .q = .{ 1.443, 1.556 }, .lo = 0, .hi = 2 }, .{ .p = .{ -2.1379, -1.1675 }, .q = .{ -0.9103, -0.5043 }, .lo = 1, .hi = 3 } },
    },
    .{
        .first = &.{ .{ .p = .{ 0.3824, 0.0014 }, .q = .{ 0.542, 0.9788 }, .lo = 0, .hi = 2 }, .{ .p = .{ 0.4224, -0.8821 }, .q = .{ 0.6272, 0.0015 }, .lo = 1, .hi = 3 } },
        .second = &.{ .{ .p = .{ 0.4318, 0 }, .q = .{ 1.0367, 0.0033 }, .lo = 1, .hi = 2 }, .{ .p = .{ -0.0334, 1.125 }, .q = .{ -0.0381, -0.3389 }, .lo = 1, .hi = 3 } },
    },
};

/// Two solids with sides along each other within the angular tolerance: each outside the
/// other along the axis, each inside, or across.
const BESIDE = [_]Fans{
    .{
        .first = &.{ .{ .p = .{ 1.4035, 0.7559 }, .q = .{ -0.1572, 0.7766 }, .lo = 1, .hi = 3 }, .{ .p = .{ 0.5588, 0.0023 }, .q = .{ 0.3631, 0.195 }, .lo = 0, .hi = 2 } },
        .second = &.{ .{ .p = .{ 0.0755, -0.5843 }, .q = .{ 0.268, -1.8752 }, .lo = 1, .hi = 3 }, .{ .p = .{ 0.377, 0.0022 }, .q = .{ 0.4646, 0.2528 }, .lo = 0, .hi = 2 } },
    },
    .{
        .first = &.{ .{ .p = .{ 0.9723, 0.778 }, .q = .{ 0.6321, 0.5232 }, .lo = 1, .hi = 2 }, .{ .p = .{ -0.0632, 1.2002 }, .q = .{ -0.0403, 0.7336 }, .lo = 0, .hi = 2 } },
        .second = &.{.{ .p = .{ 0.3002, 0.2424 }, .q = .{ -0.5214, 0.1117 }, .lo = 1, .hi = 2 }},
    },
    .{
        .first = &.{ .{ .p = .{ -0.102, 0.3532 }, .q = .{ -0.513, 1.7349 }, .lo = 0, .hi = 2 }, .{ .p = .{ -1.161, -0.1829 }, .q = .{ 0.3498, 0 }, .lo = 0, .hi = 1 } },
        .second = &.{ .{ .p = .{ 0.6885, 0.6835 }, .q = .{ 0.2543, 0.263 }, .lo = 0, .hi = 2 }, .{ .p = .{ -0.1248, 0.4276 }, .q = .{ -2.04, -0.3624 }, .lo = 0, .hi = 2 } },
    },
    .{
        .first = &.{ .{ .p = .{ 0.5005, 0 }, .q = .{ 0.9986, 1.9664 }, .lo = 1, .hi = 2 }, .{ .p = .{ -0.6336, 0.5532 }, .q = .{ 0.8051, -0.9339 }, .lo = 1, .hi = 2 } },
        .second = &.{ .{ .p = .{ 1.2343, 2.4234 }, .q = .{ -0.8343, 0.1878 }, .lo = 1, .hi = 3 }, .{ .p = .{ 2.0587, -1.6733 }, .q = .{ 1.1297, -0.9046 }, .lo = 1, .hi = 2 } },
    },
    .{
        .first = &.{.{ .p = .{ 1.0283, -0.5514 }, .q = .{ 0.399, 0.2457 }, .lo = 0, .hi = 2 }},
        .second = &.{ .{ .p = .{ 0.3507, -0.1918 }, .q = .{ 0.4932, 0 }, .lo = 1, .hi = 3 }, .{ .p = .{ 0.4334, 0.2677 }, .q = .{ 1.5276, 0.9902 }, .lo = 0, .hi = 2 } },
    },
    .{
        .first = &.{.{ .p = .{ 0.5033, 0 }, .q = .{ 0.4197, 0.001 }, .lo = 0, .hi = 2 }},
        .second = &.{ .{ .p = .{ 0.3734, 0 }, .q = .{ 0.3493, 0.0022 }, .lo = 1, .hi = 3 }, .{ .p = .{ -1.9991, 1.9571 }, .q = .{ -0.5549, -1.317 }, .lo = 1, .hi = 2 } },
    },
    .{
        .first = &.{ .{ .p = .{ -0.5408, 1.8829 }, .q = .{ 0.2549, -2.1264 }, .lo = 1, .hi = 3 }, .{ .p = .{ 1.4741, 0 }, .q = .{ 1.1794, 0.7081 }, .lo = 1, .hi = 2 } },
        .second = &.{ .{ .p = .{ 0.3848, 0.2285 }, .q = .{ -0.173, 0.5594 }, .lo = 0, .hi = 2 }, .{ .p = .{ 0.0664, -0.6416 }, .q = .{ 1.978, 0.0023 }, .lo = 1, .hi = 3 } },
    },
    .{
        .first = &.{ .{ .p = .{ -0.9989, 0.327 }, .q = .{ -0.1539, -1.1637 }, .lo = 1, .hi = 3 }, .{ .p = .{ 0.3846, 0 }, .q = .{ 1.1421, 0.0026 }, .lo = 1, .hi = 3 } },
        .second = &.{.{ .p = .{ 1.5142, 0 }, .q = .{ 0.4899, 0.0048 }, .lo = 1, .hi = 2 }},
    },
};

/// A thin wedge about the z axis and a hull with a short edge along the wedge's, touching it
/// along that edge alone: each outside the other, their faces about the edge a turn apart
/// that is less than the edge's own gap from the axis.
const TOUCHING = [_]struct { wedge: Wedge, hull: []const Vec3 }{
    .{
        .wedge = .{ .p = .{ 0.11570343078201993, -0.08938816046047895 }, .q = .{ 0.11673652613413228, -0.08803471242284525 }, .lo = 0, .hi = 1 },
        .hull = &.{ .{ 0, 0, 0.12460191036661229 }, .{ 0.022316466970350505, -0.017659656025991035, 1.0841381451362102 }, .{ 0.21018346535977175, -0.16632416347694276, 1.3919772704471076 }, .{ 0.0011301244044971117, -0.011782364833664398, 0.0326325085364616 }, .{ 0, -0.000014129526884888671, 0.12758361430103957 } },
    },
    .{
        .wedge = .{ .p = .{ 0.14161990405746414, 0.023887694718748704 }, .q = .{ 0.14148504726149083, 0.024673884688779447 }, .lo = 0, .hi = 1 },
        .hull = &.{ .{ -0.0000022958153714957308, 0.00000031392937439415737, 0.5382861099357539 }, .{ 0.17805309502528896, 0.0698251569811029, 1.39894826914508 }, .{ 0.05703465400952194, 0.010273123583442538, 0.9735448343950317 }, .{ 0, 0.000006327868992205726, 0.5390393011239477 } },
    },
};

/// A thin wedge about the z axis, and a hull past one of its sides, as thin as a zone along their
/// edges on the axis: its farther face within the zone of the side over a triangle.
const PAST: Wedge = .{ .p = .{ -0.16189160556294116, -0.2270442635871836 }, .q = .{ -0.1592798508824683, -0.22888407258359436 }, .lo = 0, .hi = 1 };
const PAST_HULL = [_]Vec3{
    .{ 0.000007064726232844773, 0.00001655435084861707, 0.6974203304421308 },
    .{ -0.9537078738197616, -1.323757174473504, 0.2682458937968524 },
    .{ -0.015525409844360794, -0.02177355170915057, -0.16666444343582637 },
    .{ -0.5622058022201906, -0.7437428589611719, -0.37381543578943277 },
    .{ -0.2021921291277349, -0.2781952851994078, 1.0809874473575583 },
    .{ -0.000009011825089315054, 0.000013549305820123423, 0.7070415381520022 },
};
/// A block about both, for the hull's cast.
const PAST_BLOCK = [_]Vec3{
    .{ -1.2, -1.5, -0.6 }, .{ 0.3, -1.5, -0.6 }, .{ 0.3, 0.2, -0.6 }, .{ -1.2, 0.2, -0.6 },
    .{ -1.2, -1.5, 1.3 },  .{ 0.3, -1.5, 1.3 },  .{ 0.3, 0.2, 1.3 },  .{ -1.2, 0.2, 1.3 },
};
/// How far the hull is slid out from the side, in zones; and how far a volume may lie from its own,
/// less than a hundredth of the thin wedge's.
const PAST_BY = [_]f64{ -0.4, 0, 0.05, 0.3 };
const PAST_CLOSE: f64 = 2e-6;

/// Two boxes, the first less `HEAP_CUT`, that meet along a strip of their sides 2e-5 high and 8.8e-5
/// long. By their lowest and highest corners.
const HEAP = [2][2]Vec3{
    .{ .{ 1.9999599, 2, 1 }, .{ 2.9999901221129646, 4.0000101, 2.00002 } },
    .{ .{ 0.00000000008645163768410709, 0, 1.9999999999157476 }, .{ 2.000047762469824, 2, 2.9999899 } },
};
const HEAP_CUT = [2]Vec3{ .{ 2.00004743166424, 2, 2.0000000000209237 }, .{ 3.00004, 2.9999584582360894, 4 } };

/// How far a result's volume may lie from the wedges': the tolerance over faces this size.
const CLOSE = 1e-4;

fn wedge(w: Wedge) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try primitives.polygon(talloc.allocator(), tol, &.{ .{ 0, 0 }, w.p, w.q }, &diag);
    defer sheet.deinit();
    var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, w.hi - w.lo }, .{}, &diag);
    defer solid.deinit();
    return transform.transform(talloc.allocator(), &solid, &mat.Affine.translate(.{ 0, 0, w.lo }), .{}, &diag);
}

fn fan(wedges: []const Wedge) !Body {
    var held = try wedge(wedges[0]);
    errdefer held.deinit();
    for (wedges[1..]) |w| {
        var next = try wedge(w);
        defer next.deinit();
        const joined = try helpers.sound(&held, &next, .@"union");
        held.deinit();
        held = joined;
    }
    return held;
}

/// `w` in the mirror of the plane x = 0.
fn mirrored(w: Wedge) Wedge {
    return .{ .p = .{ -w.q[0], w.q[1] }, .q = .{ -w.p[0], w.p[1] }, .lo = w.lo, .hi = w.hi };
}

fn leftOf(a: Vec2, b: Vec2, c: Vec2) f64 {
    return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
}

/// The volume two wedges share: the one's triangle cut by the other's three sides in turn,
/// over the heights they have in common.
fn shared(a: Wedge, b: Wedge) f64 {
    const height = @min(a.hi, b.hi) - @max(a.lo, b.lo);
    if (height <= 0) return 0;
    var polygon: [16]Vec2 = undefined;
    polygon[0..3].* = .{ .{ 0, 0 }, a.p, a.q };
    var n: usize = 3;
    const sides = [3]Vec2{ .{ 0, 0 }, b.p, b.q };
    for (sides, 0..) |u, i| {
        const v = sides[(i + 1) % 3];
        var cut: [16]Vec2 = undefined;
        var m: usize = 0;
        for (polygon[0..n], 0..) |x, j| {
            const y = polygon[(j + 1) % n];
            const at_x = leftOf(u, v, x);
            const at_y = leftOf(u, v, y);
            if (at_x >= 0) {
                cut[m] = x;
                m += 1;
            }
            if ((at_x > 0 and at_y < 0) or (at_x < 0 and at_y > 0)) {
                const t = at_x / (at_x - at_y);
                cut[m] = .{ x[0] + t * (y[0] - x[0]), x[1] + t * (y[1] - x[1]) };
                m += 1;
            }
        }
        if (m < 3) return 0;
        n = m;
        polygon = cut;
    }
    var twice: f64 = 0;
    for (1..n - 1) |i| twice += leftOf(polygon[0], polygon[i], polygon[i + 1]);
    return height * twice / 2;
}

fn volumeOf(wedges: []const Wedge) f64 {
    var sum: f64 = 0;
    for (wedges) |w| sum += leftOf(.{ 0, 0 }, w.p, w.q) / 2 * (w.hi - w.lo);
    return sum;
}

/// Every operation of `first` and `second`, either way round, made with the volume the
/// wedges have.
fn expectFans(first: []const Wedge, second: []const Wedge) !void {
    return expectFansMoved(first, second, .{ 0, 0 });
}

/// `expectFans`, the second's line `moved` from the first's.
fn expectFansMoved(first: []const Wedge, second: []const Wedge, moved: Vec2) !void {
    var a = try fan(first);
    defer a.deinit();
    var still = try fan(second);
    defer still.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var b = try transform.transform(talloc.allocator(), &still, &mat.Affine.translate(.{ moved[0], moved[1], 0 }), .{}, &diag);
    defer b.deinit();
    var both: f64 = 0;
    for (first) |x| for (second) |y| {
        both += shared(x, y);
    };
    const of = [2]f64{ volumeOf(first), volumeOf(second) };
    const operands = [2]*const Body{ &a, &b };
    for (0..2) |i| for ([_]pipeline.Op{ .@"union", .intersection, .difference }) |op| {
        errdefer std.debug.print("{s}, the operand {d} first\n", .{ @tagName(op), i });
        var made = try helpers.sound(operands[i], operands[1 - i], op);
        defer made.deinit();
        const want = switch (op) {
            .@"union" => of[0] + of[1] - both,
            .intersection => both,
            .difference => of[i] - both,
        };
        try testing.expectApproxEqAbs(want, try helpers.volume(&made), CLOSE);
    };
}

fn expectEach(cases: []const Fans) !void {
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        try expectFans(case.first, case.second);
        var wedges: [2][3]Wedge = undefined;
        for (case.first, 0..) |w, j| wedges[0][j] = mirrored(w);
        for (case.second, 0..) |w, j| wedges[1][j] = mirrored(w);
        errdefer std.debug.print("mirrored\n", .{});
        try expectFans(wedges[0][0..case.first.len], wedges[1][0..case.second.len]);
    }
}

test "fans: a knife of one solid along a side of the other's, its second side dropped from the result or the faces kept all along one another, is made with the volume its wedges have" {
    talloc.begin();
    defer talloc.end();
    // The faces about the axis are paired by their turn about it, two along each other by
    // their classes (`about_edge.pair`). A face outside the other solid is in front
    // of both sides of a knife of it, and one side told where it lay as if the knife were
    // not there when the other side was dropped; and where every face lay along the others
    // the last was compared with the first, the whole turn about the axis apart, and passed
    // it (2027-01-01: four coedges, `NotValid`)
    try expectEach(&KNIVES);
}

test "fans: a crack between two wedges of one solid, a side of the other's along it, is made with the volume its wedges have" {
    talloc.begin();
    defer talloc.end();
    // The knife's counterpart: a face inside the solid is behind both sides of its crack
    try expectEach(&CRACKS);
}

test "fans: two solids of wedges whose sides lie along each other, outside each other, inside or across, are made with the volume their wedges have" {
    talloc.begin();
    defer talloc.end();
    try expectEach(&BESIDE);
}

test "fans: a hull touching a thin wedge along a short edge of it alone is joined to it as two solids, their volumes added" {
    talloc.begin();
    defer talloc.end();
    // Each solid's faces pair among themselves where all are outside the other
    // (`about_edge.pair`): by the turn alone one solid's face lay between the
    // other's two
    for (TOUCHING, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        var thin = try wedge(case.wedge);
        defer thin.deinit();
        var hull = try degeneracy.fuzzHullPlaced(case.hull, vec.Z3, 0, null, vec.ZERO3, vec.ZERO3);
        defer hull.deinit();
        for ([2][2]*const Body{ .{ &thin, &hull }, .{ &hull, &thin } }) |operands| {
            var joined = try helpers.sound(operands[0], operands[1], .@"union");
            defer joined.deinit();
            try testing.expectEqual([2]usize{ 2, 0 }, helpers.shellKinds(&joined));
            try testing.expectApproxEqAbs(try helpers.volume(&thin) + try helpers.volume(&hull), try helpers.volume(&joined), 1e-9);
        }
    }
}

test "fans: two knives of one solid side by side, the sides between them inside a knife of the other, are made with the volume the wedges have" {
    talloc.begin();
    defer talloc.end();
    // Each knife in front of both sides of the other, as the solid's two copies of the edge have
    // them, tells no order, and the first was paired after the second: `NotValid` (2027-01-01)
    try expectEach(&TWO_KNIVES);
}

test "fans: a side of one solid in the crack between two wedges of the other, its line moved from theirs by less than the tolerance, is made with the volume the wedges have" {
    talloc.begin();
    defer talloc.end();
    // The crack is told by the turn between its sides, not by a corner of one that the merged
    // vertices put microns behind the other (2027-01-01: four coedges, `NotValid`)
    for (MOVED, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        try expectFansMoved(case.fans.first, case.fans.second, case.moved);
    }
}

test "fans: a hull past a side of a thin wedge, its farther face within the tolerance of the side where the nearer is too, leaves both whole and joins neither, and so does the hull's cast around the wedge" {
    talloc.begin();
    defer talloc.end();
    // The side and the farther face, cut alike over the triangle where the nearer face is on the side
    // too, were one region to drop in a difference, with the nearer face to keep: `unclassified`,
    // either way round (find 6 of the conditions' audit, 2027-01-01). The cast has a crack there
    // where the hull has a knife, and holds the wedge
    var thin = try wedge(PAST);
    defer thin.deinit();
    var block = try degeneracy.fuzzHullPlaced(&PAST_BLOCK, vec.Z3, 0, null, vec.ZERO3, vec.ZERO3);
    defer block.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const out = vec.normalized(.{ PAST.p[1], -PAST.p[0], 0 }).?;
    for (PAST_BY) |by| {
        var hull = try degeneracy.fuzzHullPlaced(&PAST_HULL, vec.Z3, 0, null, vec.ZERO3, vec.scale(out, by * tol.zone));
        defer hull.deinit();
        var cast = try helpers.sound(&block, &hull, .difference);
        defer cast.deinit();
        const of_thin = volumeOf(&.{PAST});
        const of_hull = try helpers.volume(&hull);
        const of_cast = try helpers.volume(&cast);
        const asked = [_]struct { first: *const Body, second: *const Body, op: pipeline.Op, volume: f64 }{
            .{ .first = &thin, .second = &hull, .op = .difference, .volume = of_thin },
            .{ .first = &hull, .second = &thin, .op = .difference, .volume = of_hull },
            .{ .first = &thin, .second = &hull, .op = .intersection, .volume = 0 },
            .{ .first = &hull, .second = &thin, .op = .intersection, .volume = 0 },
            .{ .first = &thin, .second = &cast, .op = .difference, .volume = 0 },
            .{ .first = &thin, .second = &cast, .op = .intersection, .volume = of_thin },
            .{ .first = &cast, .second = &thin, .op = .intersection, .volume = of_thin },
            .{ .first = &thin, .second = &cast, .op = .@"union", .volume = of_cast },
            .{ .first = &cast, .second = &thin, .op = .@"union", .volume = of_cast },
        };
        // The film the hull is there over the side is no solid of its own: its farther face lies on
        // the side (find 8)
        for (test_moves.AFFINES) |move| for ([2][2]*const Body{ .{ &thin, &hull }, .{ &hull, &thin } }) |operands| {
            var a = try transform.transform(talloc.allocator(), operands[0], &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), operands[1], &move, .{}, &diag);
            defer b.deinit();
            var refused = Diagnostics.init(talloc.allocator());
            defer refused.deinit();
            try testing.expectError(error.Degenerate, pipeline.boolean(talloc.allocator(), &a, &b, .@"union", .{}, &refused, null));
            try testing.expectEqual(diagnostics.Code.below_feature_size, refused.first().?.code);
        };
        for (test_moves.AFFINES, 0..) |move, m| for (asked, 0..) |it, i| {
            errdefer std.debug.print("{d} zones out, move {d}, case {d}\n", .{ by, m, i });
            var a = try transform.transform(talloc.allocator(), it.first, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), it.second, &move, .{}, &diag);
            defer b.deinit();
            var made = try helpers.sound(&a, &b, it.op);
            defer made.deinit();
            try testing.expectApproxEqAbs(it.volume, try helpers.volume(&made), PAST_CLOSE);
        };
    }
}

test "fans: two boxes held together by a strip of their sides that closes to a line are refused pinched, whichever comes first, turned and mirrored" {
    talloc.begin();
    defer talloc.end();
    // The strip's two short edges are collapsed after the assembly's pinch test, and its two long ones,
    // each box's top or bottom joined there to the other's side, are then one line: made one solid that
    // touches itself along it, which every union with a third was refused for (the review of
    // `about_edge`, 2027-01-01)
    var whole = try helpers.box(HEAP[0][0], HEAP[0][1]);
    defer whole.deinit();
    var cut = try helpers.box(HEAP_CUT[0], HEAP_CUT[1]);
    defer cut.deinit();
    var low = try helpers.sound(&whole, &cut, .difference);
    defer low.deinit();
    var high = try helpers.box(HEAP[1][0], HEAP[1][1]);
    defer high.deinit();
    // Far out the strip is as wide as the tolerance to rounding, another refusal (D27)
    for (test_moves.AFFINES[0..test_moves.FAR_BASE], 0..) |move, m| for ([2][2]*const Body{ .{ &low, &high }, .{ &high, &low } }) |operands| {
        errdefer std.debug.print("move {d}\n", .{m});
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var a = try transform.transform(talloc.allocator(), operands[0], &move, .{}, &diag);
        defer a.deinit();
        var b = try transform.transform(talloc.allocator(), operands[1], &move, .{}, &diag);
        defer b.deinit();
        if (pipeline.boolean(talloc.allocator(), &a, &b, .@"union", .{}, &diag, null)) |made| {
            var body = made;
            body.deinit();
            return error.TestUnexpectedResult;
        } else |err| try testing.expectEqual(error.Degenerate, err);
        try testing.expectEqual(diagnostics.Code.pinched, diag.first().?.code);
    };
}
