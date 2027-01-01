//! Overlay cases from the audit of 2026-12-04 (filters against the decisions they guard,
//! first matches among several candidates): arcs' circles and boxes, lens merges, cuts at
//! one foot; and from the audit of 2026-12-07 (W, "the first one met wins"): points and
//! circles within the zone of each other welded as a set, whichever came first.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const canonical = @import("../geometry/canonical.zig");
const mat = @import("../math/mat.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const Body = @import("../topology/body.zig").Body;
const primitives = @import("../construct/primitives.zig");
const transform = @import("../construct/transform.zig");
const overlay = @import("overlay.zig");
const boolean = @import("boolean.zig");
const offset = @import("offset.zig");
const sweep = @import("../construct/sweep.zig");
const section = @import("../boolean/section.zig");
const overlap = @import("overlap.zig");
const check = @import("../topology/check.zig");
const test_helpers = @import("../test_helpers.zig");
const oracle = @import("../boolean/oracle_test.zig");
const areaOf = test_helpers.areaOf;
const Vec2 = vec.Vec2;

const tol = Tolerance.fromZone(1e-5);
const PI = std.math.pi;
/// The memory an overlay of a few hundred edges may take at most: its work grows with its
/// edges and their cuts, not with how many copies of one edge it holds (find hk).
const COPIES_MEMORY_LIMIT: usize = 256 << 20;
/// Find hq's family: the offsets of its sheet, and the heights of the extruded sheet's
/// sections as shares of its height (the bottom, and the fuzzer's `SLICE_AT`).
const HQ_OFFSETS = [_]f64{ 1.5e-5, 2e-5, 2.5e-5 };
const HQ_SLICES = [_]f64{ 0, 0.37 };
/// The extruded sheet's height.
const HQ_HEIGHT: f64 = 2;

/// Arcs of about half a turn over one chord (find oh): half the chord's length, how far past
/// half of it each arc bows, in zones, a few of its last digits past it among them, the turns
/// the chord is asked in, and how near the zone two may differ and be asked.
const BOWED_HALF_CHORDS = [_]f64{ 0.85e-5, 3e-5, 1e-3, 1, 1e3, 1e5 };
const BOWED_PAST = [_]f64{ -1.45, -0.6, -1e-6, 0, 1e-6, 0.6, 1.45 };
const BOWED_TURNS = 12;

/// Bars with an arc past half a turn at their end: its radii, how far past in zones, and
/// how far the circle's centre lies from the origin, in zones.
const PAST_WEST_RADII = [_]f64{ 1, 1e3, 1e5 };
const PAST_WEST = [_]f64{ 0.7, 1.03, 1.04, 1.5, 2.1, 2.7 };
const PAST_WEST_AT = [_]Vec2{ .{ 0, 0 }, .{ 0.14, 0.55 }, .{ -0.84, -0.86 }, .{ 1.2, 0.5 }, .{ 0.03, -1.3 } };

/// Circles about one centre to the zone, one round the other, their rims touching to rounding: the
/// smaller's radius, how far apart the centres lie in zones, how much more than that the radii
/// differ by, where the smaller's centre lies, and how many places round it the touch is asked at.
const ROUND_RADII = [_]f64{ 0.02, 3.4353482027125364, 250 };
const ROUND_APART = [_]f64{ 0.55, 0.99 };
const ROUND_MORE = [_]f64{ 0, 1e-15, 1e-11 };
const ROUND_AT = [_]Vec2{ .{ 0, 0 }, .{ -4.166387143189617, 0 }, .{ 3e5, -2e5 } };
const ROUND_TURNS = 16;
/// Discs beside them, enough that a hole's ray is searched and not scanned (`SCAN_MOST`).
const ROUND_BESIDE = 20;

/// Audit W2's family: a unit square's corner (1, 1), the corner of a tab these many zones
/// off it (0.67 zones, the probe's, and 0.54 the other way), the tab's next corner 4.6
/// zones right of (1, 1) and 0.7 up; the offset the union is grown by with bevels.
const W2_CORNER_OFFS = [_]Vec2{ .{ 0.6, -0.3 }, .{ -0.2, 0.5 } };
const W2_NEXT: Vec2 = .{ 4.6, 0.7 };
const W2_GROWN: f64 = 1.5;
/// How near the areas of one placement's two orders are, and of two placements (the
/// bevels' corners rounded at 3e5 out).
const W2_ORDER_CLOSE: f64 = 1e-9;
const W2_PLACED_CLOSE: f64 = 1e-6;
/// Audit W3's family: the larger disc's radius past the unit disc's, and how far the box's
/// top lies under the unit disc's bottom, in zones (the probe's: inside the larger disc's
/// rim; and under both rims).
const W3_GROWTH: f64 = 0.5;
const W3_BOX_UNDER = [_]f64{ 0.3, 0.8 };
/// How near the areas of one placement's orders are, and of two placements (the circle's
/// points rounded at 3e5 out).
const W3_ORDER_CLOSE: f64 = 1e-9;
const W3_PLACED_CLOSE: f64 = 1e-6;
/// How near a vertex of one placement comes to its image in another: the points rounded at
/// 3e5 out (6e-11), and a shallow crossing's place along the line by that over the line's
/// slope to the circle there (3.9e-3: 1.5e-8); far under the zone, so a meeting placed
/// otherwise (a quarter of a zone, 2.5e-6) shows.
const MEETING_CLOSE: f64 = 1e-7;
/// How near the box's top line a vertex lies to be one of the meetings along it, in zones.
const MEETING_REACH_ZONES: f64 = 2;
/// The box's top under the unit disc's bottom, in zones, in the family of the touch: W3's
/// two (touching the welded circle), and 0.5 zones above it (crossing it 3.9e-3 either
/// side of its lowest point, which the seam's vertex lay 0.75 zones above, between).
const MEETING_BOX_UNDER = W3_BOX_UNDER ++ [_]f64{-0.5};
/// The diamond of the test of a corner near the welded circle's seam: its corner nearest
/// the circle this many zones outside it on the x axis (to +x, where a sheet's whole
/// circle has its seam, in place), its other corners 1 and 2 farther out.
const DIAMOND_OUT_ZONES = [_]f64{ 0.3, 0.6, 0.9 };
/// How near the union of three discs, two of one radius to rounding, comes to the union
/// of two (the radii's middle, which a copy does not move; their mean was 5.2e-6 off).
const W3_COPY_CLOSE: f64 = 1e-9;
/// Find lb's family: a strip `w` wide and `LB_LENGTH` long from its corner (`LB_STRIPS`:
/// the find's (1, 1), and the origin, its width along x or y, where one short side's ends
/// are of the strip's width and the other's of its length, so D27's band reads them at
/// two sizes), made by
/// `primitives.polygon` and as what a difference leaves of a square (`LbPath`). Its
/// widths in intersection tolerances (twice the zone), a nudge, and the outcome in every
/// frame from the corner (1, 1) by each path: under the zone the corners weld and the strip
/// has no area (`empty_input`, the difference's sheet empty); at the zone to rounding the
/// weld's band; between it and the minimum feature size refused (the polygon's short sides
/// `edge_too_short`, the difference's sides `below_feature_size`); at it to rounding
/// `at_tolerance`; past it made.
const LB_LENGTH: f64 = 1;
const LbStrip = struct { corner: Vec2, across_y: bool = false };
const LB_STRIPS = [_]LbStrip{ .{ .corner = .{ 1, 1 } }, .{ .corner = .{ 0, 0 } }, .{ .corner = .{ 0, 0 }, .across_y = true } };
/// The nudges within D27's band at the strip's size in place (64 ulps of 1 to 2: 1.4e-14
/// to 2.8e-14), and a few ulps of its coordinates.
const LB_BAND_NUDGE: f64 = 5e-15;
const LB_ULPS_NUDGE: f64 = 4.4e-16;
/// How a case of find lb's families ends (an extrusion's height refused as its argument
/// `not_positive` or `height_at_tolerance`).
const LbWant = enum { made, made_empty, empty_input, edge_too_short, below_feature_size, at_tolerance, not_positive, height_at_tolerance };
/// The nudges past the minimum feature size between D27's band at the largest coordinate
/// of the strip's sheets and at √2 times it, which a turn moved the largest coordinate
/// between, and the band with it (find lb's review): one verdict in every frame, whichever.
const LB_TURN_NUDGES = [_]f64{ 2.6e-14, 3.0e-14, 3.3e-14, 3.8e-14 };
/// A case's width and what each path ends as (null: the same in every frame, whichever).
const LbCase = struct { tolerances: f64, nudge: f64 = 0, polygon: ?LbWant = null, difference: ?LbWant = null };
const LB_CASES = [_]LbCase{
    .{ .tolerances = 0.25, .polygon = .empty_input, .difference = .made_empty },
    .{ .tolerances = 0.5, .nudge = -LB_BAND_NUDGE, .polygon = .at_tolerance, .difference = .at_tolerance },
    .{ .tolerances = 0.5, .polygon = .at_tolerance, .difference = .at_tolerance },
    .{ .tolerances = 0.5, .nudge = LB_BAND_NUDGE, .polygon = .at_tolerance, .difference = .at_tolerance },
    .{ .tolerances = 0.6, .polygon = .edge_too_short, .difference = .below_feature_size },
    .{ .tolerances = 0.75, .polygon = .edge_too_short, .difference = .below_feature_size },
    .{ .tolerances = 0.9, .polygon = .edge_too_short, .difference = .below_feature_size },
    .{ .tolerances = 1, .nudge = -LB_BAND_NUDGE, .polygon = .at_tolerance, .difference = .at_tolerance },
    .{ .tolerances = 1, .nudge = -LB_ULPS_NUDGE, .polygon = .at_tolerance, .difference = .at_tolerance },
    .{ .tolerances = 1, .polygon = .at_tolerance, .difference = .at_tolerance },
    .{ .tolerances = 1, .nudge = LB_ULPS_NUDGE, .polygon = .at_tolerance, .difference = .at_tolerance },
    .{ .tolerances = 1, .nudge = LB_BAND_NUDGE, .polygon = .at_tolerance, .difference = .at_tolerance },
    .{ .tolerances = 1.01, .polygon = .made, .difference = .made },
    .{ .tolerances = 1.5, .polygon = .made, .difference = .made },
    .{ .tolerances = 2, .polygon = .made, .difference = .made },
    .{ .tolerances = 2.5, .polygon = .made, .difference = .made },
} ++ turn_cases: {
    var out: [LB_TURN_NUDGES.len]LbCase = undefined;
    for (LB_TURN_NUDGES, &out) |nudge, *c| c.* = .{ .tolerances = 1, .nudge = nudge };
    break :turn_cases out;
};
/// The turns about the origin (a general angle, then `LB_EVEN_TURNS` more spread over the
/// circle), each mirrored in x or not, in place or moved by `LB_FAR`.
const LB_EVEN_TURNS = 18;
const LB_TURNS = [_]f64{ 0, PI / 7.0, PI / 4.0, PI / 2.0, PI, 2.3 } ++ even_turns: {
    var out: [LB_EVEN_TURNS]f64 = undefined;
    for (&out, 1..) |*t, k| t.* = 2 * PI * @as(f64, @floatFromInt(k)) / (LB_EVEN_TURNS + 1);
    break :even_turns out;
};
const LB_FAR: Vec2 = .{ 3e5, -3e5 };
/// The polygon's listings: from each of its four corners, either way round.
const LB_LISTINGS = 8;
/// How near a made strip's area comes to `w` times its length: its corners rounded 3e5
/// out (6e-11 over a length of 1).
const LB_AREA_CLOSE: f64 = 1e-9;
/// Find lb's reviews: a shallow cap, under an arc of radius `LB_ARC_RADII` from (1, y) to
/// (−1, y) over its top at the origin (its centre that far under it), against another
/// feature the minimum feature size and a nudge apart (`LB_ARC_CASES`): a box's bottom
/// over the top, a triangle's tip over the arc at x = 0.5, a cap of radius `LB_ARC_FACING`
/// facing it, a box over the arc's tangent at x = 0.5 with a third box cut by the arc there
/// (`LbArcScene`), and the arc cut to a strip by a box the minimum feature size and the
/// nudge wide. Each in `LB_ARC_TURNS` turns of `LB_ARC_STEP`, mirrored or not, in place
/// and moved 3e5 out: one verdict in each, and in place the case's. The band at the
/// circle's reach (2e2 to 2e4: 2.8e-12 to 2.8e-10) holds every small nudge; past
/// `LB_ARC_CLEAR` either way the case is clear.
const LB_ARC_RADII = [_]f64{ 1e2, 1e3, 1e4 };
const LB_ARC_FACING: f64 = 3e3;
const LB_ARC_CLEAR: f64 = 1e-8;
const LB_ARC_TURNS = 40;
const LB_ARC_STEP: f64 = 0.157;
/// Where the triangle's tip and the third box's cut lie along the arc, and the strip's
/// left side.
const LB_ARC_AT: f64 = 0.5;
const LB_ARC_STRIP_AT: f64 = 0.3;
const LbArcCase = struct { nudge: f64, near: LbWant, short: LbWant };
const LB_ARC_CASES = [_]LbArcCase{
    .{ .nudge = -LB_ARC_CLEAR, .near = .below_feature_size, .short = .edge_too_short },
    // The strip's box is refused first, its straight short sides clearly short at its
    // own size (D27's band there 3e-14)
    .{ .nudge = -1e-12, .near = .at_tolerance, .short = .edge_too_short },
    .{ .nudge = 0, .near = .at_tolerance, .short = .at_tolerance },
    .{ .nudge = 5e-14, .near = .at_tolerance, .short = .at_tolerance },
    .{ .nudge = 1e-13, .near = .at_tolerance, .short = .at_tolerance },
    .{ .nudge = 3e-13, .near = .at_tolerance, .short = .at_tolerance },
    .{ .nudge = 1e-12, .near = .at_tolerance, .short = .at_tolerance },
    .{ .nudge = LB_ARC_CLEAR, .near = .made, .short = .made },
};
/// Find lb's second review: a square [0.5, 1]² extruded the minimum feature size and a
/// nudge high (`LB_HEIGHT_CASES`), in every turn about z: its largest vertex √2 from the
/// axis, D27's band there 2.0e-14, which the nudges of 1.2e-14 and 1.7e-14 lie within and
/// 2.5e-14 past.
const LB_HEIGHT_SQUARE = [_]Vec2{ .{ 0.5, 0.5 }, .{ 1, 0.5 }, .{ 1, 1 }, .{ 0.5, 1 } };
const LB_HEIGHT_CASES = [_]struct { nudge: f64, want: LbWant }{
    .{ .nudge = -2.5e-14, .want = .not_positive },
    .{ .nudge = -1.7e-14, .want = .height_at_tolerance },
    .{ .nudge = -1.2e-14, .want = .height_at_tolerance },
    .{ .nudge = 0, .want = .height_at_tolerance },
    .{ .nudge = 1.2e-14, .want = .height_at_tolerance },
    .{ .nudge = 1.7e-14, .want = .height_at_tolerance },
    .{ .nudge = 2.5e-14, .want = .made },
};

/// A placement of a family: mirrored in x or y (`mirror` the axis), turned a quarter
/// (exactly, `(x, y) → (−y, x)`), then moved by `at`.
const Placement = struct {
    mirror: ?usize = null,
    quarter: bool = false,
    at: Vec2 = .{ 0, 0 },

    /// The point placed at `p` (`map`'s inverse).
    fn unmap(self: Placement, p: Vec2) Vec2 {
        var q = vec.sub2(p, self.at);
        if (self.quarter) {
            const was = q;
            q = .{ was[1], -was[0] };
        }
        if (self.mirror) |k| q[k] = -q[k];
        return q;
    }

    fn map(self: Placement, p: Vec2) Vec2 {
        var q = p;
        if (self.mirror) |k| q[k] = -q[k];
        if (self.quarter) {
            const was = q;
            q = .{ -was[1], was[0] };
        }
        return vec.add2(q, self.at);
    }
};
const PLACEMENTS = [_]Placement{ .{}, .{ .mirror = 0 }, .{ .mirror = 1 }, .{ .quarter = true }, .{ .mirror = 0, .quarter = true, .at = .{ 3e5, -3e5 } } };

const Outcome = struct { made: bool, code: ?diagnostics.Code = null, faces: usize = 0, loops: usize = 0, edges: usize = 0, vertices: usize = 0, area: f64 = 0, checker_ok: bool = false, sheet_rule: ?diagnostics.Code = null };

fn sheetRule(sheet: *const Body) !?diagnostics.Code {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    overlap.check(talloc.allocator(), sheet, &diag) catch |e| {
        if (e == error.OutOfMemory) return e;
        return diag.first().?.code;
    };
    return null;
}

fn outcomeOf(made: *const Body) !Outcome {
    var report = try check.run(talloc.allocator(), made, .global);
    defer report.deinit(talloc.allocator());
    const c = made.counts();
    return .{ .made = true, .faces = c.faces, .loops = c.loops, .edges = c.edges, .vertices = c.vertices, .area = if (made.isEmpty()) 0 else try areaOf(made), .checker_ok = report.ok(), .sheet_rule = try sheetRule(made) };
}

/// How the boolean of `sheets` ended, and ended alike with them reordered
/// (`oracle.expectReorderedEnded`).
fn booleanOutcome(sheets: []const *const Body, op: boolean.Op) !Outcome {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var ended = boolean.boolean(talloc.allocator(), sheets, op, .{}, &diag);
    defer if (ended) |*m| m.deinit() else |_| {};
    try oracle.expectReorderedEnded(sheets, .{ .boolean = op }, &ended, &diag, 0);
    const made = ended catch |e| {
        if (e == error.OutOfMemory) return e;
        return .{ .made = false, .code = diag.first().?.code };
    };
    return outcomeOf(&made);
}

fn onCircle(c: Vec2, r: f64, angle: f64) Vec2 {
    return .{ c[0] + r * @cos(angle), c[1] + r * @sin(angle) };
}

fn turned(sheet: *const Body, angle: f64, diag: *Diagnostics) !Body {
    return transform.transform(talloc.allocator(), sheet, &mat.Affine.rotate(vec.Z3, angle), .{}, diag);
}

/// A circular segment: the arc about `c` of radius `r` from angle `from` counter-clockwise
/// to `to`, closed by its chord.
fn segment(c: Vec2, r: f64, from: f64, to: f64, diag: *Diagnostics) !Body {
    const a = onCircle(c, r, from);
    const b = onCircle(c, r, to);
    return primitives.outlines(talloc.allocator(), tol, &.{&.{ .{ .a = a, .b = b, .arc = .{ .c = c, .r = r, .ccw = true } }, .{ .a = b, .b = a } }}, diag);
}

test "overlay: an arc whose circle lies 0.9 zones off another input's in centre and in radius keeps its own, and its box holds it; the union is alike in place and turned (audit 2026-12-04, A3 and B2)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const z = tol.zone;
    // A: a segment on the far side of a circle 0.9 zones off B's in centre and in radius
    var a = try segment(.{ 0.9 * z, 0 }, 1 + 0.9 * z, 2.0 * PI / 3.0, 4.0 * PI / 3.0, &diag);
    defer a.deinit();
    // B: a segment of the unit circle from 1e-3 rad to 60°
    var b = try segment(.{ 0, 0 }, 1, 1e-3, PI / 3.0, &diag);
    defer b.deinit();
    // C: a rectangle whose left side is 1.4 zones right of B's own arc
    const x = 1 + 1.4 * z;
    var c = try primitives.polygon(talloc.allocator(), tol, &.{ .{ x, -1 }, .{ 2, -1 }, .{ 2, 1 }, .{ x, 1 } }, &diag);
    defer c.deinit();
    var outcomes: [2]Outcome = undefined;
    var without_a: [2]Outcome = undefined;
    for ([_]f64{ 0, PI / 4.0 }, 0..) |angle, k| {
        var ta = try turned(&a, angle, &diag);
        defer ta.deinit();
        var tb = try turned(&b, angle, &diag);
        defer tb.deinit();
        var tc = try turned(&c, angle, &diag);
        defer tc.deinit();
        outcomes[k] = try booleanOutcome(&.{ &ta, &tb, &tc }, .@"union");
        without_a[k] = try booleanOutcome(&.{ &tb, &tc }, .@"union");
    }
    // B's end 1.4 zones from C's side: refused alike in place and turned, below the
    // minimum feature size (Leo 2026-12-04)
    for (outcomes) |o| try testing.expectEqual(diagnostics.Code.below_feature_size, o.code.?);
    try testing.expectEqual(without_a[0].edges, without_a[1].edges);
}

