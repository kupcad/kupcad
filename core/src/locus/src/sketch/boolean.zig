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
const Tolerance = @import("../tolerance.zig").Tolerance;
const sew = @import("../construct/sew.zig");
const primitives = @import("../construct/primitives.zig");
const overlay_mod = @import("overlay.zig");
const Body = body_mod.Body;
const Builder = primitives.Builder;
const Overlay = overlay_mod.Overlay;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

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
        try addSheet(&o, s, diag);
    }
    try options.checkCancel();
    o.run() catch |e| return mapError(diag, e);
    // Features of two sheets nearer than the minimum feature size, refused once the
    // result is otherwise made: a refusal of the build (at the zone to rounding) stands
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
    var made = try build(allocator, tol, &o, keep, diag);
    const found = near catch |e| {
        made.deinit();
        return mapError(diag, e);
    };
    if (found) |n| {
        made.deinit();
        return diag.fail(error.Degenerate, .{ .code = .below_feature_size, .label = "a vertex of one sheet and an edge of another, nearer than the minimum feature size and not meeting,", .measured = n.distance, .threshold = n.limit });
    }
    return made;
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
    var shells = traverse.Shells.init(sheet);
    while (shells.next() catch return corrupt(diag)) |s| {
        var faces = traverse.Faces.init(sheet, s);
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
}

