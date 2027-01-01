//! Booleans of boxes whose answers are known: overlapping at a corner, sharing a plane,
//! a hole cut through, a void left inside, apart, touching along a face and along an edge,
//! identical; the volume identities of booleans; empty operands; a curved operand refused.
//! Every result passes the checker to level 2 and the overlap rules (query/overlap.zig),
//! the oracle the solid overlap rules were written first to be.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const check = @import("../topology/check.zig");
const primitives = @import("../construct/primitives.zig");
const transform = @import("../construct/transform.zig");
const sweep = @import("../construct/sweep.zig");
const mat = @import("../math/mat.zig");
const mass = @import("../measure/mass.zig");
const overlap = @import("../query/overlap.zig");
const pipeline = @import("pipeline.zig");
const step_corpus = @import("step_corpus.zig");
const types = @import("../topology/types.zig");
const traverse = @import("../topology/traverse.zig");
const planar_faces = @import("../intersect/planar_faces.zig");
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Op = pipeline.Op;

const tol = Tolerance.fromZone(1e-5);
const CLOSE = 1e-9;
/// Find ug's pyramids' sides, about the 64 faces or edges the paves once kept near a vertex,
/// and the boxes they are joined to: clear of it, over its apex, its corner on the axis under
/// the apex (in every side's box), and through a few of its sides.
const CROWD_SIDES = [_]usize{ 20, 62, 63, 64, 65, 200 };
const CROWD_BOXES = [_]struct { lo: Vec3, hi: Vec3 }{
    .{ .lo = .{ 5, 5, 5 }, .hi = .{ 6, 6, 6 } },
    .{ .lo = .{ -0.3, -0.2, 0.8 }, .hi = .{ 0.4, 0.3, 1.5 } },
    .{ .lo = .{ 0, 0, 0.8 }, .hi = .{ 0.01, 0.01, 0.9 } },
    .{ .lo = .{ 0.31, -0.13, -0.5 }, .hi = .{ 0.63, 0.17, 1.5 } },
};
/// Audit C6's frames (`c6Half`): sides of a few millimetres, where the cross products of
/// coordinates 3e5 out round to more than the top's area; in place, 3e5 out and a fuzzer's
/// shift; unmirrored and mirrored in each axis plane; unturned and turned about z.
const C6_SIDES = [_]f64{ 3e-3, 1e-3 };
const C6_WALLS: f64 = 8;
const C6_PLACES = [_]Vec3{ .{ 0, 0, 0 }, .{ 3e5, 3e5, 0 }, .{ 1e5, -2e5, 3e5 } };
const C6_MIRRORS = [_]Vec3{ .{ 0, 0, 0 }, vec.X3, vec.Y3, vec.Z3 };
const C6_TURNS = [_]f64{ 0, 0.3 };
/// Probe G1b of the audit of 2026-12-06: a plate this large, and where on its top a 1 mm box
/// is cut from it (the top face's plane has its frame's origin at the plate's corner).
const G1B_PLATE: f64 = 1e6;
const G1B_SIDE: f64 = 1e-3;
const G1B_AT = [_]Vec3{ .{ 610000.123, 830000.456, 1 }, .{ 123456.789, 987654.321, 1 }, .{ 300000, 300000, 1 } };
/// Find dr's solids (the solids oracle's moved results on 05c27278), as the fuzzer placed
/// them at a zone of 1e-5 (`fuzzPlaced`: size, lower corner, turn about z, nudge): a plate,
/// and a block turned 1e-6 whose side leaves a fin of the plate; the block's nudges along x
/// (the find's, a fin 2e-5 across to a few roundings, 1e-10 thicker, and 5e-6 and 1e-5
/// thicker) and whether the difference moved far is refused; and the find's move far.
/// Find kq's family (`kqOperands`): the tilted box's turns about the fuzzer's grid middle,
/// either way and half as far, their axes, and the mirrors of the whole chain (none, in
/// x = 0, in z = 0).
const KQ_TURNS = [_]f64{ 1e-6, -1e-6, 5e-7 };
const KQ_AXES = [_]Vec3{ vec.X3, vec.Y3 };
const KQ_MIRRORS = [_]Vec3{ .{ 0, 0, 0 }, vec.X3, vec.Z3 };
const DR_PLATE = .{ .size = Vec3{ 50, 50, 1 }, .lo = Vec3{ 52, 52, 2 }, .nudge = Vec3{ -1e-5, -5e-6, -1e-5 } };
const DR_BLOCK = .{ .size = Vec3{ 50, 50, 3 }, .lo = Vec3{ 52, 2, 1 }, .turn = 1e-6, .nudge = Vec3{ 0, -5e-6, -2e-3 } };
const DR_FINS = [_]struct { nudge: f64, refused: bool, by_transform: bool = false }{
    .{ .nudge = 1.999999855049282e-5, .refused = true },
    .{ .nudge = 1.99999e-5, .refused = true, .by_transform = true },
    .{ .nudge = 1.5e-5, .refused = false },
    .{ .nudge = 1e-5, .refused = false },
};
const DR_AXIS = Vec3{ 1, 2, 3 };
const DR_TURN: f64 = 0.014142253477512098;
const DR_SHIFT = Vec3{ 1e5, -2e5, 3e5 };
/// Finds dt and dy (the solids oracle's moved results on 9015ab26), as the fuzzer placed
/// them (`fuzzPlaced`): two boxes joined, a face of one the intersection tolerance from a
/// face of the other to a few roundings in place; each with the find's nudge of the second
/// box across the gap and nudges into it and out of it, and the find's move far.
const MovedFind = struct {
    first: struct { size: Vec3, lo: Vec3, move: Vec3, nudge: Vec3 },
    second: struct { size: Vec3, lo: Vec3, axis: Vec3, turn: f64, move: Vec3, nudge: Vec3 },
    /// Which coordinate of the second box's nudge crosses the gap.
    across: usize,
    /// That coordinate's values: the find's first, then within the tolerance (touching, where
    /// a vertex within it of a face is refused below the feature size) and beyond it.
    nudges: [3]f64,
    axis: Vec3,
    turn: f64,
};
const MOVED_FINDS = [_]MovedFind{
    // dt: the first box's bottom over the second's top, turned 1e-9 about y
    .{
        .first = .{ .size = .{ 2, 3, 2 }, .lo = .{ 2, 1, 1 }, .move = .{ 0, 0, 0 }, .nudge = .{ -2e-5, -1.9999999943156583e-5, 0 } },
        .second = .{ .size = .{ 4, 2, 1 }, .lo = .{ 0, 2, 0 }, .axis = .{ 0, 1, 0 }, .turn = 1e-9, .move = .{ 0, 1, 0 }, .nudge = .{ 2e-3, 0, -1.9999999857891456e-5 } },
        .across = 2,
        .nudges = .{ -1.9999999857891456e-5, -1.5e-5, -3e-5 },
        .axis = .{ 1, 0, 0 },
        .turn = 0.014142253477512098,
    },
    // dy: the second box beside the first along y
    .{
        .first = .{ .size = .{ 2, 2, 3 }, .lo = .{ 2, 2, 1 }, .move = .{ 0, -1, 0 }, .nudge = .{ 1.9999999943156583e-5, 0, -2e-3 } },
        .second = .{ .size = .{ 3, 1, 1 }, .lo = .{ 1, 3, 2 }, .axis = .{ 0, 0, 1 }, .turn = 0, .move = .{ 0, 0, 0 }, .nudge = .{ 5e-6, 2.000000011368684e-5, 2e-3 } },
        .across = 1,
        .nudges = .{ 2.000000011368684e-5, 0, 3e-5 },
        .axis = .{ 0, 0, 1 },
        .turn = 0.014142253476507214,
    },
};

/// Find dx (the solids fuzzer on 9015ab26), as the fuzzer placed it (`fuzzPlaced`): a box
/// whose right face is the intersection tolerance from a second box's left face to a few
/// roundings in place, its bottom a zone over the second's top; the first box's nudges
/// along x (the find's, then the tolerance exactly, 1e-10 within it and 1e-10 beyond it).
const DX_FIRST = .{ .size = Vec3{ 1, 3, 2 }, .lo = Vec3{ 0, 0, 1 }, .move = Vec3{ 0, 0, 1 }, .nudge = Vec3{ -1.9999999943156583e-5, -1e-5, 0 } };
const DX_SECOND = .{ .size = Vec3{ 4, 3, 2 }, .lo = Vec3{ 0, 1, 0 }, .move = Vec3{ 1, 0, 0 }, .nudge = Vec3{ 0, 0, -1e-5 } };
const DX_NUDGES = [_]f64{ -1.9999999943156583e-5, -2e-5, -1.99999e-5, -2.00001e-5 };

/// Find dw's rule (the solids oracle's mirrored replay on 9015ab26): a small box and a large
/// one side by side, the large one's top `DW_STEP` higher, within the tolerance, so their
/// tops are one plane (the large top's, moving the least, D28) and the run of top edges
/// along a side is joined into one edge (`simplify.hold`), of either box's line.
const DW_SMALL = .{ .lo = Vec3{ 0, 0, 0 }, .hi = Vec3{ 1, 1, 1 } };
const DW_LARGE = .{ .lo = Vec3{ 1, 0, 0 }, .hi = Vec3{ 5, 1, 1 } };
const DW_STEP: f64 = 1e-5;
/// The larger zone of the tests of an empty operand at another tolerance, and how thick a
/// plate is that is valid at the file's zone and too thin for it (its shortest edge under
/// twice that zone).
const EMPTY_COARSE = Tolerance.fromZone(1e-4);
const EMPTY_THIN: f64 = 1.5e-4;

/// A box from `lo` to `hi`.
pub fn box(lo: Vec3, hi: Vec3) !Body {
    return boxAt(tol, lo, hi);
}

/// A box from `lo` to `hi` at the tolerance `t`.
pub fn boxAt(t: Tolerance, lo: Vec3, hi: Vec3) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var unit = try primitives.box(talloc.allocator(), t, hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2], false, &diag);
    defer unit.deinit();
    return transform.transform(talloc.allocator(), &unit, &mat.Affine.translate(lo), .{}, &diag);
}

/// A solid from triangles over `points`, each counter-clockwise seen from outside
/// (`primitives.polyhedron`).
pub fn polyhedron(points: []const Vec3, triangles: []const [3]u32) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return primitives.polyhedron(talloc.allocator(), tol, points, triangles, &diag);
}

/// A tetrahedron on `apex` and three other corners, wound outward.
pub fn tetrahedron(apex: Vec3, p: Vec3, q: Vec3, r: Vec3) !Body {
    // Outward: the base seen from the apex runs clockwise
    const n = vec.cross(vec.sub(q, p), vec.sub(r, p));
    const flip = vec.dot(n, vec.sub(apex, p)) > 0;
    const base: [3]u32 = if (flip) .{ 1, 3, 2 } else .{ 1, 2, 3 };
    return polyhedron(&.{ apex, p, q, r }, &.{ base, .{ 0, base[1], base[0] }, .{ 0, base[2], base[1] }, .{ 0, base[0], base[2] } });
}

/// Two boxes touching along the line x = y = 1, z 0..2, at `zone`, united: one body of two
/// solids.
pub fn touchingPair(zone: f64) !Body {
    var left = try boxAt(Tolerance.fromZone(zone), .{ 0, 0, 0 }, .{ 1, 1, 2 });
    defer left.deinit();
    var right = try boxAt(Tolerance.fromZone(zone), .{ 1, 1, 0 }, .{ 2, 2, 2 });
    defer right.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return pipeline.boolean(talloc.allocator(), &left, &right, .@"union", .{}, &diag, null);
}

/// `a op b`, checked: every rule of the checker and the overlap rules pass it, and its
/// report fits it.
pub fn sound(a: *const Body, b: *const Body, op: Op) !Body {
    var r = pipeline.Report.init(talloc.allocator());
    defer r.deinit();
    return soundReported(a, b, op, &r);
}

/// `sound`, its report in `r`.
pub fn soundReported(a: *const Body, b: *const Body, op: Op, r: *pipeline.Report) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var result = pipeline.boolean(talloc.allocator(), a, b, op, .{}, &diag, r) catch |e| {
        std.debug.print("boolean {s}: {f}\n", .{ @tagName(op), diag });
        return e;
    };
    errdefer result.deinit();
    try expectReportFits(r, a, b, &result, op);
    var report = try check.run(talloc.allocator(), &result, .global);
    defer report.deinit(talloc.allocator());
    if (report.first()) |f| {
        std.debug.print("boolean {s}, the checker: {f}\n", .{ @tagName(op), f });
        return error.TestUnexpectedResult;
    }
    overlap.check(talloc.allocator(), &result, .{}, &diag) catch |e| {
        std.debug.print("boolean {s}, the overlap rules: {f}\n", .{ @tagName(op), diag });
        return e;
    };
    var what_buf: [64]u8 = undefined;
    try step_corpus.add(&result, std.fmt.bufPrint(&what_buf, "{s} of {d} and {d} faces", .{ @tagName(op), a.counts().faces, b.counts().faces }) catch "a boolean", r.max_gap, r.shift);
    return result;
}