fn bow(sagitta: f64, from_left: bool) primitives.OutlineEdge {
    const r = (1 + sagitta * sagitta) / (2 * sagitta);
    const c: Vec2 = .{ 0, sagitta - r };
    const p: Vec2 = .{ -1, 0 };
    const q: Vec2 = .{ 1, 0 };
    return if (from_left) .{ .a = p, .b = q, .arc = .{ .c = c, .r = r, .ccw = false } } else .{ .a = q, .b = p, .arc = .{ .c = c, .r = r, .ccw = true } };
}

test "overlay: three arcs over one chord, each within the zone of the next and the outer two not, are one edge on the middle arc, which holds both: a lens and the region over the middle arc either way round alike (audit 2026-12-04, B4)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const z = tol.zone;
    const step = 0.95 * z;
    // A: the lens between the lowest arc and the highest
    var a = try primitives.outlines(talloc.allocator(), tol, &.{&.{ bow(0.5, true), bow(0.5 + 2 * step, false) }}, &diag);
    defer a.deinit();
    // B: the region over the middle arc, up to y = 3
    var b = try primitives.outlines(talloc.allocator(), tol, &.{&.{ bow(0.5 + step, true), .{ .a = .{ 1, 0 }, .b = .{ 1, 3 } }, .{ .a = .{ 1, 3 }, .b = .{ -1, 3 } }, .{ .a = .{ -1, 3 }, .b = .{ -1, 0 } } }}, &diag);
    defer b.deinit();
    var either: [2][2]Outcome = undefined;
    for ([_]boolean.Op{ .intersection, .@"union" }, 0..) |op, i| {
        either[i][0] = try booleanOutcome(&.{ &a, &b }, op);
        either[i][1] = try booleanOutcome(&.{ &b, &a }, op);
    }
    for (either) |pair| {
        try testing.expectEqual(pair[0].made, pair[1].made);
        try testing.expectEqual(pair[0].faces, pair[1].faces);
        try testing.expectEqual(pair[0].edges, pair[1].edges);
    }
}

