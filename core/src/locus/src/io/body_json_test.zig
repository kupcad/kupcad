const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const nurbs = @import("../geometry/nurbs.zig");
const types = @import("../topology/types.zig");
const Body = @import("../topology/body.zig").Body;
const check = @import("../topology/check.zig");
const euler = @import("../topology/euler.zig");
const body_json = @import("body_json.zig");
const check_test = @import("../topology/check_test.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const sweep_test = @import("../construct/sweep_test.zig");
const transform = @import("../construct/transform.zig");
const Affine = @import("../math/mat.zig").Affine;

/// How far off unit a corrupted axis is in the frame tests: past the 64 ulps of
/// `geometry.orthonormal` by a hundredfold, yet a hair to the eye.
const AXIS_OFF: f64 = 1e-12;
/// Where the frame tests move their records far out.
const FAR = vec.Vec3{ 3e5, -3e5, 3e5 };

test "dump and load: a tetrahedron round-trips to the same bytes, the same hash, and a valid body" {
    var b = try check_test.tetrahedron(testing.allocator);
    defer b.deinit();
    const text = try body_json.dump(testing.allocator, &b);
    defer testing.allocator.free(text);
    try testing.expect(std.mem.startsWith(u8, text, "{\n  \"version\": 1,"));
    var loaded = try body_json.load(testing.allocator, text);
    defer loaded.deinit();
    try testing.expectEqual(b.counts(), loaded.counts());
    try testing.expectEqual(b.tol.zone, loaded.tol.zone);
    var report = try check.run(testing.allocator, &loaded, .geometric);
    defer report.deinit(testing.allocator);
    try testing.expect(report.ok());
    const again = try body_json.dump(testing.allocator, &loaded);
    defer testing.allocator.free(again);
    try testing.expectEqualStrings(text, again);
    try testing.expectEqual(try body_json.hash(testing.allocator, &b), try body_json.hash(testing.allocator, &loaded));
}

test "dump is canonical: tombstoned entities are skipped and the rest renumbered, so the hash ignores history" {
    var b = try check_test.tetrahedron(testing.allocator);
    defer b.deinit();
    const h = try body_json.hash(testing.allocator, &b);
    // A spur made and killed again leaves tombstones; the dump is the same
    const l = b.face(types.FaceIndex.of(0)).first_loop;
    const first = b.loop(l).first;
    const from = b.coedgeEnd(first);
    const p = try b.geometry.addPoint(testing.allocator, .{ 5, 5, 5 });
    const line = try b.geometry.addLine(testing.allocator, .{ .o = b.point(from), .d = vec.Z3 });
    const spur = try euler.mevSpur(&b, l, first, from, p, .{ .curve = line, .t0 = 0, .t1 = 1 });
    try testing.expect(try body_json.hash(testing.allocator, &b) != h);
    try euler.kevSpur(&b, spur.out);
    // The geometry keeps the unused point and line (geometry is never tombstoned), so the
    // text differs there; the topology tables are the same as before
    const text = try body_json.dump(testing.allocator, &b);
    defer testing.allocator.free(text);
    var loaded = try body_json.load(testing.allocator, text);
    defer loaded.deinit();
    try testing.expectEqual(@as(usize, 4), loaded.vertices.items.len);
    try testing.expectEqual(@as(usize, 6), loaded.edges.items.len);
    try testing.expectEqual(@as(usize, 12), loaded.coedges.items.len);
    var report = try check.run(testing.allocator, &loaded, .geometric);
    defer report.deinit(testing.allocator);
    try testing.expect(report.ok());
}

test "load refuses a hostile text: wrong version, an index past its table, an unknown kind" {
    var b = try check_test.tetrahedron(testing.allocator);
    defer b.deinit();
    const text = try body_json.dump(testing.allocator, &b);
    defer testing.allocator.free(text);
    try testing.expectError(error.Malformed, body_json.load(testing.allocator, "not json"));
    try testing.expectError(error.Malformed, body_json.load(testing.allocator, "{}"));
    const wrong_version = try std.mem.replaceOwned(u8, testing.allocator, text, "\"version\": 1", "\"version\": 2");
    defer testing.allocator.free(wrong_version);
    try testing.expectError(error.Malformed, body_json.load(testing.allocator, wrong_version));
    const bad_index = try std.mem.replaceOwned(u8, testing.allocator, text, "\"start\": 0", "\"start\": 99");
    defer testing.allocator.free(bad_index);
    try testing.expectError(error.Malformed, body_json.load(testing.allocator, bad_index));
    const bad_kind = try std.mem.replaceOwned(u8, testing.allocator, text, "\"kind\": \"plane\"", "\"kind\": \"blob\"");
    defer testing.allocator.free(bad_kind);
    try testing.expectError(error.Malformed, body_json.load(testing.allocator, bad_kind));
    // Nothing leaks on any refusal (the testing allocator checks)
}

/// A tetrahedron's dump with its `"tags": []` replaced by `rows`, the caller's to free.
fn withTagRows(rows: []const u8) ![]u8 {
    var b = try check_test.tetrahedron(testing.allocator);
    defer b.deinit();
    const text = try body_json.dump(testing.allocator, &b);
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "\"tags\": []") != null);
    const tagged = try std.mem.concat(testing.allocator, u8, &.{ "\"tags\": [", rows, "]" });
    defer testing.allocator.free(tagged);
    return std.mem.replaceOwned(u8, testing.allocator, text, "\"tags\": []", tagged);
}