/// The report of a boolean that succeeded: its operation, no refusal's stage, every face
/// of the result made from some input face, every entry naming live faces, an input face
/// preserved in one result face alone, and a reversed face only from the second operand of
/// a difference.
pub fn expectReportFits(r: *const pipeline.Report, a: *const Body, b: *const Body, result: *const Body, op: Op) !void {
    try testing.expectEqual(op, r.op);
    try testing.expectEqual(@as(?pipeline.Stage, null), r.failed_in);
    const covered = try talloc.allocator().alloc(bool, result.faces.items.len);
    defer talloc.allocator().free(covered);
    @memset(covered, false);
    for (r.faces.items) |m| {
        const input = if (m.operand == 0) a else b;
        try testing.expect(m.input < input.faces.items.len and !input.faces.items[m.input].flags.tombstone);
        try testing.expect(m.result < result.faces.items.len and !result.faces.items[m.result].flags.tombstone);
        covered[m.result] = true;
        if (m.reversed) try testing.expect(op == .difference and m.operand == 1);
        if (m.role == .preserved) {
            var results: usize = 0;
            for (r.faces.items) |n| results += @intFromBool(n.operand == m.operand and n.input == m.input);
            try testing.expectEqual(@as(usize, 1), results);
        }
    }
    for (result.faces.items, covered) |f, c| if (!f.flags.tombstone) try testing.expect(c);
}

pub fn volume(body: *const Body) !f64 {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return (try mass.mass(body, .{}, &diag)).volume;
}

/// The result's volume, faces and shells.
pub fn expectShape(body: *const Body, want_volume: f64, faces: usize, shells: usize) !void {
    try testing.expectApproxEqAbs(want_volume, try volume(body), CLOSE);
    const counts = body.counts();
    try testing.expectEqual(faces, counts.faces);
    try testing.expectEqual(shells, counts.shells);
}

/// The volume identities: V(A ∪ B) + V(A ∩ B) = V(A) + V(B), V(A − B) = V(A) − V(A ∩ B).
pub fn expectIdentities(a: *const Body, b: *const Body) !void {
    var u = try sound(a, b, .@"union");
    defer u.deinit();
    var i = try sound(a, b, .intersection);
    defer i.deinit();
    var d = try sound(a, b, .difference);
    defer d.deinit();
    const va = try volume(a);
    const vb = try volume(b);
    const vi = try volume(&i);
    try testing.expectApproxEqAbs(va + vb, try volume(&u) + vi, CLOSE);
    try testing.expectApproxEqAbs(va - vi, try volume(&d), CLOSE);
}

/// The volume identities as the solids fuzzer holds them where the operands have faces or
/// features within the intersection tolerance of each other: to the slab the tolerance may
/// count either way (its thickness times the smaller operand's area) and what each
/// result's faces moved onto their coplanar groups' planes (the reports' shift, D28).
pub fn expectIdentitiesAtTolerance(a: *const Body, b: *const Body) !void {
    var reports: [3]pipeline.Report = .{ .init(talloc.allocator()), .init(talloc.allocator()), .init(talloc.allocator()) };
    defer for (&reports) |*r| r.deinit();
    var u = try soundReported(a, b, .@"union", &reports[0]);
    defer u.deinit();
    var i = try soundReported(a, b, .intersection, &reports[1]);
    defer i.deinit();
    var d = try soundReported(a, b, .difference, &reports[2]);
    defer d.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const ma = try mass.mass(a, .{}, &diag);
    const mb = try mass.mass(b, .{}, &diag);
    const slab = CLOSE * @max(ma.volume + mb.volume, 1) + Tolerance.merge(a.tol, b.tol).xsect * @min(ma.area, mb.area);
    const vi = try volume(&i);
    try testing.expectApproxEqAbs(ma.volume + mb.volume, try volume(&u) + vi, slab + reports[0].shift + reports[1].shift);
    try testing.expectApproxEqAbs(ma.volume - vi, try volume(&d), slab + reports[1].shift + reports[2].shift);
}

test "boolean: two boxes overlapping at a corner, every operation, and the identities" {
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 2 });
    defer a.deinit();
    var b = try box(.{ 1, 1, 1 }, .{ 3, 3, 3 });
    defer b.deinit();
    var u = try sound(&a, &b, .@"union");
    defer u.deinit();
    // Each box's three faces away from the other whole, its other three notched
    try expectShape(&u, 15, 12, 1);
    var i = try sound(&a, &b, .intersection);
    defer i.deinit();
    try expectShape(&i, 1, 6, 1);
    try testing.expectEqual(@as(usize, 8), i.counts().vertices);
    var d = try sound(&a, &b, .difference);
    defer d.deinit();
    // Three notched faces, three whole, the notch's three
    try expectShape(&d, 7, 9, 1);
    try expectIdentities(&a, &b);
    try expectIdentities(&b, &a);
}

test "boolean: boxes sharing their top and bottom planes, merged there into one face each" {
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 1 });
    defer a.deinit();
    var b = try box(.{ 1, 1, 0 }, .{ 3, 3, 1 });
    defer b.deinit();
    var u = try sound(&a, &b, .@"union");
    defer u.deinit();
    // An eight-sided prism: top, bottom, eight sides
    try expectShape(&u, 7, 10, 1);
    var i = try sound(&a, &b, .intersection);
    defer i.deinit();
    try expectShape(&i, 1, 6, 1);
    var d = try sound(&a, &b, .difference);
    defer d.deinit();
    // An L: top, bottom, six sides
    try expectShape(&d, 3, 8, 1);
    try expectIdentities(&a, &b);
}

test "boolean: a hole cut through a box, and a void left inside one" {
    var a = try box(.{ 0, 0, 0 }, .{ 3, 3, 3 });
    defer a.deinit();
    var drill = try box(.{ 1, 1, -1 }, .{ 2, 2, 4 });
    defer drill.deinit();
    var holed = try sound(&a, &drill, .difference);
    defer holed.deinit();
    // Six outer faces, the top and bottom with a hole each, four inner sides
    try expectShape(&holed, 24, 10, 1);
    try testing.expectEqual(@as(usize, 12), holed.counts().loops);
    var inner = try box(.{ 1, 1, 1 }, .{ 2, 2, 2 });
    defer inner.deinit();
    var hollow = try sound(&a, &inner, .difference);
    defer hollow.deinit();
    try expectShape(&hollow, 26, 12, 2);
    try expectIdentities(&a, &drill);
    try expectIdentities(&a, &inner);
}

test "boolean: boxes apart, touching along a face, touching along an edge" {
    var a = try box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer a.deinit();
    var apart = try box(.{ 2, 0, 0 }, .{ 3, 1, 1 });
    defer apart.deinit();
    var two = try sound(&a, &apart, .@"union");
    defer two.deinit();
    try expectShape(&two, 2, 12, 2);
    var none = try sound(&a, &apart, .intersection);
    defer none.deinit();
    try testing.expect(none.isEmpty());
    var same = try sound(&a, &apart, .difference);
    defer same.deinit();
    try expectShape(&same, 1, 6, 1);
    // Side by side: one box, the faces on x = 1 gone, the sides on one plane merged
    var side = try box(.{ 1, 0, 0 }, .{ 2, 1, 1 });
    defer side.deinit();
    var joined = try sound(&a, &side, .@"union");
    defer joined.deinit();
    try expectShape(&joined, 2, 6, 1);
    try testing.expectEqual(@as(usize, 8), joined.counts().vertices);
    var touching = try sound(&a, &side, .intersection);
    defer touching.deinit();
    try testing.expect(touching.isEmpty());
    // Edge to edge: two solids, an edge each along the line they touch on
    var corner = try box(.{ 1, 1, 0 }, .{ 2, 2, 1 });
    defer corner.deinit();
    var pair = try sound(&a, &corner, .@"union");
    defer pair.deinit();
    try expectShape(&pair, 2, 12, 2);
    try testing.expectEqual(@as(usize, 24), pair.counts().edges);
    try expectIdentities(&a, &side);
    try expectIdentities(&a, &corner);
}

test "boolean: a box with itself, and a box flush inside another's corner" {
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 2 });
    defer a.deinit();
    var twin = try box(.{ 0, 0, 0 }, .{ 2, 2, 2 });
    defer twin.deinit();
    var u = try sound(&a, &twin, .@"union");
    defer u.deinit();
    try expectShape(&u, 8, 6, 1);
    var i = try sound(&a, &twin, .intersection);
    defer i.deinit();
    try expectShape(&i, 8, 6, 1);
    var d = try sound(&a, &twin, .difference);
    defer d.deinit();
    try testing.expect(d.isEmpty());
    // A pocket flush with three faces of the corner
    var pocket = try box(.{ 1, 1, 1 }, .{ 2, 2, 2 });
    defer pocket.deinit();
    var notched = try sound(&a, &pocket, .difference);
    defer notched.deinit();
    try expectShape(&notched, 7, 9, 1);
    try expectIdentities(&a, &pocket);
}

test "boolean: an empty operand answers at once; a curved one is refused naming its face" {
    var a = try box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer a.deinit();
    var empty = Body.empty(talloc.allocator(), tol);
    empty.kind = .solid;
    defer empty.deinit();
    var u = try sound(&a, &empty, .@"union");
    defer u.deinit();
    try expectShape(&u, 1, 6, 1);
    var d = try sound(&empty, &a, .difference);
    defer d.deinit();
    try testing.expect(d.isEmpty());
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cylinder = try primitives.cylinder(talloc.allocator(), tol, 1, 1, false, &diag);
    defer cylinder.deinit();
    try testing.expectError(error.NotImplemented, pipeline.boolean(talloc.allocator(), &a, &cylinder, .@"union", .{}, &diag, null));
    try testing.expectEqual(diagnostics.EntityKind.face, diag.first().?.entity.kind);
}

test "boolean: an empty operand's answer, and a one-operand chain, take the boolean's tolerance and are valid there" {
    // The audit of 2026-12-06, B2: the copy of the other operand kept its own tolerance,
    // so `a ∪ ∅` came back at a's zone and `a ∩ ∅` at the larger, and a tolerance the
    // options gave was ignored. Every answer at the boolean's tolerance, the copy valid
    // there (`mixed_tolerance` otherwise, as the general path takes its operands). In
    // place, mirrored in x, y and z, turned and 3e5 out; either operand empty.
    var plain = try box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer plain.deinit();
    const placings = [_]mat.Affine{
        mat.Affine.identity,
        mat.Affine.mirror(vec.X3),
        mat.Affine.mirror(vec.Y3),
        mat.Affine.mirror(vec.Z3),
        mat.Affine.translate(.{ 3e5, -3e5, 3e5 }).compose(&mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.4)),
    };
    var empty = Body.empty(talloc.allocator(), EMPTY_COARSE);
    empty.kind = .solid;
    defer empty.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (placings, 0..) |place, m| {
        errdefer std.debug.print("placing {d}\n", .{m});
        var a = try transform.transform(talloc.allocator(), &plain, &place, .{}, &diag);
        defer a.deinit();
        for ([_]Op{ .@"union", .intersection, .difference }) |op| {
            for ([2][2]*const Body{ .{ &a, &empty }, .{ &empty, &a } }) |operands| {
                var made = try pipeline.boolean(talloc.allocator(), operands[0], operands[1], op, .{}, &diag, null);
                defer made.deinit();
                try testing.expectEqual(EMPTY_COARSE, made.tol);
            }
        }
        // The options' tolerance, with an empty operand at the file's zone, and a chain
        // of one
        var fine_empty = Body.empty(talloc.allocator(), tol);
        fine_empty.kind = .solid;
        defer fine_empty.deinit();
        const given: pipeline.Options = .{ .common = .{ .tolerance = EMPTY_COARSE } };
        var joined = try pipeline.boolean(talloc.allocator(), &a, &fine_empty, .@"union", given, &diag, null);
        defer joined.deinit();
        try testing.expectEqual(EMPTY_COARSE, joined.tol);
        var one = try pipeline.chain(talloc.allocator(), &.{&a}, .@"union", given, &diag, null);
        defer one.deinit();
        try testing.expectEqual(EMPTY_COARSE, one.tol);
        var own = try pipeline.chain(talloc.allocator(), &.{&a}, .@"union", .{}, &diag, null);
        defer own.deinit();
        try testing.expectEqual(tol, own.tol);
    }
    // A plate valid at the file's zone and too thin at the larger: refused, as a boolean
    // of it with any other solid at that zone is
    var thin = try box(.{ 0, 0, 0 }, .{ 1, 1, EMPTY_THIN });
    defer thin.deinit();
    for ([2][2]*const Body{ .{ &thin, &empty }, .{ &empty, &thin } }) |operands| {
        try testing.expectError(error.InvalidInput, pipeline.boolean(talloc.allocator(), operands[0], operands[1], .@"union", .{}, &diag, null));
        try testing.expectEqual(diagnostics.Code.mixed_tolerance, diag.first().?.code);
        diag.clear();
    }
    try testing.expectError(error.InvalidInput, pipeline.chain(talloc.allocator(), &.{&thin}, .@"union", .{ .common = .{ .tolerance = EMPTY_COARSE } }, &diag, null));
    try testing.expectEqual(diagnostics.Code.mixed_tolerance, diag.first().?.code);
}

/// `body` moved by `by`.
pub fn moved(body: *const Body, by: Vec3) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return transform.transform(talloc.allocator(), body, &mat.Affine.translate(by), .{}, &diag);
}

/// `body` mirrored across the plane through the origin normal to `normal`.
pub fn mirrored(body: *const Body, normal: Vec3) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return transform.transform(talloc.allocator(), body, &mat.Affine.mirror(normal), .{}, &diag);
}

/// `body` turned by `angle` about `axis` through `origin`.
pub fn turned(body: *const Body, origin: Vec3, axis: Vec3, angle: f64) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return transform.transform(talloc.allocator(), body, &mat.Affine.rotateAbout(origin, vec.normalized(axis).?, angle), .{}, &diag);
}

