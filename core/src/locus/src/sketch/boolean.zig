//! Sketch booleans (docs/architecture.md §7.5): the union, difference and intersection of
//! sheets on the plane `z = 0`, by the overlay engine with winding labels. Each sheet's
//! loops are the overlay's inputs (lines and arcs, every other curve refused until it is
//! needed); the region kept is a predicate on the windings (non-zero for the booleans,
//! odd for `evenOdd`, the fill of raw outlines); its boundary cycles, outer and holes told
//! by their areas and nested, become the faces of a new sheet, sewn and checked.

const std = @import("std");
const vec = @import("../math/vec.zig");
const trace = @import("../io/trace.zig");
const predicates = @import("../math/predicates.zig");
const trig = @import("../math/trig.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const check = @import("../topology/check.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const sew = @import("../construct/sew.zig");
const primitives = @import("../construct/primitives.zig");
const overlay_mod = @import("overlay.zig");
const overlap = @import("overlap.zig");
const canonical = @import("../geometry/canonical.zig");
const incidence = @import("../geometry/incidence.zig");
const chain_runs = @import("../geometry/runs.zig");
const bvh_mod = @import("../spatial/bvh.zig");
const in_face = @import("../query/in_face.zig");
const Body = body_mod.Body;
const Builder = primitives.Builder;
const Overlay = overlay_mod.Overlay;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Box3 = geometry.Box3;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// How many zones about its own ends' line a run inside a held one stays within
/// (`CycleRuns`): past it, no run containing it is held.
const STRIP_ZONES: f64 = 2;

pub const Op = enum { @"union", difference, intersection };

/// The union, difference (the first less the others) or intersection of `sheets`, as a
/// new sheet; the inputs untouched. An empty result is the empty sheet.
pub fn boolean(allocator: std.mem.Allocator, sheets: []const *const Body, op: Op, options: diagnostics.Options, diag: *Diagnostics) Error!Body {
    try diagnostics.input.nonEmpty(diag, "sheets", sheets.len);
    try options.checkCancel();
    try trace.arguments(allocator, &options, "boolean", .{ .op = op, .sheets = sheets.len });
    var tol = options.tolerance orelse sheets[0].tol;
    for (sheets) |s| {
        if (s.kind != .sheet) return diag.fail(error.InvalidInput, .{ .code = .empty_input, .label = "an operand: a sheet" });
        if (options.tolerance == null) tol = tol.merge(s.tol);
    }
    var o = Overlay.init(allocator, tol);
    defer o.deinit();
    for (sheets) |s| {
        _ = o.addInput() catch |e| return mapError(diag, e);
        try refuseTilted(s, diag);
        try addSheet(&o, s, diag);
        // A turn scales the tolerance by one to rounding (`Tolerance.scaled`)
        if (s.tol.zone >= tol.zone - canonical.roundingAt(tol.zone)) o.settleCorners() catch |e| return mapError(diag, e);
    }
    try options.checkCancel();
    o.run() catch |e| return mapError(diag, e);
    // Features of two sheets nearer than the minimum feature size and the build's own
    // refusals, two decisions of one result: the first by `Code.outranks` reported
    // (`diagnostics.Refusals`, architecture §4.1), a build at the zone to rounding no
    // longer standing before features nearer than the minimum feature size
    const near = if (o.inputs > 1) o.nearAcrossInputs() else @as(overlay_mod.Error!?overlay_mod.Near, null);
    const keep = try allocator.alloc(bool, o.faces.items.len);
    defer allocator.free(keep);
    for (keep, 0..) |*k, f| {
        const first = o.windingOf(@intCast(f), 0) != 0;
        var any_other = false;
        var all = first;
        for (1..o.inputs) |i| {
            const inside = o.windingOf(@intCast(f), @intCast(i)) != 0;
            any_other = any_other or inside;
            all = all and inside;
        }
        k.* = switch (op) {
            .@"union" => first or any_other,
            .difference => first and !any_other,
            .intersection => all,
        };
    }
    var refusals: diagnostics.Refusals = .{};
    const mark = diagnostics.Refusals.mark(diag);
    var made: ?Body = build(allocator, tol, &o, keep, diag) catch |err| made: {
        try refusals.caught(diag, mark, err);
        break :made null;
    };
    errdefer if (made) |*m| m.deinit();
    if (near) |found| {
        if (found) |n| refusals.add(error.Degenerate, .{ .code = .below_feature_size, .label = "a vertex of one sheet and an edge of another, nearer than the minimum feature size and not meeting,", .measured = n.distance, .threshold = n.limit });
    } else |e| {
        const at = diagnostics.Refusals.mark(diag);
        try refusals.caught(diag, at, mapError(diag, e));
    }
    try refusals.settle(diag);
    return made.?;
}

/// The region the outlines fill by the even-odd rule, whichever way each runs, as a
/// sheet: what a polygon of several outlines means (an outline inside another is a hole,
/// one inside the hole an island; a self-crossing outline fills both its lobes). Each
/// outline is a closed polygon of points.
pub fn evenOdd(allocator: std.mem.Allocator, tol: Tolerance, outlines: []const []const Vec2, diag: *Diagnostics) Error!Body {
    var o = Overlay.init(allocator, tol);
    defer o.deinit();
    _ = o.addInput() catch |e| return mapError(diag, e);
    for (outlines) |outline| {
        for (outline, 0..) |p, i| o.addEdge(.{ .a = p, .b = outline[(i + 1) % outline.len] }) catch |e| return mapError(diag, e);
    }
    return evenOddFill(allocator, tol, &o, diag);
}

/// The region closed outlines of lines and arcs (`overlay.InputEdge`, each outline's edges
/// head to tail) fill by the even-odd rule, as a sheet: `evenOdd` with arcs (a closed path,
/// a rounded rectangle). An outline's direction does not matter.
pub fn evenOddEdges(allocator: std.mem.Allocator, tol: Tolerance, outlines: []const []const overlay_mod.InputEdge, diag: *Diagnostics) Error!Body {
    var o = Overlay.init(allocator, tol);
    defer o.deinit();
    _ = o.addInput() catch |e| return mapError(diag, e);
    for (outlines) |outline| {
        for (outline) |edge| o.addEdge(edge) catch |e| return mapError(diag, e);
    }
    return evenOddFill(allocator, tol, &o, diag);
}

/// The faces of the one input's overlay with an odd winding, as a sheet.
fn evenOddFill(allocator: std.mem.Allocator, tol: Tolerance, o: *Overlay, diag: *Diagnostics) Error!Body {
    o.run() catch |e| return mapError(diag, e);
    const keep = try allocator.alloc(bool, o.faces.items.len);
    defer allocator.free(keep);
    for (keep, 0..) |*k, f| k.* = @mod(o.windingOf(@intCast(f), 0), 2) != 0;
    return build(allocator, tol, o, keep, diag);
}

/// The sheet's loops as the overlay's current input: each coedge an edge from its start to
/// its end, a circle's as an arc running the way the coedge does.
pub fn addSheet(o: *Overlay, sheet: *const Body, diag: *Diagnostics) Error!void {
    var faces = traverse.BodyFaces.init(sheet);
    while (faces.next() catch return corrupt(diag)) |f| {
        var loops = traverse.Loops.init(sheet, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            var it = traverse.Coedges.init(sheet, l);
            while (it.next() catch return corrupt(diag)) |c| {
                o.addEdge(try inputEdge(sheet, c, diag)) catch |err| return mapError(diag, err);
            }
        }
    }
}

/// Refuses a sheet with a tilted face (`facesDown`): an operation makes its result in the
/// sketch's plane. The sheet's own check (`overlap.check`) reads a tilted one by its shadow.
fn refuseTilted(sheet: *const Body, diag: *Diagnostics) Error!void {
    var faces = traverse.BodyFaces.init(sheet);
    while (faces.next() catch return corrupt(diag)) |f| _ = try facesDown(sheet, f, diag);
}

/// Whether face `f` of `sheet` faces down, its loops running counter-clockwise about −z: a
/// sheet mirrored in z or turned over, its region on its loops' right as the sketch's plane is
/// seen from above. What asks which side of a loop the region is on asks it here first (the
/// offset, the hull, the queries; finds la and lw). A face whose plane is tilted, some of it
/// more than the zone higher than the rest, is no sketch, and refused: read by x and y alone
/// (`flat`) it was flattened, a square of 144 turned 26° offset as one of 129.
pub fn facesDown(sheet: *const Body, f: types.FaceIndex, diag: *Diagnostics) Error!bool {
    const face = sheet.face(f);
    const normal = switch (sheet.geometry.surface(face.surface)) {
        .plane => |plane| plane.outward(face.same_sense),
        .cylinder, .cone, .sphere, .torus, .extrusion, .revolution, .nurbs => return corrupt(diag),
    };
    const tilt = @sqrt(normal[0] * normal[0] + normal[1] * normal[1]);
    if (tilt > 0) {
        var box = Box3.empty;
        var reach: f64 = 0;
        var it = traverse.Coedges.init(sheet, face.first_loop);
        while (it.next() catch return corrupt(diag)) |c| {
            box.grow(sheet.point(sheet.coedgeStart(c)));
            switch (sheet.geometry.curve(sheet.edge(sheet.coedge(c).edge).curve)) {
                .circle => |circle| reach = @max(reach, 2 * circle.r),
                .line, .ellipse, .nurbs => {},
            }
        }
        const height = tilt * (vec.length(box.size()) + reach);
        if (!(height <= sheet.tol.zone)) return diag.fail(error.NotRepresentable, .{ .code = .not_implemented, .entity = .of(.face, @backingInt(f)), .label = "a sketch whose plane is tilted: lay it flat first", .measured = height, .threshold = sheet.tol.zone });
    }
    return normal[2] < 0;
}

/// Coedge `c` of `sheet` as the overlay takes an edge: from its start to its end, a
/// circle's as an arc running the way the coedge does; any other curve refused. The one
/// reading of a sheet's coedge, the boolean's, the offset's and the queries'.
pub fn inputEdge(sheet: *const Body, c: types.CoedgeIndex, diag: *Diagnostics) Error!overlay_mod.InputEdge {
    const coedge = sheet.coedge(c);
    const e = sheet.edge(coedge.edge);
    const a = flat(sheet.point(sheet.coedgeStart(c)));
    const b = flat(sheet.point(sheet.coedgeEnd(c)));
    const computed_at = [2]f64{ sheet.vertex(sheet.coedgeStart(c)).computed_at, sheet.vertex(sheet.coedgeEnd(c)).computed_at };
    return switch (sheet.geometry.curve(e.curve)) {
        .line => .{ .a = a, .b = b, .computed_at = computed_at },
        .circle => |circle| .{ .a = a, .b = b, .computed_at = computed_at, .arc = .{ .c = flat(circle.c), .r = circle.r, .ccw = circle.ccwAbout(vec.Z3, coedge.same_sense) } },
        else => diag.fail(error.NotRepresentable, .{ .code = .not_implemented, .entity = .of(.edge, @backingInt(coedge.edge)), .label = "a sketch edge that is neither a line nor an arc" }),
    };
}

/// A sheet's point in the sketch's plane (z = 0).
pub fn flat(p: Vec3) Vec2 {
    return .{ p[0], p[1] };
}

/// The kept region of an overlay as a sheet: its boundary cycles, outer loops and holes
/// told by their signed areas, each hole in the innermost outer containing it, each outer
/// a face; consecutive pieces of one line or one circle (what a cut at a crossing left,
/// or a miter's meeting point) are one edge. What the booleans, the even-odd fill and the
/// offset end with. Refused where the boundary runs one edge both ways (`refuseStrip`).
pub fn build(allocator: std.mem.Allocator, tol: Tolerance, o: *const Overlay, keep: []const bool, diag: *Diagnostics) Error!Body {
    var halves = std.ArrayList(u32).empty;
    defer halves.deinit(allocator);
    var starts = std.ArrayList(u32).empty;
    defer starts.deinit(allocator);
    o.boundary(keep, &halves, &starts) catch |e| return mapError(diag, e);
    const n_cycles = starts.items.len - 1;

    var b = try Builder.init(allocator, tol, .sheet, diag);
    b.source_size = o.source_size;
    defer b.deinit();
    errdefer b.body.deinit();
    if (n_cycles == 0) return b.body;
    // Each cycle's pieces merged along one curve, then its vertices (once) and edges, and
    // its area
    // How many boundary half-edges leave each vertex: pieces merge across a vertex only
    // when the boundary passes it once, never across one another passage of the boundary
    // (a pinch, a hole touching the outer loop) also uses, which would leave an edge
    // running through a vertex
    const uses = try allocator.alloc(u32, o.points.items.len);
    defer allocator.free(uses);
    @memset(uses, 0);
    for (halves.items) |h| uses[o.origin(h)] += 1;
    const pieces = try allocator.alloc(Piece, halves.items.len);
    defer allocator.free(pieces);
    const piece_starts = try allocator.alloc(u32, n_cycles + 1);
    defer allocator.free(piece_starts);
    var pts: Points = .{ .o = o };
    defer pts.middles.deinit(allocator);
    var sides = try Sides.of(allocator, o, halves.items, starts.items, uses, tol);
    defer sides.deinit(allocator);
    var boundary: Boundary = .{ .allocator = allocator, .o = o, .sides = &sides };
    defer boundary.deinit();
    var n_pieces: u32 = 0;
    for (0..n_cycles) |ci| {
        piece_starts[ci] = n_pieces;
        n_pieces += try cyclePieces(allocator, &pts, halves.items[starts.items[ci]..starts.items[ci + 1]], pieces[n_pieces..], &boundary, ci, tol, diag);
    }
    piece_starts[n_cycles] = n_pieces;
    const vertex_of = try allocator.alloc(types.VertexIndex, o.points.items.len + pts.middles.items.len);
    defer allocator.free(vertex_of);
    @memset(vertex_of, .none);
    // An arc piece across its circle's seam is two edges (`arcSpecs`)
    const specs = try allocator.alloc(sew.EdgeSpec, 2 * n_pieces);
    defer allocator.free(specs);
    const spec_starts = try allocator.alloc(u32, n_cycles + 1);
    defer allocator.free(spec_starts);
    var seams: std.AutoHashMapUnmanaged(u32, types.VertexIndex) = .empty;
    defer seams.deinit(allocator);
    var circles: Circles = .empty;
    defer circles.deinit(allocator);
    const areas = try allocator.alloc(f64, n_cycles);
    defer allocator.free(areas);
    // The straight pieces, their specifications written once all their lines are decided
    // (`straightLines`)
    var straight: std.ArrayList(Straight) = .empty;
    defer straight.deinit(allocator);
    var si: u32 = 0;
    for (0..n_cycles) |ci| {
        spec_starts[ci] = si;
        for (pieces[piece_starts[ci]..piece_starts[ci + 1]]) |piece| {
            var two: [2]sew.EdgeSpec = undefined;
            const made = if (piece.arc != null and piece.a == piece.b and uses[piece.a] == 1) try wholeCircle(&b, piece.arc.?, &circles, &seams, &two) else made: {
                for ([2]u32{ piece.a, piece.b }) |v| {
                    const p = pts.at(v);
                    if (vertex_of[v] == .none) {
                        vertex_of[v] = try b.vertex(.{ p[0], p[1], 0 });
                        b.body.vertex(vertex_of[v]).computed_at = pts.computedAt(v);
                    }
                }
                if (piece.arc == null) {
                    try straight.append(allocator, .{ .spec = si, .start = vertex_of[piece.a], .end = vertex_of[piece.b] });
                    two[0] = undefined;
                    break :made 1;
                }
                break :made try arcSpecs(&b, &pts, piece, vertex_of[piece.a], vertex_of[piece.b], &circles, &seams, &two);
            };
            for (two[0..made]) |spec| {
                specs[si] = spec;
                si += 1;
            }
        }
        areas[ci] = cycleArea(&pts, pieces[piece_starts[ci]..piece_starts[ci + 1]]);
    }
    spec_starts[n_cycles] = si;
    try straightLines(&b, specs, straight.items);
    // Each hole's face: the outer cycle it lies in (`nestCycles`), by the boundary's own
    // half-edges, each with its place in the overlay's order about its ends; the region is
    // on every half-edge's left and nothing is known beyond it. Not by the merged pieces: a
    // piece runs as its chord from its first end to its last, past the vertices it merged
    // within the zone of its line, while its ends' places are its first and last
    // half-edges', so where the run bends the chord leaves a vertex at another angle than
    // its place there says. An offset's edge merged with a cut 2.9e-5 long beside it (7e-6
    // off its line) left the vertex at 11° by the chord and at −3° by its place, a hole's
    // ray took the other edge there as nearer, and a section that was the sheet itself was
    // refused `hole_outside_outer` (the locus session's find hq on c642f546)
    const segments = try allocator.alloc(overlay_mod.Segment, halves.items.len);
    defer allocator.free(segments);
    const half_starts = try allocator.alloc(u32, n_cycles + 1);
    defer allocator.free(half_starts);
    for (0..n_cycles) |ci| {
        half_starts[ci] = starts.items[ci];
        for (halves.items[starts.items[ci]..starts.items[ci + 1]], starts.items[ci]..) |h, k| {
            segments[k] = .{ .a = o.point(o.origin(h)), .b = o.point(o.target(h)), .arc = o.arcOf(h), .cycle = @intCast(ci), .slot_a = o.slot.items[h], .slot_b = o.slot.items[h ^ 1] };
        }
    }
    half_starts[n_cycles] = starts.items[n_cycles];
    const owner = try allocator.alloc(u32, n_cycles);
    defer allocator.free(owner);
    overlay_mod.nestCycles(allocator, segments, half_starts, areas, tol.zone, o.source_size, owner) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.AtTolerance => diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "a hole's ray to its face, its crossings within the zone of vertices of the result and no one of them the nearest," }),
        error.ReadingsDiffer => diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "a hole of the result, nested in one face by an arc bowing the zone from its chord to rounding and in another by that chord," }),
    };
    var n_faces: usize = 0;
    for (0..n_cycles) |ci| {
        if (areas[ci] > 0) {
            n_faces += 1;
            continue;
        }
        if (owner[ci] == overlay_mod.UNBOUNDED) return diag.fail(error.NotValid, .{ .code = .hole_outside_outer, .label = "the result" });
    }
    // The faces: each outer cycle with its holes, on the world plane
    const loops = try allocator.alloc(sew.LoopSpec, n_cycles);
    defer allocator.free(loops);
    const face_specs = try allocator.alloc(sew.FaceSpec, n_faces);
    defer allocator.free(face_specs);
    // The sketch's one plane
    const plane = try b.plane(geometry.Frame.world, &.{});
    // The holes by their outer cycles, each cycle's in their order
    var holes: std.ArrayList([2]u32) = .empty;
    defer holes.deinit(allocator);
    for (owner, areas, 0..) |outer, area, hi| if (area <= 0) try holes.append(allocator, .{ outer, @intCast(hi) });
    std.mem.sort([2]u32, holes.items, {}, vec.pairBefore);
    var hole: usize = 0;
    var li: usize = 0;
    var fi: usize = 0;
    for (0..n_cycles) |oi| {
        if (areas[oi] <= 0) continue;
        const first = li;
        loops[li] = .{ .edges = specs[spec_starts[oi]..spec_starts[oi + 1]] };
        li += 1;
        var box = geometry.Box2.empty;
        growBox(&box, &pts, pieces[piece_starts[oi]..piece_starts[oi + 1]]);
        while (hole < holes.items.len and holes.items[hole][0] == oi) : (hole += 1) {
            const hi = holes.items[hole][1];
            loops[li] = .{ .edges = specs[spec_starts[hi]..spec_starts[hi + 1]] };
            li += 1;
        }
        face_specs[fi] = .{ .surface = plane, .loops = loops[first..li], .uv_box = box };
        fi += 1;
    }
    const sheet = try b.finish(face_specs, .sheet);
    try refuseStrip(allocator, &sheet, o, halves.items, vertex_of, diag);
    return sheet;
}