test "load refuses a tag row whose parent is itself, past it or past the table, or untagged where its source makes none (audit G2)" {
    // Each walk up the table (`descendsFrom`, `nameOf`) recursed for ever on a row naming
    // itself, and indexed past the rows on a parent past the table. A named first row
    // gives every case an earlier tag to name.
    const named = "{ \"op\": 1, \"source\": \"named\", \"a\": 7, \"b\": 0 }, ";
    const refused = [_][]const u8{
        named ++ "{ \"op\": 2, \"source\": \"split\", \"a\": 2, \"b\": 0 }",
        named ++ "{ \"op\": 2, \"source\": \"split\", \"a\": 3, \"b\": 0 }",
        named ++ "{ \"op\": 2, \"source\": \"split\", \"a\": 0, \"b\": 0 }",
        named ++ "{ \"op\": 2, \"source\": \"merged\", \"a\": 1, \"b\": 2 }",
        named ++ "{ \"op\": 2, \"source\": \"merged\", \"a\": 7, \"b\": 1 }",
        named ++ "{ \"op\": 2, \"source\": \"merged\", \"a\": 0, \"b\": 1 }",
        named ++ "{ \"op\": 2, \"source\": \"pair\", \"a\": 2, \"b\": 1 }",
        named ++ "{ \"op\": 2, \"source\": \"pair\", \"a\": 1, \"b\": 4294967295 }",
        // Two rows naming each other: the second is past the first
        named ++ "{ \"op\": 2, \"source\": \"split\", \"a\": 3, \"b\": 0 }, { \"op\": 2, \"source\": \"split\", \"a\": 2, \"b\": 0 }",
    };
    for (refused) |rows| {
        errdefer std.debug.print("rows: {s}\n", .{rows});
        const text = try withTagRows(rows);
        defer testing.allocator.free(text);
        try testing.expectError(error.Malformed, body_json.load(testing.allocator, text));
    }
    // Parents before their rows load, each walk ending at the named root; a pair's parent
    // may be untagged, as `Table.pair` takes it
    const text = try withTagRows(named ++
        "{ \"op\": 2, \"source\": \"split\", \"a\": 1, \"b\": 0 }, " ++
        "{ \"op\": 3, \"source\": \"merged\", \"a\": 2, \"b\": 1 }, " ++
        "{ \"op\": 4, \"source\": \"pair\", \"a\": 0, \"b\": 3 }");
    defer testing.allocator.free(text);
    var loaded = try body_json.load(testing.allocator, text);
    defer loaded.deinit();
    const t = &loaded.tags;
    try testing.expectEqual(@as(?u32, 7), t.nameOf(types.Tag.of(2)));
    try testing.expect(try t.descendsFrom(testing.allocator, types.Tag.of(4), types.Tag.of(1)));
    try testing.expect(!try t.descendsFrom(testing.allocator, types.Tag.of(1), types.Tag.of(4)));
    // And dumped, they load again as they were
    try testing.expectEqual(@as(usize, 4), t.rows.items.len);
    const again = try body_json.dump(testing.allocator, &loaded);
    defer testing.allocator.free(again);
    var reloaded = try body_json.load(testing.allocator, again);
    defer reloaded.deinit();
    try testing.expectEqualSlices(@import("../topology/tags.zig").Row, t.rows.items, reloaded.tags.rows.items);
}

