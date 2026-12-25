//! The arrangement is planar, or refused: outlines whose corners lie within a zone or three
//! of one point, filled by the even-odd rule. The region they enclose is known without the
//! kernel (its area by the parity along rows of the outlines themselves), so a sheet made has
//! that area to the zone, in every frame and whichever outline is given first, and one that
//! can't be is refused by name. Each case here was made with a wrong area, the checker clean
//! (the overlay's audit of 2026-12-25).

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const test_reorder = @import("../test_reorder.zig");
const test_helpers = @import("../test_helpers.zig");
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const primitives = @import("../construct/primitives.zig");
const overlay = @import("overlay.zig");
const Vec2 = vec.Vec2;
const Outline = []const primitives.OutlineEdge;

const tol = Tolerance.fromZone(1e-5);
/// How near a made sheet's area is to the outlines': each edge lies within the zone or two
/// of its own, and the longest perimeter here is 60.
const AREA_CLOSE: f64 = 1e-3;
const QUARTER_TURNS = [_]Vec2{ .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 } };
const SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } };
const MOST_OUTLINES: usize = 6;
const MOST_EDGES: usize = 24;
/// How a case may be refused: a feature under the minimum size, or a distance at a
/// tolerance to rounding (D27).
const REFUSED = [_]diagnostics.Code{ .below_feature_size, .edge_too_short, .at_tolerance };

/// Outlines, the area the even-odd rule fills of them, and whether they are made as given.
const Case = struct { name: []const u8, area: f64, made: bool = false, outlines: []const Outline };

/// A smooth vertex giving way to a crossing after an arc was cut beside it: the arc's two
/// cuts in the order of where they no longer stood (find lt's cause), in outlines drawn at
/// random and dropped while the fill stayed wrong.
const STALE_CUTS = [_]Case{
    .{ .name = "five outlines within three zones", .area = 37.8255, .made = true, .outlines = &.{
        &.{
            .{ .a = .{ 0.000018592439415922967, 0.000020775374199356702 }, .b = .{ -0.04972938171823316, -0.9002366220975782 } },
            .{ .a = .{ -0.04972938171823316, -0.9002366220975782 }, .b = .{ 0.6095359957777416, -0.6643787863829957 } },
            .{ .a = .{ 0.6095359957777416, -0.6643787863829957 }, .b = .{ 0.000018592439415922967, 0.000020775374199356702 } },
        },
        &.{
            .{ .a = .{ 0.000025758409175846708, 0.000012465610266243488 }, .b = .{ 3.342170295157146, -0.8033461599381322 }, .arc = .{ .c = .{ 1.671098026783161, -0.40166684716393286 }, .r = 1.7186706480414824, .ccw = true } },
            .{ .a = .{ 3.342170295157146, -0.8033461599381322 }, .b = .{ 0.000025758409175846708, 0.000012465610266243488 }, .arc = .{ .c = .{ 1.671098026783161, -0.40166684716393286 }, .r = 1.7186706480414824, .ccw = true } },
        },
        &.{
            .{ .a = .{ 0.00001905276445024473, 0.000007172998042870304 }, .b = .{ -1.4316455514039084, 0.8668257875459348 }, .arc = .{ .c = .{ -0.7158132493197291, 0.43341648027198876 }, .r = 0.8368151004486102, .ccw = true } },
            .{ .a = .{ -1.4316455514039084, 0.8668257875459348 }, .b = .{ 0.00001905276445024473, 0.000007172998042870304 }, .arc = .{ .c = .{ -0.7158132493197291, 0.43341648027198876 }, .r = 0.8368151004486102, .ccw = true } },
        },
        &.{
            .{ .a = .{ -5.692389260081364, 0.9259106934639002 }, .b = .{ 0.3995197887144677, 2.456104698545071 }, .arc = .{ .c = .{ -2.646434735683448, 1.6910076960044857 }, .r = 3.140575168340462, .ccw = true } },
            .{ .a = .{ 0.3995197887144677, 2.456104698545071 }, .b = .{ -5.692389260081364, 0.9259106934639002 }, .arc = .{ .c = .{ -2.646434735683448, 1.6910076960044857 }, .r = 3.140575168340462, .ccw = true } },
        },
        &.{
            .{ .a = .{ 0.000012510004663100263, -0.00001575079887031645 }, .b = .{ -0.2459359003712538, 1.3627814925449846 } },
            .{ .a = .{ -0.2459359003712538, 1.3627814925449846 }, .b = .{ -0.46300795998074695, 1.3050968847259492 } },
            .{ .a = .{ -0.46300795998074695, 1.3050968847259492 }, .b = .{ 0.000012510004663100263, -0.00001575079887031645 } },
        },
    } },
    .{ .name = "two triangles and a disc", .area = 4.7591, .outlines = &.{
        &.{
            .{ .a = .{ -0.000014663843983298008, 0.000012411280715274309 }, .b = .{ 1.9784071918454056, 1.2498296320167874 }, .arc = .{ .c = .{ 0.9891962640007113, 0.6249210216487512 }, .r = 1.1700636867621657, .ccw = true } },
            .{ .a = .{ 1.9784071918454056, 1.2498296320167874 }, .b = .{ -0.000014663843983298008, 0.000012411280715274309 }, .arc = .{ .c = .{ 0.9891962640007113, 0.6249210216487512 }, .r = 1.1700636867621657, .ccw = true } },
        },
        &.{
            .{ .a = .{ -0.00000027738575246918343, 0.000004392290134522192 }, .b = .{ -0.6906337210831134, 1.0294260789532246 } },
            .{ .a = .{ -0.6906337210831134, 1.0294260789532246 }, .b = .{ -1.129342915280869, 0.5111489596657998 } },
            .{ .a = .{ -1.129342915280869, 0.5111489596657998 }, .b = .{ -0.00000027738575246918343, 0.000004392290134522192 } },
        },
        &.{
            .{ .a = .{ -0.000010369068449696488, -0.000002416760372463253 }, .b = .{ -0.5830558702566575, -0.1715326603841279 } },
            .{ .a = .{ -0.5830558702566575, -0.1715326603841279 }, .b = .{ -0.5087505755640405, -0.33249013567380387 } },
            .{ .a = .{ -0.5087505755640405, -0.33249013567380387 }, .b = .{ -0.000010369068449696488, -0.000002416760372463253 } },
        },
    } },
};
/// Two vertices this far apart, each this far from a corner a line runs from to either, in
/// zones: the zone and a hundredth, the second within the zone of the first's line.
const SPREAD_ZONES: f64 = 1.01;
const REACH_ZONES = [_]f64{ 2.02, 2.2, 3 };
/// Where the two lines' outlines run on to from there, and back to the corner.
const SPREAD_FAR = [2]Vec2{ .{ 1, -1 }, .{ 1, 1 } };