/// Refuses `sheet`, built of `o`'s boundary `halves`, where its boundary runs a stretch of one line or
/// circle twice (`overlap.runTwice`), the two sides of a strip of the region, or of a gap in it, drawn
/// as one (`below_feature_size`; a stretch the zone long to rounding `at_tolerance`). The overlay keeps
/// the region on one side of each of its edges, and two come to run along one place where pieces are
/// merged onto one line from either side, one edge with two coedges then, or where an arc ends at a
/// vertex off its circle: beside another arc of it the two leave a region in the map that the circle
/// has no room for. A sheet with an edge of two coedges passed its own rules, and every sweep of it was
/// refused for a builder's fault, an edge of more than two faces (`edge_coedge_count`, find qd); one
/// with two edges there was swept into a solid whose faces lie on each other (find strip6111).
/// `vertex_of`: the vertices made, none for a point a merged piece passes. How wide the strip is: the
/// farthest of those off an edge it runs along, within reach of it, and of the two edges' own ends.
fn refuseStrip(allocator: std.mem.Allocator, sheet: *const Body, o: *const Overlay, halves: []const u32, vertex_of: []const types.VertexIndex, diag: *Diagnostics) Error!void {
    const twice = try overlap.runTwice(allocator, sheet) orelse return;
    const edge = twice.edges[0];
    const entity: diagnostics.EntityRef = .of(.edge, @backingInt(edge));
    if (canonical.verdict(&.{twice.long}) != .apart) return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = entity, .label = "the stretch of a line or a circle a sheet's boundary runs twice, the zone long to rounding,", .measured = twice.long.measured, .threshold = twice.long.limit });
    const limit = check.shortest(sheet.tol);
    var width: f64 = 0;
    for (halves) |h| {
        if (vertex_of[o.origin(h)] != .none) continue;
        const p = o.point(o.origin(h));
        const off = in_face.edgeDistance(sheet, edge, .{ p[0], p[1], 0 });
        if (off < limit) width = @max(width, off);
    }
    const curve = sheet.geometry.curve(sheet.edge(edge).curve);
    for (twice.edges) |e| for ([2]types.VertexIndex{ sheet.edge(e).start, sheet.edge(e).end }) |v| {
        const p = sheet.point(v);
        width = @max(width, vec.distance(p, curve.eval(curve.project(p, sheet.tol.approx, in_face.NEWTON_STEPS))));
    };
    return diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = entity, .label = "the two sides of a strip of the sheet, or of a gap in it, merged onto one edge,", .measured = width, .threshold = limit });
}

