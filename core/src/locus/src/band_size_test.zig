//! The size D27's band is read at (finds lg, li and lj): a measure within rounding of its
//! tolerance is refused `at_tolerance`, the rounding taken at a size. That size is a length
//! from the origin (`canonical.magnitude`, `overlay.magnitude2`, `check.extentOf`; with
//! |c| + r for a circle, which its points are computed at; for a slice, the solid's farthest
//! point, `Section.farthest`), so a turn about the origin
//! keeps it. Read at the largest coordinate, which a turn changes by up to √2 in the plane
//! and √3 in space, a gap past its limit by between the least such band and the length's
//! was made in one frame and refused in another. Each scene puts one measure past its
//! limit by a share of the band at the length its site reads: every share up to 1, those a
//! turn moved the old band across among them, ends alike in every turn, mirrored or not, in
//! either order of its operands, in place and 3e5 out, and past 1 as its clear side does.

const std = @import("std");
const testing = std.testing;
const talloc = @import("test_alloc.zig");
const vec = @import("math/vec.zig");
const Affine = @import("math/mat.zig").Affine;
const Tolerance = @import("tolerance.zig").Tolerance;
const diagnostics = @import("diagnostics.zig");
const canonical = @import("geometry/canonical.zig");
const Body = @import("topology/body.zig").Body;
const Geometry = @import("geometry/arena.zig").Geometry;
const Interner = @import("spatial/intern.zig").Interner;
const primitives = @import("construct/primitives.zig");
const sweep = @import("construct/sweep.zig");
const hull = @import("construct/hull.zig");
const transform = @import("construct/transform.zig");
const pipeline = @import("boolean/pipeline.zig");
const section = @import("boolean/section.zig");
const boolean = @import("sketch/boolean.zig");
const offset = @import("sketch/offset.zig");
const sketch_hull = @import("sketch/hull.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;

const tol = Tolerance.fromZone(1e-5);
const TURNS = 40;
/// Where a scene lies far out, before its turn: in the plane, and in space.
const FAR2: Vec2 = .{ 3e5, -3e5 };
const FAR3: Vec3 = .{ 3e5, -3e5, 3e5 };
/// A disc about a point off the origin (`discSliced`), and its farthest point's length at its
/// top, 1 up.
const DISC_CENTRE: Vec2 = .{ 20, 0 };
const DISC_RADIUS: f64 = 19;
const DISC_SIZE: f64 = @sqrt(39.0 * 39.0 + 1);
/// The same of the disc's piece between (4.8, ±11.4) (`pieceSliced`).
const PIECE_SIZE: f64 = @sqrt(4.8 * 4.8 + 11.4 * 11.4 + 1);
/// A ring's tube (`ringSliced`), and how far a solid is spun about its own axis a turn, in
/// radians: no multiple of the frames' (`spunSliced`).
const TUBE_RADIUS: f64 = 5;
const SPIN: f64 = 0.31;
/// The radius of a circle far larger than the arc of it a sketch has (`tipOverCrest`).
const CREST_RADIUS: f64 = 1e4;
/// The turns a crest is sliced at in its sketch: none, a quarter one way (the circle's seam
/// on the crest) and the other, a hair past the first (the seam 2e-5, 1e-4 and 1e-3 beside the
/// crest, as high as it to rounding, and half a unit beside it), and one with no seam near.
const CREST_TURNS = [_]f64{ 0, -std.math.pi / 2.0, std.math.pi / 2.0, -std.math.pi / 2.0 + 2e-9, -std.math.pi / 2.0 - 1e-8, -std.math.pi / 2.0 + 1e-7, -std.math.pi / 2.0 + 5e-5, 0.3 };
/// How far under a crest it is sliced, in bands at its centre past the zone, and how that
/// ends: inside the band at the centre's length and at the circle's reach, twice it, alike.
const CREST_SHARES = [_]struct { share: f64, want: Ended }{
    .{ .share = -2.5, .want = "empty" },
    .{ .share = -0.6, .want = "at_tolerance" },
    .{ .share = 0.6, .want = "at_tolerance" },
    .{ .share = 2.5, .want = "made" },
};
/// Where the crest's arc ends on its near side, past the crest: on it, and 5e-5 and 5e-4 past
/// it, as high as it to rounding, a corner whose own height is read at the solid's size; and
/// short of it by 2e-4, the crest on no edge.
const CREST_CORNERS = [_]f64{ 0, 5e-5, 5e-4, -2e-4 };
/// How far past its limit each case's measure is, in bands at the length it is read at.
const SHARES = [_]f64{ -1.6, -1.15, -0.9, -0.7, -0.3, 0, 0.3, 0.7, 0.9, 1.15, 1.6 };

/// A frame: a turn (by `turn` steps), a mirror in x before it, 3e5 out before it, and the
/// operands' order.
const Frame = struct {
    turn: usize,
    mirrored: bool,
    far: bool,
    swapped: bool,

    /// The turn about z, the plane's; exactly none at 0.
    fn flat(self: Frame, p: Vec2) Vec2 {
        const at: Vec2 = .{ if (self.mirrored) -p[0] else p[0], p[1] };
        const q = if (self.far) vec.add2(at, FAR2) else at;
        if (self.turn == 0) return q;
        const a = 0.157 * @as(f64, @floatFromInt(self.turn));
        return .{ @cos(a) * q[0] - @sin(a) * q[1], @sin(a) * q[0] + @cos(a) * q[1] };
    }

    /// A general turn in space.
    fn space(self: Frame) Affine {
        const k: f64 = @floatFromInt(self.turn);
        const about = vec.normalized(.{ @sin(k * 1.3), @cos(k * 0.7), 0.5 + @sin(k * 2.1) }).?;
        return self.with(if (self.turn == 0) .identity else .rotate(about, 0.37 * k));
    }

    /// A turn about z, in space.
    fn level(self: Frame) Affine {
        return self.with(if (self.turn == 0) .identity else .rotate(vec.Z3, 0.157 * @as(f64, @floatFromInt(self.turn))));
    }

    fn with(self: Frame, turned: Affine) Affine {
        const moved: Affine = if (self.far) .translate(FAR3) else .identity;
        const mirror: Affine = if (self.mirrored) .mirror(vec.X3) else .identity;
        const placed = moved.compose(&mirror);
        return turned.compose(&placed);
    }
};

/// How a case ended: `made`, `empty`, or its refusal's code.
const Ended = []const u8;

fn endedOf(result: diagnostics.Error!Body, diag: *const Diagnostics) !Ended {
    var made = result catch |e| {
        if (e == error.OutOfMemory or e == error.NotValid) return e;
        return @tagName(diag.first().?.code);
    };
    defer made.deinit();
    return if (made.isEmpty()) "empty" else "made";
}

fn polygon(points: []const Vec2, frame: Frame, diag: *Diagnostics) !Body {
    var placed: [8]Vec2 = undefined;
    for (points, placed[0..points.len]) |p, *q| q.* = frame.flat(p);
    return primitives.polygon(talloc.allocator(), tol, placed[0..points.len], diag);
}

/// The disc about `c` of radius `r`, its halves' ends left and right of the centre.
fn disc(c: Vec2, r: f64, frame: Frame, diag: *Diagnostics) !Body {
    const a = frame.flat(.{ c[0] + r, c[1] });
    const b = frame.flat(.{ c[0] - r, c[1] });
    const arc = .{ .c = frame.flat(c), .r = r, .ccw = !frame.mirrored };
    const edges = [_]primitives.OutlineEdge{
        .{ .a = a, .b = b, .arc = .{ .c = arc.c, .r = arc.r, .ccw = arc.ccw } },
        .{ .a = b, .b = a, .arc = .{ .c = arc.c, .r = arc.r, .ccw = arc.ccw } },
    };
    return primitives.outlines(talloc.allocator(), tol, &.{&edges}, diag);
}

/// Two sheets' boolean, in the frame's order (a difference in its own).
fn sheets(a: *const Body, b: *const Body, op: boolean.Op, frame: Frame, diag: *Diagnostics) !Ended {
    const swapped = frame.swapped and op != .difference;
    return endedOf(boolean.boolean(talloc.allocator(), if (swapped) &.{ b, a } else &.{ a, b }, op, .{}, diag), diag);
}

/// The box from `lo` to `hi`, placed by `at`.
fn box(lo: Vec3, hi: Vec3, at: *const Affine, diag: *Diagnostics) !Body {
    const size = vec.sub(hi, lo);
    var made = try primitives.box(talloc.allocator(), tol, size[0], size[1], size[2], false, diag);
    defer made.deinit();
    const moved = Affine.translate(lo);
    const placed = at.compose(&moved);
    return transform.transform(talloc.allocator(), &made, &placed, .{}, diag);
}

/// The polygon `points` in (x, z) swept along y over [0, 1], placed by `at`.
fn prism(points: []const Vec2, at: *const Affine, diag: *Diagnostics) !Body {
    var sheet = try primitives.polygon(talloc.allocator(), tol, points, diag);
    defer sheet.deinit();
    var made = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 1 }, .{}, diag);
    defer made.deinit();
    // (x, y, z) to (x, 1 − z, y), exactly
    const stood: Affine = .fromRows(.{ 1, 0, 0, 0, 0, 0, -1, 1, 0, 1, 0, 0 });
    const placed = at.compose(&stood);
    return transform.transform(talloc.allocator(), &made, &placed, .{}, diag);
}