test "load and walk: a file whose merges reuse earlier rows is walked in time linear in its rows" {
    // A valid file of named rows and 300 merges, each of the two rows before it: walked
    // path by path (`descendsFrom`) it took time exponential in the rows, a host reading
    // a 64 KB file could hang; each row is visited once.
    var rows: std.ArrayList(u8) = .empty;
    defer rows.deinit(testing.allocator);
    try rows.appendSlice(testing.allocator, "{ \"op\": 1, \"source\": \"named\", \"a\": 7, \"b\": 0 }, { \"op\": 1, \"source\": \"named\", \"a\": 8, \"b\": 0 }, { \"op\": 1, \"source\": \"named\", \"a\": 9, \"b\": 0 }");
    const merges = 300;
    for (0..merges) |k| try rows.print(testing.allocator, ", {{ \"op\": 2, \"source\": \"merged\", \"a\": {d}, \"b\": {d} }}", .{ k + 3, k + 2 });
    const text = try withTagRows(rows.items);
    defer testing.allocator.free(text);
    var loaded = try body_json.load(testing.allocator, text);
    defer loaded.deinit();
    const last = types.Tag.of(merges + 3);
    try testing.expect(!try loaded.tags.descendsFrom(testing.allocator, last, types.Tag.of(1)));
    try testing.expect(try loaded.tags.descendsFrom(testing.allocator, last, types.Tag.of(2)));
}