/// The prism from y = -4 to 0 at `t` whose front, the rectangle x 2..8, z 0..3, is
/// notched down from its top to the apex (5, 0, `apex`), the notch's sides at 63.4° to
/// the top.
pub fn notchedPrism(t: Tolerance, apex: f64) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var outline = try primitives.polygon(talloc.allocator(), t, &.{ .{ 2, 0 }, .{ 8, 0 }, .{ 8, 3 }, .{ 6, 3 }, .{ 5, apex }, .{ 4, 3 }, .{ 2, 3 } }, &diag);
    defer outline.deinit();
    var along = try sweep.extrude(talloc.allocator(), &outline, .{ 0, 0, 4 }, .{}, &diag);
    defer along.deinit();
    // A quarter turn about x takes y to z and z to −y
    return turned(&along, .{ 0, 0, 0 }, vec.X3, std.math.pi / 2.0);
}

test "boolean: tilted boxes, no plane on an axis: the identities, and a diamond's corners cut off a cube" {
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 2 });
    defer a.deinit();
    var b0 = try box(.{ 0.5, 0.5, 0.5 }, .{ 2.5, 2.5, 2.5 });
    defer b0.deinit();
    var b = try turned(&b0, .{ 1.5, 1.5, 1.5 }, .{ 1, 2, 3 }, 0.4);
    defer b.deinit();
    try expectIdentities(&a, &b);
    try expectIdentities(&b, &a);
    // A cube turned 45° about z and about x stands on an edge through the first's centre:
    // their intersection keeps the volume of neither
    var c = try turned(&a, .{ 1, 1, 1 }, .{ 0, 0, 1 }, std.math.pi / 4.0);
    defer c.deinit();
    var d = try turned(&c, .{ 1, 1, 1 }, .{ 1, 0, 0 }, std.math.pi / 4.0);
    defer d.deinit();
    try expectIdentities(&a, &d);
    var i = try sound(&a, &d, .intersection);
    defer i.deinit();
    const vi = try volume(&i);
    try testing.expect(vi > 4 and vi < 8);
}

test "boolean: a chain, a box joined to a box and a slot cut through both, as one solid" {
    var a = try box(.{ 0, 0, 0 }, .{ 4, 2, 1 });
    defer a.deinit();
    var b = try box(.{ 3, 0, 0 }, .{ 5, 2, 3 });
    defer b.deinit();
    var joined = try sound(&a, &b, .@"union");
    defer joined.deinit();
    // An L in section: two ends, six faces around; 8 + 12 less the 2 they share
    try expectShape(&joined, 18, 8, 1);
    var slot = try box(.{ 1, 0.5, -1 }, .{ 4.5, 1.5, 4 });
    defer slot.deinit();
    var cut = try sound(&joined, &slot, .difference);
    defer cut.deinit();
    // The slot takes 3 of the low arm and 4.5 of the tower, 1 of it counted twice
    try testing.expectApproxEqAbs(18 - (3 + 4.5 - 1), try volume(&cut), CLOSE);
    try expectIdentities(&joined, &slot);
}

test "boolean: solids touching along a line, the line inside a face of one: a slit, kept as an edge" {
    // From outside: a box turned 45° about z stands on its edge against the back of
    // another, along a line from inside that face to its top (simplify once took the slit's
    // tip, a corner of the turned box, with the slit: 2026-11-12)
    var a = try box(.{ 0, 2, 0 }, .{ 3, 3, 4 });
    defer a.deinit();
    var b0 = try box(.{ 1, 3, 1 }, .{ 3, 4, 4 });
    defer b0.deinit();
    var b = try turned(&b0, .{ 1, 3, 1 }, vec.Z3, std.math.pi / 4.0);
    defer b.deinit();
    var u = try sound(&a, &b, .@"union");
    defer u.deinit();
    // Twelve faces, the back one with the slit in it: a top edge split at its end, the slit
    // one edge per solid there
    try expectShape(&u, 12 + 6, 12, 2);
    // Each box's 12 edges, `a`'s top edge in two and the slit; the turned box's corners,
    // two of them on the slit's ends, `a`'s split vertex one of those
    try testing.expectEqual(@as(usize, 26), u.counts().edges);
    try testing.expectEqual(@as(usize, 16), u.counts().vertices);
    try expectIdentities(&a, &b);
    // A solid's edge lying in another's face, the two touching along it: the face keeps
    // the edge (merged across it, the line would lie inside the face)
    var c = try box(.{ 2, 3, 3 }, .{ 4, 4, 4 });
    defer c.deinit();
    var d0 = try box(.{ 0, 2, 3 }, .{ 3, 4, 4 });
    defer d0.deinit();
    var d = try turned(&d0, .{ 0, 2, 3 }, vec.Z3, std.math.pi / 4.0);
    defer d.deinit();
    var ud = try sound(&c, &d, .@"union");
    defer ud.deinit();
    try expectShape(&ud, 8, 6 + 7, 2);
    try expectIdentities(&c, &d);
}

test "boolean: a box touching another's face along a line from inside; the difference, pinched along it, is refused by design" {
    var a = try box(.{ 0, 3, 1 }, .{ 2, 4, 4 });
    defer a.deinit();
    var b0 = try box(.{ 1, 3, 2 }, .{ 4, 4, 4 });
    defer b0.deinit();
    var b = try turned(&b0, .{ 1, 3, 2 }, vec.Z3, std.math.pi / 4.0);
    defer b.deinit();
    var u = try sound(&a, &b, .@"union");
    defer u.deinit();
    var i = try sound(&a, &b, .intersection);
    defer i.deinit();
    try testing.expectApproxEqAbs(try volume(&a) + try volume(&b), try volume(&u) + try volume(&i), CLOSE);
    // The pocket left in `a` meets its front face along the line: one shell touching
    // itself along an edge, which no shell's Euler–Poincaré count admits, refused by design
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    try testing.expectError(error.Degenerate, pipeline.boolean(talloc.allocator(), &a, &b, .difference, .{}, &diag, null));
    try testing.expectEqual(diagnostics.Code.pinched, diag.first().?.code);
    try testing.expectEqual(diagnostics.EntityKind.shell, diag.first().?.entity.kind);
}

test "boolean: warnings name what they concern: faces a hair from one plane, solids touching along an edge" {
    var a = try box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer a.deinit();
    // A top five hundred-thousandths above the other's: a step that thin in the union
    var b = try box(.{ 0.5, 0.25, 0.25 }, .{ 1.5, 0.75, 1 + 5e-5 });
    defer b.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var u = try pipeline.boolean(talloc.allocator(), &a, &b, .@"union", .{}, &diag, null);
    defer u.deinit();
    var near: usize = 0;
    for (diag.findings.items) |f| {
        if (f.code != .nearly_coplanar) continue;
        near += 1;
        try testing.expectEqual(diagnostics.Severity.warning, f.severity);
        try testing.expectEqual(diagnostics.EntityKind.face, f.entity.kind);
        try testing.expectApproxEqAbs(@as(f64, 5e-5), f.measured, 1e-12);
    }
    try testing.expectEqual(@as(usize, 1), near);
    // Edge to edge: one warning, naming an edge of the result
    var corner = try box(.{ 1, 1, 0 }, .{ 2, 2, 1 });
    defer corner.deinit();
    diag.clear();
    var pair = try pipeline.boolean(talloc.allocator(), &a, &corner, .@"union", .{}, &diag, null);
    defer pair.deinit();
    try testing.expectEqual(@as(usize, 1), diag.warnings());
    const w = diag.findings.items[0];
    try testing.expectEqual(diagnostics.Code.solids_touch, w.code);
    try testing.expectEqual(diagnostics.EntityKind.edge, w.entity.kind);
    try testing.expect(w.entity.index < pair.edges.items.len);
}

/// `a op b` with its report.
pub fn reported(a: *const Body, b: *const Body, op: Op, options: pipeline.Options, r: *pipeline.Report) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return pipeline.boolean(talloc.allocator(), a, b, op, options, &diag, r);
}

pub fn roleOf(r: *const pipeline.Report, operand: u32, input: u32) ?pipeline.Role {
    for (r.faces.items) |m| if (m.operand == operand and m.input == input) return m.role;
    return null;
}

/// The face of `body` facing along `normal`.
pub fn facing(body: *const Body, normal: Vec3) u32 {
    for (body.faces.items, 0..) |f, i| {
        if (f.flags.tombstone) continue;
        if (vec.dot(@import("../query/in_face.zig").outwardNormal(body, @import("../topology/types.zig").FaceIndex.of(i), .{ 0, 0 }), normal) > 0.5) return @intCast(i);
    }
    unreachable;
}

test "report: overlapping at a corner, the faces away from the other preserved, the rest split, exact, no contact" {
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 2 });
    defer a.deinit();
    var b = try box(.{ 1, 1, 1 }, .{ 3, 3, 3 });
    defer b.deinit();
    var r = pipeline.Report.init(talloc.allocator());
    defer r.deinit();
    var u = try reported(&a, &b, .@"union", .{}, &r);
    defer u.deinit();
    try testing.expectEqual(pipeline.Report.Quality.exact, r.quality());
    try testing.expect(!r.coincident);
    try testing.expectEqual(@as(usize, 0), r.contacts.items.len);
    for ([_]Vec3{ vec.X3, vec.Y3, vec.Z3 }) |n| {
        try testing.expectEqual(pipeline.Role.preserved, roleOf(&r, 0, facing(&a, vec.neg(n))).?);
        try testing.expectEqual(pipeline.Role.split, roleOf(&r, 0, facing(&a, n)).?);
        try testing.expectEqual(pipeline.Role.preserved, roleOf(&r, 1, facing(&b, n)).?);
    }
    // Every result face from one input face here: twelve entries, one per face
    try testing.expectEqual(@as(usize, 12), r.faces.items.len);
    // In a difference the second's notch faces are its faces inside the first, reversed
    var d_report = pipeline.Report.init(talloc.allocator());
    defer d_report.deinit();
    var d = try reported(&a, &b, .difference, .{}, &d_report);
    defer d.deinit();
    var reversed: usize = 0;
    for (d_report.faces.items) |m| reversed += @intFromBool(m.reversed);
    try testing.expectEqual(@as(usize, 3), reversed);
}

test "report: two faces of one operand made one are split, neither preserved" {
    // A pyramid whose base is two triangles, no face of them cut by the box: each is whole in
    // the one face they make
    var a = try polyhedron(&.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 }, .{ 0.5, 0.5, 1 } }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 4 }, .{ 1, 2, 4 }, .{ 2, 3, 4 }, .{ 3, 0, 4 } });
    defer a.deinit();
    try testing.expectEqual(@as(usize, 6), a.counts().faces);
    var b = try box(.{ 0.25, 0.25, 0.25 }, .{ 0.75, 0.75, 2 });
    defer b.deinit();
    var r = pipeline.Report.init(talloc.allocator());
    defer r.deinit();
    var u = try reported(&a, &b, .@"union", .{}, &r);
    defer u.deinit();
    var halves: usize = 0;
    for (r.faces.items) |m| {
        if (m.operand != 0 or m.input != 0 and m.input != 1) continue;
        try testing.expectEqual(pipeline.Role.split, m.role);
        halves += 1;
    }
    try testing.expectEqual(@as(usize, 2), halves);
}

test "report: boxes touching face to face, coincident, their contacts the shared square's corners, the tops merged" {
    var a = try box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer a.deinit();
    var b = try box(.{ 1, 0, 0 }, .{ 2, 1, 1 });
    defer b.deinit();
    var r = pipeline.Report.init(talloc.allocator());
    defer r.deinit();
    var u = try reported(&a, &b, .@"union", .{}, &r);
    defer u.deinit();
    try testing.expect(r.coincident);
    try testing.expectEqual(@as(usize, 4), r.contacts.items.len);
    for (r.contacts.items) |p| try testing.expectEqual(@as(f64, 1), p[0]);
    try testing.expectEqual(pipeline.Role.merged, roleOf(&r, 0, facing(&a, vec.Z3)).?);
    try testing.expectEqual(pipeline.Role.preserved, roleOf(&r, 0, facing(&a, vec.neg(vec.X3))).?);
    // The faces they touched by are in no face of the result
    try testing.expectEqual(@as(?pipeline.Role, null), roleOf(&r, 0, facing(&a, vec.X3)));
    try testing.expectEqual(@as(?pipeline.Role, null), roleOf(&r, 1, facing(&b, vec.neg(vec.X3))));
}

test "report: boxes touching along an edge, and at a corner a hair apart, approximate by the gap" {
    var a = try box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer a.deinit();
    var edge = try box(.{ 1, 1, 0 }, .{ 2, 2, 1 });
    defer edge.deinit();
    var r = pipeline.Report.init(talloc.allocator());
    defer r.deinit();
    var u = try reported(&a, &edge, .@"union", .{}, &r);
    defer u.deinit();
    try testing.expect(!r.coincident);
    try testing.expectEqual(@as(usize, 2), r.contacts.items.len);
    try testing.expectEqual(pipeline.Report.Quality.exact, r.quality());
    // A corner five millionths off the other's: one vertex at their middle
    var corner = try box(.{ 1 + 5e-6, 1, 1 }, .{ 2, 2, 2 });
    defer corner.deinit();
    var q = pipeline.Report.init(talloc.allocator());
    defer q.deinit();
    var v = try reported(&a, &corner, .@"union", .{}, &q);
    defer v.deinit();
    try testing.expectEqual(@as(usize, 1), q.contacts.items.len);
    switch (q.quality()) {
        .exact => return error.TestUnexpectedResult,
        .approximate => |gap| try testing.expectApproxEqAbs(@as(f64, 2.5e-6), gap, 1e-12),
    }
}