/// A piece of a cycle's boundary, what consecutive half-edges on one curve merge into: a
/// run of them from point `a` to `b` (`Points`), straight or an arc the way the cycle runs
/// it.
const Piece = struct { a: u32, b: u32, arc: ?overlay_mod.Arc };

/// The points pieces run between: the overlay's vertices, then the middle points of
/// vertices two ways of merging tied to rounding (`mergePieces`), numbered on from them.
const Points = struct {
    o: *const Overlay,
    middles: std.ArrayList(Middle) = .empty,

    fn at(self: *const Points, i: u32) Vec2 {
        const n = self.o.points.items.len;
        return if (i < n) self.o.point(i) else self.middles.items[i - n].p;
    }

    /// What point `i` was computed at (`types.Vertex.computed_at`).
    fn computedAt(self: *const Points, i: u32) f64 {
        const n = self.o.points.items.len;
        return if (i < n) self.o.computed.items[i] else self.middles.items[i - n].computed_at;
    }
};

/// The middle of two vertices, what it was computed at the larger of theirs.
const Middle = struct { p: Vec2, computed_at: f64 };

/// The cycle's half-edges as pieces (`mergePieces`), or each half-edge a piece of its own
/// where merging them would change the cycle's sense, outer or hole (its area's sign, as
/// `build` tells them apart): the sense is the cycle's area over its half-edges, as the
/// overlay reads its own cycles (`walkCycles`), and merging moves each side up to the
/// zone, so a region narrower than the two zones its sides move by can come out bounding
/// nothing. A strip 1.02e-5 to 1.04e-5 across, its ends
/// cut 1.3e-4 rad off its sides (a flat tetrahedron sliced across, 1.4 long), had each side
/// merged with an end into one line from tip to tip, its corners 9.6e-6 and 9.8e-6 off it:
/// two edges between the same two vertices, a cycle of no area, read as a hole outside every
/// outer loop (`NotValid`; the solids session on e2f02498, find hd). Kept as the overlay
/// made it, the strip is a face narrower than the zone, refused by design (`sliver_face`,
/// `Degenerate`). One reading for every cycle: a hole merged to no area, a slit, is a hole
/// still, and refused (`refuseStrip`).
fn cyclePieces(allocator: std.mem.Allocator, pts: *Points, halves: []const u32, out: []Piece, boundary: *Boundary, cycle: usize, tol: Tolerance, diag: *Diagnostics) Error!u32 {
    const o = pts.o;
    for (halves, 0..) |h, i| out[i] = halfPiece(o, h);
    const outer = cycleArea(pts, out[0..halves.len]) > 0;
    const n = try mergePieces(allocator, pts, out, boundary, cycle, tol, diag);
    if ((cycleArea(pts, out[0..n]) > 0) == outer) return n;
    for (halves, 0..) |h, i| out[i] = halfPiece(o, h);
    return @intCast(halves.len);
}

/// The half-edge `h` as a piece of its own.
fn halfPiece(o: *const Overlay, h: u32) Piece {
    return .{ .a = o.origin(h), .b = o.target(h), .arc = o.arcOf(h) };
}

/// A cycle's signed area, by its pieces about its first point (Green's theorem, an arc's
/// segment exact): positive for an outer cycle.
fn cycleArea(pts: *const Points, pieces: []const Piece) f64 {
    var twice: f64 = 0;
    const from = pts.at(pieces[0].a);
    for (pieces) |piece| twice += overlay_mod.pieceTerm(pts.at(piece.a), pts.at(piece.b), piece.arc, from);
    return twice / 2.0;
}