fn turnedPoints(comptime n: usize, points: [n]Vec2, angle: f64, by: Vec2) [n]Vec2 {
    var out: [n]Vec2 = undefined;
    for (points, &out) |p, *q| q.* = .{ @cos(angle) * p[0] - @sin(angle) * p[1] + by[0], @sin(angle) * p[0] + @cos(angle) * p[1] + by[1] };
    return out;
}

test "overlay: an arc whose end is within the zone inside its circle, and a corner within the zone outside the circle just past that end, cut alike in every frame: the arc's box holds its circle at its ends (audit 2026-12-04, A3)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const z = tol.zone;
    var outcomes: [3][4]Outcome = undefined;
    // How far inside its circle the arc's first end is: nothing, half the zone, 0.9 of it
    for ([_]f64{ 0, 0.5 * z, 0.9 * z }, 0..) |inside, i| {
        const a = onCircle(.{ 0, 0 }, 1 - inside, 1e-3);
        const b_end = onCircle(.{ 0, 0 }, 1, PI / 3.0);
        var b = try primitives.outlines(talloc.allocator(), tol, &.{&.{ .{ .a = a, .b = b_end, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } }, .{ .a = b_end, .b = a } }}, &diag);
        defer b.deinit();
        // A triangle whose corner is half the zone outside the circle, 1e-3 rad past the end
        const v = onCircle(.{ 0, 0 }, 1 + 0.5 * z, 2e-3);
        var c = try primitives.polygon(talloc.allocator(), tol, &.{ v, .{ 2, -1 }, .{ 2, 1 } }, &diag);
        defer c.deinit();
        for ([_]f64{ 0, PI / 2.0, PI / 4.0, 0.3 }, 0..) |angle, k| {
            var tb = try turned(&b, angle, &diag);
            defer tb.deinit();
            var tc = try turned(&c, angle, &diag);
            defer tc.deinit();
            outcomes[i][k] = try booleanOutcome(&.{ &tb, &tc }, .@"union");
        }
    }
    for (outcomes) |row| for (row) |x| {
        try testing.expectEqual(row[0].faces, x.faces);
        try testing.expectEqual(row[0].edges, x.edges);
    };
}

test "overlay: two corners at one foot to rounding along two overlapping collinear sides, within the zone either side, have no order along them and are refused at_tolerance at every turn; feet apart, or corners clear or welded, made (audit 2026-12-04, B3)" {
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    const above = [_]Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } };
    const below = [_]Vec2{ .{ 1, -2 }, .{ 3, -2 }, .{ 3, 0 }, .{ 1, 0 } };
    const steps: usize = 720;
    // The lower tip's foot along the sides from the upper tip's (the one foot, or apart),
    // and how far each tip stands off the sides (within the zone, or clear of it)
    const Variant = struct { apart: f64, off: f64 };
    const variants = [_]Variant{ .{ .apart = 0, .off = 0.9 * z }, .{ .apart = 0.1, .off = 0.9 * z }, .{ .apart = 0, .off = 3 * z }, .{ .apart = 0, .off = 0.4 * z } };
    var refused: [variants.len]usize = @splat(0);
    var unsound: [variants.len]usize = @splat(0);
    for (variants, 0..) |variant, v| {
        const tip_up = [_]Vec2{ .{ 2.3, variant.off }, .{ 2.8, 1 }, .{ 1.8, 1 } };
        const tip_down = [_]Vec2{ .{ 2.3 + variant.apart, -variant.off }, .{ 1.8, -1 }, .{ 2.8, -1 } };
        for (0..steps) |k| {
            const angle = 2.0 * PI * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(steps)) + 1e-3;
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var sheets: [4]Body = undefined;
            var made: usize = 0;
            defer for (sheets[0..made]) |*s| s.deinit();
            inline for (.{ above, below, tip_up, tip_down }) |ring| {
                const placed = turnedPoints(ring.len, ring, angle, .{ 0, 0 });
                sheets[made] = try primitives.polygon(talloc.allocator(), tol, &placed, &diag);
                made += 1;
            }
            const all = try booleanOutcome(&.{ &sheets[0], &sheets[1], &sheets[2], &sheets[3] }, .@"union");
            if (!all.made) {
                try testing.expectEqual(diagnostics.Code.at_tolerance, all.code.?);
                refused[v] += 1;
                continue;
            }
            if (all.faces != 1 or all.loops != 1 or all.edges != 8 or !all.checker_ok or all.sheet_rule != null or @abs(all.area - 20) > 1e-3) {
                unsound[v] += 1;
            }
        }
    }
    try testing.expectEqual(@as(usize, steps), refused[0]);
    for (refused[1..]) |r| try testing.expectEqual(@as(usize, 0), r);
    for (unsound) |u| try testing.expectEqual(@as(usize, 0), u);
}

test "sketch booleans: a triangle's tip outside a square's side, between the zone and twice it refused below the minimum feature size, past twice it made; at every turn, mirrored or not (Leo 2026-12-04)" {
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    const Case = struct { off: f64, refused: bool };
    const cases = [_]Case{ .{ .off = 1.2 * z, .refused = true }, .{ .off = 1.9 * z, .refused = true }, .{ .off = 2.1 * z, .refused = false }, .{ .off = 3 * z, .refused = false } };
    for (cases) |case| for ([_]f64{ 0, PI / 2.0, PI / 4.0, 0.3 }) |angle| for ([_]bool{ false, true }) |mirrored| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const sign: f64 = if (mirrored) -1 else 1;
        var square_pts = [_]Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } };
        var tip_pts = [_]Vec2{ .{ 2, -case.off }, .{ 1, -2 }, .{ 3, -2 } };
        for (&square_pts) |*p| p.* = .{ sign * p[0], p[1] };
        for (&tip_pts) |*p| p.* = .{ sign * p[0], p[1] };
        if (mirrored) {
            std.mem.reverse(Vec2, &square_pts);
            std.mem.reverse(Vec2, &tip_pts);
        }
        var square = try primitives.polygon(talloc.allocator(), tol, &square_pts, &diag);
        defer square.deinit();
        var tip = try primitives.polygon(talloc.allocator(), tol, &tip_pts, &diag);
        defer tip.deinit();
        var a = try turned(&square, angle, &diag);
        defer a.deinit();
        var b = try turned(&tip, angle, &diag);
        defer b.deinit();
        for ([_]boolean.Op{ .@"union", .difference, .intersection }) |op| {
            errdefer std.debug.print("off {e}, turned {d}, mirrored {}, {t}\n", .{ case.off, angle, mirrored, op });
            const got = try booleanOutcome(&.{ &a, &b }, op);
            try testing.expectEqual(!case.refused, got.made);
            if (case.refused) try testing.expectEqual(diagnostics.Code.below_feature_size, got.code.?) else try testing.expect(got.checker_ok);
        }
    };
}