/// The host names at the roots of `tag` in `table`, through splits, merges and pairs.
fn rootNames(table: *const @import("../topology/tags.zig").Table, tag: @import("../topology/types.zig").Tag, out: *std.ArrayList(u32)) !void {
    const row = table.row(tag) orelse return;
    switch (row.source) {
        .named => |n| try out.append(talloc.allocator(), n),
        .split => |parent| try rootNames(table, parent, out),
        .merged, .pair => |parents| for (parents) |t| try rootNames(table, t, out),
    }
}

test "report: the result's faces carry their input faces' tags, split and merged under the host's operation" {
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 1 });
    defer a.deinit();
    var b = try box(.{ 1, 1, 0 }, .{ 3, 3, 1 });
    defer b.deinit();
    for ([2]*Body{ &a, &b }, [2]u32{ 100, 200 }) |body, base| {
        for (body.faces.items, 0..) |*f, i| f.tag = try body.tags.named(talloc.allocator(), 1, base + @as(u32, @intCast(i)));
    }
    var r = pipeline.Report.init(talloc.allocator());
    defer r.deinit();
    var u = try reported(&a, &b, .@"union", .{ .tag_op = 7 }, &r);
    defer u.deinit();
    var names: std.ArrayList(u32) = .empty;
    defer names.deinit(talloc.allocator());
    for (r.faces.items) |m| {
        names.clearRetainingCapacity();
        try rootNames(&u.tags, u.face(@import("../topology/types.zig").FaceIndex.of(m.result)).tag, &names);
        const want: u32 = (if (m.operand == 0) @as(u32, 100) else 200) + m.input;
        try testing.expect(std.mem.indexOfScalar(u32, names.items, want) != null);
        // A row the boolean made is under its operation
        const row = u.tags.row(u.face(@import("../topology/types.zig").FaceIndex.of(m.result)).tag).?;
        if (row.source != .named) try testing.expectEqual(@as(u32, 7), row.op);
    }
    // The merged top names both tops
    names.clearRetainingCapacity();
    const top = for (r.faces.items) |m| {
        if (m.operand == 0 and m.input == facing(&a, vec.Z3)) break m.result;
    } else unreachable;
    try rootNames(&u.tags, u.face(@import("../topology/types.zig").FaceIndex.of(top)).tag, &names);
    try testing.expect(std.mem.indexOfScalar(u32, names.items, 100 + facing(&a, vec.Z3)) != null);
    try testing.expect(std.mem.indexOfScalar(u32, names.items, 200 + facing(&b, vec.Z3)) != null);
}

test "report: a face cut in two has a tag to each part, one left whole its own" {
    // A bar standing across the plate's middle, out past both its sides and under it
    var plate = try box(.{ 0, 0, 0 }, .{ 3, 1, 1 });
    defer plate.deinit();
    var bar = try box(.{ 1, -1, -1 }, .{ 2, 2, 2 });
    defer bar.deinit();
    for (plate.faces.items, 0..) |*f, i| f.tag = try plate.tags.named(talloc.allocator(), 1, @intCast(i));
    var r = pipeline.Report.init(talloc.allocator());
    defer r.deinit();
    var u = try reported(&plate, &bar, .@"union", .{}, &r);
    defer u.deinit();
    for ([_]Vec3{ vec.Y3, vec.Z3, vec.X3 }) |n| for ([_]Vec3{ n, vec.neg(n) }) |way| {
        const face = facing(&plate, way);
        var tags: [2]@import("../topology/types.zig").Tag = undefined;
        var count: usize = 0;
        for (r.faces.items) |m| {
            if (m.operand != 0 or m.input != face) continue;
            tags[count] = u.face(@import("../topology/types.zig").FaceIndex.of(m.result)).tag;
            count += 1;
        }
        const own = plate.face(@import("../topology/types.zig").FaceIndex.of(face)).tag;
        if (n[0] != 0) {
            try testing.expectEqual(@as(usize, 1), count);
            try testing.expectEqual(own, tags[0]);
            continue;
        }
        try testing.expectEqual(@as(usize, 2), count);
        try testing.expect(tags[0] != tags[1] and tags[0] != own and tags[1] != own);
    };
}

/// A trace sink keeping the phases' names, and the report's text.
const Sink = struct {
    var phases: [16][32]u8 = undefined;
    var lengths: [16]usize = undefined;
    var count: usize = 0;
    var report: [4096]u8 = undefined;
    var report_len: usize = 0;

    fn write(_: ?*anyopaque, _: []const u8, phase: []const u8, text: []const u8) void {
        if (count < phases.len) {
            const n = @min(phase.len, 32);
            @memcpy(phases[count][0..n], phase[0..n]);
            lengths[count] = n;
            count += 1;
        }
        if (std.mem.eql(u8, phase, "report")) {
            report_len = @min(text.len, report.len);
            @memcpy(report[0..report_len], text[0..report_len]);
        }
    }

    fn has(phase: []const u8) bool {
        for (0..count) |i| if (std.mem.eql(u8, phases[i][0..lengths[i]], phase)) return true;
        return false;
    }
};

test "report: the trace gets it beside the phases; a refusal's names the stage it failed in" {
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 2 });
    defer a.deinit();
    var b = try box(.{ 1, 1, 1 }, .{ 3, 3, 3 });
    defer b.deinit();
    Sink.count = 0;
    var r = pipeline.Report.init(talloc.allocator());
    defer r.deinit();
    var u = try reported(&a, &b, .@"union", .{ .common = .{ .trace = .{ .write = Sink.write } } }, &r);
    defer u.deinit();
    for ([_][]const u8{ "arguments", "assembled", "simplified", "report" }) |phase| try testing.expect(Sink.has(phase));
    try testing.expect(std.mem.indexOf(u8, Sink.report[0..Sink.report_len], "\"quality\": \"exact\"") != null);
    // A slab too thin to split where the other's face crosses it: refused in edge–face,
    // which the report and the trace's report say
    const xsect = tol.xsect;
    var slab = try box(.{ 0, 0, 0 }, .{ 1, 1, 3 * xsect });
    defer slab.deinit();
    var cut = try box(.{ 0.25, 0.25, 1.5 * xsect }, .{ 2, 2, 1 });
    defer cut.deinit();
    Sink.count = 0;
    var refused = pipeline.Report.init(talloc.allocator());
    defer refused.deinit();
    try testing.expectError(error.TooSmallEdge, reported(&slab, &cut, .difference, .{ .common = .{ .trace = .{ .write = Sink.write } } }, &refused));
    try testing.expectEqual(@as(?pipeline.Stage, .edge_face), refused.failed_in);
    try testing.expect(std.mem.indexOf(u8, Sink.report[0..Sink.report_len], "\"failed_in\": \"edge_face\"") != null);
    // A curved operand, refused before any interference
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cylinder = try primitives.cylinder(talloc.allocator(), tol, 1, 1, false, &diag);
    defer cylinder.deinit();
    var curved = pipeline.Report.init(talloc.allocator());
    defer curved.deinit();
    try testing.expectError(error.NotImplemented, reported(&a, &cylinder, .@"union", .{}, &curved));
    try testing.expectEqual(@as(?pipeline.Stage, .operands), curved.failed_in);
}

/// The shells' kinds of `body`: outer shells and voids.
pub fn shellKinds(body: *const Body) [2]usize {
    var kinds = [2]usize{ 0, 0 };
    for (body.shells.items) |s| {
        if (s.tombstone) continue;
        kinds[@intFromBool(s.kind == .void)] += 1;
    }
    return kinds;
}

test "containment: operands that meet nowhere are answered by the table as the general path answers them" {
    talloc.begin();
    defer talloc.end();
    var outer = try box(.{ 0, 0, 0 }, .{ 6, 6, 6 });
    defer outer.deinit();
    var inner = try box(.{ 2, 2, 2 }, .{ 3, 3, 3 });
    defer inner.deinit();
    var away = try box(.{ 10, 0, 0 }, .{ 11, 1, 1 });
    defer away.deinit();
    var cavity = try box(.{ 1, 1, 1 }, .{ 5, 5, 5 });
    defer cavity.deinit();
    var hollow = try sound(&outer, &cavity, .difference);
    defer hollow.deinit();
    var twins = try sound(&inner, &away, .@"union");
    defer twins.deinit();
    // A box inside, a box around, apart, a box in a hollow's cavity, a two-shell operand
    // one of whose shells is inside a box
    const pairs = [_][2]*const Body{ .{ &outer, &inner }, .{ &inner, &outer }, .{ &inner, &away }, .{ &hollow, &inner }, .{ &inner, &hollow }, .{ &twins, &outer }, .{ &outer, &twins } };
    for (pairs) |pair| for ([_]Op{ .@"union", .difference, .intersection }) |op| {
        var fast = pipeline.Report.init(talloc.allocator());
        defer fast.deinit();
        var by_table = try reported(pair[0], pair[1], op, .{}, &fast);
        defer by_table.deinit();
        var slow = pipeline.Report.init(talloc.allocator());
        defer slow.deinit();
        var by_path = try reported(pair[0], pair[1], op, .{ .fast_paths = false }, &slow);
        defer by_path.deinit();
        errdefer std.debug.print("{s}: table {d} faces, {d} shells; path {d} faces, {d} shells\n", .{ @tagName(op), by_table.counts().faces, by_table.counts().shells, by_path.counts().faces, by_path.counts().shells });
        try testing.expect(fast.by_containment);
        try testing.expect(!slow.by_containment);
        try testing.expectApproxEqAbs(try volume(&by_path), try volume(&by_table), CLOSE);
        try testing.expectEqual(by_path.counts(), by_table.counts());
        try testing.expectEqual(shellKinds(&by_path), shellKinds(&by_table));
        try testing.expectEqualSlices(pipeline.FaceMap, slow.faces.items, fast.faces.items);
    };
    // The answers themselves: a box in a cavity stays, a void in a void is none
    var floating = try sound(&hollow, &inner, .@"union");
    defer floating.deinit();
    try testing.expectEqual([2]usize{ 2, 1 }, shellKinds(&floating));
    try testing.expectApproxEqAbs(@as(f64, 216 - 64 + 1), try volume(&floating), CLOSE);
    var pocket = try sound(&outer, &inner, .difference);
    defer pocket.deinit();
    try testing.expectEqual([2]usize{ 1, 1 }, shellKinds(&pocket));
    var none = try sound(&hollow, &inner, .intersection);
    defer none.deinit();
    try testing.expect(none.isEmpty());
}

test "boolean: classification by seams, then contagion, agrees with each fragment decided alone" {
    talloc.begin();
    defer talloc.end();
    // research/truck.md §3: a component of fragments the other operand touches nowhere
    // takes its seams' class, or its fragments' readings, every one of them reading and
    // each past the first a check; the general path alone (no table), with contagion and
    // without, must give one result
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 2 });
    defer a.deinit();
    var b = try box(.{ 1, 1, 1 }, .{ 3, 3, 3 });
    defer b.deinit();
    var slab = try box(.{ -2, -2, 0 }, .{ 6, 6, 1 });
    defer slab.deinit();
    var post0 = try box(.{ 0, 0, -1 }, .{ 1, 1, 2 });
    defer post0.deinit();
    var post = try turned(&post0, .{ 0.5, 0.5, 0 }, .{ 0, 0, 1 }, 0.3);
    defer post.deinit();
    var twins = try box(.{ 3, 3, -1 }, .{ 4, 4, 2 });
    defer twins.deinit();
    var posts = try sound(&post, &twins, .@"union");
    defer posts.deinit();
    var coplanar = try box(.{ 1, 1, 0 }, .{ 3, 3, 2 });
    defer coplanar.deinit();
    // Two solids, one through a face of a box and one wholly inside it: the second's
    // fragments touch the box nowhere, no seam decides them, and every fragment of its
    // component reads, each after the first checking it
    var through = try box(.{ -1, 4, 4 }, .{ 1, 6, 6 });
    defer through.deinit();
    var inner = try box(.{ 4, 4, 4 }, .{ 6, 6, 6 });
    defer inner.deinit();
    var two = try sound(&through, &inner, .@"union");
    defer two.deinit();
    var big = try box(.{ 0, 0, 0 }, .{ 10, 10, 10 });
    defer big.deinit();
    const pairs = [_][2]*const Body{ .{ &a, &b }, .{ &slab, &posts }, .{ &a, &coplanar }, .{ &two, &big } };
    var seams_used = false;
    var contagion_used = false;
    var checked = false;
    for (pairs) |pair| for ([_]Op{ .@"union", .difference, .intersection }) |op| {
        var by_component = pipeline.Report.init(talloc.allocator());
        defer by_component.deinit();
        var with = try reported(pair[0], pair[1], op, .{ .fast_paths = false }, &by_component);
        defer with.deinit();
        var by_fragment = pipeline.Report.init(talloc.allocator());
        defer by_fragment.deinit();
        var without = try reported(pair[0], pair[1], op, .{ .fast_paths = false, .contagion = false }, &by_fragment);
        defer without.deinit();
        errdefer std.debug.print("{s}: rays {d} + by seam {d} + by contagion {d} against rays {d} + by seam {d}\n", .{ @tagName(op), by_component.rays, by_component.by_seam, by_component.by_contagion, by_fragment.rays, by_fragment.by_seam });
        try testing.expectEqual(without.counts(), with.counts());
        try testing.expectEqual(shellKinds(&without), shellKinds(&with));
        try testing.expectApproxEqAbs(try volume(&without), try volume(&with), CLOSE);
        try testing.expectEqualSlices(pipeline.FaceMap, by_fragment.faces.items, by_component.faces.items);
        // Seams first, alike either way (they depend on no component); every fragment the
        // plain run cast a ray from is a ray or contagion's here
        try testing.expectEqual(by_fragment.by_seam, by_component.by_seam);
        try testing.expectEqual(by_fragment.rays, by_component.rays + by_component.by_contagion);
        try testing.expectEqual(@as(u32, 0), by_fragment.by_contagion);
        try testing.expectEqual(@as(u32, 0), by_fragment.checks);
        seams_used = seams_used or by_component.by_seam > 0;
        contagion_used = contagion_used or by_component.by_contagion > 0;
        checked = checked or by_component.checks > 0;
    };
    try testing.expect(seams_used);
    try testing.expect(contagion_used);
    try testing.expect(checked);
}