/// The cycle's half-edges as pieces, consecutive ones on one line or on one circle (the
/// same centre, radius and sense, `CycleRuns.holdRun`) merged where the boundary passes
/// their shared vertex once (`uses`), the fewest pieces the cycle can be made, as the
/// boolean's chains of edges are (`chain_runs`, one decision): a cycle with a vertex no
/// run passes (a corner of two curves, one the boundary passes again) decided from it, a
/// cycle with none over every start (`chain_runs.decideClosed`). Merged greedily from the
/// cycle's first half-edge, a run grown a piece at a time while it held, the count
/// followed where the walk began, which the input's edge order, a mirror (it reverses the
/// loops) and the operands' order move, and which a quarter turn moved for a hull's ring
/// started at its least point: a side of six pieces 1 long, its points 0.3, −0.9, −0.3
/// and −0.9 zones off its line, kept five edges started at one vertex and four at the
/// others, and mirrored five at four starts; a hull's convex side of ten points kept 5,
/// 5, 5 and 6 edges by quarter turns (audit W, W1 and W4).
///
/// Two ways as few and as near their lines to rounding (a bevel or a cap at the zone, its
/// ends mirror images either side of the corner; a tent's ridge) are a choice no measure
/// makes: each vertex the ways keep differently is the middle of the first and the last
/// it can be (`chain_runs.spansOf`; D28's fourth exception, as site 33's middle, Leo
/// 2026-12-07). Refused, find ig's bevel 1.6e-5 long and find fi's shrunk cap were no
/// sheet. The middle is the two points' sum halved, the same whichever way the cycle runs
/// or is mirrored, and lies on a piece between them (a vertex between two straight
/// pieces only: never off an arc's circle, D26); the new boundary is, point for point,
/// the middle of the two ways' (the earliest and the latest, each held), so it comes no
/// nearer any feature of the map than one of them does, and it is decided once from the
/// overlay's own vertices, never from another middle. Refused `at_tolerance` where the
/// middle lies past the zone of the pieces it stands for, or the pieces either side do not
/// hold the vertices they pass (`CycleRuns.offPieces`, `offBetween`).
///
/// A whole circle, every piece an arc of it through vertices the boundary passes once, is
/// one piece, made two halves by `wholeCircle` (D7). Returns how many pieces `out` got,
/// round the cycle in its order.
fn mergePieces(allocator: std.mem.Allocator, pts: *Points, out: []Piece, boundary: *Boundary, cycle: usize, tol: Tolerance, diag: *Diagnostics) Error!u32 {
    const o = pts.o;
    const its = boundary.sides.starts[cycle..][0..2];
    const halves = boundary.sides.halves[its[0]..its[1]];
    var near: Neighbours = .{ .boundary = boundary, .halves = halves };
    defer near.deinit();
    const n = halves.len;
    var ctx: CycleRuns = .{ .o = o, .halves = halves, .passes = boundary.sides.passes[its[0]..its[1]], .near = &near, .tol = tol, .from = 0, .stops = &.{}, .straight_from = &.{} };
    // The first vertex no run passes, the chain's start then
    var fixed: ?usize = null;
    for (0..n) |k| if (!ctx.passes[k]) {
        fixed = k;
        break;
    };
    if (fixed == null and o.arcOf(halves[0]) != null) {
        out[0] = .{ .a = o.origin(halves[0]), .b = o.origin(halves[0]), .arc = o.arcOf(halves[0]) };
        return 1;
    }
    ctx.from = fixed orelse 0;
    const stops = try allocator.alloc(u32, 2 * n + 1);
    defer allocator.free(stops);
    const straight_from = try allocator.alloc(usize, 2 * n + 1);
    defer allocator.free(straight_from);
    ctx.fill(stops, straight_from);
    var spans: std.ArrayList(chain_runs.Span) = .empty;
    defer spans.deinit(allocator);
    const refused = if (fixed != null) try chain_runs.spansOf(void, allocator, n, ctx, 0, true, tol, &spans) else try chain_runs.spansClosed(void, allocator, n, ctx, tol, &spans);
    if (refused) |r| {
        const label = switch (r.reason) {
            .count_at_rounding => "a sketch's pieces meeting end to end, on one line or not, to within rounding",
            .tied => "a sketch's pieces meeting end to end, merged as few either way, whose middle does not hold them,",
        };
        return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = label, .measured = r.comparison.measured, .threshold = r.comparison.limit });
    }
    // Each span's point: its vertex, or the middle of its first and last
    const ends = try allocator.alloc(u32, spans.items.len);
    defer allocator.free(ends);
    for (spans.items[0 .. ends.len - 1], ends[0 .. ends.len - 1]) |span, *e| {
        if (span.first == span.last) {
            e.* = o.origin(ctx.half(span.first));
            continue;
        }
        const m = ctx.middle(span);
        const off = ctx.offPieces(m, span.first, span.last);
        if (canonical.verdict(&.{off}) != .same) return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "the middle of two ways of merging a sketch's pieces, off them by the zone or more,", .measured = off.measured, .threshold = off.limit });
        e.* = @intCast(o.points.items.len + pts.middles.items.len);
        const computed_at = @max(o.computed.items[o.origin(ctx.half(span.first))], o.computed.items[o.origin(ctx.half(span.last))]);
        try pts.middles.append(allocator, .{ .p = m, .computed_at = computed_at });
    }
    // Round the cycle to its first point again
    ends[ends.len - 1] = ends[0];
    var count: u32 = 0;
    for (spans.items[0 .. spans.items.len - 1], spans.items[1..], 0..) |sa, sb, i| {
        const h = ctx.half(sa.last);
        if (sa.first == sa.last and sb.first == sb.last) {
            // A run every best way takes, or a side of its own
            out[count] = .{ .a = ends[i], .b = ends[i + 1], .arc = o.arcOf(h) };
        } else {
            if (ctx.offBetween(pts.at(ends[i]), pts.at(ends[i + 1]), sa, sb)) |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "the middle of two ways of merging a sketch's pieces, whose pieces it does not hold,", .measured = c.measured, .threshold = c.limit });
            out[count] = .{ .a = ends[i], .b = ends[i + 1], .arc = null };
        }
        count += 1;
    }
    return count;
}

/// A boundary's sides, cycle by cycle: its half-edges, less those that start at a vertex that says
/// nothing, one the boundary passes once on a straight side, on the line between the side's ends to
/// rounding. Kept, it was one more place a run could end at: a side with such a vertex in its middle
/// was merged another way than the side without, and its solid made or refused by it (finds mw, ua),
/// and a side of hundreds was asked every run of them (find sq: 78 s). Left out here once, of every
/// cycle, so every later step reads the sides alone, the cycle's own and those near it.
const Sides = struct {
    /// Each side's first half-edge, and the vertex it goes on to.
    halves: []u32,
    to: []u32,
    /// Whether a run may pass each side's first vertex (`mayPass`), asked of the two half-edges that
    /// meet there.
    passes: []bool,
    /// Each cycle's first side, and the end.
    starts: []u32,

    fn deinit(self: *Sides, allocator: std.mem.Allocator) void {
        allocator.free(self.halves);
        allocator.free(self.to);
        allocator.free(self.passes);
        allocator.free(self.starts);
    }

    /// The sides of the cycles of `halves` that start at `starts`, a vertex passed `uses` times.
    fn of(allocator: std.mem.Allocator, o: *const Overlay, halves: []const u32, starts: []const u32, uses: []const u32, tol: Tolerance) Error!Sides {
        const kept = try allocator.alloc(u32, halves.len);
        errdefer allocator.free(kept);
        const to = try allocator.alloc(u32, halves.len);
        errdefer allocator.free(to);
        const passes = try allocator.alloc(bool, halves.len);
        errdefer allocator.free(passes);
        const firsts = try allocator.dupe(u32, starts);
        errdefer allocator.free(firsts);
        const idle = try allocator.alloc(bool, halves.len);
        defer allocator.free(idle);
        const all = try allocator.alloc(bool, halves.len);
        defer allocator.free(all);
        var count: u32 = 0;
        for (starts[0 .. starts.len - 1], starts[1..], firsts[0 .. starts.len - 1]) |from, end, *first| {
            first.* = count;
            const cycle = halves[from..end];
            const n = cycle.len;
            for (all[from..end], 0..) |*yes, k| yes.* = mayPass(o, uses, cycle[(k + n - 1) % n], cycle[k]);
            const ctx: CycleRuns = .{ .o = o, .halves = cycle, .passes = all[from..end], .near = null, .tol = tol, .from = 0, .stops = &.{}, .straight_from = &.{} };
            for (idle[from..end], 0..) |*yes, k| yes.* = ctx.isIdle(k);
            const left = dropIdle(ctx, idle[from..end], kept[count..], passes[count..]);
            for (0..left) |k| to[count + k] = o.origin(kept[count + (k + 1) % left]);
            count += @intCast(left);
        }
        firsts[firsts.len - 1] = count;
        return .{ .halves = kept, .to = to, .passes = passes, .starts = firsts };
    }

    /// Copies a cycle's half-edges and whether a run may pass each one's origin, less those that
    /// start at an `idle` vertex. How many are left.
    fn dropIdle(ctx: CycleRuns, idle: []const bool, kept: []u32, passes: []bool) usize {
        const n = ctx.halves.len;
        // A cycle has a corner; from one, each side in turn
        const start = std.mem.findScalar(bool, idle, false) orelse 0;
        var count: usize = 0;
        var k = start;
        while (k < start + n) {
            var next = k + 1;
            while (next < start + n and idle[next % n]) next += 1;
            // Each lies on its neighbours' line, and all of them on the side's, or the side is bowed
            const drop = ctx.isStraight(k, next);
            for (k..next) |i| if (i == k or !drop) {
                kept[count] = ctx.halves[i % n];
                passes[count] = ctx.passes[i % n];
                count += 1;
            };
            k = next;
        }
        if (count >= 3 or count == n) return count;
        // Two pieces between two vertices are one line twice, or an arc and its chord: left to the runs
        @memcpy(kept[0..n], ctx.halves);
        @memcpy(passes[0..n], ctx.passes);
        return n;
    }
};