/// Two solids' union, in the frame's order.
fn solids(a: *const Body, b: *const Body, frame: Frame, diag: *Diagnostics) !Ended {
    return endedOf(pipeline.boolean(talloc.allocator(), if (frame.swapped) b else a, if (frame.swapped) a else b, .@"union", .{}, diag, null), diag);
}

/// A family's scene: the limit its measure is put at, the length its band is read at in
/// place (`size`), and how its case ends under, at and past the limit.
const Scene = struct {
    name: []const u8,
    limit: f64,
    size: f64,
    run: *const fn (h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended,
    /// How many bands wide its measure reads: a slot's, two reaches from its middle, two.
    bands: f64 = 1,
    /// Whether the operands have an order.
    pair: bool = true,
    space: bool = true,
    /// Whether it is also run 3e5 out.
    far: bool = true,
    under: Ended,
    past: Ended,
};

/// Two unit boxes `h` apart: every corner of one against the other's plane (the paves).
fn boxesApart(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    const at = frame.space();
    var a = try box(.{ 0, 0, 0 }, .{ 1, 1, 1 }, &at, diag);
    defer a.deinit();
    var b = try box(.{ 0, 0, 1 + h }, .{ 1, 1, 2 }, &at, diag);
    defer b.deinit();
    return solids(&a, &b, frame, diag);
}

/// An operand with a slot `h` wide (`pipeline.featureSize`), and a box away from it.
fn operandSlot(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    const at = frame.space();
    var a = try prism(&.{ .{ 0, 0 }, .{ 3, 0 }, .{ 3, 1 }, .{ 1 + h, 1 }, .{ 1 + h, 0.5 }, .{ 1, 0.5 }, .{ 1, 1 }, .{ 0, 1 } }, &at, diag);
    defer a.deinit();
    var b = try box(.{ 0, 0, 2 }, .{ 1, 1, 3 }, &at, diag);
    defer b.deinit();
    return solids(&a, &b, frame, diag);
}

/// A slot `h` wide left between a wall and a box set on its floor: near features of the
/// result alone (`overlap.refuseNear`).
fn resultSlot(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    const at = frame.space();
    var a = try prism(&.{ .{ 0, 0 }, .{ 3, 0 }, .{ 3, 1 }, .{ 1, 1 }, .{ 1, 2 }, .{ 0, 2 } }, &at, diag);
    defer a.deinit();
    var b = try box(.{ 1 + h, 0, 1 }, .{ 3, 1, 2 }, &at, diag);
    defer b.deinit();
    return solids(&a, &b, frame, diag);
}

/// The hull of a unit box and a point `h` over its top.
fn hullPoint(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    const at = frame.space();
    var points: [9]Vec3 = undefined;
    for (points[0..8], 0..) |*p, i| p.* = at.point(.{ @floatFromInt(i & 1), @floatFromInt((i >> 1) & 1), @floatFromInt(i >> 2) });
    points[8] = at.point(.{ 0.5, 0.5, 1 + h });
    return endedOf(hull.hull(talloc.allocator(), tol, &points, diag), diag);
}

/// The ring from 1 to 3 about y, 1 high, turned by `angle`.
fn ring(angle: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    var flat = try primitives.polygon(talloc.allocator(), tol, &.{ .{ 1, 0 }, .{ 3, 0 }, .{ 3, 1 }, .{ 1, 1 } }, diag);
    defer flat.deinit();
    return revolved(&flat, angle, frame, diag);
}

fn revolved(flat: *const Body, angle: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    const at = frame.space();
    var sheet = try transform.transform(talloc.allocator(), flat, &at, .{}, diag);
    defer sheet.deinit();
    // Mirrored, the axis turned round, so the profile stays on its side of it
    const axis = if (frame.mirrored) vec.neg(vec.Y3) else vec.Y3;
    const signed = if (frame.swapped) -angle else angle;
    return endedOf(sweep.revolve(talloc.allocator(), &sheet, at.point(vec.ZERO3), at.vector(axis), signed, .{}, diag), diag);
}

/// The ring's caps `h` apart at its inner rim (`sweep.Turn.of`; `swapped`, the other way
/// round).
fn ringGap(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    return ring(2 * std.math.asin(h / 2), frame, diag);
}

/// The ring turned `h` short of the full turn at its outer rim.
fn ringShort(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    return ring(2 * std.math.pi - h / 3, frame, diag);
}

/// A disc of radius 1 about 2 from the axis, its caps `h` apart at its nearest point.
fn discGap(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    var flat = try disc(.{ 2, 1 }, 1, .{ .turn = 0, .mirrored = false, .far = false, .swapped = false }, diag);
    defer flat.deinit();
    return revolved(&flat, 2 * std.math.asin(h / 2), frame, diag);
}

/// A wedge sliced where it is `h` wide.
fn wedgeSliced(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    const at = frame.level();
    var wedge = try prism(&.{ .{ 0, 0 }, .{ 1, 0 }, .{ 0.5, 1 } }, &at, diag);
    defer wedge.deinit();
    const height = 1 - h + if (frame.far) FAR3[2] else 0;
    return endedOf(section.slice(talloc.allocator(), &wedge, height, .{}, diag), diag);
}

/// A triangle's tip `h` over a unit square's top.
fn tipOverSide(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    var a = try polygon(&.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }, frame, diag);
    defer a.deinit();
    var b = try polygon(&.{ .{ 0.5, 1 + h }, .{ 0.7, 2 }, .{ 0.3, 2 } }, frame, diag);
    defer b.deinit();
    return sheets(&a, &b, .@"union", frame, diag);
}