test "every geometry kind survives the round trip" {
    var b = Body.init(testing.allocator, @import("../tolerance.zig").Tolerance.fromZone(1e-5));
    defer b.deinit();
    const g = &b.geometry;
    const a = testing.allocator;
    _ = try g.addPoint(a, .{ 1, 2, 3 });
    const line = try g.addLine(a, .{ .o = .{ 0, 0, 0 }, .d = vec.Z3 });
    const circle = try g.addCircle(a, .{ .c = .{ 0, 0, 0 }, .x = vec.X3, .y = vec.Y3, .r = 2 });
    _ = try g.addEllipse(a, .{ .c = .{ 0, 0, 0 }, .x = vec.X3, .y = vec.Y3, .a = 2, .b = 1 });
    var arc = try nurbs.circleArc(a, vec.ZERO3, vec.X3, vec.Y3, 1, 0, 3);
    defer arc.deinit(a);
    const nc = try g.addNurbsCurve(a, arc.view());
    _ = try g.addPlane(a, .{ .frame = geometry.Frame.world });
    _ = try g.addCylinder(a, .{ .frame = geometry.Frame.world, .r = 2 });
    _ = try g.addCone(a, .{ .frame = geometry.Frame.world, .r = 2, .half_angle = 0.3 });
    _ = try g.addSphere(a, .{ .frame = geometry.Frame.world, .r = 2 });
    _ = try g.addTorus(a, .{ .frame = geometry.Frame.world, .major = 5, .minor = 1 });
    _ = try g.addExtrusion(a, circle, vec.Z3);
    _ = try g.addRevolution(a, line, geometry.Frame.fromAxis(.{ 3, 0, 0 }, vec.Y3));
    var swept = try nurbs.extrusion(a, arc.view(), vec.Z3, 0, 5);
    defer swept.deinit(a);
    _ = try g.addNurbsSurface(a, swept.view());
    _ = try g.addLine2(a, .{ .o = .{ 0, 0 }, .d = .{ 1, 0 } });
    _ = try g.addCircle2(a, .{ .c = .{ 1, 1 }, .r = 2 });
    const knots = [_]f64{ 0, 0, 1, 1 };
    const pts = [_]vec.Vec3{ .{ 0, 0, 1 }, .{ 1, 1, 1 } };
    _ = try g.addNurbs2(a, .{ .degree = 1, .knots = &knots, .points = &pts });
    _ = try b.tags.named(a, 1, 7);
    _ = try b.tags.split(a, 2, types.Tag.of(1));
    _ = nc;
    const text = try body_json.dump(a, &b);
    defer a.free(text);
    var loaded = try body_json.load(a, text);
    defer loaded.deinit();
    const again = try body_json.dump(a, &loaded);
    defer a.free(again);
    try testing.expectEqualStrings(text, again);
    try testing.expectEqual(@as(usize, 2), loaded.tags.rows.items.len);
    try testing.expectApproxEqAbs(@as(f64, 2), vec.length(loaded.geometry.curve(geometry.CurveRef.of(.circle, 0)).eval(1)), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 1), vec.length(loaded.geometry.curve(geometry.CurveRef.of(.nurbs, 0)).eval(1.5)), 1e-12);
    const rev = loaded.geometry.surface(geometry.SurfaceRef.of(.revolution, 0));
    try testing.expectApproxEqAbs(@as(f64, 0), rev.eval(0, 0)[1], 1e-12);
}

test "dump and load: a face's attribute round-trips, and a file written before it reads as none" {
    const a = testing.allocator;
    var b = try check_test.tetrahedron(a);
    defer b.deinit();
    for (b.faces.items, 0..) |*f, i| f.attribute = @intCast(10 * i);
    const text = try body_json.dump(a, &b);
    defer a.free(text);
    var back = try body_json.load(a, text);
    defer back.deinit();
    for (b.faces.items, back.faces.items) |x, y| try testing.expectEqual(x.attribute, y.attribute);
    // The same file without the field: every face's attribute is 0
    var old: std.ArrayList(u8) = .empty;
    defer old.deinit(a);
    var rest: []const u8 = text;
    while (std.mem.indexOf(u8, rest, "\"attribute\"")) |at| {
        // From the comma ending the line before to the end of the field's line
        const comma = std.mem.lastIndexOfScalar(u8, rest[0..at], ',').?;
        try old.appendSlice(a, rest[0..comma]);
        rest = rest[std.mem.indexOfScalarPos(u8, rest, at, '\n').?..];
    }
    try old.appendSlice(a, rest);
    try testing.expect(std.mem.indexOf(u8, old.items, "attribute") == null);
    var older = try body_json.load(a, old.items);
    defer older.deinit();
    for (older.faces.items) |f| try testing.expectEqual(@as(u32, 0), f.attribute);
}