/// A ring's edge from `a` to `b` as the sketch fuzzer draws it: a line, or the arc through
/// both whose centre is `bulge` of the half-chord off the chord's middle, to the left for
/// a positive bulge.
fn drawn(a: Vec2, b: Vec2, bulge: ?f64, ccw: bool) primitives.OutlineEdge {
    const k = bulge orelse return .{ .a = a, .b = b };
    const half = vec.scale2(vec.sub2(b, a), 0.5);
    const c = vec.add2(vec.add2(a, half), vec.scale2(vec.perp2(half), k));
    return .{ .a = a, .b = b, .arc = .{ .c = c, .r = vec.distance2(a, c), .ccw = ccw } };
}

test "offset: a sheet whose offset's vertices lie closer than the zone, cut round among themselves pass after pass, takes the work of its edges, not of their copies (find hk)" {
    // The sketch fuzzer's find hk (2026-12-05): two rings with arcs, offset 2e-5 with a
    // bevel; the offset's vertices near (1, 2) lie closer than the zone, and each pass of
    // the cuts cut the pieces between them at one another. The copies of one edge were cut
    // copy by copy, every pair of copies asked again: an edge 6177 copies deep, 78
    // million cuts and 2 GB at the eighth pass, past the fuzzer's two minutes on a loaded
    // runner. Cut once per edge, its copies taking its pieces, the work is the edges'
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const first = [_]primitives.OutlineEdge{
        drawn(.{ 3, 5 }, .{ 1, 2 }, -0.5, true),
        drawn(.{ 1, 2 }, .{ 1, 2 }, null, true),
        drawn(.{ 1, 2 }, .{ 4, 4 }, 1, true),
        drawn(.{ 4, 4 }, .{ 3, 5 }, -1, false),
    };
    const second = [_]primitives.OutlineEdge{
        drawn(.{ 5, 5 }, .{ 3, 3 }, -1, false),
        drawn(.{ 3, 3 }, .{ 0, 2 }, null, true),
        drawn(.{ 0, 2 }, .{ 4, 5 }, null, true),
        drawn(.{ 4, 5 }, .{ 2, 1 }, null, true),
        drawn(.{ 2, 1 }, .{ 1, 3 }, -0.5, true),
        drawn(.{ 1, 3 }, .{ 2, 2 }, null, true),
        drawn(.{ 2, 2 }, .{ 2, 0 }, -0.5, true),
        drawn(.{ 2, 0 }, .{ 5, 5 }, -1, false),
    };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ &first, &second }, &diag);
    defer sheet.deinit();
    var limited: std.heap.DebugAllocator(.{ .enable_memory_limit = true }) = .init;
    defer _ = limited.deinit();
    limited.requested_memory_limit = COPIES_MEMORY_LIMIT;
    // Refused within the limit: the passes never settle (`MAX_CUT_PASSES`), its features too near
    // each other, no work too large (find md)
    try testing.expectError(error.Degenerate, offset.offset(limited.allocator(), &sheet, 2 * tol.zone, .bevel, -1e15, .{}, &diag));
    try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
}

test "overlay: copies of one edge, given either way, lines and arcs, cut by a bar across them take the pieces of one edge: a union, an intersection and a difference alike with the copies and without, at every turn, mirrored or not (find hk)" {
    // A and B squares side by side; D the half disc right of their shared side, its chord
    // on that side; E the region between D's arc, given the other way, and a frame to its
    // right; C a bar across the shared side and the arc, cutting both. The shared side is
    // A's going up and B's and D's going down, the arc D's one way and E's the other: each
    // copy given the other way takes its first copy's cuts from the far end. Given again
    // (A or B, E and C), every outcome is the one without
    talloc.begin();
    defer talloc.end();
    const arc_c: Vec2 = .{ 2, 1 };
    for ([_]f64{ 0, PI / 2.0, PI / 4.0, 0.3 }) |angle| for ([_]bool{ false, true }) |mirrored| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const a_edges = [_]primitives.OutlineEdge{ .{ .a = .{ 0, 0 }, .b = .{ 2, 0 } }, .{ .a = .{ 2, 0 }, .b = .{ 2, 2 } }, .{ .a = .{ 2, 2 }, .b = .{ 0, 2 } }, .{ .a = .{ 0, 2 }, .b = .{ 0, 0 } } };
        const b_edges = [_]primitives.OutlineEdge{ .{ .a = .{ 2, 0 }, .b = .{ 4, 0 } }, .{ .a = .{ 4, 0 }, .b = .{ 4, 2 } }, .{ .a = .{ 4, 2 }, .b = .{ 2, 2 } }, .{ .a = .{ 2, 2 }, .b = .{ 2, 0 } } };
        const d_edges = [_]primitives.OutlineEdge{ .{ .a = .{ 2, 0 }, .b = .{ 2, 2 }, .arc = .{ .c = arc_c, .r = 1, .ccw = true } }, .{ .a = .{ 2, 2 }, .b = .{ 2, 0 } } };
        const e_edges = [_]primitives.OutlineEdge{ .{ .a = .{ 2, 0 }, .b = .{ 3.5, -0.5 } }, .{ .a = .{ 3.5, -0.5 }, .b = .{ 3.5, 2.5 } }, .{ .a = .{ 3.5, 2.5 }, .b = .{ 2, 2 } }, .{ .a = .{ 2, 2 }, .b = .{ 2, 0 }, .arc = .{ .c = arc_c, .r = 1, .ccw = false } } };
        const c_edges = [_]primitives.OutlineEdge{ .{ .a = .{ 1, 0.6 }, .b = .{ 3.2, 0.6 } }, .{ .a = .{ 3.2, 0.6 }, .b = .{ 3.2, 1.4 } }, .{ .a = .{ 3.2, 1.4 }, .b = .{ 1, 1.4 } }, .{ .a = .{ 1, 1.4 }, .b = .{ 1, 0.6 } } };
        var shapes: [5]Body = undefined;
        var made: usize = 0;
        defer for (shapes[0..made]) |*b| b.deinit();
        for ([_][]const primitives.OutlineEdge{ &a_edges, &b_edges, &d_edges, &e_edges, &c_edges }) |edges| {
            var plain = try primitives.outlines(talloc.allocator(), tol, &.{edges}, &diag);
            defer plain.deinit();
            var placed = if (mirrored) try transform.transform(talloc.allocator(), &plain, &mat.Affine.mirror(vec.X3), .{}, &diag) else try plain.clone(talloc.allocator());
            defer placed.deinit();
            shapes[made] = try turned(&placed, angle, &diag);
            made += 1;
        }
        const a = &shapes[0];
        const b = &shapes[1];
        const d = &shapes[2];
        const e = &shapes[3];
        const c = &shapes[4];
        for ([_]boolean.Op{ .@"union", .intersection, .difference }) |op| {
            errdefer std.debug.print("turned {d}, mirrored {}, {t}\n", .{ angle, mirrored, op });
            const once = try booleanOutcome(&.{ a, b, d, e, c }, op);
            // A difference takes the first from the rest: its copies are of the rest
            const twice = if (op == .difference) try booleanOutcome(&.{ a, b, b, d, e, e, c, c }, op) else try booleanOutcome(&.{ a, a, b, d, e, e, c, c }, op);
            try testing.expect(once.made);
            if (op == .@"union") try testing.expect(once.checker_ok);
            try testing.expectEqual(once.made, twice.made);
            try testing.expectEqual(once.faces, twice.faces);
            try testing.expectEqual(once.loops, twice.loops);
            try testing.expectEqual(once.edges, twice.edges);
            try testing.expectEqual(once.vertices, twice.vertices);
            try testing.expectApproxEqAbs(once.area, twice.area, 1e-12);
        }
    };
}

test "sketch build: a hole nested by the boundary's own half-edges, not by merged pieces' chords: an offset sheet extruded is sliced as itself, turned and mirrored (find hq)" {
    // The sketch fuzzer's find hq (2026-12-05): two rings offset 2e-5 with square joins,
    // extruded 2. The offset left a cut 2.9e-5 long beside an edge, 7e-6 off its line, and
    // the section's build merged the two into one piece; nested by the piece's chord, its
    // end's place in the overlay's order (the cut's, at −3°) disagreed with the chord's
    // angle there (11°), a hole's ray took another edge as nearer, and the section, the
    // sheet itself, was refused `hole_outside_outer`. Nested by the half-edges, each in its
    // place (`boolean.build`). The sheet at each of `HQ_OFFSETS`, turned and mirrored, its
    // extrusion sliced at `HQ_SLICES`: each section made with the sheet's area to the
    // welding's slack, or refused by design, never invalid
    talloc.begin();
    defer talloc.end();
    const first = [_]primitives.OutlineEdge{ drawn(.{ 5, 3 }, .{ 1, 6 }, null, true), drawn(.{ 1, 6 }, .{ 3, 4 }, null, true), drawn(.{ 3, 4 }, .{ 3, 4 }, null, true), drawn(.{ 3, 4 }, .{ 5, 1 }, null, true), drawn(.{ 5, 1 }, .{ 5, 3 }, null, true) };
    const second = [_]primitives.OutlineEdge{ drawn(.{ 1, 5 }, .{ 6, 1 }, null, true), drawn(.{ 6, 1 }, .{ 3, 3 }, null, true), drawn(.{ 3, 3 }, .{ 5, 5 }, null, true), drawn(.{ 5, 5 }, .{ 6, 5 }, null, true), drawn(.{ 6, 5 }, .{ 1, 4 }, null, true), drawn(.{ 1, 4 }, .{ 1, 5 }, null, true) };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ &first, &second }, &diag);
    defer sheet.deinit();
    for ([_]f64{ 0, PI / 2.0, PI, 3.0 * PI / 2.0 }) |angle| for ([_]bool{ false, true }) |mirrored| {
        var placed = if (mirrored) try transform.transform(talloc.allocator(), &sheet, &mat.Affine.mirror(vec.X3), .{}, &diag) else try sheet.clone(talloc.allocator());
        defer placed.deinit();
        var turned_sheet = try turned(&placed, angle, &diag);
        defer turned_sheet.deinit();
        for (HQ_OFFSETS) |delta| {
            var grown = offset.offset(talloc.allocator(), &turned_sheet, delta, .square, 1e15, .{}, &diag) catch |e| {
                if (e == error.OutOfMemory or e == error.NotValid) return e;
                continue;
            };
            defer grown.deinit();
            const area = try areaOf(&grown);
            // The welding's slack: the zone along the sheet's perimeter
            var perimeter: f64 = 0;
            for (grown.edges.items) |e| {
                if (!e.flags.tombstone) perimeter += vec.distance(grown.point(e.start), grown.point(e.end));
            }
            var solid = try sweep.extrude(talloc.allocator(), &grown, .{ 0, 0, HQ_HEIGHT }, .{}, &diag);
            defer solid.deinit();
            for (HQ_SLICES) |share| {
                errdefer std.debug.print("turned {d}, mirrored {}, offset {e}, sliced at {d}\n", .{ angle, mirrored, delta, share * HQ_HEIGHT });
                var cut = section.slice(talloc.allocator(), &solid, share * HQ_HEIGHT, .{}, &diag) catch |e| {
                    if (e == error.OutOfMemory or e == error.NotValid or e == error.IntersectionFailed) return e;
                    continue;
                };
                defer cut.deinit();
                try testing.expectApproxEqAbs(area, try areaOf(&cut), tol.zone * perimeter);
            }
        }
    };
}