/// A triangle's tip `h` over a disc.
fn tipOverDisc(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    var a = try disc(.{ 1, 1 }, 1, frame, diag);
    defer a.deinit();
    var b = try polygon(&.{ .{ 1, 2 + h }, .{ 1.2, 3 }, .{ 0.8, 3 } }, frame, diag);
    defer b.deinit();
    return sheets(&a, &b, .@"union", frame, diag);
}

/// A box's bottom `h` over a disc.
fn sideOverDisc(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    var a = try disc(.{ 1, 1 }, 1, frame, diag);
    defer a.deinit();
    var b = try polygon(&.{ .{ 0, 2 + h }, .{ 2, 2 + h }, .{ 2, 3 }, .{ 0, 3 } }, frame, diag);
    defer b.deinit();
    return sheets(&a, &b, .@"union", frame, diag);
}

/// Two discs `h` apart.
fn discsApart(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    var a = try disc(.{ 1, 1 }, 1, frame, diag);
    defer a.deinit();
    var b = try disc(.{ 1, 3 + h }, 1, frame, diag);
    defer b.deinit();
    return sheets(&a, &b, .@"union", frame, diag);
}

/// A box less a disc dipping `h` under its top: a lens that thick (`Overlay.lensSize`).
fn lens(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    var a = try polygon(&.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 0, 1 } }, frame, diag);
    defer a.deinit();
    var b = try disc(.{ 1, 2 - h }, 1, frame, diag);
    defer b.deinit();
    return sheets(&a, &b, .difference, frame, diag);
}