/// A body holding one record of each kind with a frame, axes or a direction, moved by
/// `move`'s linear part (turned, mirrored) and its offset, its axes as `transform` maps a
/// similarity's: mapped and renormalized.
fn framedRecords(move: *const Affine) !Body {
    var b = Body.init(testing.allocator, Tolerance.fromZone(1e-5));
    errdefer b.deinit();
    const g = &b.geometry;
    const a = testing.allocator;
    const dir = struct {
        fn of(m: *const Affine, d: vec.Vec3) vec.Vec3 {
            return vec.normalized(m.vector(d)).?;
        }
    }.of;
    var frame = geometry.Frame.world;
    frame = .{ .origin = move.point(frame.origin), .x = dir(move, frame.x), .y = dir(move, frame.y), .z = dir(move, frame.z) };
    const line = try g.addLine(a, .{ .o = move.point(.{ 1, 0, 0 }), .d = dir(move, vec.Z3) });
    const circle = try g.addCircle(a, .{ .c = move.point(vec.ZERO3), .x = frame.x, .y = frame.y, .r = 2 });
    _ = try g.addEllipse(a, .{ .c = move.point(vec.ZERO3), .x = frame.x, .y = frame.y, .a = 2, .b = 1 });
    _ = try g.addPlane(a, .{ .frame = frame });
    _ = try g.addCylinder(a, .{ .frame = frame, .r = 2 });
    _ = try g.addCone(a, .{ .frame = frame, .r = 2, .half_angle = 0.3 });
    _ = try g.addSphere(a, .{ .frame = frame, .r = 2 });
    _ = try g.addTorus(a, .{ .frame = frame, .major = 5, .minor = 1 });
    _ = try g.addExtrusion(a, circle, frame.z);
    _ = try g.addRevolution(a, line, frame);
    return b;
}

/// The moves the frame tests take their records through: in place, turned about a slant
/// axis, mirrored in x, y and z, far out, and far out turned and mirrored.
fn frameMoves() [7]Affine {
    const turn = Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.7);
    return .{
        Affine.translate(vec.ZERO3),
        turn,
        Affine.mirror(vec.X3),
        Affine.mirror(vec.Y3),
        Affine.mirror(vec.Z3),
        Affine.translate(FAR),
        Affine.translate(FAR).compose(&turn.compose(&Affine.mirror(vec.Y3))),
    };
}