/// Whether a run may pass the vertex half-edge `before` ends and `after` starts at: the boundary
/// passes it once, between two straight pieces or two arcs of one circle, and it is no corner an
/// operand settled (`Overlay.isSettled`).
fn mayPass(o: *const Overlay, uses: []const u32, before: u32, after: u32) bool {
    if (uses[o.origin(after)] != 1) return false;
    if (o.arcOf(before)) |b| {
        const a = o.arcOf(after) orelse return false;
        return std.meta.eql(a, b);
    }
    return o.arcOf(after) == null and !o.isSettled(o.origin(after), before / 2, after / 2);
}

/// A boundary's sides, its cycles' all: an index of their boxes, built the first time a run is asked
/// for (a boundary with nothing to merge pays nothing).
const Boundary = struct {
    allocator: std.mem.Allocator,
    o: *const Overlay,
    sides: *const Sides,
    tree: ?bvh_mod.Bvh = null,
    /// The size of the boundary's farthest point, D27's bands taken at it.
    size: f64 = 0,
    /// Which side of the cycle being asked about starts at each vertex of the map (`Neighbours`).
    at: []u32 = &.{},
    /// Each side's distance from the run being asked about, and the run it was measured for.
    was: []f64 = &.{},
    asked: []u32 = &.{},
    asks: u32 = 0,

    const none = std.math.maxInt(u32);

    fn deinit(self: *Boundary) void {
        if (self.tree) |*t| t.deinit(self.allocator);
        self.allocator.free(self.at);
        self.allocator.free(self.was);
        self.allocator.free(self.asked);
    }

    fn build(self: *Boundary) error{OutOfMemory}!void {
        const boxes = try self.allocator.alloc(Box3, self.sides.starts[self.sides.starts.len - 1]);
        defer self.allocator.free(boxes);
        for (boxes, 0..) |*b, item| {
            const h = self.sides.halves[item];
            const ends = self.endsOf(item);
            const box: Overlay.Box = if (self.o.arcOf(h) != null) self.o.edgeBox(h / 2) else .{
                .min = .{ @min(ends[0][0], ends[1][0]), @min(ends[0][1], ends[1][1]) },
                .max = .{ @max(ends[0][0], ends[1][0]), @max(ends[0][1], ends[1][1]) },
            };
            b.* = .{ .min = .{ box.min[0], box.min[1], 0 }, .max = .{ box.max[0], box.max[1], 0 } };
            for ([2]Vec2{ box.min, box.max }) |corner| self.size = @max(self.size, overlay_mod.magnitude2(corner));
        }
        self.at = try self.allocator.alloc(u32, self.o.points.items.len);
        @memset(self.at, none);
        self.was = try self.allocator.alloc(f64, boxes.len);
        self.asked = try self.allocator.alloc(u32, boxes.len);
        @memset(self.asked, 0);
        self.tree = try bvh_mod.Bvh.build(self.allocator, boxes);
    }

    /// The points side `item` goes from and to.
    fn endsOf(self: *const Boundary, item: usize) [2]Vec2 {
        return .{ self.o.point(self.o.origin(self.sides.halves[item])), self.o.point(self.sides.to[item]) };
    }

    /// How far the segment from `p` to `q` lies from side `item`.
    fn apartFrom(self: *const Boundary, item: usize, p: Vec2, q: Vec2) f64 {
        return overlay_mod.apartFrom(self.endsOf(item), self.o.arcOf(self.sides.halves[item]), p, q);
    }
};

/// What lies near each piece of a cycle, asked whether a line may be drawn in place of a run of its
/// lines (`clearOf`). A line that holds a run lies within the zone of its pieces, so what comes near
/// the line is near one of them: each piece asks the boundary once, whichever runs it is in (each run
/// asking for itself, a side of 500 points took 15 s).
const Neighbours = struct {
    boundary: *Boundary,
    /// The cycle's sides (`Sides`).
    halves: []const u32,
    /// Each piece's stretch of `found`, once it is asked for.
    of: []?[2]u32 = &.{},
    found: std.ArrayList(Near) = .empty,

    /// An edge of the boundary (its place in `Sides`), and how far it lies from the piece.
    const Near = struct { item: u32, distance: f64 };

    fn deinit(self: *Neighbours) void {
        const allocator = self.boundary.allocator;
        if (self.of.len > 0) for (self.halves) |h| {
            self.boundary.at[self.boundary.o.origin(h)] = Boundary.none;
        };
        allocator.free(self.of);
        self.found.deinit(allocator);
    }

    fn build(self: *Neighbours) error{OutOfMemory}!void {
        const b = self.boundary;
        if (b.tree == null) try b.build();
        self.of = try b.allocator.alloc(?[2]u32, self.halves.len);
        @memset(self.of, null);
        for (self.halves, 0..) |h, k| b.at[b.o.origin(h)] = @intCast(k);
    }

    /// The edges within reach of piece `k`: all its arcs, and the lines that do not end on it.
    fn near(self: *Neighbours, k: usize) error{OutOfMemory}![]const Near {
        if (self.of[k]) |r| return self.found.items[r[0]..r[1]];
        const o = self.boundary.o;
        const a = o.origin(self.halves[k]);
        const b = o.origin(self.halves[(k + 1) % self.halves.len]);
        const p = o.point(a);
        const q = o.point(b);
        const size = self.boundary.size;
        const reach = o.reachPast(o.tol.xsect, size) + o.reachPast(o.tol.zone, size);
        const Ask = struct {
            in: *Neighbours,
            piece: usize,
            reach: f64,
            p: Vec2,
            q: Vec2,
            failed: bool = false,

            fn visit(ask: *@This(), item: u32) bool {
                const map = ask.in.boundary.o;
                if (map.arcOf(ask.in.boundary.sides.halves[item]) == null and ask.in.touches(item, ask.piece, 1)) return true;
                const d = ask.in.boundary.apartFrom(item, ask.p, ask.q);
                if (d > ask.reach) return true;
                ask.in.found.append(ask.in.boundary.allocator, .{ .item = item, .distance = d }) catch {
                    ask.failed = true;
                    return false;
                };
                return true;
            }
        };
        const start: u32 = @intCast(self.found.items.len);
        var ask: Ask = .{ .in = self, .piece = k, .reach = reach, .p = p, .q = q };
        self.boundary.tree.?.query(.{
            .min = .{ @min(p[0], q[0]) - reach, @min(p[1], q[1]) - reach, 0 },
            .max = .{ @max(p[0], q[0]) + reach, @max(p[1], q[1]) + reach, 0 },
        }, &ask, Ask.visit);
        if (ask.failed) return error.OutOfMemory;
        self.of[k] = .{ start, @intCast(self.found.items.len) };
        return self.found.items[start..];
    }

    /// Whether side `item` ends at a vertex of the `count` pieces from `first`.
    fn touches(self: *const Neighbours, item: u32, first: usize, count: usize) bool {
        const o = self.boundary.o;
        const n = self.halves.len;
        const ends = [2]u32{ o.origin(self.halves[first]), o.origin(self.halves[(first + count) % n]) };
        for ([2]u32{ o.origin(self.boundary.sides.halves[item]), self.boundary.sides.to[item] }) |v| {
            if (v == ends[0] or v == ends[1]) return true;
            const place = self.boundary.at[v];
            // A run passes only vertices the boundary passes once: one place each
            if (place != Boundary.none and (place + n - first) % n < count) return true;
        }
        return false;
    }

    /// Whether the line through vertices `lo` and `hi` of a cycle, which holds the run between them,
    /// meets the boundary's arcs only where its edges may meet (`Overlay.lineClearOf`), and comes no
    /// nearer to the rest of the boundary than the run did (`crowds`).
    fn clearOf(self: *Neighbours, run: CycleRuns, lo: usize, hi: usize) error{OutOfMemory}!canonical.Verdict {
        if (self.of.len == 0) try self.build();
        const b = self.boundary;
        const n = self.halves.len;
        const first = (run.from + lo) % n;
        // Each edge's distance from the run is its least from a piece
        b.asks += 1;
        var alone = true;
        for (0..hi - lo) |i| for (try self.near((first + i) % n)) |x| {
            alone = false;
            b.was[x.item] = if (b.asked[x.item] == b.asks) @min(b.was[x.item], x.distance) else x.distance;
            b.asked[x.item] = b.asks;
        };
        if (alone) return .same;
        const from = b.asks;
        // Asked once each: marked as of the next run
        b.asks += 1;
        var clear: canonical.Verdict = .same;
        for (0..hi - lo) |i| for (try self.near((first + i) % n)) |x| {
            if (b.asked[x.item] != from) continue;
            b.asked[x.item] = b.asks;
            const h = b.sides.halves[x.item];
            if (b.o.arcOf(h) != null) clear = canonical.both(clear, b.o.lineClearOf(b.o.origin(run.half(lo)), b.o.origin(run.half(hi)), h / 2));
            if (clear == .apart or (!self.touches(x.item, first, hi - lo) and self.crowds(x.item, run.point(lo), run.point(hi), b.was[x.item]))) return .apart;
        };
        return clear;
    }

    /// Whether the line from `p` to `q` lies within the zone of side `item`, or within the minimum
    /// feature size, where no piece of the run does, the nearest `was` away: the merge would make a
    /// sheet too fine, or two parts of its boundary one place, of one that is neither. Not asked of
    /// an edge at a vertex of the run, which they meet at. At a limit to rounding the line is near
    /// and the pieces are not: the run is kept, which moves nothing.
    fn crowds(self: *const Neighbours, item: u32, p: Vec2, q: Vec2, was: f64) bool {
        const o = self.boundary.o;
        const now = self.boundary.apartFrom(item, p, q);
        if (self.within(now, o.tol.xsect) == .apart) return false;
        const limit = if (self.within(now, o.tol.zone) == .apart) o.tol.xsect else o.tol.zone;
        return self.within(was, limit) != .same;
    }

    fn within(self: *const Neighbours, d: f64, limit: f64) canonical.Verdict {
        return canonical.verdict(&.{canonical.Comparison.distance(d, limit, self.boundary.o.sizeAt(self.boundary.size))});
    }
};