/// A sheet of the outline `ring` placed by `place` (even-odd, so a mirror's reversed ring
/// is the same region).
fn placedSheet(ring: []const Vec2, place: Placement) !Body {
    var placed: [8]Vec2 = undefined;
    for (ring, placed[0..ring.len]) |p, *q| q.* = place.map(p);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return boolean.evenOdd(talloc.allocator(), tol, &.{placed[0..ring.len]}, &diag);
}

test "sketch booleans: two sheets' corners within the zone of each other weld at their middle, whichever sheet comes first: their union grown with bevels has one area either way round, in place, mirrored, turned and moved 3e5 out (audit 2026-12-07, W2)" {
    // The audit's W2: the overlay kept the first input's point within the zone, so the
    // tab's edge of 4.6 zones from the welded corner ran from the square's corner or the
    // tab's, 7° apart, and the union grown 1.5 with bevels was 12.28672 square first and
    // 12.29982 tab first. Welded as a set, the corner is their middle either way round
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    for (W2_CORNER_OFFS) |off| {
        var first_area: ?f64 = null;
        for (PLACEMENTS) |place| {
            const square = [_]Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
            const tab = [_]Vec2{ .{ 0.5, 0.5 }, .{ 1 + off[0] * z, 1 + off[1] * z }, .{ 1 + W2_NEXT[0] * z, 1 + W2_NEXT[1] * z }, .{ 0.5, 2 } };
            var sheets = [2]Body{ try placedSheet(&square, place), try placedSheet(&tab, place) };
            defer for (&sheets) |*sheet| sheet.deinit();
            var areas: [2]f64 = undefined;
            for (0..2) |order| {
                var diag = Diagnostics.init(talloc.allocator());
                defer diag.deinit();
                const ops: [2]*const Body = if (order == 0) .{ &sheets[0], &sheets[1] } else .{ &sheets[1], &sheets[0] };
                var u = try boolean.boolean(talloc.allocator(), &ops, .@"union", .{}, &diag);
                defer u.deinit();
                var grown = try offset.offset(talloc.allocator(), &u, W2_GROWN, .bevel, 2, .{}, &diag);
                defer grown.deinit();
                areas[order] = try areaOf(&grown);
            }
            errdefer std.debug.print("corner off {any}, placed {any}: square first {d}, tab first {d}\n", .{ off, place, areas[0], areas[1] });
            try testing.expectApproxEqAbs(areas[0], areas[1], W2_ORDER_CLOSE);
            if (first_area) |a| try testing.expectApproxEqAbs(a, areas[0], W2_PLACED_CLOSE) else first_area = areas[0];
        }
    }
}

/// A disc of radius `r` about `c`, two arcs from its east point.
fn disc(c: Vec2, r: f64, place: Placement) !Body {
    const east = place.map(.{ c[0] + r, c[1] });
    const west = place.map(.{ c[0] - r, c[1] });
    // A mirror turns a counter-clockwise arc clockwise
    const ccw = place.mirror == null;
    const centre = place.map(c);
    const edges = [_]@import("overlay.zig").InputEdge{
        .{ .a = east, .b = west, .arc = .{ .c = centre, .r = r, .ccw = ccw } },
        .{ .a = west, .b = east, .arc = .{ .c = centre, .r = r, .ccw = ccw } },
    };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return boolean.evenOddEdges(talloc.allocator(), tol, &.{&edges}, &diag);
}

test "sketch booleans: two discs whose rims are within the zone of each other weld onto their mean circle, whichever comes first: a box's top between the rims meets it alike in every order, in place, mirrored, turned and moved 3e5 out (audit 2026-12-07, W3)" {
    // The audit's W3: `weldArc` kept the first circle seen, so the union of the unit disc,
    // a disc 0.5 zones larger and a box whose top lies 0.3 zones under the unit disc's
    // bottom touched the welded circle at a point (two faces, pinched) when the unit disc
    // came first and crossed it twice (one face) when the larger did. Welded as a set, the
    // circle is their mean, and the union is one outcome in every order; the top 0.8
    // zones under, under both rims, alike
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    const orders = [_][3]usize{ .{ 0, 1, 2 }, .{ 1, 0, 2 }, .{ 2, 0, 1 }, .{ 2, 1, 0 }, .{ 0, 2, 1 }, .{ 1, 2, 0 } };
    for (W3_BOX_UNDER) |under| {
        var first: ?Outcome = null;
        for (PLACEMENTS) |place| {
            var placed_first: ?Outcome = null;
            const box = [_]Vec2{ .{ -0.5, -2 }, .{ 0.5, -2 }, .{ 0.5, -1 - under * z }, .{ -0.5, -1 - under * z } };
            var sheets = [3]Body{ try disc(.{ 0, 0 }, 1, place), try disc(.{ 0, 0 }, 1 + W3_GROWTH * z, place), try placedSheet(&box, place) };
            defer for (&sheets) |*sheet| sheet.deinit();
            for (orders) |order| {
                const got = try booleanOutcome(&.{ &sheets[order[0]], &sheets[order[1]], &sheets[order[2]] }, .@"union");
                errdefer std.debug.print("box {d} zones under, placed {any}, order {any}: {any} against {any}\n", .{ under, place, order, got, first });
                if (first) |f| {
                    try testing.expectEqual(f.made, got.made);
                    try testing.expectEqual(f.code, got.code);
                    try testing.expectEqual(f.faces, got.faces);
                    try testing.expectEqual(f.edges, got.edges);
                    try testing.expectEqual(f.vertices, got.vertices);
                    // One arrangement in every order, and since W1 one merge of the box's
                    // top pieces whatever the cycle's start: the areas agree to rounding
                    try testing.expectApproxEqAbs(f.area, got.area, W3_PLACED_CLOSE);
                } else first = got;
                if (placed_first) |f| {
                    try testing.expectApproxEqAbs(f.area, got.area, W3_ORDER_CLOSE);
                } else placed_first = got;
            }
        }
    }
}

/// The vertices of `sheet` within `MEETING_REACH_ZONES` of the line y = `y` in the
/// placement's frame, unplaced, by x.
fn meetingsAlong(sheet: *const Body, place: Placement, y: f64) !std.ArrayList(Vec2) {
    var out: std.ArrayList(Vec2) = .empty;
    errdefer out.deinit(talloc.allocator());
    for (sheet.vertices.items) |v| {
        if (v.point == .none) continue;
        const p = sheet.geometry.points.items[@backingInt(v.point)];
        const q = place.unmap(.{ p[0], p[1] });
        if (@abs(q[1] - y) <= MEETING_REACH_ZONES * tol.zone) try out.append(talloc.allocator(), q);
    }
    const ByX = struct {
        fn lessThan(_: void, a: Vec2, b: Vec2) bool {
            return a[0] < b[0];
        }
    };
    std.mem.sort(Vec2, out.items, {}, ByX.lessThan);
    return out;
}

test "sketch booleans: a box's top touching or crossing two welded discs meets their circle at one place in every frame, never at the vertex the circle's seam puts there (the touch's family of W3)" {
    // W3's union: two discs welded onto their mean circle and a box whose top lies 0.8
    // zones under the unit disc's bottom touch at the circle's lowest point, and 0.3 zones
    // under cross it 1e-3 either side. In place the touch was the overlay's, midway between
    // the line and the circle; turned a quarter, the discs' sheets have the vertex their
    // whole circle is split at (the seam, to +x of the centre) at that point, and the box
    // was cut at it, on the circle: 0.275 zones apart. Crossing, the seam's vertex lay
    // 0.05 zones off the box's top between the crossings, and the box was cut there too
    const z = tol.zone;
    talloc.begin();
    defer talloc.end();
    for (MEETING_BOX_UNDER) |under| {
        var first: ?std.ArrayList(Vec2) = null;
        defer if (first) |*f| f.deinit(talloc.allocator());
        for (PLACEMENTS) |place| {
            const box = [_]Vec2{ .{ -0.5, -2 }, .{ 0.5, -2 }, .{ 0.5, -1 - under * z }, .{ -0.5, -1 - under * z } };
            var sheets = [3]Body{ try disc(.{ 0, 0 }, 1, place), try disc(.{ 0, 0 }, 1 + W3_GROWTH * z, place), try placedSheet(&box, place) };
            defer for (&sheets) |*sheet| sheet.deinit();
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var made = try boolean.boolean(talloc.allocator(), &.{ &sheets[0], &sheets[1], &sheets[2] }, .@"union", .{}, &diag);
            defer made.deinit();
            var got = try meetingsAlong(&made, place, -1 - under * z);
            var kept = false;
            defer if (!kept) got.deinit(talloc.allocator());
            errdefer std.debug.print("box {d} zones under, placed {any}: {any} against {any}\n", .{ under, place, got.items, if (first) |f| f.items else got.items });
            if (first) |f| {
                try testing.expectEqual(f.items.len, got.items.len);
                for (f.items, got.items) |x, y| try testing.expect(vec.distance2(x, y) <= MEETING_CLOSE);
            } else {
                first = got;
                kept = true;
            }
        }
    }
}

