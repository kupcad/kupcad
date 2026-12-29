//! Overlap rules read through the face index, cases from the audit of 2026-12-04 (filters
//! against the decisions they guard): the index boxes as wide as the rules' reach.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const Body = @import("../topology/body.zig").Body;
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const transform = @import("../construct/transform.zig");
const overlap = @import("overlap.zig");
const solid_hull = @import("../construct/hull.zig");
const pipeline = @import("../boolean/pipeline.zig");
const check = @import("../topology/check.zig");
const traverse = @import("../topology/traverse.zig");
const types = @import("../topology/types.zig");
const cover = @import("../topology/cover.zig");

const tol = Tolerance.fromZone(1e-5);
const PI = std.math.pi;

const Verdict = struct { made: bool, code: ?diagnostics.Code = null, measured: f64 = 0, threshold: f64 = 0 };

fn verdictOf(result: anytype, diag: *Diagnostics) !Verdict {
    if (result) |made| {
        var body = made;
        if (@TypeOf(made) == Body) body.deinit();
        return .{ .made = true };
    } else |e| {
        if (e == error.OutOfMemory) return e;
        const f = diag.first().?;
        return .{ .made = false, .code = f.code, .measured = f.measured, .threshold = f.threshold };
    }
}

fn boxAt(lo: vec.Vec3, hi: vec.Vec3, diag: *Diagnostics) !Body {
    var unit = try primitives.box(talloc.allocator(), tol, hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2], false, diag);
    defer unit.deinit();
    return transform.transform(talloc.allocator(), &unit, &mat.Affine.translate(lo), .{}, diag);
}

fn rulesOn(body: *const Body) !Verdict {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return verdictOf(overlap.check(talloc.allocator(), body, .{}, &diag), &diag);
}

test "overlap rules: two solids whose facing walls are the intersection tolerance apart to rounding read alike in place and turned (audit 2026-12-04, A5)" {
    talloc.begin();
    defer talloc.end();
    const turns = [_]f64{ 0, PI / 2.0, PI / 4.0, 0.3 };
    // How far past the intersection tolerance the walls are, 100 out (D27's band there
    // 1.45e-12, a coordinate's rounding 1.4e-14): within the band beyond the tolerance and
    // short of it, and clear of the band either way
    const pasts = [_]f64{ 5e-13, -5e-13, 1e-11, -1e-11 };
    const out: f64 = 100;
    var extruded: [pasts.len][turns.len]Verdict = undefined;
    var checked: [pasts.len][turns.len]Verdict = undefined;
    for (pasts, 0..) |past, i| {
        const w = tol.xsect + past;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &.{ .{ out, 0 }, .{ out + 1, 0 }, .{ out + 1, 1 }, .{ out, 1 } }, &.{ .{ out + 1 + w, 0 }, .{ out + 2 + w, 0 }, .{ out + 2 + w, 1 }, .{ out + 1 + w, 1 } } }, &diag);
        defer sheet.deinit();
        var in_place: ?Body = sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 1 }, .{}, &diag) catch null;
        defer if (in_place) |*body| body.deinit();
        diag.clear();
        for (turns, 0..) |turn, k| {
            const place = mat.Affine.rotate(vec.Z3, turn);
            // The sheet turned, then extruded
            var turned_sheet = try transform.transform(talloc.allocator(), &sheet, &place, .{}, &diag);
            defer turned_sheet.deinit();
            extruded[i][k] = try verdictOf(sweep.extrude(talloc.allocator(), &turned_sheet, .{ 0, 0, 1 }, .{}, &diag), &diag);
            diag.clear();
            // The solid made in place, turned, then the overlap rules on it
            checked[i][k] = .{ .made = false };
            if (in_place) |*body| {
                var turned_body = try transform.transform(talloc.allocator(), body, &place, .{}, &diag);
                defer turned_body.deinit();
                checked[i][k] = try verdictOf(overlap.check(talloc.allocator(), &turned_body, .{}, &diag), &diag);
                diag.clear();
            }
        }
    }
    for (extruded, checked) |row, rules| for (row, rules) |x, r| {
        try testing.expectEqual(row[0].made, x.made);
        try testing.expectEqual(rules[0].made, r.made);
    };
}

test "overlap rules: a tip whose vertex lies off its edges' lines within the tolerance toward a wall reads alike in every turn: the index boxes hold a face's vertices and its surface's reach (audit 2026-12-04, A2; find hh)" {
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    const turns = [_]f64{ 0, PI / 2.0, PI / 4.0, 0.3 };
    // How far the tip's vertex is moved toward the wall off its edges' lines; the tip
    // 2.6 zones from the wall before
    const moves = [_]f64{ 0, 1.0 * z, 1.9 * z };
    var verdicts: [moves.len][turns.len]Verdict = undefined;
    for (moves, 0..) |move, i| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const s = 2.6 * z;
        var wall = try boxAt(.{ 0, 0, 0 }, .{ 1, 1, 1 }, &diag);
        defer wall.deinit();
        var slab = try boxAt(.{ 0, 0, -1 }, .{ 2, 1, 0 }, &diag);
        defer slab.deinit();
        const tip: vec.Vec3 = .{ 1 + s, 0.5, 0.5 };
        var house = try solid_hull.hull(talloc.allocator(), tol, &.{ tip, .{ 1.3 + s, 0, 0 }, .{ 1.3 + s, 1, 0 }, .{ 1.3 + s, 0, 1 }, .{ 1.3 + s, 1, 1 }, .{ 2, 0, 0 }, .{ 2, 1, 0 }, .{ 2, 0, 1 }, .{ 2, 1, 1 } }, &diag);
        defer house.deinit();
        var first = try pipeline.boolean(talloc.allocator(), &wall, &slab, .@"union", .{}, &diag, null);
        defer first.deinit();
        var body = try pipeline.boolean(talloc.allocator(), &first, &house, .@"union", .{}, &diag, null);
        defer body.deinit();
        // The tip's vertex moved toward the wall, its edges' ranges ending at its foot on
        // their lines (as overlap_test's corner off its edges, find eh), its gap covering it
        var found: usize = 0;
        for (body.vertices.items, 0..) |v, k| {
            if (v.tombstone or vec.distance(body.point(.of(k)), tip) > z) continue;
            found += 1;
            body.geometry.points.items[@backingInt(v.point)] = vec.add(tip, .{ -move, 0, 0 });
            for (body.edges.items) |*e| {
                if (e.flags.tombstone) continue;
                const line = body.geometry.curve(e.curve).line;
                if (e.start == types.VertexIndex.of(k)) e.t0 = line.project(body.point(e.start));
                if (e.end == types.VertexIndex.of(k)) e.t1 = line.project(body.point(e.end));
            }
            try cover.coverBody(&body, .declared, &diag);
        }
        try testing.expectEqual(@as(usize, 1), found);
        {
            var report = try check.run(talloc.allocator(), &body, .global);
            defer report.deinit(talloc.allocator());
        }
        for (turns, 0..) |turn, k| {
            var turned_body = try transform.transform(talloc.allocator(), &body, &mat.Affine.rotate(vec.Z3, turn), .{}, &diag);
            defer turned_body.deinit();
            verdicts[i][k] = try rulesOn(&turned_body);
        }
    }
    for (verdicts) |row| for (row) |x| try testing.expectEqual(row[0].made, x.made);
}
