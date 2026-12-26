const std = @import("std");
const testing = std.testing;
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const primitives = @import("../construct/primitives.zig");
const test_bodies = @import("../construct/test_bodies.zig");
const step_write = @import("step_write.zig");
const vec = @import("../math/vec.zig");
const types = @import("../topology/types.zig");
const Body = @import("../topology/body.zig").Body;
const helpers = @import("../boolean/pipeline_test.zig");
const decompose = @import("../construct/decompose.zig");
const step_audit = @import("step_audit_test.zig");

const tol = Tolerance.fromZone(1e-5);

fn count(text: []const u8, needle: []const u8) usize {
    return std.mem.count(u8, text, needle);
}

test "step: the header's FILE_NAME has ISO 10303-21's seven parameters, its author and organization lists" {
    // name, time stamp, author (a list), organization (a list), preprocessor, originating
    // system, authorization: written as strings, the author and organization were two
    // unresolved references to OpenCascade's reader (its check list, every file)
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
    defer b.deinit();
    const text = try step_write.write(testing.allocator, &.{&b});
    defer testing.allocator.free(text);
    try step_audit.expectKept(text, &.{&b});
    const start = (std.mem.indexOf(u8, text, "\nFILE_NAME(") orelse return error.TestUnexpectedResult) + "\nFILE_NAME(".len;
    const end = std.mem.indexOfPos(u8, text, start, ");\n") orelse return error.TestUnexpectedResult;
    // The parameters, split at the commas outside parentheses and strings
    var params: [8][]const u8 = undefined;
    var n: usize = 0;
    var depth: usize = 0;
    var quoted = false;
    var from = start;
    for (text[start..end], start..) |c, i| {
        switch (c) {
            '\'' => quoted = !quoted,
            '(' => depth += @intFromBool(!quoted),
            ')' => depth -= @intFromBool(!quoted),
            ',' => if (!quoted and depth == 0) {
                if (n == params.len) return error.TestUnexpectedResult;
                params[n] = text[from..i];
                n += 1;
                from = i + 1;
            },
            else => {},
        }
    }
    if (n == params.len) return error.TestUnexpectedResult;
    params[n] = text[from..end];
    n += 1;
    try testing.expectEqual(7, n);
    for (params[0..n], 0..) |param, k| {
        const list = k == 2 or k == 3;
        errdefer std.debug.print("parameter {d}: {s}\n", .{ k, param });
        try testing.expectEqual(list, std.mem.startsWith(u8, param, "(") and std.mem.endsWith(u8, param, ")"));
        if (!list) try testing.expect(std.mem.startsWith(u8, param, "'") and std.mem.endsWith(u8, param, "'"));
    }
}

test "step: a box is one solid of eight vertices, twelve edges, six faces, written once each" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.box(testing.allocator, tol, 2.1, 3, 4, false, &diag);
    defer b.deinit();
    const text = try step_write.write(testing.allocator, &.{&b});
    defer testing.allocator.free(text);
    try step_audit.expectKept(text, &.{&b});
    try testing.expect(std.mem.startsWith(u8, text, "ISO-10303-21;\nHEADER;"));
    try testing.expect(std.mem.endsWith(u8, text, "ENDSEC;\nEND-ISO-10303-21;\n"));
    try testing.expectEqual(@as(usize, 8), count(text, "=VERTEX_POINT("));
    try testing.expectEqual(@as(usize, 12), count(text, "=EDGE_CURVE("));
    try testing.expectEqual(@as(usize, 12), count(text, "=LINE("));
    try testing.expectEqual(@as(usize, 24), count(text, "=ORIENTED_EDGE("));
    try testing.expectEqual(@as(usize, 6), count(text, "=EDGE_LOOP("));
    try testing.expectEqual(@as(usize, 6), count(text, "=FACE_OUTER_BOUND("));
    try testing.expectEqual(@as(usize, 6), count(text, "=PLANE("));
    try testing.expectEqual(@as(usize, 6), count(text, "=ADVANCED_FACE("));
    try testing.expectEqual(@as(usize, 1), count(text, "=CLOSED_SHELL("));
    try testing.expectEqual(@as(usize, 1), count(text, "=MANIFOLD_SOLID_BREP("));
    // Numbers at full precision, with a decimal point: 2.1 is "2.1", 0 is "0.", 4 is "4."
    try testing.expect(count(text, "(2.1,") > 0);
    try testing.expect(count(text, "2.100000") == 0);
    try testing.expect(count(text, "(0.,0.,0.)") > 0);
    try testing.expect(count(text, ",4.)") > 0);
    // The uncertainty is the checker's allowance: the intersection tolerance and the
    // exchange error bound (no gap here: the coordinates' rounding)
    try testing.expectApproxEqRel(tol.xsect, try uncertaintyOf(text), 1e-6);
    // Every entity referenced exists: the ids are 1..n with no gap
    var max_id: u32 = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len < 2 or line[0] != '#') continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        max_id = @max(max_id, try std.fmt.parseInt(u32, line[1..eq], 10));
    }
    try testing.expectEqual(@as(usize, max_id), count(text, "\n#") + 1);
}

