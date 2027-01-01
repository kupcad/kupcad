//! The vertices of a body that decide nothing (`topology/smooth.zig`): which edges are seams, and
//! where arcs run on through a vertex, on bodies cut by hand.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const primitives = @import("../construct/primitives.zig");
const euler = @import("euler.zig");
const types = @import("types.zig");
const Body = @import("body.zig").Body;
const smooth = @import("smooth.zig");
const Smooth = smooth.Smooth;

const tol = Tolerance.fromZone(1e-5);

/// The first edge of `b` on a curve of `kind`, no seam.
fn edgeOn(b: *const Body, kind: anytype) types.EdgeIndex {
    for (b.edges.items, 0..) |e, i| if (e.curve.kind == kind and !e.flags.seam) return .of(i);
    unreachable;
}

/// Edge `e` of `b` split in its middle: the vertex there.
fn split(b: *Body, e: types.EdgeIndex) !types.VertexIndex {
    const t = (b.edge(e).t0 + b.edge(e).t1) / 2;
    const at = try b.geometry.addPoint(b.allocator, b.geometry.curve(b.edge(e).curve).eval(t));
    _ = try euler.mevSplitEdge(b, b.edge(e).coedge, t, at);
    return .of(b.vertices.items.len - 1);
}

test "smooth: a seam is an edge two faces of one curved surface share the same way out, and nothing else is one" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.cylinder(testing.allocator, tol, 1, 2, false, &diag);
    defer b.deinit();
    const at = for (b.edges.items, 0..) |e, i| {
        if (e.curve.kind == .line) break i;
    } else unreachable;
    const e = &b.edges.items[at];
    try testing.expect(smooth.isSeam(&b, e));
    try testing.expect(!smooth.isSeam(&b, b.edge(edgeOn(&b, .circle))));
    var gone = e.*;
    gone.flags.tombstone = true;
    try testing.expect(!smooth.isSeam(&b, &gone));
    // Mid-construction
    var bare = e.*;
    bare.coedge = .none;
    try testing.expect(!smooth.isSeam(&b, &bare));
    // A face facing in beside one facing out: the surface folds back there
    const face = b.face(b.loop(b.coedge(e.coedge).loop).face);
    face.same_sense = !face.same_sense;
    try testing.expect(!smooth.isSeam(&b, e));
}

test "smooth: an arc cut in two runs on through the cut, a line cut in two does not, and an edge that is gone stands in no way" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for ([_]bool{ false, true }) |gone| {
        var b = try primitives.cylinder(testing.allocator, tol, 1, 2, false, &diag);
        defer b.deinit();
        const arc = edgeOn(&b, .circle);
        const on_arc = try split(&b, arc);
        if (gone) {
            var dead = b.edge(arc).*;
            dead.end = on_arc;
            dead.flags.tombstone = true;
            _ = try b.addEdge(dead);
        }
        var found = try Smooth.init(testing.allocator, &b);
        defer found.deinit(testing.allocator);
        try testing.expect(found.at(on_arc));
        try testing.expect(found.decidesNothing(on_arc));
        // Where a seam meets the rim the rim's two arcs run on, and the seam decides nothing
        const e = b.edge(edgeOn(&b, .circle));
        try testing.expect(found.decidesNothing(if (e.start == on_arc) e.end else e.start));
    }
    // A half disc: its diameter cut in two beside an arc, which gives the body its tables
    const half = [_]primitives.OutlineEdge{
        .{ .a = .{ 1, 0 }, .b = .{ -1, 0 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } },
        .{ .a = .{ -1, 0 }, .b = .{ 1, 0 } },
    };
    var b = try primitives.outlines(testing.allocator, tol, &.{&half}, &diag);
    defer b.deinit();
    const on_line = try split(&b, edgeOn(&b, .line));
    var found = try Smooth.init(testing.allocator, &b);
    defer found.deinit(testing.allocator);
    for (b.vertices.items, 0..) |_, v| try testing.expect(!found.decidesNothing(.of(v)));
    try testing.expect(!found.at(on_line));
}

test "smooth: a vertex where seams alone meet decides nothing, one where a seam meets an edge does" {
    // A cylinder's seam cut in two, and its rim given by a second circle record at one half: no arc
    // runs on through the seam's ends
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.cylinder(testing.allocator, tol, 1, 2, false, &diag);
    defer b.deinit();
    const seam: types.EdgeIndex = for (b.edges.items, 0..) |e, i| {
        if (e.flags.seam) break .of(i);
    } else unreachable;
    const ends = [2]types.VertexIndex{ b.edge(seam).start, b.edge(seam).end };
    const middle = try split(&b, seam);
    for (b.edges.items) |*e| if (e.curve.kind == .circle and e.t0 > 1) {
        e.curve = try b.geometry.addCircle(testing.allocator, b.geometry.curve(e.curve).circle);
    };
    // A vertex on no edge is on no seam
    const lone = try b.addVertex(.{ .point = b.vertex(middle).point });
    for ([_]bool{ true, false }) |arcs| {
        // With its rims given as splines too, no arc anywhere
        if (!arcs) for (b.edges.items) |*e| if (e.curve.kind == .circle) {
            e.curve = try b.geometry.addNurbsCurve(testing.allocator, .{ .degree = 1, .knots = &.{ 0, 0, 1, 1 }, .points = &.{ .{ 0, 0, 0, 1 }, .{ 1, 0, 0, 1 } } });
        };
        var found = try Smooth.init(testing.allocator, &b);
        defer found.deinit(testing.allocator);
        try testing.expect(found.decidesNothing(middle));
        for (ends) |v| try testing.expect(!found.decidesNothing(v));
        try testing.expect(!found.decidesNothing(lone));
    }
}

test "smooth: a run may be stopped in a body with none" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.box(testing.allocator, tol, 1, 2, 3, false, &diag);
    defer b.deinit();
    var found = try Smooth.init(testing.allocator, &b);
    defer found.deinit(testing.allocator);
    found.stopAt(.of(0));
    try testing.expect(!found.decidesNothing(.of(0)));
}