/// Whether a run of a cycle's half-edges is one piece (`chain_runs`' question), the cycle
/// numbered from its half-edge `from`, round it twice (vertex `k` the origin of half-edge
/// `from + k`). A run of arcs is one piece when it passes only vertices the boundary passes
/// once between arcs of one circle (as the overlay welded it, `weldCircles`: arcs it took for
/// one circle carry its centre and radius, the same bits; not a centre and radius each
/// within the zone, which merged arcs of circles the overlay kept apart, their rims up to
/// two zones apart, and left a vertex 1.4 zones off its edge's circle, the audit of
/// 2026-12-06, D4).
///
/// A straight run is one piece when every piece runs forward along the line through the
/// run's ends and every vertex it passes lies within the zone of that line (the distance
/// as `Comparison.distance` measures it at the points' size, D27's band: at the zone to
/// rounding, at the tolerance); not the angle tolerance, which merged pieces a fraction of
/// a degree apart into a line the vertex was far off; and not each vertex against its
/// neighbours alone, which let a run of short pieces of several lines, each vertex within
/// the zone of the line to the next, drift into a line an earlier vertex was 1.4 zones
/// off, through another vertex of its cycle (the nightly of 2026-11-19, bi: an offset's
/// bevel 2e-5 across, cut by a line through the corner it bevelled). The pieces between
/// lie within the zone of the merged line then, so no vertex of the map, more than the
/// zone from them, is left on its other side, and no line crosses it. An arc may: its ends'
/// vertices lie up to the zone off its circle, so it starts beside its vertex and not at
/// it, on the pieces' one side and the merged line's other. So the arcs of the boundary are
/// asked, by the overlay's own rule (`Neighbours`, `Overlay.lineClearOf`): a run whose
/// line would cross one away from a vertex of both is no piece. Unasked, two sides of an
/// outline became one line through another's arc, a sheet no check holds (find mc). And a line may
/// come nearer the rest of the boundary than its pieces do, by up to the zone: one that would lie
/// within the zone of it, or within the minimum feature size, where they do not is no piece either
/// (`Neighbours.clearOf`; find ub: a sheet made with a gap its own next use took for a fault). A run
/// exactly straight moves nothing and asks nothing; a tie's middle line lies between the
/// lines of two ways each asked. How far the vertices lie off the line is
/// the run's stray, which picks among ways as few.
///
/// Of a run held, every run inside it lies in a strip of two zones about its own ends'
/// line: the vertices lie within the zone of the held run's line and forward along it, so
/// the inner run's line lies within the zone of that line between its ends, and a vertex
/// between them within two zones of it. A run with a vertex farther than that (its
/// rounding added) is in no held run (`apart_beyond`), and the programme looks no farther.
const CycleRuns = struct {
    o: *const Overlay,
    halves: []const u32,
    /// Whether a run may pass each half-edge's origin (`mayPass`).
    passes: []const bool,
    /// What lies near the pieces, for `holdRun`.
    near: ?*Neighbours,
    tol: Tolerance,
    from: usize,
    /// How many vertices below `k` no run passes (`passes`), round the cycle twice.
    stops: []const u32,
    /// The first vertex of the longest run to vertex `k` that is exactly on one line, every
    /// piece forward (exact predicates: one line exactly, nothing to measure).
    straight_from: []const usize,

    /// The cycle's vertex `k` (the origin of half-edge `from + k`).
    fn point(self: CycleRuns, k: usize) Vec2 {
        return self.o.point(self.o.origin(self.halves[(self.from + k) % self.halves.len]));
    }

    fn half(self: CycleRuns, k: usize) u32 {
        return self.halves[(self.from + k) % self.halves.len];
    }

    /// Whether vertex `k` lies on the line between its neighbours to rounding, the boundary passing it
    /// once and forward between two straight pieces.
    fn isIdle(self: CycleRuns, k: usize) bool {
        const n = self.halves.len;
        if (!self.passes[k] or self.o.arcOf(self.halves[k]) != null) return false;
        const q = self.point(k);
        if (vec.dot2(vec.sub2(q, self.point(k + n - 1)), vec.sub2(self.point(k + 1), q)) <= 0) return false;
        return self.isStraight(k + n - 1, k + n + 1);
    }

    /// Whether the vertices between `lo` and `hi` lie on the line through the two to rounding.
    fn isStraight(self: CycleRuns, lo: usize, hi: usize) bool {
        const a = self.point(lo);
        const c = self.point(hi);
        const length = vec.distance2(a, c);
        for (lo + 1..hi) |k| {
            if (length == 0 or !canonical.tieToRounding(self.tol, @abs(predicates.orient2d(a, self.point(k), c)) / length, 0)) return false;
        }
        return true;
    }

    /// `stops` and `straight_from`, from `from`.
    fn fill(self: *CycleRuns, stops: []u32, straight_from: []usize) void {
        const n = self.halves.len;
        stops[0] = 0;
        for (1..2 * n + 1) |k| stops[k] = stops[k - 1] + @intFromBool(!self.passes[(self.from + k - 1) % n]);
        straight_from[0] = 0;
        for (1..2 * n + 1) |k| {
            straight_from[k] = k - 1;
            if (k < 2 or self.o.arcOf(self.half(k - 1)) != null or self.o.arcOf(self.half(k - 2)) != null) continue;
            if (!self.passes[(self.from + k - 1) % n]) continue;
            const p = self.point(k - 2);
            const q = self.point(k - 1);
            const r = self.point(k);
            if (vec.dot2(vec.sub2(q, p), vec.sub2(r, q)) <= 0) continue;
            if (predicates.orient2d(self.point(straight_from[k - 1]), q, r) != 0) continue;
            straight_from[k] = straight_from[k - 1];
        }
        self.stops = stops;
        self.straight_from = straight_from;
    }

    /// The size D27's band is taken at for points `a` and `b`.
    fn scaleOf(self: CycleRuns, a: Vec2, b: Vec2) f64 {
        return self.o.sizeAt(@max(overlay_mod.magnitude2(a), overlay_mod.magnitude2(b)));
    }

    /// The point a span's vertex is put at: its vertex, or the middle of its first and last, the
    /// two's sum halved: the same bits whichever way the cycle runs or is mirrored.
    fn middle(self: CycleRuns, span: chain_runs.Span) Vec2 {
        if (span.first == span.last) return self.point(span.first);
        return vec.scale2(vec.add2(self.point(span.first), self.point(span.last)), 0.5);
    }

    /// How far apart a span's first and last vertices lie.
    pub fn lengthOf(self: CycleRuns, span: chain_runs.Span) f64 {
        return vec.distance2(self.point(span.first), self.point(span.last));
    }

    /// Whether the piece from `p` to `q` runs forward along a run, `along` from its first point to its
    /// last and `length` long, or square to it to rounding. A bevel's corner cut through is two
    /// pieces, each square to the side it leaves: how far such a piece runs along the merged side is
    /// rounding. By its sign the corner was merged in place and, moved far out, kept as an edge under
    /// the minimum feature size, refused (find lu).
    fn isOnward(self: CycleRuns, p: Vec2, q: Vec2, along: Vec2, length: f64) bool {
        const step = vec.dot2(vec.sub2(q, p), along) / length;
        return step > 0 or canonical.tieToRounding(self.tol, step, 0);
    }

    /// How far a middle point `m` of a span from vertex `first` to `last` lies off the boundary:
    /// within the zone of the pieces between them (D27's band) no curve moves past the zone.
    fn offPieces(self: CycleRuns, m: Vec2, first: usize, last: usize) canonical.Comparison {
        var nearest = std.math.inf(f64);
        for (first..last) |k| nearest = @min(nearest, segmentDistance(m, self.point(k), self.point(k + 1)));
        return canonical.Comparison.distance(nearest, self.tol.zone, self.scaleOf(self.point(first), self.point(last)));
    }

    /// Whether spans `sa` and `sb`, next to each other round the cycle, may have their middles:
    /// `sa`'s on its pieces, and the piece between the two holding what it passes. Asked of the
    /// ways round a cycle with no vertex they all keep (`chain_runs.Rounds`).
    pub fn middlesHold(self: CycleRuns, sa: chain_runs.Span, sb: chain_runs.Span) bool {
        const p = self.middle(sa);
        if (sa.first != sa.last and canonical.verdict(&.{self.offPieces(p, sa.first, sa.last)}) != .same) return false;
        return self.offBetween(p, self.middle(sb), sa, sb) == null;
    }

    /// The piece from `p` to `q`, the points of spans `sa` and `sb` (a middle at least one),
    /// holds the vertices between them as a run must (`holdRun`): each piece forward along
    /// it, each vertex within the zone of it (D27's band). A span's own vertices go to the
    /// piece on their side of its middle, by their distance along the cycle (one at the
    /// middle to both); else what it does not hold them by.
    fn offBetween(self: CycleRuns, p: Vec2, q: Vec2, sa: chain_runs.Span, sb: chain_runs.Span) ?canonical.Comparison {
        const along = vec.sub2(q, p);
        const length = vec.distance2(p, q);
        const scale = self.scaleOf(p, q);
        // Distances along the cycle from `sa.first`
        var at: f64 = 0;
        var mid_a: f64 = 0;
        var mid_b: f64 = 0;
        for (sa.first..sb.last) |k| {
            if (k == sa.last) mid_a = at / 2;
            if (k == sb.first) mid_b = at;
            at += vec.distance2(self.point(k), self.point(k + 1));
        }
        if (sb.last == sb.first) mid_b = at else mid_b = (mid_b + at) / 2;
        if (sa.first == sa.last) mid_a = 0;
        var tally: canonical.Tally = .{};
        var forward = length > 0;
        var before = p;
        at = 0;
        for (sa.first..sb.last + 1) |k| {
            if (k > sa.first) at += vec.distance2(self.point(k - 1), self.point(k));
            const after_a = if (sa.first == sa.last) k > sa.first else at >= mid_a;
            const before_b = if (sb.first == sb.last) k < sb.first else at <= mid_b;
            if (!after_a or !before_b) continue;
            const v = self.point(k);
            forward = forward and self.isOnward(before, v, along, length);
            before = v;
            if (length > 0) tally.add(canonical.Comparison.distance(@abs(predicates.orient2d(p, v, q)) / length, self.tol.zone, scale));
        }
        forward = forward and self.isOnward(before, q, along, length);
        const verdict = tally.verdict();
        if (forward and verdict == .same) return null;
        return switch (verdict) {
            .at_tolerance => |x| x,
            else => .{ .measured = length, .limit = self.tol.zone, .band = 0 },
        };
    }

    pub fn holdRun(self: CycleRuns, lo: usize, hi: usize) error{OutOfMemory}!chain_runs.Hold(void) {
        // A vertex no run passes, inside
        if (self.stops[hi] - self.stops[lo + 1] > 0) return .apart_beyond;
        if (self.o.arcOf(self.half(lo)) != null or lo >= self.straight_from[hi]) return .{ .held = .{ .line = {} } };
        const a = self.point(lo);
        const c = self.point(hi);
        const length = vec.distance2(a, c);
        if (length == 0) return .apart_beyond;
        const along = vec.sub2(c, a);
        const scale = self.scaleOf(a, c);
        var tally: canonical.Tally = .{};
        var stray: chain_runs.Stray = .{};
        var forward = true;
        var p = a;
        for (lo + 1..hi + 1) |k| {
            const q = self.point(k);
            forward = forward and self.isOnward(p, q, along, length);
            p = q;
            if (k == hi) break;
            const off = canonical.Comparison.distance(@abs(predicates.orient2d(a, q, c)) / length, self.tol.zone, scale);
            if (off.measured > STRIP_ZONES * (off.limit + off.band)) return .apart_beyond;
            tally.add(off);
            stray.add(off);
        }
        if (!forward) return .apart;
        const verdict = tally.verdict();
        if (verdict == .apart) return .apart;
        return switch (canonical.both(verdict, try self.near.?.clearOf(self, lo, hi))) {
            .same => .{ .held = .{ .line = {}, .stray = stray } },
            .apart => .apart,
            .at_tolerance => |c2| .{ .at_tolerance = c2 },
        };
    }
};