test "step: a solid with a void is a BREP_WITH_VOIDS, the void its cavity's own shell reversed; a body of parts with voids is written by its parts" {
    // Written as a plain solid, the void's shell was referenced by nothing: OpenCascade
    // read the box whole (6 faces, volume 64; `pnpm check:step`)
    var outer = try helpers.box(.{ 0, 0, 0 }, .{ 4, 4, 4 });
    defer outer.deinit();
    var cavity = try helpers.box(.{ 1, 1, 1 }, .{ 3, 3, 3 });
    defer cavity.deinit();
    var hollow = try helpers.sound(&outer, &cavity, .difference);
    defer hollow.deinit();
    const written = try step_write.writeReported(testing.allocator, &.{&hollow});
    defer testing.allocator.free(written.text);
    const text = written.text;
    try step_audit.expectKept(text, &.{&hollow});
    try testing.expectEqual(@as(usize, 1), count(text, "=BREP_WITH_VOIDS("));
    try testing.expectEqual(@as(usize, 0), count(text, "=MANIFOLD_SOLID_BREP("));
    try testing.expectEqual(@as(usize, 2), count(text, "=CLOSED_SHELL("));
    // The void under its orientation, false
    try testing.expectEqual(@as(usize, 1), countLines(text, "=ORIENTED_CLOSED_SHELL('',*,#", ",.F.);"));
    // The void's six faces, and theirs alone, bounded the other way round
    try testing.expectEqual(@as(usize, 6), countLines(text, "=FACE_OUTER_BOUND('',#", ",.F.);"));
    try testing.expectEqual(@as(usize, 6), countLines(text, "=FACE_OUTER_BOUND('',#", ",.T.);"));
    try testing.expectEqual(@as(usize, 1), written.report.solids);
    try testing.expectEqual(@as(usize, 2), written.report.shells);

    // With a solid apart: which outer shell holds the void is decompose's query, not the
    // writer's, so the body is refused and its parts written
    var apart = try helpers.box(.{ 6, 0, 0 }, .{ 7, 1, 1 });
    defer apart.deinit();
    var parts = try helpers.sound(&apart, &hollow, .@"union");
    defer parts.deinit();
    try testing.expectError(error.VoidsInParts, step_write.write(testing.allocator, &.{&parts}));
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const pieces = try decompose.decompose(testing.allocator, &parts, .{}, &diag);
    defer {
        for (pieces) |*piece| piece.deinit();
        testing.allocator.free(pieces);
    }
    var bodies: [2]*const Body = undefined;
    for (pieces, &bodies) |*piece, *b| b.* = piece;
    const both = try step_write.writeReported(testing.allocator, &bodies);
    defer testing.allocator.free(both.text);
    try step_audit.expectKept(both.text, &bodies);
    try testing.expectEqual(@as(usize, 1), count(both.text, "=BREP_WITH_VOIDS("));
    try testing.expectEqual(@as(usize, 1), count(both.text, "=MANIFOLD_SOLID_BREP("));
    try testing.expectEqual(@as(usize, 2), both.report.solids);
    try testing.expectEqual(@as(usize, 3), both.report.shells);
}

/// How many lines of `text` hold `entity` and end in `ending`.
fn countLines(text: []const u8, entity: []const u8, ending: []const u8) usize {
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, entity) != null and std.mem.endsWith(u8, line, ending)) n += 1;
    }
    return n;
}