/// A corner turning so little that its offsets' ends, 1 out, lie `h` apart
/// (`offset.Band.corner`).
fn offsetCorner(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    const half = std.math.asin(h / 2);
    const d: Vec2 = vec.scale2(.{ -1, 1 }, std.math.sqrt1_2);
    const n: Vec2 = vec.scale2(.{ -1, -1 }, std.math.sqrt1_2);
    const v: Vec2 = .{ 7, 7 };
    const back = vec.addScaled2(vec.addScaled2(v, d, -5 * @cos(half)), n, 5 * @sin(half));
    const on = vec.addScaled2(vec.addScaled2(v, d, 5 * @cos(half)), n, 5 * @sin(half));
    var sheet = try polygon(&.{ back, v, on, .{ 3, 3 } }, frame, diag);
    defer sheet.deinit();
    return endedOf(offset.offset(talloc.allocator(), &sheet, 1, .round, 2, .{}, diag), diag);
}

/// The hull of a disc about (3, 3) and three points, the disc's arc between their tangents
/// bowing `h` off its chord (`sketch/hull.zig`'s `arcOrChord`).
fn hullArc(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    var a = try disc(.{ 3, 3 }, 1, frame, diag);
    defer a.deinit();
    const half = 2 * std.math.asin(@sqrt(h / 2));
    const s = @sin(half);
    const c = @cos(half);
    // From the tangent points at `half` either side of straight up, 4 along each tangent
    var b = try polygon(&.{ .{ 3 + s + 4 * c, 3 + c - 4 * s }, .{ 3 - s - 4 * c, 3 + c - 4 * s }, .{ 3, -2 } }, frame, diag);
    defer b.deinit();
    const swapped = frame.swapped;
    return endedOf(sketch_hull.hull(talloc.allocator(), if (swapped) &.{ &b, &a } else &.{ &a, &b }, .{}, diag), diag);
}