/// A straight piece of the new sheet: where its specification goes in the sheet's, and
/// its two vertices.
const Straight = struct { spec: u32, start: types.VertexIndex, end: types.VertexIndex };

/// The straight pieces' lines, decided as a set (`Builder.decideLines`, the interner's
/// `lineSet`), and their specifications into `specs`: pieces whose lines may be one are one
/// line, or each its own, alike whatever order the overlay walks the boundary in. Asked of
/// the interner a piece at a time, the first line kept took a later piece whose ends it
/// held, and a mirror, reversing the walk, kept the other first: a notch's two edges on one
/// line, one end lifted half the zone, were one record in place and two mirrored, and
/// lifted the zone, refused in place and made mirrored (2026-12-09).
fn straightLines(b: *Builder, specs: []sew.EdgeSpec, straight: []const Straight) Error!void {
    const ends = try b.allocator.alloc([2]Vec3, straight.len);
    defer b.allocator.free(ends);
    for (straight, ends) |piece, *e| e.* = .{ b.body.point(piece.start), b.body.point(piece.end) };
    try b.decideLines(ends);
    for (straight) |piece| specs[piece.spec] = try b.straight(piece.start, piece.end);
}

/// The sheet's circle record of each circle the overlay welded, by its centre's and
/// radius's bits (`arcSpecs`).
const Circles = std.AutoHashMapUnmanaged([3]u64, geometry.CurveRef);