test "step: a cylinder writes its circles and cylindrical surface; two bodies; a sheet is refused" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var c = try primitives.cylinder(testing.allocator, tol, 2.5, 10, true, &diag);
    defer c.deinit();
    const text = try step_write.write(testing.allocator, &.{&c});
    defer testing.allocator.free(text);
    try step_audit.expectKept(text, &.{&c});
    try testing.expectEqual(@as(usize, 4), count(text, "=VERTEX_POINT("));
    try testing.expectEqual(@as(usize, 6), count(text, "=EDGE_CURVE("));
    try testing.expectEqual(@as(usize, 4), count(text, "=CIRCLE("));
    try testing.expectEqual(@as(usize, 2), count(text, "=LINE("));
    try testing.expectEqual(@as(usize, 2), count(text, "=CYLINDRICAL_SURFACE("));
    try testing.expectEqual(@as(usize, 2), count(text, "=PLANE("));
    try testing.expectEqual(@as(usize, 4), count(text, "=ADVANCED_FACE("));
    try testing.expect(count(text, ",2.5)") >= 4);

    var b = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
    defer b.deinit();
    const two = try step_write.write(testing.allocator, &.{ &c, &b });
    defer testing.allocator.free(two);
    try step_audit.expectKept(two, &.{ &c, &b });
    try testing.expectEqual(@as(usize, 2), count(two, "=MANIFOLD_SOLID_BREP("));
    try testing.expect(count(two, "ADVANCED_BREP_SHAPE_REPRESENTATION('',(#17,#18)") == 1);

    var sq = try primitives.square(testing.allocator, tol, 1, 1, false, &diag);
    defer sq.deinit();
    try testing.expectError(error.NotSolid, step_write.write(testing.allocator, &.{&sq}));
    try testing.expectError(error.NotSolid, step_write.write(testing.allocator, &.{}));
}

test "step: a cone narrowing along its axis is written widening along the axis reversed, its semi-angle positive" {
    // OpenCascade reads a negative semi-angle as zero (a cylinder): the narrowing cone's
    // surface is the same one described from the other end of the axis
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var narrowing = try primitives.cone(testing.allocator, tol, 2, 1, 3, false, &diag);
    defer narrowing.deinit();
    const text = try step_write.write(testing.allocator, &.{&narrowing});
    defer testing.allocator.free(text);
    try step_audit.expectKept(text, &.{&narrowing});
    try testing.expectEqual(@as(usize, 2), count(text, "=CONICAL_SURFACE("));
    try testing.expectEqual(@as(usize, 2), count(text, ",2.,0.3217505543966422)"));
    try testing.expectEqual(@as(usize, 0), count(text, ",-0.3217505543966422)"));
    // The two cone faces' placements point down the axis; the caps' keep their own
    try testing.expect(count(text, "=DIRECTION('',(-0.,-0.,-1.))") >= 2);

    var widening = try primitives.cone(testing.allocator, tol, 1, 2, 3, false, &diag);
    defer widening.deinit();
    const up = try step_write.write(testing.allocator, &.{&widening});
    defer testing.allocator.free(up);
    try step_audit.expectKept(up, &.{&widening});
    try testing.expectEqual(@as(usize, 2), count(up, ",1.,0.3217505543966422)"));
}

/// A torus entity's two radii and, of a degenerate one, whether it is the outer sheet.
const WrittenTorus = struct { major: f64, minor: f64, outer: ?bool };

/// The torus entities of STEP text, in the order written.
fn toriOf(text: []const u8, out: *std.ArrayList(WrittenTorus)) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOf(u8, line, "TOROIDAL_SURFACE('',#") orelse continue;
        const degenerate = std.mem.indexOf(u8, line, "=DEGENERATE_") != null;
        var fields = std.mem.splitScalar(u8, line[at..std.mem.lastIndexOfScalar(u8, line, ')').?], ',');
        _ = fields.next();
        _ = fields.next();
        const major = try std.fmt.parseFloat(f64, fields.next().?);
        const minor = try std.fmt.parseFloat(f64, fields.next().?);
        const outer: ?bool = if (fields.next()) |flag| std.mem.eql(u8, flag, ".T.") else null;
        try testing.expectEqual(degenerate, outer != null);
        try out.append(testing.allocator, .{ .major = major, .minor = minor, .outer = outer });
    }
}