/// A disc of radius 19 about (20, 0) swept up 1, sliced `h` under its top: every point of
/// its rim alike high, its seams at ±x of its centre in every frame (`DISC_SIZE`).
fn discSliced(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    var flat = try disc(DISC_CENTRE, DISC_RADIUS, frame, diag);
    defer flat.deinit();
    return sweptSliced(&flat, h, diag);
}

/// A piece of that disc on the origin's side, between two corners, swept and sliced the
/// same: a seam vertex stands on its arc in the frames that put the disc's seam between the
/// corners, which are the farthest points in every one (`PIECE_SIZE`; the circle reaches 3
/// times as far).
fn pieceSliced(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    const c = frame.flat(DISC_CENTRE);
    const a = frame.flat(.{ DISC_CENTRE[0] - DISC_RADIUS * 0.8, DISC_RADIUS * 0.6 });
    const b = frame.flat(.{ DISC_CENTRE[0] - DISC_RADIUS * 0.8, -DISC_RADIUS * 0.6 });
    const edges = [_]primitives.OutlineEdge{
        .{ .a = a, .b = b, .arc = .{ .c = c, .r = DISC_RADIUS, .ccw = !frame.mirrored } },
        .{ .a = b, .b = a, .arc = null },
    };
    var flat = try primitives.outlines(talloc.allocator(), tol, &.{&edges}, diag);
    defer flat.deinit();
    return sweptSliced(&flat, h, diag);
}

fn sweptSliced(flat: *const Body, h: f64, diag: *Diagnostics) anyerror!Ended {
    var solid = try sweep.extrude(talloc.allocator(), flat, .{ 0, 0, 1 }, .{}, diag);
    defer solid.deinit();
    return endedOf(section.slice(talloc.allocator(), &solid, 1 - h, .{}, diag), diag);
}

/// A sphere of radius 19 about (20, 0, 0), spun about its own axis by the frame's turn as
/// it is turned about the origin, sliced `h` under its top: its seams' meridians at every
/// place round it, its farthest point on one of them or inside a face.
fn ballSliced(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    var made = try primitives.sphere(talloc.allocator(), tol, DISC_RADIUS, diag);
    defer made.deinit();
    return spunSliced(&made, DISC_RADIUS - h, frame, diag);
}

/// The same of a ring of radius 14, its tube's 5.
fn ringSliced(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    var made = try primitives.torus(talloc.allocator(), tol, DISC_RADIUS - TUBE_RADIUS, TUBE_RADIUS, diag);
    defer made.deinit();
    return spunSliced(&made, TUBE_RADIUS - h, frame, diag);
}

fn spunSliced(made: *const Body, height: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    const out: Affine = .translate(.{ DISC_CENTRE[0], DISC_CENTRE[1], 0 });
    const spin: Affine = if (frame.turn == 0) .identity else .rotate(vec.Z3, SPIN * @as(f64, @floatFromInt(frame.turn)));
    const spun = out.compose(&spin);
    const placed = frame.level().compose(&spun);
    var solid = try transform.transform(talloc.allocator(), made, &placed, .{}, diag);
    defer solid.deinit();
    return endedOf(section.slice(talloc.allocator(), &solid, height, .{}, diag), diag);
}

/// The region under an arc of radius 1e4 2 wide, its crest at the origin.
fn crest(frame: Frame, turn: f64, diag: *Diagnostics) !Body {
    return crestTo(1, frame, turn, diag);
}