/// An arc piece as edge specifications of the new sheet, into `out`: its circle with the
/// angles of its ends as the range, run the way the piece does.
/// The circle is the overlay's (`weldCircles`, which gave arcs it took for one circle the same
/// centre and radius): one record per welded circle, carried, not interned again, which
/// took two circles the overlay kept apart for one (a radius half a zone larger about the
/// same centre, welded so from a circle 0.9 zones off it) and left a vertex 1.4 zones off
/// its edge's circle (D28; the audit of 2026-12-06, D4). An arc across its circle's seam (the parameter's start, the point to +x of the
/// centre) is two edges meeting at a vertex there (one per circle, `seams`), so that no
/// edge's range leaves its circle's period and no face swept from it is periodic (D7); an
/// end within the zone of the seam (`Tolerance.atSeam`) makes no vertex there, and the range
/// passes the period by as much: it ends where its vertex is. Cut to the seam, it ended up to
/// the zone off its vertex, and the faces swept from the two were open there, by the checker's
/// rules within every gap: a D of radius 1 at 1003 from the axis, its arc 0.9 zones past the
/// seam, turned to 0.9945 of its volume (find sa). A piece no longer than the zone round
/// its circle is refused, `edge_too_short`, as the checker refuses any under the minimum
/// feature (`check.shortest`): its two vertices are over the zone apart only across the
/// circle, one either side, nearly on one ray from the centre. How far apart is what the
/// refusal measures, not the arc, which may be none: a section's strip is as wide as that
/// (`section.tooNarrow`). Its turn may be less than its
/// range's rounding, and its range come out empty, which the checker names a damaged body. Returns how many were written.
fn arcSpecs(b: *Builder, pts: *const Points, piece: Piece, start: types.VertexIndex, end: types.VertexIndex, circles: *Circles, seams: *std.AutoHashMapUnmanaged(u32, types.VertexIndex), out: *[2]sew.EdgeSpec) Error!usize {
    const arc = piece.arc.?;
    const ref = try circleRecord(b, arc, circles);
    const range = rangeOf(pts, piece);
    var from = range[0];
    var to = range[1];
    const slack = b.body.tol.atSeam(arc.r);
    if (to - from <= slack) return b.diag.fail(error.Degenerate, .{ .code = .edge_too_short, .label = "a piece of a sketch's circle", .measured = vec.distance2(pts.at(piece.a), pts.at(piece.b)), .threshold = check.shortest(b.body.tol) });
    if (from >= geometry.TWO_PI - slack) {
        from -= geometry.TWO_PI;
        to -= geometry.TWO_PI;
    }
    // A whole circle from a vertex another passage of the boundary also uses, on the seam:
    // two halves, as `wholeCircle` makes them
    if (piece.a == piece.b and from <= slack) return twoHalves(arc, ref, from, start, try b.seamVertex(.{ arc.c[0] - arc.r, arc.c[1], 0 }), out);
    if (to <= geometry.TWO_PI + slack) {
        out[0] = .{ .start = start, .end = end, .curve = ref, .t0 = from, .t1 = to, .forward = arc.ccw };
        return 1;
    }
    const seam = try seamOf(b, arc, ref, seams);
    if (arc.ccw) {
        out[0] = .{ .start = start, .end = seam, .curve = ref, .t0 = from, .t1 = geometry.TWO_PI, .forward = true };
        out[1] = .{ .start = seam, .end = end, .curve = ref, .t0 = 0, .t1 = to - geometry.TWO_PI, .forward = true };
    } else {
        out[0] = .{ .start = start, .end = seam, .curve = ref, .t0 = 0, .t1 = to - geometry.TWO_PI, .forward = false };
        out[1] = .{ .start = seam, .end = end, .curve = ref, .t0 = from, .t1 = geometry.TWO_PI, .forward = false };
    }
    return 2;
}

/// The sheet's record of the overlay's welded circle `arc`, one per circle (`arcSpecs`);
/// one reaching past the scale guard (`Circle.coordinateReach`) refused as the interner refuses the
/// solids' (find lh): the overlay welded these circles, so they never pass through it.
fn circleRecord(b: *Builder, arc: overlay_mod.Arc, circles: *Circles) Error!geometry.CurveRef {
    const kept = try circles.getOrPut(b.allocator, .{ @bitCast(arc.c[0]), @bitCast(arc.c[1]), @bitCast(arc.r) });
    if (!kept.found_existing) {
        const circle = overlay_mod.flatCircle(arc.c, arc.r);
        try diagnostics.input.scale(b.diag, circle.coordinateReach(), b.body.tol);
        kept.value_ptr.* = b.body.geometry.addCircle(b.allocator, circle) catch |e| return b.fail(e);
    }
    return kept.value_ptr.*;
}

/// The vertex at the seam of circle record `ref` (the point to +x of the centre), one per
/// circle. A seam decides nothing (Leo, 2026-12-10): its point is where D7 puts it, never
/// welded onto a vertex of the sheet or refused at the zone of one (`Builder.seamVertex`),
/// and the checker takes it for no feature (`topology/smooth.zig`). Interned, an arc ending the zone
/// past the seam to rounding was refused `at_tolerance` where the frame put the seam
/// there and made elsewhere (the audit of tolerance semantics, 2026-12-10).
fn seamOf(b: *Builder, arc: overlay_mod.Arc, ref: geometry.CurveRef, seams: *std.AutoHashMapUnmanaged(u32, types.VertexIndex)) Error!types.VertexIndex {
    const gop = try seams.getOrPut(b.allocator, @as(u32, ref.index));
    if (!gop.found_existing) gop.value_ptr.* = try b.seamVertex(.{ arc.c[0] + arc.r, arc.c[1], 0 });
    return gop.value_ptr.*;
}

/// A whole circle, the boundary passing none of its vertices again: its two halves from
/// the seam to the point opposite and back, the way `arc` runs, whatever vertices the
/// overlay cut it at (D7: a closed edge would sweep a periodic face). Kept at the vertices
/// it came with, which way the source was turned decided its edges: a cone sliced under
/// its apex left its seams' crossings on the circle, the overlay its own cuts at the axes'
/// directions, and the merge kept whichever two its walk ended at, a quarter turn apart or
/// one a hair from the seam, its short arc refused `edge_too_short` at one turn about z and
/// made at another (a 45° cone sliced 1.1e-5 under its apex; one of radius 1 turned 3e-5
/// rad and sliced through its middle; the audit of 2026-12-06, batch 4's open item). The point
/// opposite is no more a feature than the seam: welded onto another circle's, half a zone off its
/// own line, it left the sheet invalid (`vertex_off_curve`).
fn wholeCircle(b: *Builder, arc: overlay_mod.Arc, circles: *Circles, seams: *std.AutoHashMapUnmanaged(u32, types.VertexIndex), out: *[2]sew.EdgeSpec) Error!usize {
    const ref = try circleRecord(b, arc, circles);
    return twoHalves(arc, ref, 0, try seamOf(b, arc, ref, seams), try b.seamVertex(.{ arc.c[0] - arc.r, arc.c[1], 0 }), out);
}

/// The two halves of circle record `ref` from `seam`, its vertex at parameter `from`, at the
/// seam, to `opposite`, at π, and back, the way `arc` runs.
fn twoHalves(arc: overlay_mod.Arc, ref: geometry.CurveRef, from: f64, seam: types.VertexIndex, opposite: types.VertexIndex, out: *[2]sew.EdgeSpec) usize {
    if (arc.ccw) {
        out[0] = .{ .start = seam, .end = opposite, .curve = ref, .t0 = from, .t1 = std.math.pi, .forward = true };
        out[1] = .{ .start = opposite, .end = seam, .curve = ref, .t0 = std.math.pi, .t1 = from + geometry.TWO_PI, .forward = true };
    } else {
        out[0] = .{ .start = seam, .end = opposite, .curve = ref, .t0 = std.math.pi, .t1 = from + geometry.TWO_PI, .forward = false };
        out[1] = .{ .start = opposite, .end = seam, .curve = ref, .t0 = from, .t1 = std.math.pi, .forward = false };
    }
    return 2;
}

/// The circle's parameter range an arc piece covers, counter-clockwise from the end the
/// arc starts from that way round: the start in `[0, 2π)`, the end past it by the sweep.
fn rangeOf(pts: *const Points, piece: Piece) [2]f64 {
    const arc = piece.arc.?;
    const pa = pts.at(piece.a);
    const pb = pts.at(piece.b);
    const first = if (arc.ccw) pa else pb;
    const from = @mod(trig.atan2(first[1] - arc.c[1], first[0] - arc.c[0]), geometry.TWO_PI);
    return .{ from, from + overlay_mod.arcSweep(pa, pb, arc) };
}

/// The UV box of a cycle on the world plane: its ends and its arcs' extreme points.
fn growBox(box: *geometry.Box2, pts: *const Points, pieces: []const Piece) void {
    for (pieces) |piece| {
        box.grow(pts.at(piece.a));
        if (piece.arc) |arc| {
            const circle = curves.Circle{ .c = .{ arc.c[0], arc.c[1], 0 }, .x = vec.X3, .y = vec.Y3, .r = arc.r };
            const range = rangeOf(pts, piece);
            const b3 = circle.bounds(range[0], range[1]);
            box.grow(.{ b3.min[0], b3.min[1] });
            box.grow(.{ b3.max[0], b3.max[1] });
        }
    }
}

pub fn mapError(diag: *Diagnostics, err: overlay_mod.Error) Error {
    return overlay_mod.refusal(diag, err, .{ .edges = "the sketch's edges", .at_tolerance = "two curves of a sketch the zone apart to within rounding, touching or not," });
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "an operand");
}

/// The distance from `p` to the segment from `a` to `b` (`incidence.segmentDistance2`, the one 2D reading).
fn segmentDistance(p: Vec2, a: Vec2, b: Vec2) f64 {
    return incidence.segmentDistance2(a, b, p);
}