test "sketch booleans: a corner within the zone of the welded discs' circle stays where it is in every frame, never welded with the vertex the circle's seam puts there (the touch's family of W3)" {
    // The corner of a diamond outside the two discs of W3 near the circle's point to +x:
    // in place there is the seam's vertex of each disc's sheet (their whole circles split
    // there, D7), and the corner was welded with it at their middle; turned a quarter the
    // corner lay by the circle with no vertex there and stayed, cutting the arc
    const z = tol.zone;
    talloc.begin();
    defer talloc.end();
    const mean = 1 + W3_GROWTH * z / 2;
    for (DIAMOND_OUT_ZONES) |out| {
        const corner = Vec2{ mean + out * z, 0 };
        for (PLACEMENTS) |place| {
            const diamond = [_]Vec2{ corner, .{ corner[0] + 1, -1 }, .{ corner[0] + 2, 0 }, .{ corner[0] + 1, 1 } };
            var sheets = [3]Body{ try disc(.{ 0, 0 }, 1, place), try disc(.{ 0, 0 }, 1 + W3_GROWTH * z, place), try placedSheet(&diamond, place) };
            defer for (&sheets) |*sheet| sheet.deinit();
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var made = try boolean.boolean(talloc.allocator(), &.{ &sheets[0], &sheets[1], &sheets[2] }, .@"union", .{}, &diag);
            defer made.deinit();
            var nearest = std.math.inf(f64);
            for (made.vertices.items) |v| {
                if (v.point == .none) continue;
                const p = made.geometry.points.items[@backingInt(v.point)];
                nearest = @min(nearest, vec.distance2(place.unmap(.{ p[0], p[1] }), corner));
            }
            errdefer std.debug.print("corner {d} zones out, placed {any}: the nearest vertex {e} from it\n", .{ out, place, nearest });
            try testing.expect(nearest <= MEETING_CLOSE);
        }
    }
}

test "sketch booleans: a circle the same as another to rounding counts once in their weld, near and far, mirrored and in every order: three discs, two of one radius to rounding, unite as the two (find ij's rule)" {
    // Circles welded as a set stand at the middle of their radii, the least and the
    // greatest, as points at their smallest circle's centre (`weld_set`, find ij): their
    // mean weighed the unit circle twice where an arc reached it by other arithmetic, a
    // radius one ulp off, and the welded circle stood a sixth of the way to the larger
    // disc's rim, not a quarter (`Overlay.weldCircles`)
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    const orders = [_][3]usize{ .{ 0, 1, 2 }, .{ 1, 0, 2 }, .{ 2, 0, 1 }, .{ 2, 1, 0 }, .{ 0, 2, 1 }, .{ 1, 2, 0 } };
    for (PLACEMENTS) |place| {
        var sheets = [3]Body{ try disc(.{ 0, 0 }, 1, place), try disc(.{ 0, 0 }, std.math.nextAfter(f64, 1, 2), place), try disc(.{ 0, 0 }, 1 + W3_GROWTH * z, place) };
        defer for (&sheets) |*sheet| sheet.deinit();
        const two = try booleanOutcome(&.{ &sheets[0], &sheets[2] }, .@"union");
        try testing.expect(two.made);
        for (orders) |order| {
            const got = try booleanOutcome(&.{ &sheets[order[0]], &sheets[order[1]], &sheets[order[2]] }, .@"union");
            errdefer std.debug.print("placed {any}, order {any}: {any} against {any}\n", .{ place, order, got, two });
            try testing.expect(got.made);
            try testing.expectApproxEqAbs(two.area, got.area, W3_COPY_CLOSE);
        }
    }
}

const LbPath = enum { polygon, difference };
/// A frame of the family, and where the polygon's corners start and which way they run
/// (a polygon's points listed from each corner, either way round, are one polygon).
const LbFrame = struct { turn: f64, mirrored: bool, far: bool, start: usize = 0, reversed: bool = false };

fn lbPlace(frame: LbFrame, p: Vec2) Vec2 {
    const x = if (frame.mirrored) -p[0] else p[0];
    const t: Vec2 = if (frame.turn == 0) .{ x, p[1] } else .{ @cos(frame.turn) * x - @sin(frame.turn) * p[1], @sin(frame.turn) * x + @cos(frame.turn) * p[1] };
    return if (frame.far) vec.add2(t, LB_FAR) else t;
}

/// The rectangle from `lo` to `hi` (across and along the strip; swapped to y and x where
/// the strip is across y), placed by `frame`.
fn lbPolygon(strip: LbStrip, lo: Vec2, hi: Vec2, frame: LbFrame, diag: *Diagnostics) !Body {
    const corners = [4]Vec2{ lo, .{ hi[0], lo[1] }, hi, .{ lo[0], hi[1] } };
    var placed: [4]Vec2 = undefined;
    for (&placed, 0..) |*q, i| {
        const c = corners[(if (frame.reversed) 4 - i else i + frame.start) % 4];
        q.* = lbPlace(frame, if (strip.across_y) .{ strip.corner[0] + c[1], strip.corner[1] + c[0] } else vec.add2(strip.corner, c));
    }
    return primitives.polygon(talloc.allocator(), tol, &placed, diag);
}

/// Find lb's `strip` `w` wide, placed by `frame`, by `path`: what it ended as, and the
/// made sheet's area.
fn lbOutcome(strip: LbStrip, w: f64, path: LbPath, frame: LbFrame) !struct { want: LbWant, area: f64 = 0 } {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const ended = switch (path) {
        .polygon => lbPolygon(strip, .{ 0, 0 }, .{ w, LB_LENGTH }, frame, &diag),
        .difference => ended: {
            // A unit square less a box over all of it but the strip
            var square = try lbPolygon(strip, .{ 0, 0 }, .{ 1, LB_LENGTH }, frame, &diag);
            defer square.deinit();
            var box = try lbPolygon(strip, .{ w, -0.5 }, .{ 2, LB_LENGTH + 0.5 }, frame, &diag);
            defer box.deinit();
            break :ended boolean.boolean(talloc.allocator(), &.{ &square, &box }, .difference, .{}, &diag);
        },
    };
    var made = ended catch |e| {
        if (e == error.OutOfMemory or e == error.NotValid) return e;
        return .{ .want = switch (diag.first().?.code) {
            .empty_input => .empty_input,
            .edge_too_short => .edge_too_short,
            .below_feature_size => .below_feature_size,
            .at_tolerance => .at_tolerance,
            else => |c| {
                std.debug.print("refused {s}\n", .{@tagName(c)});
                return error.TestUnexpectedResult;
            },
        } };
    };
    defer made.deinit();
    if (made.isEmpty()) return .{ .want = .made_empty };
    var report = try check.run(talloc.allocator(), &made, .global);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    try testing.expectEqual(null, try sheetRule(&made));
    return .{ .want = .made, .area = try areaOf(&made) };
}

test "sketch booleans and polygons: a strip at, under or past the minimum feature size ends alike however it lies, turned by any angle, mirrored and moved 3e5 out, drawn or left by a difference (find lb)" {
    // The verdict on a strip's width is one in every frame: refused under the minimum
    // feature size, `at_tolerance` at it to rounding, made past it. From the corner (1, 1)
    // the frames' roundings stay within D27's band at the strip's size, so every frame
    // ends as the table says; from the origin a short side's ends are of the strip's
    // width, the band there far under the nudge, so in place the strip ends as its clear
    // side says (`Code.outranks`: a clear refusal holds whatever a band reads), in every
    // turn and mirror alike, and 3e5 out, where the band holds both, alike again
    talloc.begin();
    defer talloc.end();
    var failed: usize = 0;
    for (LB_STRIPS, 0..) |strip, k| for (LB_CASES) |case| for ([_]LbPath{ .polygon, .difference }) |path| {
        const w = case.tolerances * tol.xsect + case.nudge;
        const want = if (path == .polygon) case.polygon else case.difference;
        const band = case.nudge != 0 or case.tolerances == 0.5 or case.tolerances == 1;
        const pinned = want != null;
        var first: [2]?LbWant = @splat(null);
        for ([_]bool{ false, true }) |far| for (LB_TURNS) |turn| for ([_]bool{ false, true }) |mirrored| for (0..if (path == .polygon) LB_LISTINGS else 1) |listing| {
            const frame: LbFrame = .{ .turn = turn, .mirrored = mirrored, .far = far, .start = listing % 4, .reversed = listing >= 4 };
            const got = try lbOutcome(strip, w, path, frame);
            if (got.want == .made) try testing.expectApproxEqAbs(w * LB_LENGTH, got.area, LB_AREA_CLOSE);
            // In place and far out, each frame as the first; from (1, 1) every frame as the
            // table, from the origin where no band reads
            const as_first = if (first[@intFromBool(far)]) |f| f == got.want else as_first: {
                first[@intFromBool(far)] = got.want;
                break :as_first true;
            };
            if (as_first and (!pinned or got.want == want.? or (k != 0 and band))) continue;
            std.debug.print("strip {any}, {d} tolerances nudged {e}, {s}, {any}: {s}, want {any}, the first {any}\n", .{ strip, case.tolerances, case.nudge, @tagName(path), frame, @tagName(got.want), want, first[@intFromBool(far)] });
            failed += 1;
        };
    };
    try testing.expectEqual(0, failed);
}