test "step: a torus is written with positive radii, a spindle's as a degenerate one, an apple its outer sheet and a lemon its inner, in place and mirrored (find mn)" {
    // ISO 10303-42 takes both radii positive and a tube reaching past its axis as a
    // `degenerate_toroidal_surface`; a lemon, a disc's lesser part turned, was written with
    // its major radius negative
    const sweep = @import("../construct/sweep.zig");
    const transform = @import("../construct/transform.zig");
    const mat = @import("../math/mat.zig");
    const PI = std.math.pi;
    for ([_]f64{ 0.5, 0.999, -0.5, -0.05 }) |major| for ([_]f64{ 2 * PI, 2 }) |angle| for ([_]bool{ false, true }) |mirrored| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const h = @sqrt((1 - major) * (1 + major));
        const arc: primitives.OutlineArc = .{ .c = .{ major, 0 }, .r = 1, .ccw = true };
        var profile = try primitives.outlines(testing.allocator, tol, &.{&.{ .{ .a = .{ 0, -h }, .b = .{ 0, h }, .arc = arc }, .{ .a = .{ 0, h }, .b = .{ 0, -h } } }}, &diag);
        defer profile.deinit();
        var turned = try sweep.revolve(testing.allocator, &profile, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer turned.deinit();
        const map = if (mirrored) mat.Affine.mirror(vec.X3) else mat.Affine.translate(.{ 1, 2, 3 });
        var spindle = try transform.transform(testing.allocator, &turned, &map, .{}, &diag);
        defer spindle.deinit();
        const text = try step_write.write(testing.allocator, &.{&spindle});
        defer testing.allocator.free(text);
        try step_audit.expectKept(text, &.{&spindle});
        var tori: std.ArrayList(WrittenTorus) = .empty;
        defer tori.deinit(testing.allocator);
        try toriOf(text, &tori);
        try testing.expect(tori.items.len > 0);
        for (tori.items) |t| {
            try testing.expectEqual(@abs(major), t.major);
            try testing.expectEqual(@as(f64, 1), t.minor);
            try testing.expectEqual(@as(?bool, major > 0), t.outer);
        }
        // The sheet chosen holds the faces: of the standard's two, `R + r cos v` from the axis,
        // the outer where that is positive and the inner where negative
        for (spindle.faces.items) |face| {
            const torus = switch (spindle.geometry.surface(face.surface)) {
                .torus => |t| t,
                .plane, .cylinder, .cone, .sphere, .extrusion, .revolution, .nurbs => continue,
            };
            const local = torus.frame.toLocal(torus.eval((face.uv_box.min[0] + face.uv_box.max[0]) / 2, (face.uv_box.min[1] + face.uv_box.max[1]) / 2));
            const rho = std.math.hypot(local[0], local[1]) * @as(f64, if (tori.items[0].outer.?) 1 else -1);
            try testing.expectApproxEqAbs(@as(f64, 1), std.math.hypot(rho - tori.items[0].major, local[2]), 1e-12);
        }
    };
    // A ring's is the plain one
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var ring = try primitives.torus(testing.allocator, tol, 5, 1, &diag);
    defer ring.deinit();
    const text = try step_write.write(testing.allocator, &.{&ring});
    defer testing.allocator.free(text);
    try testing.expectEqual(@as(usize, 4), count(text, "=TOROIDAL_SURFACE("));
    try testing.expectEqual(@as(usize, 0), count(text, "DEGENERATE_"));
}

/// The senses written of the faces on degenerate toruses, in the order written, a letter each.
fn spindleSenses(text: []const u8, out: *std.ArrayList(u8)) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "=ADVANCED_FACE(") == null) continue;
        // "…),#surface,.T.);"
        const sense_at = std.mem.lastIndexOfScalar(u8, line, ',').?;
        const surface_at = std.mem.lastIndexOfScalar(u8, line[0..sense_at], '#').?;
        var room: [64]u8 = undefined;
        const entity = try std.fmt.bufPrint(&room, "\n{s}=DEGENERATE_TOROIDAL_SURFACE(", .{line[surface_at..sense_at]});
        if (std.mem.indexOf(u8, text, entity) != null) try out.append(testing.allocator, line[sense_at + 2]);
    }
}