test "boolean: operands with several shells and voids: a cavity filled, two solids joined, a wall cut" {
    var outer = try box(.{ 0, 0, 0 }, .{ 4, 4, 4 });
    defer outer.deinit();
    var cavity = try box(.{ 1, 1, 1 }, .{ 3, 3, 3 });
    defer cavity.deinit();
    var hollow = try sound(&outer, &cavity, .difference);
    defer hollow.deinit();
    // The cavity filled exactly: the void's faces and the filler's touch, both go
    var filled = try sound(&hollow, &cavity, .@"union");
    defer filled.deinit();
    try expectShape(&filled, 64, 6, 1);
    try expectIdentities(&hollow, &cavity);
    // Two boxes apart joined by a bar: one solid
    var left = try box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer left.deinit();
    var right = try box(.{ 3, 0, 0 }, .{ 4, 1, 1 });
    defer right.deinit();
    var pair = try sound(&left, &right, .@"union");
    defer pair.deinit();
    var bar = try box(.{ 0.5, 0.25, 0.25 }, .{ 3.5, 0.75, 0.75 });
    defer bar.deinit();
    var joined = try sound(&pair, &bar, .@"union");
    defer joined.deinit();
    try testing.expectEqual([2]usize{ 1, 0 }, shellKinds(&joined));
    try testing.expectApproxEqAbs(@as(f64, 2 + 2 * 0.25), try volume(&joined), CLOSE);
    try expectIdentities(&pair, &bar);
    // A box through the hollow's wall into its cavity
    var through = try box(.{ 2, 2, 2 }, .{ 5, 3, 3 });
    defer through.deinit();
    try expectIdentities(&hollow, &through);
    var part = try sound(&hollow, &through, .intersection);
    defer part.deinit();
    // The wall's thickness of it: from x = 3 to 4
    try testing.expectApproxEqAbs(@as(f64, 1), try volume(&part), CLOSE);
}

test "chain: unions, differences and intersections folded from the left, the report followed through the steps" {
    var a = try box(.{ 0, 0, 0 }, .{ 2, 1, 1 });
    defer a.deinit();
    var b = try box(.{ 1, 0, 0 }, .{ 3, 1, 1 });
    defer b.deinit();
    var c = try box(.{ 2, 0, 0 }, .{ 4, 1, 1 });
    defer c.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var r = pipeline.Report.init(talloc.allocator());
    defer r.deinit();
    var row = try pipeline.chain(talloc.allocator(), &.{ &a, &b, &c }, .@"union", .{}, &diag, &r);
    defer row.deinit();
    // One bar, four long: six faces, each from faces of the operands
    try expectShape(&row, 4, 6, 1);
    // The first's bottom merged with the others' into the bar's; its far end kept whole
    try testing.expectEqual(pipeline.Role.merged, roleOf(&r, 0, facing(&a, vec.neg(vec.Z3))).?);
    try testing.expectEqual(pipeline.Role.preserved, roleOf(&r, 0, facing(&a, vec.neg(vec.X3))).?);
    try testing.expectEqual(pipeline.Role.preserved, roleOf(&r, 2, facing(&c, vec.X3)).?);
    for (r.faces.items) |m| try testing.expect(m.operand <= 2 and m.result < row.faces.items.len);
    // Two holes drilled through a slab
    var slab = try box(.{ 0, 0, 0 }, .{ 5, 2, 1 });
    defer slab.deinit();
    var drill1 = try box(.{ 1, 0.5, -1 }, .{ 2, 1.5, 2 });
    defer drill1.deinit();
    var drill2 = try box(.{ 3, 0.5, -1 }, .{ 4, 1.5, 2 });
    defer drill2.deinit();
    var holes = pipeline.Report.init(talloc.allocator());
    defer holes.deinit();
    var drilled = try pipeline.chain(talloc.allocator(), &.{ &slab, &drill1, &drill2 }, .difference, .{}, &diag, &holes);
    defer drilled.deinit();
    try expectShape(&drilled, 10 - 2, 6 + 8, 1);
    var reversed: usize = 0;
    for (holes.faces.items) |m| {
        if (m.reversed) {
            reversed += 1;
            try testing.expect(m.operand == 1 or m.operand == 2);
        }
    }
    try testing.expectEqual(@as(usize, 8), reversed);
    // What all three hold: the middle unit
    var common = try pipeline.chain(talloc.allocator(), &.{ &a, &b, &c }, .intersection, .{}, &diag, null);
    defer common.deinit();
    try testing.expect(common.isEmpty());
    var middle = try pipeline.chain(talloc.allocator(), &.{ &a, &b }, .intersection, .{}, &diag, null);
    defer middle.deinit();
    try expectShape(&middle, 1, 6, 1);
    // One operand: its copy
    var alone = try pipeline.chain(talloc.allocator(), &.{&a}, .difference, .{}, &diag, null);
    defer alone.deinit();
    try expectShape(&alone, 2, 6, 1);
}

test "chain: an empty step goes on; a refusal names its step and stage" {
    var a = try box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer a.deinit();
    var b = try box(.{ 2, 0, 0 }, .{ 3, 1, 1 });
    defer b.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // Nothing left after the first step, the next union gives the third back
    var r = pipeline.Report.init(talloc.allocator());
    defer r.deinit();
    var gone = try pipeline.chain(talloc.allocator(), &.{ &a, &a, &b }, .difference, .{}, &diag, &r);
    defer gone.deinit();
    try testing.expect(gone.isEmpty());
    var back = try pipeline.chain(talloc.allocator(), &.{ &a, &b, &b }, .intersection, .{}, &diag, null);
    defer back.deinit();
    try testing.expect(back.isEmpty());
    // A slab too thin to split, cut in the second step
    const xsect = tol.xsect;
    var slab = try box(.{ 0, 0, 0 }, .{ 1, 1, 3 * xsect });
    defer slab.deinit();
    var big = try box(.{ -1, -1, -1 }, .{ 2, 2, 2 });
    defer big.deinit();
    var cut = try box(.{ 0.25, 0.25, 1.5 * xsect }, .{ 2, 2, 1 });
    defer cut.deinit();
    var failed = pipeline.Report.init(talloc.allocator());
    defer failed.deinit();
    try testing.expectError(error.TooSmallEdge, pipeline.chain(talloc.allocator(), &.{ &slab, &big, &cut }, .intersection, .{}, &diag, &failed));
    try testing.expectEqual(@as(?u32, 2), failed.failed_step);
    try testing.expectEqual(@as(?pipeline.Stage, .edge_face), failed.failed_in);
}

/// The volume identities of `a` and `b` to what the results' faces moved: each result's
/// reported shift (a face given its coplanar group's plane moves by the gap over its
/// area, D28), and the merged tolerance's slab over the smaller operand for the merged
/// vertices. Every result passes `sound` and carries the merged tolerance.
fn expectIdentitiesMerged(a: *const Body, b: *const Body) !void {
    const merged = Tolerance.merge(a.tol, b.tol);
    var results: [3]Body = undefined;
    var shifts: [3]f64 = undefined;
    var made: usize = 0;
    defer for (results[0..made]) |*r| r.deinit();
    for ([_]Op{ .@"union", .intersection, .difference }, 0..) |op, k| {
        results[made] = try sound(a, b, op);
        made += 1;
        try testing.expectEqual(merged.zone, results[made - 1].tol.zone);
        var report = pipeline.Report.init(talloc.allocator());
        defer report.deinit();
        var again = try reported(a, b, op, .{}, &report);
        again.deinit();
        shifts[k] = report.shift;
    }
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const ma = try mass.mass(a, .{}, &diag);
    const mb = try mass.mass(b, .{}, &diag);
    const slab = merged.xsect * @min(ma.area, mb.area) + CLOSE * (ma.volume + mb.volume);
    const vi = try volume(&results[1]);
    try testing.expectApproxEqAbs(ma.volume + mb.volume, try volume(&results[0]) + vi, slab + shifts[0] + shifts[1]);
    try testing.expectApproxEqAbs(ma.volume - vi, try volume(&results[2]), slab + shifts[1] + shifts[2]);
}

test "boolean: operands of different tolerances merge to the larger: a 200 mm plate with 5 mm pegs, valid, the identities to the merged slab" {
    talloc.begin();
    defer talloc.end();
    // KupCAD's zone by size: the plate's 1e-4, a peg's 1e-5
    const plate_tol = Tolerance.fromSize(200);
    const peg_tol = Tolerance.fromSize(15);
    try testing.expect(plate_tol.zone > peg_tol.zone);
    var plate = try boxAt(plate_tol, .{ 0, 0, 0 }, .{ 200, 200, 10 });
    defer plate.deinit();
    // A peg sunk 5 into the plate, one standing on it, and one standing 5e-5 above it:
    // within the plate's zone, past the peg's own, so on the merged tolerance it stands on
    // the plate too
    const PEG_GAP = 5e-5;
    var sunk = try boxAt(peg_tol, .{ 20, 20, 5 }, .{ 25, 25, 20 });
    defer sunk.deinit();
    var standing = try boxAt(peg_tol, .{ 100, 100, 10 }, .{ 105, 105, 25 });
    defer standing.deinit();
    var hovering = try boxAt(peg_tol, .{ 150, 40, 10 + PEG_GAP }, .{ 155, 45, 25 + PEG_GAP });
    defer hovering.deinit();
    try testing.expect(PEG_GAP < plate_tol.zone and PEG_GAP > peg_tol.zone);
    for ([_]*const Body{ &sunk, &standing, &hovering }) |peg| {
        errdefer std.debug.print("peg at {any}\n", .{peg.point(.of(0))});
        try expectIdentitiesMerged(&plate, peg);
        try expectIdentitiesMerged(peg, &plate);
    }
    // All of them on the plate: one solid, its volume the plate's and the pegs' above it
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var report = pipeline.Report.init(talloc.allocator());
    defer report.deinit();
    var all = try pipeline.chain(talloc.allocator(), &.{ &plate, &sunk, &standing, &hovering }, .@"union", .{}, &diag, &report);
    defer all.deinit();
    try testing.expectEqual(plate_tol.zone, all.tol.zone);
    try testing.expectEqual([2]usize{ 1, 0 }, shellKinds(&all));
    const above = 25.0 * 10 + 25.0 * 15 + 25.0 * 15;
    try testing.expectApproxEqAbs(200 * 200 * 10 + above, try volume(&all), plate_tol.xsect * 25);
}

test "boolean: a small cavity near the tolerance's reach stays a void" {
    // The result's shells are told outer from void by their signed volumes; summed from the
    // world's origin, terms of 1e20 for a volume under 0.1, the sign was the rounding's
    const far = mat.Affine.translate(.{ 6e6, -7e6, 8e6 }).compose(&mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.3));
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var outer_near = try box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer outer_near.deinit();
    var cavity_near = try box(.{ 0.3, 0.3, 0.3 }, .{ 0.7, 0.7, 0.7 });
    defer cavity_near.deinit();
    var outer = try transform.transform(talloc.allocator(), &outer_near, &far, .{}, &diag);
    defer outer.deinit();
    var cavity = try transform.transform(talloc.allocator(), &cavity_near, &far, .{}, &diag);
    defer cavity.deinit();
    var hollow = try sound(&outer, &cavity, .difference);
    defer hollow.deinit();
    try testing.expectEqual([2]usize{ 1, 1 }, shellKinds(&hollow));
}

test "boolean: the result's planes are its operands' own records, its lines theirs or its sections' (D28)" {
    // Provenance, as OCCT's images: nothing in the result is made again by geometry. Turned
    // off every axis, so a plane rebuilt from a face's frame would not be the record bit for
    // bit
    var a0 = try box(.{ 0, 0, 0 }, .{ 2, 2, 2 });
    defer a0.deinit();
    var b0 = try box(.{ 1, 1, 1 }, .{ 3, 3, 3 });
    defer b0.deinit();
    var a = try turned(&a0, .{ 1, 1, 1 }, .{ 1, 2, 3 }, 0.3);
    defer a.deinit();
    var b = try turned(&b0, .{ 1, 1, 1 }, .{ 1, 2, 3 }, 0.3);
    defer b.deinit();
    var u = try sound(&a, &b, .@"union");
    defer u.deinit();
    for (u.geometry.planes.items) |plane| {
        var found = false;
        for ([_]*const Body{ &a, &b }) |operand| for (operand.geometry.planes.items) |own| {
            found = found or std.meta.eql(own, plane);
        };
        try testing.expect(found);
    }
    // Every operand edge the result keeps whole keeps its line, bit for bit
    var from_operands: usize = 0;
    for (u.geometry.lines.items) |line| for ([_]*const Body{ &a, &b }) |operand| for (operand.geometry.lines.items) |own| {
        from_operands += @intFromBool(std.meta.eql(own, line));
    };
    try testing.expect(from_operands >= 12);
}