test "load refuses a frame, axes or a direction not orthonormal, and takes them turned, mirrored and far (audit G3)" {
    // Probe G3: a unit box whose planes have no normal loaded, the checker passed it and
    // its mass was 0
    {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var box = try primitives.box(testing.allocator, Tolerance.fromZone(1e-5), 1, 1, 1, false, &diag);
        defer box.deinit();
        for (box.geometry.planes.items) |*plane| plane.frame.z = vec.ZERO3;
        const text = try body_json.dump(testing.allocator, &box);
        defer testing.allocator.free(text);
        try testing.expectError(error.Malformed, body_json.load(testing.allocator, text));
    }
    const Corrupt = struct {
        fn planeNoNormal(g: *@import("../geometry/arena.zig").Geometry) void {
            g.planes.items[0].frame.z = vec.ZERO3;
        }
        fn planeLongX(g: *@import("../geometry/arena.zig").Geometry) void {
            g.planes.items[0].frame.x = vec.scale(g.planes.items[0].frame.x, 1 + AXIS_OFF);
        }
        fn planeLeaningY(g: *@import("../geometry/arena.zig").Geometry) void {
            const f = &g.planes.items[0].frame;
            f.y = vec.normalized(vec.addScaled(f.y, f.x, AXIS_OFF)).?;
        }
        fn cylinderShortZ(g: *@import("../geometry/arena.zig").Geometry) void {
            g.cylinders.items[0].frame.z = vec.scale(g.cylinders.items[0].frame.z, 1 - AXIS_OFF);
        }
        fn coneLeaningX(g: *@import("../geometry/arena.zig").Geometry) void {
            const f = &g.cones.items[0].frame;
            f.x = vec.normalized(vec.addScaled(f.x, f.z, AXIS_OFF)).?;
        }
        fn sphereScaled(g: *@import("../geometry/arena.zig").Geometry) void {
            const f = &g.spheres.items[0].frame;
            f.x = vec.scale(f.x, 2);
            f.y = vec.scale(f.y, 2);
            f.z = vec.scale(f.z, 2);
        }
        fn torusNoX(g: *@import("../geometry/arena.zig").Geometry) void {
            g.tori.items[0].frame.x = vec.ZERO3;
        }
        fn revolutionLongY(g: *@import("../geometry/arena.zig").Geometry) void {
            g.revolutions.items[0].frame.y = vec.scale(g.revolutions.items[0].frame.y, 1 + AXIS_OFF);
        }
        fn extrusionLong(g: *@import("../geometry/arena.zig").Geometry) void {
            g.extrusions.items[0].d = vec.scale(g.extrusions.items[0].d, 1 + AXIS_OFF);
        }
        fn lineNoDirection(g: *@import("../geometry/arena.zig").Geometry) void {
            g.lines.items[0].d = vec.ZERO3;
        }
        fn lineLong(g: *@import("../geometry/arena.zig").Geometry) void {
            g.lines.items[0].d = vec.scale(g.lines.items[0].d, 2);
        }
        fn circleLeaning(g: *@import("../geometry/arena.zig").Geometry) void {
            const c = &g.circles.items[0];
            c.y = vec.normalized(vec.addScaled(c.y, c.x, AXIS_OFF)).?;
        }
        fn ellipseShortX(g: *@import("../geometry/arena.zig").Geometry) void {
            g.ellipses.items[0].x = vec.scale(g.ellipses.items[0].x, 1 - AXIS_OFF);
        }
    };
    const corruptions = [_]*const fn (*@import("../geometry/arena.zig").Geometry) void{
        Corrupt.planeNoNormal, Corrupt.planeLongX,      Corrupt.planeLeaningY, Corrupt.cylinderShortZ,
        Corrupt.coneLeaningX,  Corrupt.sphereScaled,    Corrupt.torusNoX,      Corrupt.revolutionLongY,
        Corrupt.extrusionLong, Corrupt.lineNoDirection, Corrupt.lineLong,      Corrupt.circleLeaning,
        Corrupt.ellipseShortX,
    };
    for (frameMoves(), 0..) |move, m| {
        errdefer std.debug.print("move {d}\n", .{m});
        // As made: every record loads
        {
            var b = try framedRecords(&move);
            defer b.deinit();
            const text = try body_json.dump(testing.allocator, &b);
            defer testing.allocator.free(text);
            var loaded = try body_json.load(testing.allocator, text);
            loaded.deinit();
        }
        for (corruptions, 0..) |corrupt, k| {
            errdefer std.debug.print("corruption {d}\n", .{k});
            var b = try framedRecords(&move);
            defer b.deinit();
            corrupt(&b.geometry);
            const text = try body_json.dump(testing.allocator, &b);
            defer testing.allocator.free(text);
            try testing.expectError(error.Malformed, body_json.load(testing.allocator, text));
        }
    }
}

test "body json: an edge's record of how far it lies off its faces is written where it has one, read back the same, and none where a file has no such field" {
    const tol = Tolerance.fromZone(1e-5);
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var body = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
    defer body.deinit();
    const plain = try body_json.dump(testing.allocator, &body);
    defer testing.allocator.free(plain);
    try testing.expect(std.mem.indexOf(u8, plain, "off_face") == null);
    body.edges.items[3].off_face = 0.3 * tol.zone;
    const text = try body_json.dump(testing.allocator, &body);
    defer testing.allocator.free(text);
    try testing.expectEqual(1, std.mem.count(u8, text, "off_face"));
    var back = try body_json.load(testing.allocator, text);
    defer back.deinit();
    for (body.edges.items, back.edges.items) |a, b| try testing.expectEqual(a.off_face, b.off_face);
}