/// The region under that arc from 1 before its crest to `past` after it.
fn crestTo(past: f64, frame: Frame, turn: f64, diag: *Diagnostics) !Body {
    const drop = 1 / (CREST_RADIUS + @sqrt(CREST_RADIUS * CREST_RADIUS - 1));
    const end = past * past / (CREST_RADIUS + @sqrt(CREST_RADIUS * CREST_RADIUS - past * past));
    var placed = [_]Vec2{ .{ past, -end }, .{ -1, -drop }, .{ 0, -1 }, .{ 0, -CREST_RADIUS } };
    for (&placed) |*p| {
        const at = frame.flat(p.*);
        p.* = if (turn == 0) at else .{ @cos(turn) * at[0] - @sin(turn) * at[1], @sin(turn) * at[0] + @cos(turn) * at[1] };
    }
    const edges = [_]primitives.OutlineEdge{
        .{ .a = placed[0], .b = placed[1], .arc = .{ .c = placed[3], .r = CREST_RADIUS, .ccw = !frame.mirrored } },
        .{ .a = placed[1], .b = placed[2], .arc = null },
        .{ .a = placed[2], .b = placed[0], .arc = null },
    };
    return primitives.outlines(talloc.allocator(), tol, &.{&edges}, diag);
}

/// A triangle's tip `h` over that crest: the arc's box and the tip lie within 1 of the origin, the tip read at the circle's reach
/// (`Overlay.onCircle`), which the search for its pair must allow for (`Overlay.cutPass`).
fn tipOverCrest(h: f64, frame: Frame, diag: *Diagnostics) anyerror!Ended {
    var a = try crest(frame, 0, diag);
    defer a.deinit();
    var b = try polygon(&.{ .{ 0, h }, .{ 0.2, 1 }, .{ -0.2, 1 } }, frame, diag);
    defer b.deinit();
    return sheets(&a, &b, .@"union", frame, diag);
}

const SOLID_SCENES = [_]Scene{
    .{ .name = "boxes apart", .limit = tol.xsect, .size = @sqrt(6.0), .run = boxesApart, .under = "made", .past = "made" },
    .{ .name = "an operand's slot", .limit = 2 * tol.xsect, .size = @sqrt(11.0), .run = operandSlot, .under = "below_feature_size", .past = "made" },
    .{ .name = "a result's slot", .limit = 2 * tol.xsect, .size = @sqrt(14.0), .bands = 2, .run = resultSlot, .under = "made", .past = "made" },
    .{ .name = "a point over a hull's face", .limit = tol.zone, .size = @sqrt(3.0), .run = hullPoint, .pair = false, .under = "made", .past = "made" },
};
const REVOLVE_SCENES = [_]Scene{
    .{ .name = "a ring's gap", .limit = tol.xsect, .size = 4, .run = ringGap, .under = "below_feature_size", .past = "made" },
    .{ .name = "a ring's shortfall", .limit = tol.zone, .size = 4, .run = ringShort, .under = "made", .past = "below_feature_size" },
    .{ .name = "a disc's gap", .limit = tol.xsect, .size = 4, .run = discGap, .under = "below_feature_size", .past = "made" },
};
const SKETCH_SCENES = [_]Scene{
    .{ .name = "a tip over a side", .limit = tol.zone, .size = @sqrt(2.0), .run = tipOverSide, .space = false, .under = "made", .past = "below_feature_size" },
    .{ .name = "a tip over a disc", .limit = tol.zone, .size = @sqrt(2.0) + 1, .run = tipOverDisc, .space = false, .under = "made", .past = "below_feature_size" },
    .{ .name = "a side over a disc", .limit = tol.zone, .size = @sqrt(8.0), .run = sideOverDisc, .space = false, .under = "made", .past = "below_feature_size" },
    .{ .name = "discs apart", .limit = tol.zone, .size = @sqrt(10.0) + 1, .run = discsApart, .space = false, .under = "made", .past = "below_feature_size" },
    .{ .name = "a lens", .limit = tol.zone, .size = @sqrt(5.0) + 1, .run = lens, .pair = false, .space = false, .under = "made", .past = "below_feature_size" },
    .{ .name = "an offset's corner", .limit = tol.zone, .size = @sqrt(98.0) + 1, .run = offsetCorner, .pair = false, .space = false, .under = "made", .past = "edge_too_short" },
    .{ .name = "a hull's arc", .limit = tol.zone, .size = @sqrt(18.0) + 1, .run = hullArc, .space = false, .under = "made", .past = "made" },
    .{ .name = "a disc's slice", .limit = tol.zone, .size = DISC_SIZE, .space = false, .run = discSliced, .pair = false, .under = "empty", .past = "made" },
    .{ .name = "a disc's piece's slice", .limit = tol.zone, .size = PIECE_SIZE, .space = false, .run = pieceSliced, .pair = false, .under = "empty", .past = "made" },
    .{ .name = "a ball's slice", .limit = tol.zone, .size = DISC_CENTRE[0] + DISC_RADIUS, .far = false, .run = ballSliced, .pair = false, .under = "empty", .past = "made" },
    .{ .name = "a ring's slice", .limit = tol.zone, .size = DISC_CENTRE[0] + DISC_RADIUS, .far = false, .run = ringSliced, .pair = false, .under = "empty", .past = "made" },
    .{ .name = "a tip over a far circle's crest", .limit = tol.zone, .size = 2 * CREST_RADIUS, .far = false, .run = tipOverCrest, .space = false, .under = "made", .past = "below_feature_size" },
    .{ .name = "a wedge's slice", .limit = tol.zone, .size = 1.5, .run = wedgeSliced, .pair = false, .under = "empty", .past = "edge_too_short" },
};