test "boolean: faces the paves found in one plane take the plane that moves them least, either way round, the shift reported" {
    // D28 (OCCT's same-domain faces): a peg's face 1e-5 out of a plate's, a group of two;
    // its plane is the plate's face's, which moves the peg's small face by the gap, either
    // way round (the first operand's once, which moved the plate's face with the peg
    // first), and the report bounds what moved (the nightly's find, run 43515591144, moved
    // the plate's face by the interner's first record and nothing said so)
    const plate_tol = Tolerance.fromSize(200);
    var plate = try boxAt(plate_tol, .{ 2.00001, -98.5, 0.5 }, .{ 102.00001, 101.5, 3.5 });
    defer plate.deinit();
    var peg = try boxAt(tol, .{ 2, -0.5, 1 }, .{ 3, 0.5, 2 });
    defer peg.deinit();
    const plate_volume = try volume(&plate);
    for ([2][2]*const Body{ .{ &peg, &plate }, .{ &plate, &peg } }) |pair| {
        var u = try sound(pair[0], pair[1], .@"union");
        defer u.deinit();
        // The face toward -x on the plate's plane, the record copied
        const face = types.FaceIndex.of(facing(&u, .{ -1, 0, 0 }));
        const plane = u.geometry.planes.items[u.face(face).surface.index];
        try testing.expectEqual(2.00001, @abs(vec.dot(plane.frame.origin, plane.frame.z)));
        var report = pipeline.Report.init(talloc.allocator());
        defer report.deinit();
        var again = try reported(pair[0], pair[1], .@"union", .{}, &report);
        defer again.deinit();
        // The volume within what the report says the faces moved
        try testing.expect(report.shift <= 1e-5 * 600 * (1 + 1e-6) + CLOSE);
        try testing.expectApproxEqAbs(plate_volume, try volume(&u), report.shift + CLOSE * plate_volume);
    }
}

test "boolean: operands of different tolerances merge to the larger: a 1 m beam with a 50 mm bracket, valid, the identities to the merged slab" {
    const beam_tol = Tolerance.fromSize(1000);
    const bracket_tol = Tolerance.fromSize(50);
    try testing.expect(beam_tol.zone > bracket_tol.zone);
    var beam = try boxAt(beam_tol, .{ 0, 0, 0 }, .{ 1000, 50, 50 });
    defer beam.deinit();
    // A bracket against the beam's side, and one let into it 5 deep
    var against = try boxAt(bracket_tol, .{ 400, -10, 0 }, .{ 450, 0, 50 });
    defer against.deinit();
    var let_in = try boxAt(bracket_tol, .{ 600, -10, 10 }, .{ 650, 5, 40 });
    defer let_in.deinit();
    for ([_]*const Body{ &against, &let_in }) |bracket| {
        errdefer std.debug.print("bracket at {any}\n", .{bracket.point(.of(0))});
        try expectIdentitiesMerged(&beam, bracket);
        try expectIdentitiesMerged(bracket, &beam);
    }
    // Against the side, the union is one solid; the bracket let in notches the beam
    var joined = try sound(&beam, &against, .@"union");
    defer joined.deinit();
    try testing.expectEqual([2]usize{ 1, 0 }, shellKinds(&joined));
    try testing.expectApproxEqAbs(1000 * 50 * 50 + 50 * 10 * 50, try volume(&joined), beam_tol.xsect * 2500);
    var notched = try sound(&beam, &let_in, .difference);
    defer notched.deinit();
    try testing.expectApproxEqAbs(1000 * 50 * 50 - 50 * 5 * 30, try volume(&notched), CLOSE * 1e6);
}

test "boolean: the report's largest gap covers a vertex paved onto an edge from inside the tolerance" {
    // A tetrahedron's apex 1.5e-5 from a box's top edge is that edge's pave: the result's
    // vertex lies that far from the edge's line, and the report said "exact" (the research
    // review, 2026-11-14: OCCT measures the distance and grows the tolerance; Locus reports it)
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 2 });
    defer a.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var b = try @import("../construct/hull.zig").hull(talloc.allocator(), tol, &.{ .{ 1, 1.5e-5, 2 }, .{ 0.5, 0.5, 3 }, .{ 1.5, 0.5, 3 }, .{ 1, 1, 3 } }, &diag);
    defer b.deinit();
    var report = pipeline.Report.init(talloc.allocator());
    defer report.deinit();
    var u = try reported(&a, &b, .@"union", .{}, &report);
    defer u.deinit();
    try testing.expect(report.max_gap >= 1.5e-5 * (1 - 1e-9));
    try testing.expect(report.quality() != .exact);
}

/// A box of `size` from `lo` at the tolerance `t`, placed by `turn` about `axis` through
/// the solids fuzzer's grid middle, then moved by `move` and by `nudge`, as the fuzzer
/// composes a placement (one rounding of each, in its order).
pub fn fuzzPlaced(t: Tolerance, size: Vec3, lo: Vec3, axis: Vec3, turn: f64, move: Vec3, nudge: Vec3) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var unit = try primitives.box(talloc.allocator(), t, size[0], size[1], size[2], false, &diag);
    defer unit.deinit();
    var shape = try transform.transform(talloc.allocator(), &unit, &mat.Affine.translate(lo), .{}, &diag);
    defer shape.deinit();
    var place = mat.Affine.translate(.{ 0, 0, 0 });
    if (turn != 0) place = mat.Affine.rotateAbout(.{ 2, 2, 2 }, vec.normalized(axis).?, turn).compose(&place);
    place = mat.Affine.translate(move).compose(&place);
    place = mat.Affine.translate(nudge).compose(&place);
    return transform.transform(talloc.allocator(), &shape, &place, .{}, &diag);
}

test "boolean: a box and a plate the tolerance apart, a merged crossing in an edge's end strip, refused" {
    // The solids fuzzer's draws at the tolerance (2026-11-14): a box and a plate 1.95e-4
    // apart at an intersection tolerance of 2e-4, their left faces 2.05e-4 apart. The
    // crossing of the plate's edge with the box's, merged with a gap of 9.75e-5, lies 2.27e-4
    // from the end of the box's edge, in its end strip: too near the end to split the
    // edge, too far to be it. Refused as placed and moved whole (a quarter turn's half
    // about (1, 2, 3), then far out); before, it was refused moved and not as placed, the
    // edges' trees reaching the vertex's gap only when the turn grew their boxes
    const zone_4 = Tolerance.fromZone(1e-4);
    var a = try fuzzPlaced(tol, .{ 2, 1, 2 }, .{ 2, 3, 0 }, vec.Z3, 0, .{ 0, -1, 0 }, .{ -5e-6, 0, -5e-6 });
    defer a.deinit();
    var plate = try fuzzPlaced(zone_4, .{ 50, 150, 2 }, .{ 2, -48, 2 }, vec.Z3, 0, .{ 0, 0, 0 }, .{ 1.9999999855049283e-4, 1e-4, -2.000000014495072e-4 });
    defer plate.deinit();
    const whole = mat.Affine.translate(.{ 1e5, -2e5, 3e5 }).compose(&mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, std.math.pi / 4.0));
    for ([_]mat.Affine{ mat.Affine.translate(.{ 0, 0, 0 }), whole }) |move| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var ma = try transform.transform(talloc.allocator(), &a, &move, .{}, &diag);
        defer ma.deinit();
        var mp = try transform.transform(talloc.allocator(), &plate, &move, .{}, &diag);
        defer mp.deinit();
        // Since find ht (2026-12-05) the crossing joins the vertex within the tolerance and
        // both gaps (`pave.joinedVertex`, the one merge decision), which lies beyond the
        // reach of the box's edge: refused below the minimum feature size, as placed and
        // moved whole alike
        try testing.expectError(error.Degenerate, pipeline.boolean(talloc.allocator(), &ma, &mp, .@"union", .{}, &diag, null));
        try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
    }
}

test "boolean: a step whose riser is 1.025 tolerances high is made; the next boolean with it refused, below the minimum feature size" {
    // A step 1.025 intersection tolerances high (its riser a strip that wide), crossed by
    // a box's face: the section across the riser has both ends on its long sides and its
    // middle within the tolerance of both, and was taken for the strip's boundary, the
    // strip left whole across the box. A piece is the boundary only where a run of the
    // face's own pave blocks joins its ends within reach of it (OCCT's IsExistingPaveBlock)
    const w = 1.025 * tol.xsect;
    var low = try box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer low.deinit();
    var high = try box(.{ 1, 0, 0 }, .{ 2, 1, 1 - w });
    defer high.deinit();
    var step = try sound(&low, &high, .@"union");
    defer step.deinit();
    var b = try box(.{ 0.5, 0.5, 0.5 }, .{ 1.5, 2, 2 });
    defer b.deinit();
    // Since the operand precondition (2026-11-15) the riser's long edges, 2.05e-5 apart,
    // are below the boolean's minimum feature size: every boolean with the step refused
    for ([_]Op{ .@"union", .intersection, .difference }) |op| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        try testing.expectError(error.Degenerate, pipeline.boolean(talloc.allocator(), &step, &b, op, .{}, &diag, null));
        try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
    }
}

test "boolean: an operand valid at its own tolerance but not at the larger one the boolean takes is refused, mixed_tolerance" {
    // The gap draws (2026-11-14): a flat tetrahedron at a zone of 1e-5, its opposite edges
    // 3e-5 apart, joined whole with a plate at 1e-4: at the larger tolerance its own faces
    // met away from their boundaries, and the union came out failing the overlap rules.
    // Here 6e-5 apart, past its own minimum feature size (twice its tolerance, 4e-5), so
    // that at one tolerance it is joined
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var tetra = try @import("../construct/hull.zig").hull(talloc.allocator(), tol, &.{ .{ -1, 0, 0 }, .{ 1, 0, 0 }, .{ 0, -1, 6e-5 }, .{ 0, 1, 6e-5 } }, &diag);
    defer tetra.deinit();
    var plate = try boxAt(Tolerance.fromZone(1e-4), .{ -50, 5, 0 }, .{ 50, 60, 3 });
    defer plate.deinit();
    for ([_]Op{ .@"union", .intersection, .difference }) |op| {
        diag.findings.clearRetainingCapacity();
        try testing.expectError(error.InvalidInput, pipeline.boolean(talloc.allocator(), &tetra, &plate, op, .{}, &diag, null));
        try testing.expectEqual(diagnostics.Code.mixed_tolerance, diag.first().?.code);
        diag.findings.clearRetainingCapacity();
        try testing.expectError(error.InvalidInput, pipeline.boolean(talloc.allocator(), &plate, &tetra, op, .{}, &diag, null));
        try testing.expectEqual(diagnostics.Code.mixed_tolerance, diag.first().?.code);
    }
    // At one tolerance, the same tetrahedron is valid and joined
    var near = try box(.{ -50, 5, 0 }, .{ 50, 60, 3 });
    defer near.deinit();
    var u = try sound(&tetra, &near, .@"union");
    defer u.deinit();
    try testing.expectEqual([2]usize{ 2, 0 }, shellKinds(&u));
}

test "boolean: two operands each with a gap too narrow, one at the minimum feature size to rounding and one below it, are refused below it whichever comes first" {
    talloc.begin();
    defer talloc.end();
    // The first operand asked was the one reported: `at_tolerance` or `below_feature_size`
    // by the order the operands came in (2027-01-01)
    var at = try gapped(4e-5, 0);
    defer at.deinit();
    var below = try gapped(3.3e-5, 5);
    defer below.deinit();
    for ([2][2]*const Body{ .{ &at, &below }, .{ &below, &at } }) |operands| {
        for ([_]Op{ .@"union", .intersection, .difference }) |op| {
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            try testing.expectError(error.Degenerate, pipeline.boolean(talloc.allocator(), operands[0], operands[1], op, .{}, &diag, null));
            try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
            try testing.expectApproxEqAbs(3.3e-5, diag.first().?.measured, 1e-9);
        }
    }
}

/// Two unit boxes `gap` apart along x, the first's corner at `x`.
fn gapped(gap: f64, x: f64) !Body {
    var left = try box(.{ x, 0, 0 }, .{ x + 1, 1, 1 });
    defer left.deinit();
    var right = try box(.{ x + 1 + gap, 0, 0 }, .{ x + 2 + gap, 1, 1 });
    defer right.deinit();
    return sound(&left, &right, .@"union");
}