/// The refusal `diag` holds, as find lb's families tell it.
fn lbRefused(diag: *const Diagnostics) !LbWant {
    const f = diag.first().?;
    return switch (f.code) {
        .empty_input => .empty_input,
        .edge_too_short => .edge_too_short,
        .below_feature_size => .below_feature_size,
        .at_tolerance => if (f.entity.kind == .argument) .height_at_tolerance else .at_tolerance,
        .not_positive => .not_positive,
        else => |c| {
            std.debug.print("refused {s}\n", .{@tagName(c)});
            return error.TestUnexpectedResult;
        },
    };
}

/// The cap of find lb's arc families, of radius `r`, placed by `frame`.
fn lbCap(r: f64, frame: LbFrame, diag: *Diagnostics) !Body {
    const y = -r + @sqrt(r * r - 1);
    const a = lbPlace(frame, .{ 1, y });
    const b = lbPlace(frame, .{ -1, y });
    // A mirror turns a counter-clockwise arc clockwise
    const cap = [_]primitives.OutlineEdge{
        .{ .a = a, .b = b, .arc = .{ .c = lbPlace(frame, .{ 0, -r }), .r = r, .ccw = !frame.mirrored } },
        .{ .a = b, .b = a },
    };
    return primitives.outlines(talloc.allocator(), tol, &.{&cap}, diag);
}

/// The polygon of `points` placed by `frame`.
fn lbPlaced(points: []const Vec2, frame: LbFrame, diag: *Diagnostics) !Body {
    var placed: [4]Vec2 = undefined;
    for (points, placed[0..points.len]) |c, *q| q.* = lbPlace(frame, c);
    return primitives.polygon(talloc.allocator(), tol, placed[0..points.len], diag);
}

const LbArcScene = enum { box_over_top, tip_over_arc, facing_cap, cut_on_arc, arc_strip };

/// Find lb's arc family `scene` with the cap of radius `r` and the gap `h` (the strip's
/// width for `arc_strip`), placed by `frame`: how it ended.
fn lbArcOutcome(scene: LbArcScene, r: f64, h: f64, frame: LbFrame) !LbWant {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cap = try lbCap(r, frame, &diag);
    defer cap.deinit();
    var others: [2]Body = undefined;
    var count: usize = 0;
    defer for (others[0..count]) |*o| o.deinit();
    switch (scene) {
        .box_over_top => {
            others[0] = try lbPlaced(&.{ .{ -2, h }, .{ 2, h }, .{ 2, 1 }, .{ -2, 1 } }, frame, &diag);
            count = 1;
        },
        .tip_over_arc => {
            // `h` out along the arc's normal there
            const at = LB_ARC_AT;
            const y = -r + @sqrt(r * r - at * at);
            const tip: Vec2 = .{ at + h * at / r, y + h * (y + r) / r };
            others[0] = try lbPlaced(&.{ tip, .{ 0.7, 1 }, .{ 0.3, 1 } }, frame, &diag);
            count = 1;
        },
        .facing_cap => {
            // A cap of radius `LB_ARC_FACING` upside down, its bottom `h` over the top
            const f = LB_ARC_FACING;
            const y = h + f - @sqrt(f * f - 1);
            const a = lbPlace(frame, .{ -1, y });
            const b = lbPlace(frame, .{ 1, y });
            const facing = [_]primitives.OutlineEdge{
                .{ .a = a, .b = b, .arc = .{ .c = lbPlace(frame, .{ 0, h + f }), .r = f, .ccw = !frame.mirrored } },
                .{ .a = b, .b = a },
            };
            others[0] = try primitives.outlines(talloc.allocator(), tol, &.{&facing}, &diag);
            count = 1;
        },
        .cut_on_arc => {
            // A box whose bottom runs along the arc's tangent at x = 0.5, `h` over it, and
            // a box whose left side cuts the arc there: the cut vertex against the bottom
            const at = LB_ARC_AT;
            const y = -r + @sqrt(r * r - at * at);
            const slope = -at / @sqrt(r * r - at * at);
            const up = h * @sqrt(1 + slope * slope);
            others[0] = try lbPlaced(&.{ .{ at - 0.1, y + up - 0.1 * slope }, .{ at + 0.1, y + up + 0.1 * slope }, .{ at + 0.1, 0.8 }, .{ at - 0.1, 0.8 } }, frame, &diag);
            count = 1;
            others[1] = try lbPlaced(&.{ .{ at, -1 }, .{ 0.9, -1 }, .{ 0.9, 1 }, .{ at, 1 } }, frame, &diag);
            count = 2;
        },
        .arc_strip => {
            const x = LB_ARC_STRIP_AT;
            // The box that narrow is refused alike, its short sides read at its own size
            others[0] = lbPlaced(&.{ .{ x, -1 }, .{ x + h, -1 }, .{ x + h, 1 }, .{ x, 1 } }, frame, &diag) catch |e| {
                if (e == error.OutOfMemory or e == error.NotValid) return e;
                return lbRefused(&diag);
            };
            count = 1;
        },
    }
    var operands: [3]*const Body = undefined;
    operands[0] = &cap;
    for (others[0..count], operands[1 .. count + 1]) |*o, *q| q.* = o;
    const op: boolean.Op = if (scene == .arc_strip) .intersection else .@"union";
    var made = boolean.boolean(talloc.allocator(), operands[0 .. count + 1], op, .{}, &diag) catch |e| {
        if (e == error.OutOfMemory or e == error.NotValid) return e;
        return lbRefused(&diag);
    };
    defer made.deinit();
    var report = try check.run(talloc.allocator(), &made, .global);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    return .made;
}

/// The square `LB_HEIGHT_SQUARE` placed by `frame` and extruded `h` along z: how it ended.
fn lbHeightOutcome(h: f64, frame: LbFrame) !LbWant {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try lbPlaced(&LB_HEIGHT_SQUARE, frame, &diag);
    defer sheet.deinit();
    var made = sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, h }, .{}, &diag) catch |e| {
        if (e == error.OutOfMemory or e == error.NotValid) return e;
        return lbRefused(&diag);
    };
    made.deinit();
    return .made;
}

/// Find lb's reviews' frames: `LB_ARC_TURNS` turns, mirrored or not, in place and 3e5 out.
/// The frames where `outcome` (of `ctx` and the frame) ends otherwise than the first in place
/// or far out, or in place otherwise than `in_place`, each printed with `label`.
fn lbEveryFrame(label: []const u8, ctx: anytype, comptime outcome: anytype, in_place: LbWant) !usize {
    var failed: usize = 0;
    var first: [2]?LbWant = @splat(null);
    for ([_]bool{ false, true }) |far| for (0..LB_ARC_TURNS) |k| for ([_]bool{ false, true }) |mirrored| {
        const frame: LbFrame = .{ .turn = LB_ARC_STEP * @as(f64, @floatFromInt(k)), .mirrored = mirrored, .far = far };
        const got = try @call(.auto, outcome, ctx ++ .{frame});
        const slot = &first[@intFromBool(far)];
        const as_first = if (slot.*) |f| f == got else as_first: {
            slot.* = got;
            break :as_first true;
        };
        if (as_first and (far or got == in_place)) continue;
        std.debug.print("{s} {any}, {any}: {s}, want {s} in place, the first {any}\n", .{ label, ctx, frame, @tagName(got), @tagName(in_place), slot.* });
        failed += 1;
    };
    return failed;
}

test "sketch booleans: a shallow arc the minimum feature size and a nudge from a box's side, a triangle's tip, a facing arc or a third sheet's cut, or cut to a strip that wide, ends alike in every turn, mirrored or not, in place and 3e5 out (find lb's reviews)" {
    // Read at the overlay's points alone, the band fell under the rounding of the points
    // computed from a circle 1e4 away: a box over the cap's top made in 34 turns and
    // refused `below_feature_size` in 6, a vertex cut from the arc and a box's side against
    // a third box `at_tolerance` or `below_feature_size` by the turn; and the checker read
    // a strip's arc piece at its vertices' size, made or `edge_too_short` by the turn
    talloc.begin();
    defer talloc.end();
    var failed: usize = 0;
    for ([_]LbArcScene{ .box_over_top, .tip_over_arc, .facing_cap, .cut_on_arc, .arc_strip }) |scene| for (LB_ARC_RADII) |r| for (LB_ARC_CASES) |case| {
        if (scene == .facing_cap and r < 1e3) continue;
        const want = if (scene == .arc_strip) case.short else case.near;
        failed += try lbEveryFrame(@tagName(scene), .{ scene, r, tol.xsect + case.nudge }, lbArcOutcome, want);
    };
    try testing.expectEqual(0, failed);
}

test "sweeps: an extrusion's height the minimum feature size and a nudge is decided alike in every turn about z, mirrored or not, by its own rule at the checker's size (find lb's second review)" {
    // Read at the largest coordinate, which a turn grows by up to √2, a height 1.7e-14
    // short of the minimum was refused `not_positive` in 12 of 48 turns and at the
    // tolerance in the rest, and 1.7e-14 past it at the tolerance by the height's rule or
    // by the checker's
    talloc.begin();
    defer talloc.end();
    var failed: usize = 0;
    for (LB_HEIGHT_CASES) |case| failed += try lbEveryFrame("height", .{tol.xsect + case.nudge}, lbHeightOutcome, case.want);
    try testing.expectEqual(0, failed);
}

/// The arc from `a` to `b` bowing `s` to the left of its chord, a major one where that is past
/// half the chord.
fn bowed(a: Vec2, b: Vec2, s: f64) overlay.Arc {
    const half = vec.distance2(a, b) / 2;
    const r = (half * half + s * s) / (2 * @abs(s));
    const left = vec.scale2(vec.perp2(vec.sub2(b, a)), 1 / (2 * half));
    return .{ .c = vec.addScaled2(vec.lerp2(a, b, 0.5), left, s - std.math.copysign(r, s)), .r = r, .ccw = s < 0 };
}