test "step: a lemon's faces, and an apple's, are written facing by the standard's normal, out of the sheet: with it alone, against it as a bite, and with it as a void, written reversed (find mn)" {
    // Of a lemon the standard's normal is against its parametrization's (ISO 10303-42, 4.5.64),
    // which OpenCascade takes; `check:step` measures one's volume by its size alone, so only
    // this holds the sense
    const sweep = @import("../construct/sweep.zig");
    const transform = @import("../construct/transform.zig");
    const mat = @import("../math/mat.zig");
    const whole = 2 * std.math.pi;
    const cases = [_]struct { bite: bool, angle: f64, sense: u8 }{
        .{ .bite = false, .angle = whole, .sense = 'T' },
        .{ .bite = false, .angle = 2, .sense = 'T' },
        .{ .bite = true, .angle = 2, .sense = 'F' },
        .{ .bite = true, .angle = whole, .sense = 'T' },
    };
    for ([_]f64{ 0.5, -0.5, -0.9 }) |major| for (cases) |case| for ([_]bool{ false, true }) |mirrored| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("centre {d}, bite {}, angle {d}, mirrored {}: {f}\n", .{ major, case.bite, case.angle, mirrored, diag });
        const h = @sqrt((1 - major) * (1 + major));
        const arc: primitives.OutlineArc = .{ .c = .{ major, 0 }, .r = 1, .ccw = !case.bite };
        const alone = [_]primitives.OutlineEdge{ .{ .a = .{ 0, -h }, .b = .{ 0, h }, .arc = arc }, .{ .a = .{ 0, h }, .b = .{ 0, -h } } };
        const bitten = [_]primitives.OutlineEdge{ .{ .a = .{ 0, -2 }, .b = .{ 3, -2 } }, .{ .a = .{ 3, -2 }, .b = .{ 3, 2 } }, .{ .a = .{ 3, 2 }, .b = .{ 0, 2 } }, .{ .a = .{ 0, 2 }, .b = .{ 0, h } }, .{ .a = .{ 0, h }, .b = .{ 0, -h }, .arc = arc }, .{ .a = .{ 0, -h }, .b = .{ 0, -2 } } };
        var profile = try primitives.outlines(testing.allocator, tol, &.{if (case.bite) &bitten else &alone}, &diag);
        defer profile.deinit();
        var turned = try sweep.revolve(testing.allocator, &profile, vec.ZERO3, vec.Y3, case.angle, .{}, &diag);
        defer turned.deinit();
        const map = if (mirrored) mat.Affine.mirror(vec.X3) else mat.Affine.translate(.{ 1, 2, 3 });
        var solid = try transform.transform(testing.allocator, &turned, &map, .{}, &diag);
        defer solid.deinit();
        const text = try step_write.write(testing.allocator, &.{&solid});
        defer testing.allocator.free(text);
        try testing.expectEqual(@as(usize, if (case.bite and case.angle == whole) 1 else 0), count(text, "=BREP_WITH_VOIDS("));
        var senses: std.ArrayList(u8) = .empty;
        defer senses.deinit(testing.allocator);
        try spindleSenses(text, &senses);
        try testing.expect(senses.items.len > 0);
        for (senses.items) |sense| try testing.expectEqual(case.sense, sense);
    };
}

test "step: a free-form edge is a B-spline curve; swept, a surface of linear extrusion or of revolution" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const sweep = @import("../construct/sweep.zig");
    const transform = @import("../construct/transform.zig");
    const mat = @import("../math/mat.zig");
    const check = @import("../topology/check.zig");
    var sheet = try test_bodies.splineSheet(testing.allocator, tol, &diag);
    defer sheet.deinit();

    var block = try sweep.extrude(testing.allocator, &sheet, .{ 0, 0, 4 }, .{}, &diag);
    defer block.deinit();
    var report = try check.run(testing.allocator, &block, .geometric);
    defer report.deinit(testing.allocator);
    try testing.expect(report.ok());
    const text = try step_write.write(testing.allocator, &.{&block});
    defer testing.allocator.free(text);
    try step_audit.expectKept(text, &.{&block});
    // The bottom and top edges, and the surface's own generator
    try testing.expectEqual(@as(usize, 3), count(text, "=B_SPLINE_CURVE_WITH_KNOTS("));
    try testing.expectEqual(@as(usize, 1), count(text, "=SURFACE_OF_LINEAR_EXTRUSION("));
    try testing.expectEqual(@as(usize, 5), count(text, "=PLANE("));
    try testing.expect(count(text, ",(2,2),(0.,1.),") == 3);

    var shifted = try transform.transform(testing.allocator, &sheet, &mat.Affine.translate(.{ 1, 0, 0 }), .{}, &diag);
    defer shifted.deinit();
    var profile = try transform.transform(testing.allocator, &shifted, &mat.Affine.rotate(vec.X3, std.math.pi / 2.0), .{}, &diag);
    defer profile.deinit();
    var ring = try sweep.revolve(testing.allocator, &profile, vec.ZERO3, vec.Z3, 2 * std.math.pi, .{}, &diag);
    defer ring.deinit();
    var ring_report = try check.run(testing.allocator, &ring, .geometric);
    defer ring_report.deinit(testing.allocator);
    try testing.expect(ring_report.ok());
    const ring_text = try step_write.write(testing.allocator, &.{&ring});
    defer testing.allocator.free(ring_text);
    try step_audit.expectKept(ring_text, &.{&ring});
    try testing.expectEqual(@as(usize, 2), count(ring_text, "=SURFACE_OF_REVOLUTION("));
    try testing.expectEqual(@as(usize, 2), count(ring_text, "=AXIS1_PLACEMENT("));
}