test "boolean: the report keeps the result's nearest features that do not meet, which the next boolean with it refuses" {
    // research/consistent-tolerances.md, T3: a chain sees the step that will refuse before
    // it does. Two boxes 3e-5 apart, each far past the minimum feature size, joined: two
    // solids whose faces are 3e-5 apart, under twice the tolerance (4e-5); the next boolean
    // with the union refuses it as an operand (`below_feature_size`, 2026-11-15)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var lower = try box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer lower.deinit();
    var upper = try box(.{ 0, 0, 1 + 3e-5 }, .{ 1, 1, 2 });
    defer upper.deinit();
    var far = try box(.{ 5, 5, 5 }, .{ 6, 6, 6 });
    defer far.deinit();
    var r = pipeline.Report.init(talloc.allocator());
    defer r.deinit();
    var u = try pipeline.boolean(talloc.allocator(), &lower, &upper, .@"union", .{}, &diag, &r);
    defer u.deinit();
    try testing.expect(r.near != null);
    try testing.expectApproxEqAbs(@as(f64, 3e-5), r.near.?.distance, 1e-12);
    diag.findings.clearRetainingCapacity();
    try testing.expectError(error.Degenerate, pipeline.boolean(talloc.allocator(), &u, &far, .@"union", .{}, &diag, null));
    try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
    // Two boxes apart: nothing near
    var other = try box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer other.deinit();
    var v = try pipeline.boolean(talloc.allocator(), &other, &far, .@"union", .{}, &diag, &r);
    defer v.deinit();
    try testing.expect(r.near == null);
}

test "boolean: faces of a union the tolerance apart to rounding, moved far, are refused at_tolerance by the overlap rules (finds dt, dy)" {
    // Finds dt and dy: two boxes joined, a face of one the intersection tolerance from the
    // other's to a few roundings, past D27's band in place: made and sound. Moved far (to
    // 3e5) the distance falls in the band, and the overlap rules read the faces in one
    // plane (a plain comparison, `incidence.holds`) covering a region: two solids' faces on
    // each other, `faces_intersect`, NotValid. A decision the rules rest on at the
    // tolerance to rounding is refused, `at_tolerance` (`planar_faces.onPlaneOf`,
    // `planar_faces.place`), as the boolean refuses one. Nudged across the gap by more
    // than a rounding, into the tolerance or out of it, the union stays sound moved;
    // mirrored, nothing rounds
    const mirror = mat.Affine.mirror(vec.X3);
    for (MOVED_FINDS, 0..) |find, k| {
        var first = try fuzzPlaced(tol, find.first.size, find.first.lo, vec.Z3, 0, find.first.move, find.first.nudge);
        defer first.deinit();
        const whole = mat.Affine.translate(DR_SHIFT).compose(&mat.Affine.rotate(vec.normalized(find.axis).?, find.turn));
        for (find.nudges, 0..) |across, i| {
            errdefer std.debug.print("find {d}, the second box nudged {e} across the gap\n", .{ k, across });
            var nudge = find.second.nudge;
            nudge[find.across] = across;
            var second = try fuzzPlaced(tol, find.second.size, find.second.lo, find.second.axis, find.second.turn, find.second.move, nudge);
            defer second.deinit();
            var u = try sound(&first, &second, .@"union");
            defer u.deinit();
            for ([_]mat.Affine{ mirror, whole, whole.compose(&mirror) }, [_]bool{ false, i == 0, i == 0 }) |move, refused| {
                var diag = Diagnostics.init(talloc.allocator());
                defer diag.deinit();
                var placed = try transform.transform(talloc.allocator(), &u, &move, .{}, &diag);
                defer placed.deinit();
                if (!refused) {
                    overlap.check(talloc.allocator(), &placed, .{}, &diag) catch |e| {
                        std.debug.print("the overlap rules: {f}\n", .{diag});
                        return e;
                    };
                    continue;
                }
                try testing.expectError(error.Degenerate, overlap.check(talloc.allocator(), &placed, .{}, &diag));
                try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
            }
        }
    }
}

test "boolean: boxes whose faces in parallel planes the tolerance apart to rounding do not meet are joined either way round (find dx)" {
    // Find dx: a box's right face the intersection tolerance from a second box's left face
    // to a few roundings, the faces' regions apart (the first's bottom a zone over the
    // second's top). The union is made, and the overlap rules it runs on its result (its
    // features nearer than the minimum feature size) read the right face's corners in the
    // left face's plane (a plain comparison): the faces "in one plane", overlaid, their
    // edges a zone apart to rounding, refused `at_tolerance` with the boxes swapped only.
    // A corner at its reach of a plane to rounding outside the face is off the plane, as
    // the paves take it (`planar_faces.onPlaneOf`): the faces cross nowhere, and the union
    // is made either way round. Nudged within the tolerance or beyond it, and mirrored,
    // the two ways round agree
    const mirror = mat.Affine.mirror(vec.X3);
    var second = try fuzzPlaced(tol, DX_SECOND.size, DX_SECOND.lo, vec.Z3, 0, DX_SECOND.move, DX_SECOND.nudge);
    defer second.deinit();
    for (DX_NUDGES, 0..) |x, i| {
        var first = try fuzzPlaced(tol, DX_FIRST.size, DX_FIRST.lo, vec.Z3, 0, DX_FIRST.move, .{ x, DX_FIRST.nudge[1], DX_FIRST.nudge[2] });
        defer first.deinit();
        for ([_]?mat.Affine{ null, mirror }) |move| {
            errdefer std.debug.print("the first box nudged {e} along x, mirrored {}\n", .{ x, move != null });
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var a = if (move) |m| try transform.transform(talloc.allocator(), &first, &m, .{}, &diag) else try first.clone(talloc.allocator());
            defer a.deinit();
            var b = if (move) |m| try transform.transform(talloc.allocator(), &second, &m, .{}, &diag) else try second.clone(talloc.allocator());
            defer b.deinit();
            if (i == 0) {
                var forward = try sound(&a, &b, .@"union");
                defer forward.deinit();
                var swapped = try sound(&b, &a, .@"union");
                defer swapped.deinit();
                try testing.expectEqual(forward.counts(), swapped.counts());
                continue;
            }
            var forward = pipeline.boolean(talloc.allocator(), &a, &b, .@"union", .{}, &diag, null);
            defer if (forward) |*r| r.deinit() else |_| {};
            var swapped = pipeline.boolean(talloc.allocator(), &b, &a, .@"union", .{}, &diag, null);
            defer if (swapped) |*r| r.deinit() else |_| {};
            errdefer std.debug.print("forward {any}, swapped {any}: {f}\n", .{ if (forward) |r| r.counts() else |e| e, if (swapped) |r| r.counts() else |e| e, diag });
            if (forward) |r| {
                try testing.expectEqual(r.counts(), (try swapped).counts());
            } else |e| try testing.expectError(e, swapped);
        }
    }
}

test "boolean: a run of edges joined takes the line nearest its faces, mirrored, turned and either way round (find dw)" {
    // Find dw: a needle a chain of booleans left, its corner edge a run of two edges joined
    // (`simplify.hold`), each on a line of its own within the tolerance of the other. Of
    // the lines that hold the run, the least record was taken: mirrored, the records came
    // in another order, the edge took a line 1.5e-5 off one of its faces where in place it
    // took one 1e-5 off, and the solid's area differed by 4%. The line nearest the run's
    // faces' planes is taken (`offFaces`), wherever the solids are: here a small box's top
    // edge and a large box's, its top `DW_STEP` higher, joined along the sides; the tops
    // one plane, the large top's, so the joined edges take the large box's lines
    const mirror = mat.Affine.mirror(vec.X3);
    const turn = mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.3);
    var small = try box(DW_SMALL.lo, DW_SMALL.hi);
    defer small.deinit();
    var large = try box(DW_LARGE.lo, .{ DW_LARGE.hi[0], DW_LARGE.hi[1], DW_LARGE.hi[2] + DW_STEP });
    defer large.deinit();
    for ([_]?mat.Affine{ null, mirror, turn }) |move| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var a = if (move) |m| try transform.transform(talloc.allocator(), &small, &m, .{}, &diag) else try small.clone(talloc.allocator());
        defer a.deinit();
        var b = if (move) |m| try transform.transform(talloc.allocator(), &large, &m, .{}, &diag) else try large.clone(talloc.allocator());
        defer b.deinit();
        for ([2][2]*const Body{ .{ &a, &b }, .{ &b, &a } }) |pair| {
            var u = try sound(pair[0], pair[1], .@"union");
            defer u.deinit();
            try testing.expectEqual(@as(usize, 6), u.counts().faces);
            // Every edge between the top and a side: on the top's plane
            const up = if (move) |m| m.vector(vec.Z3) else vec.Z3;
            var joined: usize = 0;
            for (u.edges.items, 0..) |e, i| {
                if (e.flags.tombstone) continue;
                var top: ?@import("../geometry/surfaces.zig").Plane = null;
                for (traverse.coedgesOfEdge(&u, .of(@intCast(i)))) |c| {
                    if (c == .none) continue;
                    const f = u.loop(u.coedge(c).loop).face;
                    if (vec.dot(planar_faces.outward(&u, f), up) > 0.5) top = u.geometry.planes.items[u.face(f).surface.index];
                }
                const plane = top orelse continue;
                const curve = u.geometry.curve(e.curve);
                if (vec.distance(curve.eval(e.t0), curve.eval(e.t1)) < 4.5) continue;
                joined += 1;
                errdefer std.debug.print("edge {d}: {e} and {e} off the top's plane\n", .{ i, plane.height(curve.eval(e.t0)), plane.height(curve.eval(e.t1)) });
                try testing.expect(@abs(plane.height(curve.eval(e.t0))) < CLOSE);
                try testing.expect(@abs(plane.height(curve.eval(e.t1))) < CLOSE);
            }
            try testing.expectEqual(@as(usize, 2), joined);
        }
    }
}

test "boolean: a fin the intersection tolerance thick, moved far, is refused at the tolerance (find dr)" {
    // Find dr: a plate less a block turned 1e-6 about z leaves a fin of the plate between
    // the plate's side and the block's, 2.0000051e-5 across at its far edge, past D27's
    // band in place: made, its fin's faces sharing its tip edge. Moved far, the fin's far
    // edge read within the tolerance of the plate's side (a plain comparison): the two
    // faces in one plane, back to back, covering a region, which the overlap rules called
    // invalid (`faces_intersect`), then a pinch (`overlap.backToBack`). The fin's far edge
    // is the tolerance from the side's plane to rounding there, and the rules refuse it,
    // `at_tolerance` (`planar_faces.onPlaneOf`; finds dt, dy). The block nudged 1.99999e-5
    // leaves a fin edge 2.0000045e-5 long, the minimum feature size to rounding far out:
    // the transform's checker refuses it there first (`at_tolerance`, the edge-length rule a
    // verdict since find ky's review; `by_transform`). The block nudged so the fin is
    // thicker stays sound moved; mirrored alone the fin is as placed
    var plate = try fuzzPlaced(tol, DR_PLATE.size, DR_PLATE.lo, vec.Z3, 0, .{ 0, 0, 0 }, DR_PLATE.nudge);
    defer plate.deinit();
    const whole = mat.Affine.translate(DR_SHIFT).compose(&mat.Affine.rotate(vec.normalized(DR_AXIS).?, DR_TURN));
    const mirror = mat.Affine.mirror(vec.X3);
    for (DR_FINS) |fin| {
        errdefer std.debug.print("the block nudged {e} along x\n", .{fin.nudge});
        var block = try fuzzPlaced(tol, DR_BLOCK.size, DR_BLOCK.lo, vec.Z3, DR_BLOCK.turn, .{ 0, 0, 0 }, .{ fin.nudge, DR_BLOCK.nudge[1], DR_BLOCK.nudge[2] });
        defer block.deinit();
        var d = try sound(&plate, &block, .difference);
        defer d.deinit();
        for ([_]mat.Affine{ mirror, whole, whole.compose(&mirror) }, [_]bool{ false, fin.refused, fin.refused }) |move, refused| {
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            if (refused and fin.by_transform) {
                try testing.expectError(error.Degenerate, transform.transform(talloc.allocator(), &d, &move, .{}, &diag));
                try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
                continue;
            }
            var placed = try transform.transform(talloc.allocator(), &d, &move, .{}, &diag);
            defer placed.deinit();
            if (!refused) {
                overlap.check(talloc.allocator(), &placed, .{}, &diag) catch |e| {
                    std.debug.print("the overlap rules: {f}\n", .{diag});
                    return e;
                };
                continue;
            }
            try testing.expectError(error.Degenerate, overlap.check(talloc.allocator(), &placed, .{}, &diag));
            try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
        }
    }
}

test "pipeline: the top of a small box cut from a large plate has a point inside it wherever on the plate it lies, turned or not (audit G1)" {
    // Probe G1b: the result's top face lies in the plate's plane, its frame's origin at the
    // plate's corner, 1e6 away: summed about that origin, its shoelace came out backwards
    // and the face had no interior point
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var plate = try primitives.box(talloc.allocator(), tol, G1B_PLATE, G1B_PLATE, 1, false, &diag);
    defer plate.deinit();
    var drawn = try primitives.box(talloc.allocator(), tol, G1B_SIDE, G1B_SIDE, G1B_SIDE, true, &diag);
    defer drawn.deinit();
    for (G1B_AT) |at| for ([_]f64{ 0, 0.3 }) |turn| {
        errdefer std.debug.print("at {any}, turned {d}\n", .{ at, turn });
        const move = mat.Affine.translate(at).compose(&mat.Affine.rotate(vec.Z3, turn));
        var small = try transform.transform(talloc.allocator(), &drawn, &move, .{}, &diag);
        defer small.deinit();
        var part = try pipeline.boolean(talloc.allocator(), &plate, &small, .intersection, .{}, &diag, null);
        defer part.deinit();
        var faces: usize = 0;
        for (part.faces.items, 0..) |face, i| {
            if (face.flags.tombstone) continue;
            faces += 1;
            const p = (try overlap.facePoint(talloc.allocator(), &part, types.FaceIndex.of(i), &diag)) orelse return error.TestNoFacePoint;
            try testing.expect(vec.distance(p, vec.add(at, .{ 0, 0, -G1B_SIDE / 4 })) < G1B_SIDE);
        }
        try testing.expectEqual(@as(usize, 6), faces);
    };
}