/// Whether two curves from `a` to `b` are one to the zone, neither at the tolerance.
fn isOne(a: Vec2, b: Vec2, x: ?overlay.Arc, y: ?overlay.Arc) error{AtTolerance}!bool {
    return switch (overlay.oneToZone(a, b, x, y, tol.zone, 2 * vec.length2(a))) {
        .same => true,
        .apart => false,
        .at_tolerance => error.AtTolerance,
    };
}

test "overlay: two arcs over one chord are one by how far their bows differ, less than half a turn or more, whichever way they run (find oh)" {
    // One past the half had no bow and was apart from every other curve, so two caps of half a
    // turn were one curve or two by their ends' last digits
    for (BOWED_HALF_CHORDS) |half| for (0..BOWED_TURNS) |k| for ([_]f64{ 1, -1 }) |side| {
        const angle = 0.1 + std.math.tau * @as(f64, @floatFromInt(k)) / BOWED_TURNS;
        const a: Vec2 = .{ half * @cos(angle), half * @sin(angle) };
        const b: Vec2 = .{ -a[0], -a[1] };
        for (BOWED_PAST) |x| for (BOWED_PAST) |y| {
            errdefer std.debug.print("half the chord {d}, turn {d}, side {d}, {d} and {d} zones past it\n", .{ half, k, side, x, y });
            const one = half + x * tol.zone;
            const other = half + y * tol.zone;
            if (one <= 0 or other <= 0) continue;
            const arc = bowed(a, b, side * one);
            try testing.expectEqual(@abs(x - y) < 1, isOne(a, b, arc, bowed(a, b, side * other)));
            // Bowing the other way it is as far off as both bow, and from its chord as it bows
            try testing.expectEqual(one + other < tol.zone, isOne(a, b, arc, bowed(a, b, -side * other)));
            try testing.expectEqual(one < tol.zone, isOne(a, b, arc, null));
        };
    };
}

test "overlay: a bar with an arc of half a turn and a zone or two more at its end is one face, whichever side its circle's west extreme lies of the arc's end to a rounding (the test of circle splits)" {
    // The outer boundary's ray from its leftmost vertex met the arc's own piece past the
    // west extreme a rounding west of it, and nested the boundary in the sheet's one face:
    // refused, in the frame that puts the end there and in no other
    for (PAST_WEST_RADII) |r| for (PAST_WEST) |past| for (PAST_WEST_AT) |off| for ([_]bool{ false, true }) |mirrored| for (0..4) |quarter| {
        errdefer std.debug.print("radius {d}, {d} zones past, about {any}, mirrored {}, turned {d} quarters\n", .{ r, past, off, mirrored, quarter });
        const c = vec.scale2(off, tol.zone);
        const end = PI + past * tol.zone / r;
        const back = vec.scale2(.{ @cos(end / 2), @sin(end / 2) }, -2 * r);
        const a: Vec2 = .{ c[0] + r, c[1] };
        const b: Vec2 = .{ c[0] + r * @cos(end), c[1] + r * @sin(end) };
        const corners = [_]Vec2{ a, b, vec.add2(b, back), vec.add2(a, back) };
        const place = struct {
            fn of(p: Vec2, flip: bool, quarters: usize) Vec2 {
                var q: Vec2 = if (flip) .{ p[0], -p[1] } else p;
                for (0..quarters) |_| q = vec.perp2(q);
                return q;
            }
        }.of;
        var o = overlay.Overlay.init(testing.allocator, tol);
        defer o.deinit();
        _ = try o.addInput();
        for (corners, 0..) |p, i| {
            const arc: ?overlay.Arc = if (i == 0) .{ .c = place(c, mirrored, quarter), .r = r, .ccw = !mirrored } else null;
            try o.addEdge(.{ .a = place(p, mirrored, quarter), .b = place(corners[(i + 1) % corners.len], mirrored, quarter), .arc = arc });
        }
        try o.run();
        try testing.expectEqual(1, o.faces.items.len);
        try testing.expectEqual(@as(i32, if (mirrored) -1 else 1), o.windingOf(0, 0));
    };
}

/// A whole circle counter-clockwise about `c`, two arcs from the angle `from`.
fn circleArcs(c: Vec2, r: f64, from: f64) [2]overlay.InputEdge {
    const p: Vec2 = .{ c[0] + r * @cos(from), c[1] + r * @sin(from) };
    const q: Vec2 = .{ c[0] - r * @cos(from), c[1] - r * @sin(from) };
    const arc: overlay.Arc = .{ .c = c, .r = r, .ccw = true };
    return .{ .{ .a = p, .b = q, .arc = arc }, .{ .a = q, .b = p, .arc = arc } };
}

/// The smaller circle and the larger of `ROUND_RADII`' cases, touching in the direction `angle`.
fn touchingRound(r: f64, at: Vec2, angle: f64, apart: f64, more: f64) [2][2]overlay.InputEdge {
    const d = apart * tol.zone;
    return .{ circleArcs(at, r, 0.4), circleArcs(.{ at[0] - d * @cos(angle), at[1] - d * @sin(angle) }, r + d + more, 1.9) };
}

test "overlay: of two circles about one centre to the zone the larger is round the smaller wherever their rims touch to rounding, whichever comes first, alone and among many" {
    // The map has no vertex where such rims touch (`arcArc`), and a hole was nested by its ray's
    // crossings there, two rounded points: where the touch was west of the centres, the smaller
    // circle lay beside the larger in four cases of ten, the region between them wound the wrong
    // way. A fill's two faces lay over each other, and a difference was refused
    // `hole_outside_outer` in the frames with the touch in the west
    for (ROUND_RADII) |r| for (ROUND_AT) |at| for (ROUND_APART) |apart| for (ROUND_MORE) |more| for (0..ROUND_TURNS) |k| {
        const angle = 2 * PI * @as(f64, @floatFromInt(k)) / ROUND_TURNS;
        errdefer std.debug.print("radius {d} at {any}, {d} zones apart and {e}, touching at {d} of {d}\n", .{ r, at, apart, more, k, ROUND_TURNS });
        const two = touchingRound(r, at, angle, apart, more);
        for ([_]bool{ false, true }) |larger_first| for ([_]usize{ 0, ROUND_BESIDE }) |beside| {
            var o = overlay.Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            _ = try o.addInput();
            for (two[@intFromBool(larger_first)] ++ two[@intFromBool(!larger_first)]) |e| try o.addEdge(e);
            for (0..beside) |i| {
                const row = @as(f64, @floatFromInt(i)) - ROUND_BESIDE / 2.0;
                for ([_]f64{ -3 * r, 3 * r }) |x| for (circleArcs(.{ at[0] + x, at[1] + row * r / 8 }, r / 20, 0)) |e| try o.addEdge(e);
            }
            try o.run();
            try testing.expectEqual(2 + 2 * beside, o.faces.items.len);
            var inside: usize = 0;
            for (0..o.faces.items.len) |f| inside += @intFromBool(o.windingOf(@intCast(f), 0) == 2);
            try testing.expectEqual(@as(usize, 1), inside);
        };
    };
}

test "sketch booleans: a disc round a hole it touches to rounding, about one centre to the zone, is refused alike wherever they touch" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (ROUND_AT) |at| for (0..ROUND_TURNS) |k| {
        errdefer std.debug.print("at {any}, touching at {d} of {d}: {f}\n", .{ at, k, ROUND_TURNS, &diag });
        const r = ROUND_RADII[1];
        const two = touchingRound(r, at, 2 * PI * @as(f64, @floatFromInt(k)) / ROUND_TURNS, 0.99, 0);
        const round = circleArcs(at, 3 * r, 0);
        var ring = try boolean.evenOddEdges(talloc.allocator(), tol, &.{ &round, &two[0] }, &diag);
        defer ring.deinit();
        var larger = try boolean.evenOddEdges(talloc.allocator(), tol, &.{&two[1]}, &diag);
        defer larger.deinit();
        for (std.enums.values(boolean.Op)) |op| {
            var of = Diagnostics.init(talloc.allocator());
            defer of.deinit();
            try testing.expectError(error.Degenerate, boolean.boolean(talloc.allocator(), &.{ &ring, &larger }, op, .{}, &of));
            try testing.expectEqual(.below_feature_size, of.first().?.code);
        }
    };
}

test "even-odd fill: two circles about one centre whose points a circle is split at lie within the zone of each other are each split at their own" {
    // The point opposite a whole circle's seam was welded as a corner is: the second circle took
    // the first's, half a zone off its own line, and the fill was no valid sheet
    // (`vertex_off_curve`) where the touch lay aslant, and made elsewhere
    const r = ROUND_RADII[1];
    const s = 3 * r;
    for (ROUND_AT) |at| for (0..ROUND_TURNS) |k| for ([_]bool{ false, true }) |larger_first| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("at {any}, touching at {d} of {d}, the larger first {}: {f}\n", .{ at, k, ROUND_TURNS, larger_first, &diag });
        const two = touchingRound(r, at, 2 * PI * @as(f64, @floatFromInt(k)) / ROUND_TURNS, 0.55, 0);
        const corners = [4]Vec2{ .{ at[0] - s, at[1] - s }, .{ at[0] + s, at[1] - s }, .{ at[0] + s, at[1] + s }, .{ at[0] - s, at[1] + s } };
        var plate: [4]overlay.InputEdge = undefined;
        for (&plate, corners, 0..) |*e, p, i| e.* = .{ .a = p, .b = corners[(i + 1) % 4] };
        var made = try boolean.evenOddEdges(talloc.allocator(), tol, &.{ &plate, &two[@intFromBool(larger_first)], &two[@intFromBool(!larger_first)] }, &diag);
        defer made.deinit();
        try testing.expectEqual(@as(usize, 2), made.counts().faces);
        try testing.expectApproxEqAbs(4 * s * s, try areaOf(&made), 2 * 2 * PI * r * tol.zone);
        try overlap.check(talloc.allocator(), &made, &diag);
    };
}