test "step: a face on a B-spline surface, and a rational curve's weights" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const check = @import("../topology/check.zig");
    var body = try test_bodies.patchTopBox(testing.allocator, tol, 0, &diag);
    defer body.deinit();
    var report = try check.run(testing.allocator, &body, .geometric);
    defer report.deinit(testing.allocator);
    try testing.expect(report.ok());
    const text = try step_write.write(testing.allocator, &.{&body});
    defer testing.allocator.free(text);
    try step_audit.expectKept(text, &.{&body});
    try testing.expectEqual(@as(usize, 1), count(text, "=B_SPLINE_SURFACE_WITH_KNOTS("));
    try testing.expect(count(text, ",1,1,((#") == 1);

    // The arc, its copy at the top, and the extrusion's generator: three rational curves
    var disc = try test_bodies.quarterDisc(testing.allocator, tol, &diag);
    defer disc.deinit();
    const sweep = @import("../construct/sweep.zig");
    var wedge = try sweep.extrude(testing.allocator, &disc, .{ 0, 0, 1 }, .{}, &diag);
    defer wedge.deinit();
    const wedge_text = try step_write.write(testing.allocator, &.{&wedge});
    defer testing.allocator.free(wedge_text);
    try step_audit.expectKept(wedge_text, &.{&wedge});
    try testing.expectEqual(@as(usize, 3), count(wedge_text, "RATIONAL_B_SPLINE_CURVE("));
    try testing.expectEqual(@as(usize, 0), count(wedge_text, "=B_SPLINE_CURVE_WITH_KNOTS("));
}

test "step: the report counts what was written and bounds what a reader may find off" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var box = try primitives.box(testing.allocator, tol, 2, 3, 4, false, &diag);
    defer box.deinit();
    const written = try step_write.writeReported(testing.allocator, &.{&box});
    defer testing.allocator.free(written.text);
    try step_audit.expectKept(written.text, &.{&box});
    const r = written.report;
    try testing.expectEqual(@as(u32, 1), r.solids);
    try testing.expectEqual(@as(u32, 1), r.shells);
    try testing.expectEqual(@as(u32, 6), r.faces);
    try testing.expectEqual(@as(u32, 12), r.edges);
    try testing.expectEqual(@as(u32, 8), r.vertices);
    try testing.expectEqual(@as(u32, 0), r.degenerate_edges);
    try testing.expectEqual(@as(u32, 0), r.bspline_curves);
    try testing.expectEqual(@as(u32, 0), r.bspline_surfaces);
    try testing.expectEqual(@as(u64, written.text.len), r.bytes);
    // Entities are numbered 1..entities, every one present
    try testing.expectEqual(@as(usize, r.entities), count(written.text, "\n#") + 1);
    // An exact box: the bound is the reader's rounding of its largest coordinate alone
    try testing.expect(r.error_bound > 0 and r.error_bound < 1e-13);
    try testing.expectEqual(64.0 * std.math.floatEps(f64) * 4.0, r.error_bound);
    // The header says the same
    try testing.expect(count(written.text, "'1 solids, 1 shells, 6 faces, 12 edges, 8 vertices, error bound ") == 1);
    // `write` is the text alone
    const text = try step_write.write(testing.allocator, &.{&box});
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(written.text, text);
    // A sphere: its poles are degenerate edges, not written; a gap recorded on a vertex
    // joins the bound
    var sphere = try primitives.sphere(testing.allocator, tol, 3, &diag);
    defer sphere.deinit();
    sphere.vertex(types.VertexIndex.of(0)).gap = 1e-6;
    const spherical = try step_write.writeReported(testing.allocator, &.{&sphere});
    defer testing.allocator.free(spherical.text);
    try step_audit.expectKept(spherical.text, &.{&sphere});
    try testing.expect(spherical.report.degenerate_edges > 0);
    try testing.expectEqual(spherical.report.faces, count(spherical.text, "=ADVANCED_FACE("));
    try testing.expect(spherical.report.error_bound >= 1e-6);
    try testing.expect(spherical.report.error_bound < 1.1e-6);
}