test "pipeline: a small frame merged from two U-shaped halves keeps its outer loop first wherever it lies, mirrored, turned and either operand first" {
    talloc.begin();
    defer talloc.end();
    // Audit C6: the merged top's bridge removed, its outer loop and its hole told apart by
    // the checker's loop area, never by cross products of world coordinates
    for (C6_SIDES) |side| for (C6_PLACES) |at| for (C6_MIRRORS) |normal| for (C6_TURNS) |turn| for ([_]bool{ false, true }) |swap| {
        errdefer std.debug.print("side {e}, at {any}, mirror {any}, turn {d}, swapped {}\n", .{ side, at, normal, turn, swap });
        var halves: [2]Body = undefined;
        for (&halves, 0..) |*half, k| half.* = try c6Half(side, k == 1, turn, at, normal);
        defer for (&halves) |*half| half.deinit();
        var u = try sound(&halves[@intFromBool(swap)], &halves[@intFromBool(!swap)], .@"union");
        defer u.deinit();
        try testing.expectEqual(@as(usize, 10), u.counts().faces);
        const wall = side / C6_WALLS;
        const want = side * (side * side - (side - 2 * wall) * (side - 2 * wall));
        try testing.expectApproxEqRel(want, try volume(&u), 1e-6);
    };
}

/// Half of audit C6's frame, `side` across and as high, its walls `side / C6_WALLS` thick:
/// the U of x below `side / 2` (the right one when `right`), a box with its hole's half cut
/// out, then turned `turn` about z through its corner, moved to `at` and mirrored across the
/// plane through `at` normal to `normal` (none when zero).
fn c6Half(side: f64, right: bool, turn: f64, at: Vec3, normal: Vec3) !Body {
    const wall = side / C6_WALLS;
    const middle = side / 2;
    const lo: Vec3 = if (right) .{ middle, 0, 0 } else .{ 0, 0, 0 };
    const hi: Vec3 = if (right) .{ side, side, side } else .{ middle, side, side };
    var outer = try box(lo, hi);
    defer outer.deinit();
    var hole = try box(.{ if (right) -side else wall, wall, -side }, .{ if (right) side - wall else 2 * side, side - wall, 2 * side });
    defer hole.deinit();
    var u = try sound(&outer, &hole, .difference);
    defer u.deinit();
    var t = try turned(&u, .{ 0, 0, 0 }, vec.Z3, turn);
    defer t.deinit();
    var m = try moved(&t, at);
    if (vec.length(normal) == 0) return m;
    defer m.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return transform.transform(talloc.allocator(), &m, &mat.Affine.translate(at).compose(&mat.Affine.mirror(normal).compose(&mat.Affine.translate(vec.neg(at)))), .{}, &diag);
}

test "trimByPlane: a cut leaving a corner's prism whose ends are the zone wide to rounding is refused at the tolerance, by design, wherever the box lies (find nr)" {
    // The kept triangle's legs are 2 + √2 zones, so its area is the zone times half its
    // perimeter: a sliver, or made, by the cut's rounding. A hundredth of a zone either side
    // of it, one and the other
    talloc.begin();
    defer talloc.end();
    const trim = @import("trim.zig");
    const legs = 2 + @sqrt(2.0);
    for ([_]struct { off: f64, code: ?diagnostics.Code }{ .{ .off = -0.01, .code = .sliver_face }, .{ .off = 0, .code = .at_tolerance }, .{ .off = 0.01, .code = null } }) |cut| for (0..8) |k| {
        errdefer std.debug.print("{d} zones off, place {d}\n", .{ cut.off, k });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const x = 0.37 * @as(f64, @floatFromInt(k));
        var a = try box(.{ x, 0, x }, .{ 1 + x, 1, 1 + x });
        defer a.deinit();
        const deep = (legs + cut.off) * tol.zone / @sqrt(2.0);
        // The edge kept at (1 + x, ·, x): the normal's height there is 1/√2
        const normal: vec.Vec3 = .{ std.math.sqrt1_2, 0, -std.math.sqrt1_2 };
        if (trim.trimByPlane(talloc.allocator(), &a, normal, std.math.sqrt1_2 - deep, .{}, &diag, null)) |made| {
            var body = made;
            body.deinit();
            try testing.expectEqual(cut.code, null);
        } else |err| {
            try testing.expectEqual(error.Degenerate, err);
            try testing.expectEqual(cut.code, diag.first().?.code);
        }
    };
}

test "refuseInvalid: an edge too short among simplification's slivers is refused by design only where the checker finds no fault, a fault never hidden behind it (find ko's review)" {
    // A box's edge 0, its range cut to 1e-5: too short, and its end vertex off its curve,
    // a fault. Recorded as a sliver (`simplify.recordSlivers`), the fault is still what is
    // reported (`NotValid`), as it outranks every size; the find's own case, a sliver edge
    // alone, refused `edge_too_short` (`TooSmallEdge`), is fuzz_finds_test's find ko
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var body = try primitives.box(talloc.allocator(), tol, 1, 1, 1, false, &diag);
    defer body.deinit();
    const e = body.edge(.of(0));
    e.t1 = e.t0 + @as(f64, if (e.t1 > e.t0) 1e-5 else -1e-5);
    var checked = try check.run(talloc.allocator(), &body, .geometric);
    defer checked.deinit(talloc.allocator());
    var short = false;
    var fault = false;
    for (checked.findings.items) |g| if (g.severity == .failure) {
        if (g.code == .edge_too_short and g.entity.kind == .edge and g.entity.index == 0) short = true;
        if (g.code != .edge_too_short and g.code != .sliver_face) fault = true;
    };
    try testing.expect(short and fault);
    try testing.expectError(error.NotValid, pipeline.refuseInvalid(talloc.allocator(), &body, .geometric, &.{0}, &diag));
    try testing.expect(diag.first().?.code != .edge_too_short);
    diag.clear();
    // Not recorded, the same
    try testing.expectError(error.NotValid, pipeline.refuseInvalid(talloc.allocator(), &body, .geometric, &.{}, &diag));
}

test "refuseInvalid: of two edges too short, the one not among simplification's slivers is refused NotValid though a recorded one is stored first (find ko's review)" {
    // A unit square with its corner chamfered 1e-5 back along each side, extruded 1: the
    // chamfer's edges, bottom and top, 1.4e-5 long, made at a zone of 1e-7 and read at
    // 1e-5, are the checker's only failures, both `edge_too_short` (their vertices past
    // the zone apart, the chamfer's face wider than a sliver). Only the first stored
    // recorded, the second is the body's fault: refused first (`refuseInvalid`'s fault pass)
    // and kept, as `Refusals.add` keeps the first of one code, never the sliver's
    // `TooSmallEdge` in its place. Both recorded, the refusal is by design.
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const cut = 1e-5;
    var outline = try primitives.polygon(talloc.allocator(), Tolerance.fromZone(1e-7), &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 - cut }, .{ 1 - cut, 1 }, .{ 0, 1 } }, &diag);
    defer outline.deinit();
    var body = try sweep.extrude(talloc.allocator(), &outline, .{ 0, 0, 1 }, .{}, &diag);
    defer body.deinit();
    body.tol = tol;
    var checked = try check.run(talloc.allocator(), &body, .geometric);
    defer checked.deinit(talloc.allocator());
    var short: [2]u32 = undefined;
    var n: usize = 0;
    for (checked.findings.items) |g| if (g.severity == .failure) {
        try testing.expectEqual(diagnostics.Code.edge_too_short, g.code);
        try testing.expectEqual(diagnostics.EntityKind.edge, g.entity.kind);
        try testing.expect(n < short.len);
        short[n] = g.entity.index;
        n += 1;
    };
    try testing.expectEqual(short.len, n);
    std.mem.sort(u32, &short, {}, std.sort.asc(u32));
    try testing.expectError(error.NotValid, pipeline.refuseInvalid(talloc.allocator(), &body, .geometric, short[0..1], &diag));
    const found = diag.first().?;
    try testing.expectEqual(diagnostics.Code.edge_too_short, found.code);
    try testing.expectEqual(diagnostics.EntityKind.edge, found.entity.kind);
    try testing.expectEqual(short[1], found.entity.index);
    diag.clear();
    // Both recorded, by design
    try testing.expectError(error.TooSmallEdge, pipeline.refuseInvalid(talloc.allocator(), &body, .geometric, &short, &diag));
}

test "boolean: a plate's top given a box's top tilted a hair, then a flush box's flat top, the volume each moved reported, mirrored, turned either way and either operand first (find kq's family)" {
    // Find kq (run 179671 of a locus_solids session on 89c84233): a box turned 1e-6 rad
    // about x under a plate 200 wide (zone 1e-4), its top 2e-6 to 4e-6 above the plate's;
    // both planes held the group and tied by what they move (D28), and the union gave the
    // plate's top the box's plane, 1e-4 off its corners at either end, reported. A box
    // flush with that top then gave the face back a flat plane 1e-7 from its corners: the
    // face moved 0.04 in volume, and the report, reading its corners alone, said 0.004
    // (`fragmentShift`). Each chain's steps hold the identities to what they report
    talloc.begin();
    defer talloc.end();
    for (KQ_TURNS) |turn| for (KQ_AXES) |axis| for (KQ_MIRRORS) |normal| {
        errdefer std.debug.print("turn {e} about {any}, mirror {any}\n", .{ turn, axis, normal });
        var operands = try kqOperands(turn, axis, normal);
        defer for (&operands) |*body| body.deinit();
        try expectIdentitiesMerged(&operands[0], &operands[1]);
        try expectIdentitiesMerged(&operands[1], &operands[0]);
        // The second step from the first's result either way round
        for ([2][2]usize{ .{ 0, 1 }, .{ 1, 0 } }) |order| {
            var joined = try sound(&operands[order[0]], &operands[order[1]], .@"union");
            defer joined.deinit();
            try expectIdentitiesMerged(&joined, &operands[2]);
            try expectIdentitiesMerged(&operands[2], &joined);
        }
    };
}

/// Find kq's operands as the fuzzer placed them: the box turned `turn` about `axis`, the
/// plate (zone 1e-4) and the box flush with the plate's top, mirrored in the plane through
/// the origin normal to `normal` (none when zero).
fn kqOperands(turn: f64, axis: Vec3, normal: Vec3) ![3]Body {
    const zone_4 = Tolerance.fromZone(1e-4);
    var placed: [3]Body = undefined;
    placed[0] = try fuzzPlaced(tol, .{ 2, 2, 4 }, .{ 2, 2, 0 }, axis, turn, .{ 0, 1, 0.5 }, .{ -2e-5, 0, 0 });
    errdefer placed[0].deinit();
    placed[1] = try fuzzPlaced(zone_4, .{ 200, 200, 3 }, .{ -98, -98, 1 }, vec.X3, 1e-9, .{ 0, 0, 0.5 }, .{ 5e-5, 0, 0 });
    errdefer placed[1].deinit();
    placed[2] = try fuzzPlaced(tol, .{ 2, 2, 1 }, .{ 2, 2, 3 }, vec.X3, 0, .{ 0, 0, 0.5 }, .{ -2.0000000006394886e-4, -5e-5, 0 });
    if (vec.length(normal) == 0) return placed;
    defer for (&placed) |*body| body.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var flipped: [3]Body = undefined;
    var made: usize = 0;
    errdefer for (flipped[0..made]) |*body| body.deinit();
    for (&placed, &flipped) |*body, *out| {
        out.* = try transform.transform(talloc.allocator(), body, &mat.Affine.mirror(normal), .{}, &diag);
        made += 1;
    }
    return flipped;
}

/// The pyramid over a regular polygon of `n` corners on the unit circle, 1 high, its base a fan
/// about the origin: `n` sides about the apex.
fn crowdedPyramid(n: usize) !Body {
    const allocator = talloc.allocator();
    const points = try allocator.alloc(Vec3, n + 2);
    defer allocator.free(points);
    const triangles = try allocator.alloc([3]u32, 2 * n);
    defer allocator.free(triangles);
    points[0] = .{ 0, 0, 1 };
    points[1] = .{ 0, 0, 0 };
    for (0..n) |i| {
        const t = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
        points[2 + i] = .{ @cos(t), @sin(t), 0 };
        const here: u32 = @intCast(2 + i);
        const next: u32 = @intCast(2 + (i + 1) % n);
        triangles[2 * i] = .{ 0, here, next };
        triangles[2 * i + 1] = .{ 1, next, here };
    }
    return polyhedron(points, triangles);
}

test "boolean: a solid with many sides about one corner is joined and cut as one with few (find ug: 64 faces or edges near a vertex were refused, a box far away or not)" {
    talloc.begin();
    defer talloc.end();
    for (CROWD_SIDES) |n| {
        var pyramid = try crowdedPyramid(n);
        defer pyramid.deinit();
        const sides: f64 = @floatFromInt(n);
        try testing.expectApproxEqRel(sides * @sin(2 * std.math.pi / sides) / 6, try volume(&pyramid), CLOSE);
        for (CROWD_BOXES, 0..) |b, i| {
            errdefer std.debug.print("{d} sides, box {d}\n", .{ n, i });
            var other = try box(b.lo, b.hi);
            defer other.deinit();
            try expectIdentities(&pyramid, &other);
            try expectIdentities(&other, &pyramid);
        }
    }
}