fn everyFrame(scenes: []const Scene) !void {
    talloc.begin();
    defer talloc.end();
    var failed: usize = 0;
    for (scenes) |scene| for ([_]bool{ false, true }) |far| for (SHARES) |share| {
        if (far and !scene.far) continue;
        const size = if (!far) scene.size else if (scene.space) vec.length(FAR3) else vec.length2(FAR2);
        const h = scene.limit + share * scene.bands * canonical.roundingAt(size);
        const want = if (share < -1) scene.under else if (share > 1) scene.past else "at_tolerance";
        var counts: [8]struct { ended: Ended, n: usize } = undefined;
        var kinds: usize = 0;
        for (0..TURNS) |turn| for ([_]bool{ false, true }) |mirrored| for ([_]bool{ false, true }) |swapped| {
            if (swapped and !scene.pair) continue;
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            const ended = try scene.run(h, .{ .turn = turn, .mirrored = mirrored, .far = far, .swapped = swapped }, &diag);
            for (counts[0..kinds]) |*c| {
                if (std.mem.eql(u8, c.ended, ended)) {
                    c.n += 1;
                    break;
                }
            } else {
                counts[kinds] = .{ .ended = ended, .n = 1 };
                kinds += 1;
            }
        };
        if (kinds == 1 and std.mem.eql(u8, counts[0].ended, want)) continue;
        failed += 1;
        std.debug.print("{s}, {s}, {d} bands past: want {s}, got", .{ scene.name, if (far) "3e5 out" else "in place", share, want });
        for (counts[0..kinds]) |c| std.debug.print(" {s} {d}", .{ c.ended, c.n });
        std.debug.print("\n", .{});
    };
    try testing.expectEqual(0, failed);
}

test "band size: solids a tolerance apart to rounding end alike in every turn in space, mirrored, either way round, in place and 3e5 out (find lg)" {
    try everyFrame(&SOLID_SCENES);
}

test "band size: a revolve whose caps or shortfall lie at a tolerance to rounding ends alike in every turn in space, mirrored, either way round, in place and 3e5 out (find li)" {
    try everyFrame(&REVOLVE_SCENES);
}

test "band size: sketches, offsets, hulls and sections a tolerance apart to rounding end alike in every turn, mirrored, either way round, in place and 3e5 out (find lj)" {
    try everyFrame(&SKETCH_SCENES);
}

test "band size: a slice reads a crown at its circle's size whether a seam vertex stands on it or beside it or none does" {
    // The region under a crest lying on its side, swept, stood up, and sliced under the crest
    // by the zone and a share of the band at the circle's centre, 1e4 off. Turned a quarter in
    // its sketch the arc's seam falls on the crest, a vertex; turned a hair more, beside it; in
    // the other frames the crest is a turn of the arc. Read at the solid's own size where a
    // vertex and at the circle's where a turn, the slice was made in the first and refused in
    // the others. From under the plane and over it, the crest its highest point or its lowest:
    // a crest the zone past the plane decides nothing and is empty, not refused, with a
    // seam on it as without
    talloc.begin();
    defer talloc.end();
    const still: Frame = .{ .turn = 0, .mirrored = false, .far = false, .swapped = false };
    for (CREST_SHARES) |case| for (CREST_TURNS) |turn| for ([_]f64{ 1, -1 }) |up| for ([_]bool{ false, true }) |past| {
        errdefer std.debug.print("{d} bands past, turned {d}, up {d}, the plane past the crest {}\n", .{ case.share, turn, up, past });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var flat = try crest(still, turn, &diag);
        defer flat.deinit();
        var swept = try sweep.extrude(talloc.allocator(), &flat, .{ 0, 0, 1 }, .{}, &diag);
        defer swept.deinit();
        const stood: Affine = .fromRows(.{ 1, 0, 0, 0, 0, 0, -1, 0, 0, 1, 0, 0 });
        const back: Affine = .rotate(vec.Z3, -turn);
        var placed = stood.compose(&back);
        if (up < 0) placed = Affine.mirror(vec.Z3).compose(&placed);
        var solid = try transform.transform(talloc.allocator(), &swept, &placed, .{}, &diag);
        defer solid.deinit();
        const h = tol.zone + case.share * canonical.roundingAt(CREST_RADIUS);
        const want = if (past) "empty" else case.want;
        try testing.expectEqualStrings(want, try endedOf(section.slice(talloc.allocator(), &solid, if (past) up * h else -up * h, .{}, &diag), &diag));
    };
}