test "step: a coordinate too small or too large for decimals is written with an exponent, a point in its mantissa" {
    // The solids fuzzer through the STEP corpus (2026-11-14): a solid moved by the least
    // float had a corner at 4.9e-324, three hundred and twenty-four digits as decimals,
    // and the writer panicked; ISO 10303-21 writes such a REAL as `5.E-324`
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.box(testing.allocator, tol, 2, 3, 4, false, &diag);
    defer b.deinit();
    var moved = try @import("../construct/transform.zig").transform(testing.allocator, &b, &@import("../math/mat.zig").Affine.translate(.{ std.math.floatTrueMin(f64), -1e-300, 0 }), .{}, &diag);
    defer moved.deinit();
    const text = try step_write.write(testing.allocator, &.{&moved});
    defer testing.allocator.free(text);
    try step_audit.expectKept(text, &.{&moved});
    try testing.expect(count(text, "CARTESIAN_POINT('',(5.E-324,-1.E-300,0.))") > 0);
    try testing.expect(count(text, "CARTESIAN_POINT('',(5.E-324,-1.E-300,4.))") > 0);
    // Every REAL of the entities has a capital exponent (the header's description is text)
    const data = text[std.mem.indexOf(u8, text, "DATA;").?..];
    try testing.expectEqual(@as(usize, 0), count(data, "e-"));
}

/// The file's uncertainty, as written in its `LENGTH_MEASURE`.
fn uncertaintyOf(text: []const u8) !f64 {
    const at = std.mem.indexOf(u8, text, "LENGTH_MEASURE(").? + "LENGTH_MEASURE(".len;
    const end = std.mem.indexOfScalarPos(u8, text, at, ')').?;
    return std.fmt.parseFloat(f64, text[at..end]);
}

test "step: the uncertainty is what the checker allows a vertex off its curve, the gaps with the tolerance" {
    // The file's uncertainty was the zone, and a vertex the checker allows off its edge's
    // curve by the intersection tolerance and its gap was off by more than a reader takes
    // for the same point. A box with a corner's gap of 5e-6: the uncertainty 2.5e-5
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.box(testing.allocator, tol, 2, 3, 4, false, &diag);
    defer b.deinit();
    b.vertices.items[0].gap = 5e-6;
    const written = try step_write.writeReported(testing.allocator, &.{&b});
    defer testing.allocator.free(written.text);
    try step_audit.expectKept(written.text, &.{&b});
    try testing.expectApproxEqRel(tol.xsect + written.report.error_bound, try uncertaintyOf(written.text), 1e-12);
    try testing.expectApproxEqRel(@as(f64, 2.5e-5), try uncertaintyOf(written.text), 1e-6);
}

/// The senses (`true` for `.T.`) STEP text gives the ADVANCED_FACEs on a
/// SURFACE_OF_REVOLUTION, in the order written.
fn revolutionSenses(text: []const u8, out: *std.ArrayList(bool)) !void {
    var ids: std.ArrayList([]const u8) = .empty;
    defer ids.deinit(testing.allocator);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "=SURFACE_OF_REVOLUTION(")) |eq| try ids.append(testing.allocator, line[0..eq]);
    }
    lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "=ADVANCED_FACE(") == null) continue;
        for (ids.items) |id| {
            var tail_buf: [32]u8 = undefined;
            const tail = try std.fmt.bufPrint(&tail_buf, "),{s},.", .{id});
            if (std.mem.indexOf(u8, line, tail)) |at| try out.append(testing.allocator, line[at + tail.len] == 'T');
        }
    }
}