/// Coedge `c` of `sheet` as the overlay takes an edge: from its start to its end, a
/// circle's as an arc running the way the coedge does; any other curve refused. The one
/// reading of a sheet's coedge, the boolean's, the offset's and the queries'.
pub fn inputEdge(sheet: *const Body, c: types.CoedgeIndex, diag: *Diagnostics) Error!overlay_mod.InputEdge {
    const coedge = sheet.coedge(c);
    const e = sheet.edge(coedge.edge);
    const a = flat(sheet.point(sheet.coedgeStart(c)));
    const b = flat(sheet.point(sheet.coedgeEnd(c)));
    return switch (sheet.geometry.curve(e.curve)) {
        .line => .{ .a = a, .b = b },
        .circle => |circle| .{ .a = a, .b = b, .arc = .{ .c = flat(circle.c), .r = circle.r, .ccw = circle.ccwAbout(vec.Z3, coedge.same_sense) } },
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
/// offset end with.
pub fn build(allocator: std.mem.Allocator, tol: Tolerance, o: *const Overlay, keep: []const bool, diag: *Diagnostics) Error!Body {
    var halves = std.ArrayList(u32).empty;
    defer halves.deinit(allocator);
    var starts = std.ArrayList(u32).empty;
    defer starts.deinit(allocator);
    o.boundary(keep, &halves, &starts) catch |e| return mapError(diag, e);
    const n_cycles = starts.items.len - 1;

    var b = try Builder.init(allocator, tol, .sheet, diag);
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
    var n_pieces: u32 = 0;
    for (0..n_cycles) |ci| {
        piece_starts[ci] = n_pieces;
        n_pieces += cyclePieces(o, halves.items[starts.items[ci]..starts.items[ci + 1]], pieces[n_pieces..], uses, tol);
    }
    piece_starts[n_cycles] = n_pieces;
    const vertex_of = try allocator.alloc(types.VertexIndex, o.points.items.len);
    defer allocator.free(vertex_of);
    @memset(vertex_of, .none);
    // An arc piece across its circle's seam is two edges (`edgeSpecs`)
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
    var si: u32 = 0;
    for (0..n_cycles) |ci| {
        spec_starts[ci] = si;
        for (pieces[piece_starts[ci]..piece_starts[ci + 1]]) |piece| {
            var two: [2]sew.EdgeSpec = undefined;
            const made = if (piece.arc != null and piece.a == piece.b and uses[piece.a] == 1) try wholeCircle(&b, piece.arc.?, &circles, &seams, &two) else made: {
                if (vertex_of[piece.a] == .none) vertex_of[piece.a] = try b.vertex(o.points.items[piece.a]);
                if (vertex_of[piece.b] == .none) vertex_of[piece.b] = try b.vertex(o.points.items[piece.b]);
                break :made try edgeSpecs(&b, o, piece, vertex_of[piece.a], vertex_of[piece.b], &circles, &seams, &two);
            };
            for (two[0..made]) |spec| {
                specs[si] = spec;
                si += 1;
            }
        }
        areas[ci] = cycleArea(o, pieces[piece_starts[ci]..piece_starts[ci + 1]]);
    }
    spec_starts[n_cycles] = si;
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
    try overlay_mod.nestCycles(allocator, segments, half_starts, areas, tol.zone, owner);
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
    var li: usize = 0;
    var fi: usize = 0;
    for (0..n_cycles) |oi| {
        if (areas[oi] <= 0) continue;
        const first = li;
        loops[li] = .{ .edges = specs[spec_starts[oi]..spec_starts[oi + 1]] };
        li += 1;
        var box = geometry.Box2.empty;
        growBox(&box, o, pieces[piece_starts[oi]..piece_starts[oi + 1]]);
        for (0..n_cycles) |hi| {
            if (owner[hi] != oi) continue;
            loops[li] = .{ .edges = specs[spec_starts[hi]..spec_starts[hi + 1]] };
            li += 1;
        }
        face_specs[fi] = .{ .surface = plane, .loops = loops[first..li], .uv_box = box };
        fi += 1;
    }
    return b.finish(face_specs, .sheet);
}

/// A piece of a cycle's boundary, what consecutive half-edges on one curve merge into: a
/// run of them from vertex `a` to `b` of the overlay, straight or an arc the way the cycle
/// runs it; the first leaves `a`, the last arrives at `b`. The run is `count` of its
/// cycle's half-edges from the one at `at`, round the cycle's end to its start; `passed`
/// bounds where the vertices a straight run passes between its ends lie.
const Piece = struct { a: u32, b: u32, arc: ?overlay_mod.Arc, first: u32, last: u32, at: u32, count: u32 = 1, passed: Passed = .{} };

/// Where the vertices a straight run passes between its ends lie, each a bound: none
/// farther than `off` from the line through the run's ends, nor than `far` from its first
/// end.
const Passed = struct { off: f64 = 0, far: f64 = 0 };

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
/// still.
fn cyclePieces(o: *const Overlay, halves: []const u32, out: []Piece, uses: []const u32, tol: Tolerance) u32 {
    for (halves, 0..) |h, i| out[i] = halfPiece(o, h, i);
    const outer = cycleArea(o, out[0..halves.len]) > 0;
    const n = mergePieces(o, halves, out, uses, tol);
    if ((cycleArea(o, out[0..n]) > 0) == outer) return n;
    for (halves, 0..) |h, i| out[i] = halfPiece(o, h, i);
    return @intCast(halves.len);
}

/// The half-edge `h`, the `i`-th of its cycle, as a piece of its own.
fn halfPiece(o: *const Overlay, h: u32, i: usize) Piece {
    return .{ .a = o.origin(h), .b = o.target(h), .arc = o.arcOf(h), .first = h, .last = h, .at = @intCast(i) };
}

/// A cycle's signed area, by its pieces about its first point (Green's theorem, an arc's
/// segment exact): positive for an outer cycle.
fn cycleArea(o: *const Overlay, pieces: []const Piece) f64 {
    var twice: f64 = 0;
    const from = o.point(pieces[0].a);
    for (pieces) |piece| twice += areaTerm(o, piece, from);
    return twice / 2.0;
}

/// The cycle's half-edges as pieces, consecutive ones on one line (collinear, the same
/// way) or on one circle (the same centre, radius and sense) merged where the boundary
/// passes their shared vertex once (`uses`), the merge wrapping
/// round the cycle's start. Returns how many pieces `out` got.
fn mergePieces(o: *const Overlay, halves: []const u32, out: []Piece, uses: []const u32, tol: Tolerance) u32 {
    var n: u32 = 0;
    for (halves, 0..) |h, i| {
        const piece = halfPiece(o, h, i);
        const passed = if (n > 0 and uses[piece.a] == 1) continues(o, halves, out[n - 1], piece, tol) else null;
        if (passed) |merged| {
            out[n - 1].b = piece.b;
            out[n - 1].last = h;
            out[n - 1].count += 1;
            out[n - 1].passed = merged;
        } else {
            out[n] = piece;
            n += 1;
        }
    }
    // The last and the first
    while (n > 1 and uses[out[0].a] == 1) {
        const merged = continues(o, halves, out[n - 1], out[0], tol) orelse break;
        out[0].a = out[n - 1].a;
        out[0].first = out[n - 1].first;
        out[0].at = out[n - 1].at;
        out[0].count += out[n - 1].count;
        out[0].passed = merged;
        n -= 1;
    }
    return n;
}

/// Whether `next` carries on `prev`'s curve, the two pieces of their cycle's `halves`:
/// the same line the same way, or the same circle the same way round, closing it too (a
/// whole circle is one piece, made two halves by `edgeSpecs`, D7). Null when it does not,
/// else the merged piece's `passed`.
///
/// On a circle, the same circle as the overlay welded it (`weldArc`, `canonical.sameCircle`:
/// arcs it took for one circle carry its centre and radius, the same bits): not a centre
/// and radius each within the zone, which merged arcs of circles the overlay kept apart,
/// their rims up to two zones apart, and left a vertex 1.4 zones off its edge's circle
/// (the audit of 2026-12-06, D4).
///
/// On a line, the same way at the shared vertex, and every vertex the merged piece
/// passes, the shared one and those the two runs passed already, within the zone of the
/// line from the first end to the last (the turn is twice the triangle's area, that
/// distance times the line's length): not the angle tolerance, which merged pieces a
/// fraction of a degree apart into a line the vertex was far off; and not the shared
/// vertex alone, which let a run of short pieces of several lines, each vertex within
/// the zone of the line to the next, drift into a line an earlier vertex was 1.4 zones
/// off, through another vertex of its cycle (the nightly of 2026-11-19, bi: an offset's
/// bevel 2e-5 across, cut by a line through the corner it bevelled). The pieces between
/// lie within the zone of the merged line then, so no vertex of the map, more than the
/// zone from them, is left on its other side.
fn continues(o: *const Overlay, halves: []const u32, prev: Piece, next: Piece, tol: Tolerance) ?Passed {
    if (prev.arc) |pa| {
        const na = next.arc orelse return null;
        return if (std.meta.eql(pa, na)) .{} else null;
    }
    if (next.arc != null) return null;
    const a = o.point(prev.a);
    const b = o.point(prev.b);
    const c = o.point(next.b);
    if (vec.dot2(vec.sub2(b, a), vec.sub2(c, b)) <= 0) return null;
    const length = vec.distance2(a, c);
    const reach = tol.zone * length;
    const turn = @abs(predicates.orient2d(a, b, c));
    if (turn > reach) return null;
    const shared = vec.distance2(a, b);
    var passed: Passed = .{ .off = turn / length, .far = @max(prev.passed.far, shared) };
    // The line turns about its first end from the shared vertex onto the last end, by an
    // angle whose sine is the turn over the two lengths. A point `r` from that end and `d`
    // from the line before is within `d + r·sine` of the line after, wherever it lies: the
    // first run's vertices are within the zone still when its bounds say so, and a run of
    // collinear pieces, however long, is measured once a piece. Past that, each vertex is
    // measured
    if (next.count == 1) {
        const bound = @max(passed.off, prev.passed.off + prev.passed.far * turn / (shared * length));
        if (bound <= tol.zone) return .{ .off = bound, .far = passed.far };
    }
    for ([2]Piece{ prev, next }) |run| {
        for (1..run.count) |step| {
            const q = o.point(o.origin(halves[(run.at + step) % halves.len]));
            const area = @abs(predicates.orient2d(a, q, c));
            if (area > reach) return null;
            passed.off = @max(passed.off, area / length);
            passed.far = @max(passed.far, vec.distance2(a, q));
        }
    }
    return passed;
}

/// The sheet's circle record of each circle the overlay welded, by its centre's and
/// radius's bits (`edgeSpecs`).
const Circles = std.AutoHashMapUnmanaged([3]u64, geometry.CurveRef);

/// A piece as edge specifications of the new sheet, into `out`: a line through its ends,
/// or its circle with the angles of its ends as the range, run the way the piece does.
/// The circle is the overlay's (`weldArc`, which gave arcs it took for one circle the same
/// centre and radius): one record per welded circle, carried, not interned again, which
/// took two circles the overlay kept apart for one (a radius half a zone larger about the
/// same centre, welded so from a circle 0.9 zones off it) and left a vertex 1.4 zones off
/// its edge's circle (D28; the audit of 2026-12-06, D4). An arc across its circle's seam (the parameter's start, the point to +x of the
/// centre) is two edges meeting at a vertex there (one per circle, `seams`), so that no
/// edge's range leaves its circle's period and no face swept from it is periodic (D7); an
/// end within the zone of the seam is taken as on it. Returns how many were written.
fn edgeSpecs(b: *Builder, o: *const Overlay, piece: Piece, start: types.VertexIndex, end: types.VertexIndex, circles: *Circles, seams: *std.AutoHashMapUnmanaged(u32, types.VertexIndex), out: *[2]sew.EdgeSpec) Error!usize {
    const arc = piece.arc orelse {
        out[0] = try b.straight(start, end);
        return 1;
    };
    const ref = try circleRecord(b, arc, circles);
    const range = rangeOf(o, piece);
    var from = range[0];
    var to = range[1];
    const slack = b.body.tol.zone / arc.r;
    if (from >= geometry.TWO_PI - slack) {
        from = 0;
        to -= geometry.TWO_PI;
    }
    // A whole circle from a vertex another passage of the boundary also uses, on the seam:
    // two halves, as `wholeCircle` makes them
    if (piece.a == piece.b and from <= slack) return twoHalves(arc, ref, start, try b.vertex(.{ arc.c[0] - arc.r, arc.c[1], 0 }), out);
    if (to <= geometry.TWO_PI + slack) {
        out[0] = .{ .start = start, .end = end, .curve = ref, .t0 = from, .t1 = @min(to, geometry.TWO_PI), .forward = arc.ccw };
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

/// The sheet's record of the overlay's welded circle `arc`, one per circle (`edgeSpecs`).
fn circleRecord(b: *Builder, arc: overlay_mod.Arc, circles: *Circles) Error!geometry.CurveRef {
    const kept = try circles.getOrPut(b.allocator, .{ @bitCast(arc.c[0]), @bitCast(arc.c[1]), @bitCast(arc.r) });
    if (!kept.found_existing) {
        const circle = curves.Circle{ .c = .{ arc.c[0], arc.c[1], 0 }, .x = vec.X3, .y = vec.Y3, .r = arc.r };
        kept.value_ptr.* = b.body.geometry.addCircle(b.allocator, circle) catch |e| return b.fail(e);
    }
    return kept.value_ptr.*;
}

/// The vertex at the seam of circle record `ref` (the point to +x of the centre), one per
/// circle.
fn seamOf(b: *Builder, arc: overlay_mod.Arc, ref: geometry.CurveRef, seams: *std.AutoHashMapUnmanaged(u32, types.VertexIndex)) Error!types.VertexIndex {
    const gop = try seams.getOrPut(b.allocator, @as(u32, ref.index));
    if (!gop.found_existing) gop.value_ptr.* = try b.vertex(.{ arc.c[0] + arc.r, arc.c[1], 0 });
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
/// rad and sliced through its middle; the audit of 2026-12-06, batch 4's open item).
fn wholeCircle(b: *Builder, arc: overlay_mod.Arc, circles: *Circles, seams: *std.AutoHashMapUnmanaged(u32, types.VertexIndex), out: *[2]sew.EdgeSpec) Error!usize {
    const ref = try circleRecord(b, arc, circles);
    return twoHalves(arc, ref, try seamOf(b, arc, ref, seams), try b.vertex(.{ arc.c[0] - arc.r, arc.c[1], 0 }), out);
}

/// The two halves of circle record `ref` from `seam`, its vertex at parameter 0, to
/// `opposite`, at π, and back, the way `arc` runs.
fn twoHalves(arc: overlay_mod.Arc, ref: geometry.CurveRef, seam: types.VertexIndex, opposite: types.VertexIndex, out: *[2]sew.EdgeSpec) usize {
    if (arc.ccw) {
        out[0] = .{ .start = seam, .end = opposite, .curve = ref, .t0 = 0, .t1 = std.math.pi, .forward = true };
        out[1] = .{ .start = opposite, .end = seam, .curve = ref, .t0 = std.math.pi, .t1 = geometry.TWO_PI, .forward = true };
    } else {
        out[0] = .{ .start = seam, .end = opposite, .curve = ref, .t0 = std.math.pi, .t1 = geometry.TWO_PI, .forward = false };
        out[1] = .{ .start = opposite, .end = seam, .curve = ref, .t0 = 0, .t1 = std.math.pi, .forward = false };
    }
    return 2;
}

/// The circle's parameter range an arc piece covers, counter-clockwise from the end the
/// arc starts from that way round: the start in `[0, 2π)`, the end past it by the sweep.
fn rangeOf(o: *const Overlay, piece: Piece) [2]f64 {
    const arc = piece.arc.?;
    const pa = o.point(piece.a);
    const pb = o.point(piece.b);
    const first = if (arc.ccw) pa else pb;
    const from = @mod(trig.atan2(first[1] - arc.c[1], first[0] - arc.c[0]), geometry.TWO_PI);
    return .{ from, from + overlay_mod.arcSweep(pa, pb, arc) };
}

/// Twice a piece's share of its cycle's area about `from`, a point of the cycle, as the
/// overlay reckons it.
fn areaTerm(o: *const Overlay, piece: Piece, from: Vec2) f64 {
    const a = o.point(piece.a);
    const b = o.point(piece.b);
    var twice = overlay_mod.chordTerm(a, b, from);
    if (piece.arc) |arc| {
        const range = rangeOf(o, piece);
        const theta = range[1] - range[0];
        const segment = arc.r * arc.r * (theta - @sin(theta));
        twice += if (arc.ccw) segment else -segment;
    }
    return twice;
}

/// The UV box of a cycle on the world plane: its ends and its arcs' extreme points.
fn growBox(box: *geometry.Box2, o: *const Overlay, pieces: []const Piece) void {
    for (pieces) |piece| {
        box.grow(o.point(piece.a));
        if (piece.arc) |arc| {
            const circle = curves.Circle{ .c = .{ arc.c[0], arc.c[1], 0 }, .x = vec.X3, .y = vec.Y3, .r = arc.r };
            const range = rangeOf(o, piece);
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