test "band size: a crest a corner stands beside, as high as it to rounding, is on the corner's side whether a seam is on the crest or not (find lr's review)" {
    // The region under half the crest's arc, its near corner on the crest, just past it or just
    // short of it. The corner's height is read at the solid's own size, so it is decided where
    // the crest, read at its circle's, is not, and the crest is on its side (`cornerSide`).
    // Asked by an arc's turn alone, the slice was made with no seam near and refused with one on
    // the crest or 2e-5 beside it, and refused beside a crest the arc stopped short of. The
    // plane over the zone past a highest or lowest crest gives nothing. A lowest crest within the
    // zone is left out: the strip between a seam and the corner lies in the plane, a sliver of
    // the section with a seam there and none without
    talloc.begin();
    defer talloc.end();
    const still: Frame = .{ .turn = 0, .mirrored = false, .far = false, .swapped = false };
    const stood: Affine = .fromRows(.{ 1, 0, 0, 0, 0, 0, -1, 0, 0, 1, 0, 0 });
    for (CREST_CORNERS) |corner| for (CREST_TURNS) |turn| for ([_]bool{ false, true }) |mirrored| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var flat = try crestTo(corner, still, turn, &diag);
        defer flat.deinit();
        var swept = try sweep.extrude(talloc.allocator(), &flat, .{ 0, 0, 1 }, .{}, &diag);
        defer swept.deinit();
        const back: Affine = .rotate(vec.Z3, -turn);
        const upright = stood.compose(&back);
        for ([_]f64{ 1, -1 }) |up| {
            var placed = if (up < 0) Affine.mirror(vec.Z3).compose(&upright) else upright;
            if (mirrored) placed = Affine.mirror(vec.X3).compose(&placed);
            var solid = try transform.transform(talloc.allocator(), &swept, &placed, .{}, &diag);
            defer solid.deinit();
            for ([_]f64{ -0.6, 0.6 }) |share| for ([_]bool{ false, true }) |past| {
                errdefer std.debug.print("corner {e} past the crest, {d} bands past the zone, turned {d}, up {d}, mirrored {}, the plane past the crest {}\n", .{ corner, share, turn, up, mirrored, past });
                if (share < 0 and up < 0) continue;
                const h = tol.zone + share * canonical.roundingAt(CREST_RADIUS);
                const want = if (past or share < 0) "empty" else "made";
                try testing.expectEqualStrings(want, try endedOf(section.slice(talloc.allocator(), &solid, if (past) up * h else -up * h, .{}, &diag), &diag));
            };
        }
    };
}

test "band size: the interner finds a point at the tolerance as far out as the scale guard lets one lie, past the largest band (find lg)" {
    // At a corner of the guard's box a point is √3 times its coordinates from the origin,
    // and its band as much wider than the largest coordinate's: a point the zone and 1.5
    // largest bands from the one kept is at the tolerance, and the search must reach it
    const allocator = talloc.allocator();
    const most = 0.99 * tol.zone / diagnostics.SCALE_GUARD;
    const at: Vec3 = .{ most, -most, most };
    const band = canonical.largestBand(tol);
    try testing.expect(canonical.magnitude(&.{at}) > 1.7 * canonical.largestCoordinate(&.{at}));
    try testing.expect(canonical.widestBand(tol) >= canonical.roundingAt(canonical.magnitude(&.{at})));
    var g: Geometry = .{};
    defer g.deinit(allocator);
    var interner = Interner.init(tol);
    defer interner.deinit(allocator);
    _ = try interner.point(allocator, &g, at);
    const near: Vec3 = .{ at[0], at[1] + tol.zone + 1.5 * band, at[2] };
    try testing.expectError(error.AtTolerance, interner.point(allocator, &g, near));
    const past: Vec3 = .{ at[0], at[1] + tol.zone + 2 * band, at[2] };
    _ = try interner.point(allocator, &g, past);
    try testing.expectEqual(2, g.points.items.len);
}