/// How many faces on a surface of revolution, written with `senses` in the body's face
/// order, face into the body: STEP's surface of revolution turns its generator
/// right-handed about its axis (ISO 10303-42, `surface_of_revolution`), its normal
/// `σu × σv` with `u` the angle, against Locus's outward normal at the face's middle.
fn revolutionFacesIn(body: *const Body, senses: []const bool) !usize {
    const traverse = @import("../topology/traverse.zig");
    var wrong: usize = 0;
    var k: usize = 0;
    var shells = traverse.Shells.init(body);
    while (try shells.next()) |s| {
        var faces = traverse.Faces.init(body, s);
        while (try faces.next()) |f| {
            const face = body.face(f);
            const r = switch (body.geometry.surface(face.surface)) {
                .revolution => |r| r,
                .plane, .cylinder, .cone, .sphere, .torus, .extrusion, .nurbs => continue,
            };
            const u = (face.uv_box.min[0] + face.uv_box.max[0]) / 2;
            const v = (face.uv_box.min[1] + face.uv_box.max[1]) / 2;
            const sample = r.sample(u, v);
            const outward = vec.scale(r.normal(u, v), if (face.same_sense) 1 else -1);
            const z = vec.normalized(r.frame.z).?;
            const step_n = vec.cross(vec.cross(z, vec.sub(sample.p, r.frame.origin)), sample.dv);
            const written = vec.scale(step_n, if (senses[k]) 1 else -1);
            if (vec.dot(written, outward) <= 0) wrong += 1;
            k += 1;
        }
    }
    try testing.expectEqual(senses.len, k);
    return wrong;
}

test "step: a mirrored body's surfaces of revolution are written facing out, mirrored in x, y or z" {
    // The audit of 2026-12-06, G4: the writer gave a surface of revolution `flipped =
    // false` whatever its frame. Locus turns the generator through the frame's `x` and `y`
    // (`Revolution.turn`), so its normal follows the frame's handedness, while STEP's
    // turns right-handed about the axis written: a mirrored ring's revolved faces were
    // written facing in. Now flipped by the frame's sign, as the elementary surfaces.
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const sweep = @import("../construct/sweep.zig");
    const transform = @import("../construct/transform.zig");
    const mat = @import("../math/mat.zig");
    var sheet = try test_bodies.splineSheet(testing.allocator, tol, &diag);
    defer sheet.deinit();
    var shifted = try transform.transform(testing.allocator, &sheet, &mat.Affine.translate(.{ 1, 0, 0 }), .{}, &diag);
    defer shifted.deinit();
    var profile = try transform.transform(testing.allocator, &shifted, &mat.Affine.rotate(vec.X3, std.math.pi / 2.0), .{}, &diag);
    defer profile.deinit();
    var ring = try sweep.revolve(testing.allocator, &profile, vec.ZERO3, vec.Z3, 2 * std.math.pi, .{}, &diag);
    defer ring.deinit();
    const turned = mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.7);
    const moves = [_]mat.Affine{
        mat.Affine.translate(vec.ZERO3),
        mat.Affine.mirror(vec.X3),
        mat.Affine.mirror(vec.Y3),
        mat.Affine.mirror(vec.Z3),
        turned.compose(&mat.Affine.mirror(vec.X3)),
        mat.Affine.translate(.{ 3e5, -2e5, 1e5 }).compose(&mat.Affine.mirror(vec.Z3)),
    };
    for (moves, 0..) |move, m| {
        var moved = try transform.transform(testing.allocator, &ring, &move, .{}, &diag);
        defer moved.deinit();
        const text = try step_write.write(testing.allocator, &.{&moved});
        defer testing.allocator.free(text);
        try step_audit.expectKept(text, &.{&moved});
        var senses: std.ArrayList(bool) = .empty;
        defer senses.deinit(testing.allocator);
        try revolutionSenses(text, &senses);
        try testing.expectEqual(@as(usize, 2), senses.items.len);
        errdefer std.debug.print("move {d}\n", .{m});
        try testing.expectEqual(@as(usize, 0), try revolutionFacesIn(&moved, senses.items));
    }
}