test "load refuses a surface of revolution whose frame does not name its generator's side of the axis, and takes what a revolve makes, to the zone past the axis, moved, mirrored and scaled (review of m5-sweeps: a place on such a surface was sought on the wrong side)" {
    const allocator = testing.allocator;
    const tol = Tolerance.fromZone(1e-5);
    const pi = std.math.pi;
    const wave = [_]vec.Vec4{ .{ 1, 0, 0, 1 }, .{ 1.6, 0.5, 0, 1 }, .{ 0.7, 1.2, 0, 1 }, .{ 1.2, 2, 0, 1 } };
    // From the axis to it, dipping a part of the zone past it first
    const dip = [_]vec.Vec4{ .{ 0, 0, 0, 1 }, .{ -0.5 * tol.zone, 0.5, 0, 1 }, .{ 1.2, 1.5, 0, 1 }, .{ 0, 2, 0, 1 } };
    const Kind = enum { on_axis, past_axis, short_of_axis, dipping, beside };
    for (std.enums.values(Kind)) |kind| for ([_]f64{ 1, 2 * pi }) |angle| {
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        errdefer std.debug.print("{t}, turned {d}: {f}\n", .{ kind, angle, diag });
        // Half an ellipse from pole to pole, its poles on the axis or within the zone of it, or a
        // spline, and the straight way back
        const pole: f64 = switch (kind) {
            .on_axis, .dipping, .beside => 0,
            .past_axis => -0.9 * tol.zone,
            .short_of_axis => 0.9 * tol.zone,
        };
        const oval: curves.Curve = .{ .ellipse = .{ .c = .{ pole, 0, 0 }, .x = vec.Y3, .y = vec.neg(vec.X3), .a = 1.5, .b = 0.8 } };
        const knots = [_]f64{ 0, 0, 0, 0, 1, 1, 1, 1 };
        var profile = switch (kind) {
            .on_axis, .past_axis, .short_of_axis => try sweep_test.arcSheet(oval, pi, 2 * pi, &.{}, &diag),
            .dipping => try sweep_test.arcSheet(.{ .nurbs = .{ .degree = 3, .knots = &knots, .points = &dip } }, 0, 1, &.{}, &diag),
            .beside => try sweep_test.arcSheet(.{ .nurbs = .{ .degree = 3, .knots = &knots, .points = &wave } }, 0, 1, &.{.{ 0.5, 1, 0 }}, &diag),
        };
        defer profile.deinit();
        var solid = try sweep.revolve(allocator, &profile, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer solid.deinit();
        for ([_]Affine{
            .identity,
            Affine.scaleBy(@splat(1e3)),
            Affine.scaleBy(@splat(0.5)),
            Affine.translate(FAR).compose(&Affine.mirror(vec.Y3).compose(&Affine.rotateAbout(vec.ZERO3, vec.normalized(.{ 1, 2, 3 }).?, 0.7))),
        }) |map| {
            var moved = try transform.transform(allocator, &solid, &map, .{}, &diag);
            defer moved.deinit();
            const text = try body_json.dump(allocator, &moved);
            defer allocator.free(text);
            var back = try body_json.load(allocator, text);
            defer back.deinit();
            try testing.expect(back.geometry.revolutions.items.len > 0);
            // The frame turned about its own axis: the same surface, its angles from elsewhere
            for ([_]f64{ 1e-3, -0.3, pi / 2.0, pi }) |turned| {
                errdefer std.debug.print("the frame turned {d}\n", .{turned});
                const kept = moved.geometry.revolutions.items[0].frame;
                defer moved.geometry.revolutions.items[0].frame = kept;
                const by = Affine.rotateAbout(vec.ZERO3, kept.z, turned);
                moved.geometry.revolutions.items[0].frame.x = by.vector(kept.x);
                moved.geometry.revolutions.items[0].frame.y = by.vector(kept.y);
                const other = try body_json.dump(allocator, &moved);
                defer allocator.free(other);
                try testing.expectError(error.GeneratorOffFrame, body_json.load(allocator, other));
            }
        }
    };
}