/// `p` in frame `f`: a quarter turn, mirrored in x past the fourth, moved out past the
/// eighth.
const Frame = struct {
    turn: Vec2,
    mirrored: bool,
    shift: Vec2,

    const COUNT: usize = QUARTER_TURNS.len * 2 * SHIFTS.len;

    fn of(f: usize) Frame {
        return .{
            .turn = QUARTER_TURNS[f % QUARTER_TURNS.len],
            .mirrored = f / QUARTER_TURNS.len % 2 == 1,
            .shift = SHIFTS[f / (2 * QUARTER_TURNS.len)],
        };
    }

    fn point(self: Frame, p: Vec2) Vec2 {
        return test_helpers.movedPoint(if (self.mirrored) .{ -p[0], p[1] } else p, self.turn, self.shift);
    }

    fn edge(self: Frame, e: primitives.OutlineEdge) primitives.OutlineEdge {
        const arc = e.arc orelse return .{ .a = self.point(e.a), .b = self.point(e.b) };
        return .{ .a = self.point(e.a), .b = self.point(e.b), .arc = .{ .c = self.point(arc.c), .r = arc.r, .ccw = arc.ccw != self.mirrored } };
    }
};

/// `case` in frame `f`, its outlines in the order given or, `reversed`, the last first and
/// each run the other way: made with the area the outlines enclose, or refused by a code of
/// `REFUSED`; whether made.
fn madeRight(case: Case, f: usize, reversed: bool) !bool {
    errdefer std.debug.print("{s}, frame {d}, reversed {}\n", .{ case.name, f, reversed });
    const frame = Frame.of(f);
    var edges: [MOST_EDGES]primitives.OutlineEdge = undefined;
    var outlines: [MOST_OUTLINES]Outline = undefined;
    var used: usize = 0;
    const count = case.outlines.len;
    for (0..count) |k| {
        const given = case.outlines[if (reversed) count - 1 - k else k];
        const moved = edges[used..][0..given.len];
        used += given.len;
        for (moved, 0..) |*e, i| {
            e.* = frame.edge(given[if (reversed) given.len - 1 - i else i]);
            if (reversed) e.* = test_reorder.flipped(e.*);
        }
        outlines[k] = moved;
    }
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = primitives.outlines(talloc.allocator(), tol, outlines[0..count], &diag) catch {
        const code = diag.first().?.code;
        errdefer std.debug.print("{f}\n", .{&diag});
        try testing.expect(std.mem.indexOfScalar(diagnostics.Code, &REFUSED, code) != null);
        return false;
    };
    defer sheet.deinit();
    try test_helpers.expectValid(&sheet);
    try testing.expectApproxEqAbs(case.area, try test_helpers.areaOf(&sheet), AREA_CLOSE);
    return true;
}

test "planar: a cut is where its vertex stands, a smooth vertex moved beside it or not: outlines about one point enclose their area or are refused, in every frame and order (find lt)" {
    talloc.begin();
    defer talloc.end();
    for (STALE_CUTS) |case| for (0..Frame.COUNT) |f| for ([_]bool{ false, true }) |reversed| {
        const made = try madeRight(case, f, reversed);
        if (f == 0 and !reversed) try testing.expectEqual(case.made, made);
    };
}

test "planar: two lines from one corner to vertices as far from it, within the zone of each other's line, are cut into each other in no pass, in every frame and order (the overlay's audit of 2026-12-25)" {
    // Each vertex cut the other's line, the cut line the first's again: refused
    // `limit_exceeded`, as offsets by two zones about such a corner were
    talloc.begin();
    defer talloc.end();
    for (REACH_ZONES) |reach| for (0..Frame.COUNT) |f| for ([_]bool{ false, true }) |swapped| {
        errdefer std.debug.print("reach {d}, frame {d}, swapped {}\n", .{ reach, f, swapped });
        const frame = Frame.of(f);
        const half = SPREAD_ZONES / 2 / reach;
        const along = reach * @sqrt(1 - half * half) * tol.zone;
        var o = overlay.Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        for ([2]usize{ 0, 1 }) |turn| {
            const k = if (swapped) 1 - turn else turn;
            const side: f64 = if (k == 0) -1 else 1;
            const near: Vec2 = .{ along, side * SPREAD_ZONES / 2 * tol.zone };
            const ring = [_]Vec2{ .{ 0, 0 }, near, SPREAD_FAR[k] };
            _ = try o.addInput();
            for (ring, 0..) |p, i| try o.addEdge(frame.edge(.{ .a = p, .b = ring[(i + 1) % ring.len] }));
        }
        try o.run();
    };
}
