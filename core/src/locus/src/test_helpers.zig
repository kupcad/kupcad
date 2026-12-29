//! The small checks and measures the test files share (only tests import it): a body's
//! area, the checker's verdict, a vector's coordinates, a body's counts, a point moved as
//! the fuzzer moves an arrangement, a code's warnings. Each was copied between test files
//! before (the audit of 2026-12-06, H10); a file names the ones it uses after its imports.
//! The boolean tests' bodies (a box, a polyhedron, a tetrahedron) are pipeline_test.zig's.

const std = @import("std");
const testing = std.testing;
const talloc = @import("test_alloc.zig");
const vec = @import("math/vec.zig");
const check = @import("topology/check.zig");
const canonical = @import("geometry/canonical.zig");
const traverse = @import("topology/traverse.zig");
const mass = @import("measure/mass.zig");
const diagnostics = @import("diagnostics.zig");
const Body = @import("topology/body.zig").Body;
const Diagnostics = diagnostics.Diagnostics;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

/// The area of a sheet's faces (a solid's surface area), its findings its own.
pub fn areaOf(body: *const Body) !f64 {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return (try mass.mass(body, .{}, &diag)).area;
}

/// The body passes the checker at the geometric level, or the first finding is printed.
pub fn expectValid(body: *const Body) !void {
    return expectValidAt(body, .geometric);
}

/// The body passes the checker at `level`, or the first finding is printed.
pub fn expectValidAt(body: *const Body, level: check.Level) !void {
    var report = try check.run(talloc.allocator(), body, level);
    defer report.deinit(talloc.allocator());
    if (report.first()) |f| std.debug.print("checker: {f}\n", .{f});
    try testing.expect(report.ok());
}

/// The body passes the checker, and each edge's record of how far it lies off its faces
/// (`Edge.off_face`) is how far it does, none within the rounding. How many have one.
pub fn expectRecords(body: *const Body) !usize {
    try expectValid(body);
    const band = canonical.largestBand(body.tol);
    var recorded: usize = 0;
    for (body.edges.items, 0..) |e, i| {
        if (e.flags.tombstone) continue;
        var off: f64 = 0;
        for (traverse.coedgesOfEdge(body, .of(i))) |c| if (c != .none) {
            off = @max(off, check.offFace(body, c));
        };
        errdefer std.debug.print("edge {d}: off {e}, recorded {e}\n", .{ i, off, e.off_face });
        try testing.expect(e.off_face == 0 or e.off_face > band);
        try testing.expectApproxEqAbs(off, e.off_face, band);
        recorded += @intFromBool(e.off_face != 0);
    }
    return recorded;
}

/// Each coordinate of `actual` within `t` of `expected`'s.
pub fn expectVec(expected: Vec3, actual: Vec3, t: f64) !void {
    for (0..3) |k| try testing.expectApproxEqAbs(expected[k], actual[k], t);
}

/// The body's vertices, edges, faces and loops, counted.
pub fn expectCounts(body: *const Body, vertices: usize, edges: usize, faces: usize, loops: usize) !void {
    const c = body.counts();
    try testing.expectEqual(vertices, c.vertices);
    try testing.expectEqual(edges, c.edges);
    try testing.expectEqual(faces, c.faces);
    try testing.expectEqual(loops, c.loops);
}

/// `p` turned about the origin by the angle whose cosine and sine are `turn`, then
/// shifted: as the fuzzer moves a whole arrangement, the turn's rounding with it (the
/// cosine of a quarter turn is 6.1e-17, not 0).
pub fn movedPoint(p: Vec2, turn: Vec2, shift: Vec2) Vec2 {
    return .{ turn[0] * p[0] - turn[1] * p[1] + shift[0], turn[1] * p[0] + turn[0] * p[1] + shift[1] };
}

/// The diagnostics' warnings of `code`.
pub fn warned(diag: *const Diagnostics, code: diagnostics.Code) usize {
    var n: usize = 0;
    for (diag.findings.items) |f| n += @intFromBool(f.severity == .warning and f.code == code);
    return n;
}
