//! The offset of a sketch (docs/architecture.md §7.5, D25): the sheet grown by `delta`
//! is the sheet united with the band its boundary sweeps; shrunk, the sheet less that
//! band. The band is a union of simple regions: each edge's sweep (a line's rectangle; an
//! arc's annular sector between it and its concentric offset, or, when the offset passes
//! the centre, the pie to the centre and for a bevel the reflected pie beyond it) and, at each corner
//! that opens on the offset side, the join asked for (a pie about the corner, a chord, the
//! offset lines' meeting point within the miter limit, or a cap at the offset distance).
//! The sheet is one input of the overlay and the band's regions another, so a face lies
//! in the band where that input's winding is positive. The classic recipe, the outline
//! displaced and filled by its winding, is wrong where a feature is thinner than the
//! offset: a sliver shrunk past its width turns its outline inside out with positive
//! winding and leaves a region where it should vanish (the fuzzer, 2026-11-08). A
//! positive `delta` grows the region, a negative one shrinks it (to nothing, past its
//! half-width). Each region is given to the overlay without what a nearer part of the
//! boundary surely holds (`cells.zig`), so that features finer than the offset do not cross
//! each other's regions all through the band; or whole, where a cut would come near anything
//! else.

const std = @import("std");
const vec = @import("../math/vec.zig");
const diagnostics = @import("../diagnostics.zig");
const trace = @import("../io/trace.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const overlay_mod = @import("overlay.zig");
const boolean = @import("boolean.zig");
const cells = @import("cells.zig");
const incidence = @import("../geometry/incidence.zig");
const canonical = @import("../geometry/canonical.zig");
const smooth_mod = @import("../topology/smooth.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Body = body_mod.Body;
const VertexIndex = body_mod.VertexIndex;
const Overlay = overlay_mod.Overlay;
const Arc = overlay_mod.Arc;
const InputEdge = overlay_mod.InputEdge;
const Vec2 = vec.Vec2;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

pub const Join = enum { round, miter, bevel, square };

/// How a corner that turns back on itself is named where a limit of it is refused.
const CUSP = "a corner whose tangents are opposite within the angular tolerance";
/// The least a miter may be limited to, in multiples of the offset (what the scripts get).
pub const LEAST_MITER_LIMIT: f64 = 2;
/// How many times wider the margin is that a region is cut by again where a chord of it came near
/// something, and how often, before it goes in whole (`Band.settleCuts`).
const WIDER: f64 = 4;
const MOST_WIDENED: u8 = 3;
/// How small the cross of two unit directions is before they are taken as parallel.
const PARALLEL: f64 = 1e-12;
/// The overlay's input the sheet is, and the one the band is.
const SHEET: u32 = 0;
const BAND: u32 = 1;

/// The sheet grown by `delta` (shrunk when negative); `miter_limit` times `delta` is how
/// far a miter may reach before it is squared off. The input is untouched.
pub fn offset(allocator: std.mem.Allocator, sheet: *const Body, delta: f64, join: Join, miter_limit: f64, options: diagnostics.Options, diag: *Diagnostics) Error!Body {
    try diagnostics.input.finite(diag, "delta", delta);
    try diagnostics.input.finite(diag, "miter_limit", miter_limit);
    try options.checkCancel();
    try trace.arguments(allocator, &options, "offset", .{ .delta = delta, .join = join, .miter_limit = miter_limit });
    if (sheet.kind != .sheet) return diag.fail(error.InvalidInput, .{ .code = .empty_input, .label = "the sketch: a sheet" });
    const tol = options.tolerance orelse sheet.tol;
    if (@abs(delta) <= tol.zone) return sheet.clone(allocator) catch return error.OutOfMemory;
    var pieces = std.ArrayList(Piece).empty;
    defer pieces.deinit(allocator);
    // The outlines the band covers all of, given to it as they are, for all their regions
    var covered = std.ArrayList(InputEdge).empty;
    defer covered.deinit(allocator);
    const lone = sheet.counts().faces == 1;
    var smooth = smooth_mod.Smooth.init(allocator, sheet) catch return error.OutOfMemory;
    defer smooth.deinit(allocator);
    var faces = traverse.BodyFaces.init(sheet);
    while (faces.next() catch return corrupt(diag)) |f| {
        const face_down = try boolean.facesDown(sheet, f, diag);
        const face_first = pieces.items.len;
        var loops = traverse.Loops.init(sheet, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            try options.checkCancel();
            const first = pieces.items.len;
            try loopPieces(allocator, sheet, &smooth, l, &pieces, diag);
            if (face_down) turnAround(pieces.items[first..], @intCast(first));
            // A hole grown shut
            if (delta > 0 and join == .round and areaOf(pieces.items[first..]) < 0) try cover(allocator, &pieces, first, &covered, delta, tol);
        }
        // The face shrunk to nothing. Another join may reach past it into the next face
        if (delta < 0 and (join == .round or lone and join != .bevel)) try cover(allocator, &pieces, face_first, &covered, -delta, tol);
    }
    // Or all of the sheet is covered, and no piece is left
    if (try nothingLeft(pieces.items, delta, join, tol, diag)) {
        var gone = Body.empty(allocator, tol);
        gone.kind = .sheet;
        return gone;
    }
    var o = Overlay.init(allocator, tol);
    defer o.deinit();
    _ = o.addInput() catch |e| return boolean.mapError(diag, e);
    try boolean.addSheet(&o, sheet, diag);
    _ = o.addInput() catch |e| return boolean.mapError(diag, e);
    const next = corners(allocator, pieces.items, delta, tol.zone) catch |e| return boolean.mapError(diag, e);
    defer allocator.free(next);
    const edges = try allocator.alloc(InputEdge, pieces.items.len);
    defer allocator.free(edges);
    for (pieces.items, edges) |piece, *e| e.* = piece.edge();
    var boundary = try cells.Boundary.init(allocator, edges, tol.zone, surelyWithin(pieces.items, next, delta, join, tol));
    defer boundary.deinit(allocator);
    var band: Band = .{ .allocator = allocator, .o = &o, .boundary = &boundary, .delta = delta, .join = join, .miter_limit = @max(miter_limit, LEAST_MITER_LIMIT), .tol = tol, .diag = diag };
    defer band.deinit(allocator);
    try band.regions.ensureTotalCapacity(allocator, 2 * pieces.items.len);
    for (pieces.items, next) |piece, after| {
        try options.checkCancel();
        try band.sweep(piece);
        try band.corner(piece, pieces.items[after]);
        band.piece += 1;
    }
    try band.settleCuts(next, &options);
    for (band.regions.items) |r| try band.add(r);
    // Covered: a face's outline as it runs, its region on its left, and a hole's turned around
    for (covered.items) |e| try band.edge(if (delta < 0) e else Band.reversed(e));
    try options.checkCancel();
    o.run() catch |e| return boolean.mapError(diag, e);
    const keep = try allocator.alloc(bool, o.faces.items.len);
    defer allocator.free(keep);
    for (keep, 0..) |*k, f| {
        const in_sheet = o.windingOf(@intCast(f), SHEET) != 0;
        const in_band = o.windingOf(@intCast(f), BAND) > 0;
        k.* = if (delta > 0) in_sheet or in_band else in_sheet and !in_band;
    }
    return boolean.build(allocator, tol, &o, keep, diag);
}

/// Moves the pieces from `first` on to `covered` where the band surely holds all they bound
/// (`cells.coversAll`): then no part of its boundary is theirs. Nor does the band of theirs hold a
/// point anywhere else that another part of the boundary, nearer to it, does not.
fn cover(allocator: std.mem.Allocator, pieces: *std.ArrayList(Piece), first: usize, covered: *std.ArrayList(InputEdge), reach: f64, tol: Tolerance) Error!void {
    const start = covered.items.len;
    for (pieces.items[first..]) |piece| try covered.append(allocator, piece.edge());
    if (try cells.coversAll(allocator, covered.items[start..], tol.zone, reach)) {
        pieces.shrinkRetainingCapacity(first);
    } else covered.shrinkRetainingCapacity(start);
}

/// The area a loop's pieces run counter-clockwise about, a hole's below 0.
fn areaOf(loop: []const Piece) f64 {
    var twice: f64 = 0;
    for (loop) |piece| twice += overlay_mod.pieceTerm(piece.a, piece.b, piece.arc, loop[0].a);
    return twice / 2;
}

/// How far from the boundary the band surely reaches: every point of the offset's side as near
/// lies in the region of the part of the boundary nearest it. That is the offset, but a bevel's
/// join ends at its chord, `|delta|·cos(θ/2)` from a corner of turn θ, and any corner may be the
/// nearest: the least of them.
fn surelyWithin(pieces: []const Piece, next: []const u32, delta: f64, join: Join, tol: Tolerance) f64 {
    var least = @abs(delta);
    if (join != .bevel) return least;
    for (pieces, next) |piece, after| {
        const then = pieces[after];
        if (turnAt(piece, then, tol) * delta <= 0) continue;
        const across = @max(0, 1 + vec.dot2(piece.endTangent(), then.startTangent()));
        least = @min(least, @abs(delta) * @sqrt(across / 2));
    }
    return least;
}

/// Whether the sheet the `pieces` bound is shrunk to nothing for its reach alone; refused where
/// the distance is past the scale guard's (`too_large_for_tolerance`). Asked before the band is
/// made, so no coordinate is computed there: grown by 1e308 with miters, a sheet of three rings
/// was refused `at_tolerance` or `not_finite` by which ring came first.
///
/// A sheet grown holds a disc of the distance about each corner, so it reaches that far past its
/// farthest one. A bevel cuts a little off that, and is held to the same limit. A sheet shrunk is
/// no larger than it was, and past its reach nothing is left: all of it lies nearer than that to
/// its boundary, the band holding every point as near. A bevel's does not. At a corner turned
/// into the sheet it ends at the chord between the two sides' offsets, which passes the nearer
/// the corner the sharper that is, and through it at a cusp, so there a part of the sheet may be
/// left at any distance. It is computed as every offset is, up to the guard's distance, and
/// refused past it.
fn nothingLeft(pieces: []const Piece, delta: f64, join: Join, tol: Tolerance, diag: *Diagnostics) Error!bool {
    // An empty sheet is empty at any distance
    if (pieces.len == 0) return true;
    var farthest: f64 = 0;
    var reach: f64 = 0;
    for (pieces) |piece| {
        farthest = @max(farthest, @abs(piece.a[0]), @abs(piece.a[1]));
        reach = @max(reach, overlay_mod.magnitude2(piece.a), if (piece.arc) |arc| overlay_mod.circleReach(arc) else 0);
    }
    if (delta > 0) {
        try diagnostics.input.scale(diag, farthest + delta, tol);
        return false;
    }
    if (join != .bevel) return -delta > reach;
    try diagnostics.input.scale(diag, -delta, tol);
    return false;
}

/// An edge of a loop as the loop runs it: from `a` to `b`, straight or an arc; the
/// sheet's vertex it ends at, and the piece after it in its loop.
const Piece = struct {
    a: Vec2,
    b: Vec2,
    arc: ?Arc,
    to: VertexIndex,
    after: u32,
    /// What `a` and `b` were computed at (`InputEdge.computed_at`).
    computed_at: [2]f64,

    fn edge(self: Piece) overlay_mod.InputEdge {
        return .{ .a = self.a, .b = self.b, .arc = self.arc, .computed_at = self.computed_at };
    }

    /// What a point moved off the piece's end `i` (0 `a`, 1 `b`) is computed at
    /// (`types.Vertex.computed_at`): along an arc's ray or its tangent, its circle's reach, along
    /// a line's normal what both its ends were.
    fn movedAt(self: Piece, i: usize) f64 {
        if (self.arc) |arc| return @max(self.computed_at[i], overlay_mod.circleReach(arc));
        return @max(self.computed_at[0], self.computed_at[1]);
    }

    /// The unit tangent at the start and at the end, the way the piece runs.
    fn startTangent(self: Piece) Vec2 {
        return self.edge().startTangent();
    }

    fn endTangent(self: Piece) Vec2 {
        return self.edge().endTangent();
    }
};

/// The loop's `pieces` (the first of them piece `first`) run the other way, the last piece
/// first: every rule of the band has the sheet on the pieces' left, and a loop of a face
/// that faces down (`boolean.facesDown`) has it on the right. Taken as they ran, a sheet mirrored
/// in z was grown into itself, its area unchanged, and shrunk by nothing, or refused for
/// the features of a band on the wrong side (find la).
fn turnAround(pieces: []Piece, first: u32) void {
    if (pieces.len == 0) return;
    std.mem.reverse(Piece, pieces);
    // A piece now ends where it started, at the end of the one before it in its old order:
    // the next in this one
    const last_to = pieces[0].to;
    for (pieces, 0..) |*piece, i| {
        std.mem.swap(Vec2, &piece.a, &piece.b);
        std.mem.swap(f64, &piece.computed_at[0], &piece.computed_at[1]);
        if (piece.arc) |*arc| arc.ccw = !arc.ccw;
        const next = (i + 1) % pieces.len;
        piece.to = if (next == 0) last_to else pieces[next].to;
        piece.after = first + @as(u32, @intCast(next));
    }
}

/// The loop's edges as pieces in its order, appended to `pieces` (which `allocator` owns),
/// each knowing the one after it (by index: a piece is a coedge, which the sheet numbers
/// in 32 bits). A run of arcs across smooth vertices (`topology/smooth.zig`: a seam the
/// build split a circle at, D7, or a vertex the overlay kept on one circle) is one piece,
/// from the real vertex before it to the real one after: a smooth vertex decides nothing
/// (Leo, 2026-12-10), and swept on its own its ray from the circle to its moved circle
/// put a vertex in the band where the seam lay, which a turn moves. A sheet's corner of
/// a circle of radius 2e-5 touching another circle, its seam 6e-6 from the touch, welded
/// the two (`weld_set`) halfway and left a kink of 0.16 rad between the circles; turned
/// 0.014 rad the seam moved round and the kink with it, and a bevel 1 out took 2.1e-4 of
/// area apart (the 2D chain fuzzer's find km). A loop of smooth vertices alone (a whole
/// circle) has no real vertex to run from, and keeps its edges.
fn loopPieces(allocator: std.mem.Allocator, sheet: *const Body, smooth: *const smooth_mod.Smooth, l: anytype, pieces: *std.ArrayList(Piece), diag: *Diagnostics) Error!void {
    const first: u32 = @intCast(pieces.items.len);
    // The loop's first coedge from a real vertex, if any
    var start = sheet.loop(l).first;
    var it = traverse.Coedges.init(sheet, l);
    const real = while (it.next() catch return corrupt(diag)) |c| {
        if (!smooth.at(sheet.coedgeStart(c))) {
            start = c;
            break true;
        }
    } else false;
    var c = start;
    var steps: usize = 0;
    // The current run's first vertex and the first smooth vertex it passed
    var from: VertexIndex = sheet.coedgeStart(start);
    var through: ?VertexIndex = null;
    while (true) {
        if (steps >= sheet.coedges.items.len) return corrupt(diag);
        steps += 1;
        const edge = try boolean.inputEdge(sheet, c, diag);
        const end = sheet.coedgeEnd(c);
        const joined = real and pieces.items.len > first and smooth.at(sheet.coedgeStart(c));
        if (joined) {
            // The run goes on along its circle (one curve record, run the same way)
            const run = &pieces.items[pieces.items.len - 1];
            run.b = edge.b;
            run.computed_at[1] = edge.computed_at[1];
            run.to = end;
            if (through == null) through = sheet.coedgeStart(c);
        } else {
            try closeRun(allocator, pieces, first, from, through);
            from = sheet.coedgeStart(c);
            through = null;
            try pieces.append(allocator, .{ .a = edge.a, .b = edge.b, .arc = edge.arc, .to = end, .after = @intCast(pieces.items.len + 1), .computed_at = edge.computed_at });
        }
        c = sheet.coedge(c).next;
        if (c == start) break;
    }
    try closeRun(allocator, pieces, first, from, through);
    if (pieces.items.len > first) pieces.items[pieces.items.len - 1].after = first;
}

/// The last piece of `pieces` (past `first`), a run from vertex `from` that passed smooth
/// vertex `through` first (null for a single edge), as the overlay takes it: a run back
/// to the vertex it left is a whole circle through one real vertex (a pinch: two discs
/// touching, a hole touching the outer loop, a line tangent to a circle), its ends one
/// point, which the overlay takes for no edge (a whole circle is given as two). It is
/// split at the point opposite that vertex, a place of the circle and the vertex alone,
/// never the seam's, so the seam still decides nothing; the two halves meet straight on,
/// no join between them (`Band.corner`). Merged whole, the circle lost its sweep: two
/// unit discs touching, grown 0.1, kept the area 2π (the review of find km's fix).
fn closeRun(allocator: std.mem.Allocator, pieces: *std.ArrayList(Piece), first: u32, from: VertexIndex, through: ?VertexIndex) Error!void {
    if (pieces.items.len <= first) return;
    const run = &pieces.items[pieces.items.len - 1];
    const middle_vertex = through orelse return;
    if (run.to != from) return;
    const arc = run.arc orelse return;
    const opposite = vec.sub2(vec.scale2(arc.c, 2), run.a);
    const reach = overlay_mod.circleReach(arc);
    const second: Piece = .{ .a = opposite, .b = run.b, .arc = arc, .to = run.to, .after = @intCast(pieces.items.len + 1), .computed_at = .{ reach, run.computed_at[1] } };
    run.b = opposite;
    run.computed_at[1] = reach;
    run.to = middle_vertex;
    try pieces.append(allocator, second);
}

/// The piece each piece's corner joins it to, by index (which `allocator` owns): where the
/// boundary passes its end vertex once, the one after it in its loop. A shrunk sheet is
/// its complement grown, and the joins go at the corners of the region grown: the sheet's
/// own when growing, the complement's when shrinking. At a vertex the boundary passes once
/// they are one corner turned either way; at one it passes more than once (a pinch: a
/// hole touching itself, another hole or the outer loop, as D26 makes a line or circle
/// missing a circle by no more than the zone touch it) the loops' walk pairs each piece
/// arriving with the one leaving clockwise after it, about the sheet's sector between, and
/// the complement's sectors pair it with the one leaving counter-clockwise after it. A
/// hole touching itself where a line was tangent to a round join, shrunk 1.5 square, kept
/// no cap at the touch, the loop running on along the line and along the circle; moved
/// 3.6e6 out the line crossed the circle by 7.7e-11, two cusps 1.76e-5 apart (the
/// overlay's crossings, D26, the lens between them merged), and each tip of the hole took
/// its cap, the area 4.85e-4 less (the 2D chain fuzzer's find fi on 3b5e72da). By the
/// complement's sectors the touch is the two tips the crossing makes, and the caps differ
/// by where the tips are; where the touch ends, a line missing the circle past the zone
/// (D27's band at the zone), the hole runs on through the gap untipped.
fn corners(allocator: std.mem.Allocator, pieces: []const Piece, delta: f64, zone: f64) overlay_mod.Error![]u32 {
    const next = try allocator.alloc(u32, pieces.len);
    errdefer allocator.free(next);
    for (next, pieces) |*n, piece| n.* = piece.after;
    if (delta > 0) return next;
    // The pieces by the vertex they end at
    const by_end = try allocator.alloc(u32, pieces.len);
    defer allocator.free(by_end);
    for (by_end, 0..) |*x, i| x.* = @intCast(i);
    const ByEnd = struct {
        fn lessThan(ps: []const Piece, x: u32, y: u32) bool {
            const vx = @backingInt(ps[x].to);
            const vy = @backingInt(ps[y].to);
            if (vx != vy) return vx < vy;
            return x < y;
        }
    };
    std.mem.sort(u32, by_end, pieces, ByEnd.lessThan);
    var leaving = std.ArrayList(u32).empty;
    defer leaving.deinit(allocator);
    var ls: std.ArrayList(overlay_mod.Leaving) = .empty;
    defer ls.deinit(allocator);
    var places: std.ArrayList(u32) = .empty;
    defer places.deinit(allocator);
    var sorted: std.ArrayList(u32) = .empty;
    defer sorted.deinit(allocator);
    var start: usize = 0;
    while (start < by_end.len) {
        var end = start + 1;
        while (end < by_end.len and pieces[by_end[end]].to == pieces[by_end[start]].to) end += 1;
        defer start = end;
        if (end - start < 2) continue;
        // The pieces leaving the vertex, each the one after a piece arriving, counter-
        // clockwise about it; the sheet's sector runs counter-clockwise from each to the
        // piece arriving before it, and the complement's from that piece to the next
        // leaving one
        leaving.clearRetainingCapacity();
        for (by_end[start..end]) |i| try leaving.append(allocator, pieces[i].after);
        const v = pieces[by_end[start]].b;
        // Counter-clockwise by the overlay's one order predicate (`overlay.sortAbout`),
        // cyclic: the pairing below reads each piece's successor round the vertex (two
        // are one cyclic order whatever they read)
        if (leaving.items.len > 2) try sortedAbout(allocator, v, pieces, zone, &leaving, &ls, &places, &sorted);
        for (by_end[start..end]) |i| {
            const k = std.mem.indexOfScalar(u32, leaving.items, pieces[i].after).?;
            next[i] = leaving.items[(k + 1) % leaving.items.len];
        }
    }
    return next;
}

/// The pieces `leaving` (indices into `pieces`) sorted counter-clockwise about `v` by the
/// overlay's order predicate (`overlay.sortAbout`), with the scratch lists `ls`, `places`
/// and `sorted`.
fn sortedAbout(allocator: std.mem.Allocator, v: Vec2, pieces: []const Piece, zone: f64, leaving: *std.ArrayList(u32), ls: *std.ArrayList(overlay_mod.Leaving), places: *std.ArrayList(u32), sorted: *std.ArrayList(u32)) overlay_mod.Error!void {
    try ls.resize(allocator, leaving.items.len);
    for (leaving.items, ls.items) |k, *l| l.* = overlay_mod.leaving(v, pieces[k].b, pieces[k].arc, zone);
    try places.resize(allocator, leaving.items.len);
    try overlay_mod.sortAbout(allocator, v, ls.items, places.items);
    try sorted.resize(allocator, leaving.items.len);
    for (places.items, sorted.items) |k, *x| x.* = leaving.items[k];
    @memcpy(leaving.items, sorted.items);
}

/// The band a boundary sweeps, as regions of the overlay's current input: every region a
/// closed loop of edges running counter-clockwise, so the input's winding counts how
/// many regions cover a face and is positive on the band.
const Band = struct {
    allocator: std.mem.Allocator,
    o: *Overlay,
    /// What the regions are cut to their cells by (`cells.zig`).
    boundary: *const cells.Boundary,
    delta: f64,
    join: Join,
    miter_limit: f64,
    /// A corner whose tangents are opposite within its angle turns back on itself, a cusp (`corner`).
    tol: Tolerance,
    diag: *Diagnostics,
    /// The band's regions, each a stretch of `edges`, and which piece's they are.
    regions: std.ArrayList(Region) = .empty,
    edges: std.ArrayList(InputEdge) = .empty,
    /// Which of `edges` are chords a region was cut by: none of a whole region's.
    chords: std.DynamicBitSetUnmanaged = .{},
    piece: u32 = 0,

    const Kind = enum { sweep, join, past_centre };

    /// A region's outline, a stretch of `edges`, and the sides in it that it shares with its
    /// neighbours at its element's two ends (`cells.Role`), by their place in it.
    const Loop = struct { start: u32, count: u32, sides: [2]u32 };

    /// A region, whole and as it was cut, if it is; its loops turned around when not `forward`.
    const Region = struct {
        piece: u32,
        kind: Kind,
        forward: bool,
        whole: Loop,
        trimmed: ?Loop = null,
        /// What it is cut by: its element, if it can be, and that one's ends.
        element: ?cells.Element,
        ends: [2]Vec2,
        /// Which of its two sides a neighbour has too, noted for both at once (`findBoth`), and which of
        /// those go in with neither (`joinSides`).
        both: [2]bool = .{ false, false },
        /// How often it was cut again, each time by a wider margin (`settleCuts`).
        widened: u8 = 0,
        left_out: [2]bool = .{ false, false },

        fn loop(self: Region) Loop {
            return self.trimmed orelse self.whole;
        }
    };

    fn deinit(self: *Band, allocator: std.mem.Allocator) void {
        self.regions.deinit(allocator);
        self.edges.deinit(allocator);
        self.chords.deinit(allocator);
    }

    /// The points within the offset of the piece on the offset side (the region's right
    /// for a positive delta, its left for a negative one): a line's rectangle; an arc's
    /// annular sector between it and its concentric offset, or, when the offset passes
    /// the centre, the pie to the centre and the reflected pie beyond it (the points
    /// past the centre nearer the arc than the offset along the ray through it). Such a point
    /// lies nearer an end of the arc than that, so another part of the boundary is nearest it
    /// (`cells.zig`) and the band has it already, but for a bevel, whose joins end at their
    /// chords: the reflected pie is a bevel's alone.
    fn sweep(self: *Band, piece: Piece) Error!void {
        const delta = self.delta;
        // Each loop below runs the piece its own way with the sweep on its left: that is
        // counter-clockwise when the sweep is on the left, else it is turned around
        const forward = delta < 0;
        // What the piece's ends, and the points they move to, were computed at
        const at_a, const at_b = piece.computed_at;
        const moved_a = piece.movedAt(0);
        const moved_b = piece.movedAt(1);
        if (piece.arc) |arc| {
            // The region is inside a counter-clockwise arc's circle, outside a clockwise
            // one's; the moved radius is signed, negative past the centre
            const radius = if (arc.ccw) arc.r + delta else arc.r - delta;
            // Each end moves along its own ray from the centre onto the moved circle: an end
            // is within the zone of its circle, not on it, and scaled by the circle's growth
            // its error grows as much (an end 9e-6 off a circle of radius 5e-5, grown by 1,
            // landed 0.18 off the moved circle; the audit of 2026-11-22)
            const a_moved = vec.addScaled2(arc.c, vec.sub2(piece.a, arc.c), radius / vec.distance2(piece.a, arc.c));
            const b_moved = vec.addScaled2(arc.c, vec.sub2(piece.b, arc.c), radius / vec.distance2(piece.b, arc.c));
            if (radius > self.tol.zone) {
                const annulus = [_]InputEdge{
                    .{ .a = piece.a, .b = piece.b, .arc = arc, .computed_at = .{ at_a, at_b } },
                    .{ .a = piece.b, .b = b_moved, .computed_at = .{ at_b, moved_b } },
                    .{ .a = b_moved, .b = a_moved, .arc = .{ .c = arc.c, .r = radius, .ccw = !arc.ccw }, .computed_at = .{ moved_b, moved_a } },
                    .{ .a = a_moved, .b = piece.a, .computed_at = .{ moved_a, at_a } },
                };
                return self.region(.sweep, if (radius > arc.r) .{ .outside = arc } else null, .{ piece.a, piece.b }, &annulus, 3, 1, forward);
            }
            try self.region(.sweep, null, .{ piece.a, piece.b }, &.{
                .{ .a = piece.a, .b = piece.b, .arc = arc, .computed_at = .{ at_a, at_b } },
                .{ .a = piece.b, .b = arc.c, .computed_at = .{ at_b, 0 } },
                .{ .a = arc.c, .b = piece.a, .computed_at = .{ 0, at_a } },
            }, 2, 1, forward);
            if (-radius > self.tol.zone and self.join == .bevel) {
                try self.region(.past_centre, null, .{ arc.c, arc.c }, &.{
                    .{ .a = arc.c, .b = a_moved, .computed_at = .{ 0, moved_a } },
                    .{ .a = a_moved, .b = b_moved, .arc = .{ .c = arc.c, .r = -radius, .ccw = arc.ccw }, .computed_at = .{ moved_a, moved_b } },
                    .{ .a = b_moved, .b = arc.c, .computed_at = .{ moved_b, 0 } },
                }, 0, 2, forward);
            }
            return;
        }
        const right = vec.scale2(vec.perp2(piece.startTangent()), -1);
        const a_moved = vec.addScaled2(piece.a, right, delta);
        const b_moved = vec.addScaled2(piece.b, right, delta);
        try self.region(.sweep, .{ .line = .{ .at = piece.a, .normal = if (forward) vec.scale2(right, -1) else right } }, .{ piece.a, piece.b }, &.{
            .{ .a = piece.a, .b = piece.b, .computed_at = .{ at_a, at_b } },
            .{ .a = piece.b, .b = b_moved, .computed_at = .{ at_b, moved_b } },
            .{ .a = b_moved, .b = a_moved, .computed_at = .{ moved_b, moved_a } },
            .{ .a = a_moved, .b = piece.a, .computed_at = .{ moved_a, at_a } },
        }, 3, 1, forward);
    }

    /// The join at the corner `piece` and `next` share, where the turn opens a gap
    /// between their sweeps on the offset side; where they cross, the sweeps overlap
    /// and nothing is needed.
    fn corner(self: *Band, piece: Piece, next: Piece) Error!void {
        const delta = self.delta;
        const t1 = piece.endTangent();
        const t2 = next.startTangent();
        const turn = turnAt(piece, next, self.tol);
        // A cusp whose two curves never part by the zone (told, its turn is 1): which way it turns
        // back is the tangents' rounding, and the join half a disc on one side or none
        if (vec.dot2(t1, t2) < 0 and @abs(turn) < 1) {
            const across: canonical.Comparison = .angle(1 + vec.dot2(t1, t2), self.tol.angle);
            if (try self.decide(across, piece, CUSP) == .same) return self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.vertex, @backingInt(piece.to)), .label = CUSP, .measured = across.measured, .threshold = across.limit });
        }
        if (turn * delta <= 0) return;
        const v = piece.b;
        const end1 = vec.addScaled2(v, vec.scale2(vec.perp2(t1), -1), delta);
        const start2 = vec.addScaled2(v, vec.scale2(vec.perp2(t2), -1), delta);
        // Each decision here and below at its limit to rounding (D27's band at the corner's size,
        // `cornerSize`) is refused, `at_tolerance`: no join or one, a cusp or not, a miter
        // or a cap, each changes the sheet past the zone
        const scale = self.cornerSize(piece, next);
        if (try self.decide(.distance(vec.distance2(end1, start2), self.tol.zone, scale), piece, "a corner whose offsets' ends lie the zone apart") == .same) return;
        // Each loop below runs from the corner out to the end of the first sweep, across
        // to the start of the next and back: counter-clockwise when the gap is on the
        // region's right, else turned around
        const forward = delta > 0;
        // What the corner and the two sweeps' ends there were computed at; a miter's tip and a
        // cap's ends are made of both sweeps
        const at_v = piece.computed_at[1];
        const at_1 = piece.movedAt(1);
        const at_2 = next.movedAt(0);
        const at_both = @max(at_1, at_2);
        const out: InputEdge = .{ .a = v, .b = end1, .computed_at = .{ at_v, at_1 } };
        const back: InputEdge = .{ .a = start2, .b = v, .computed_at = .{ at_2, at_v } };
        switch (self.join) {
            .round => try self.atCorner(v, &.{
                out,
                .{ .a = end1, .b = start2, .arc = .{ .c = v, .r = @abs(delta), .ccw = turn > 0 }, .computed_at = .{ at_1, at_2 } },
                back,
            }, forward),
            .bevel => try self.atCorner(v, &.{ out, .{ .a = end1, .b = start2, .computed_at = .{ at_1, at_2 } }, back }, forward),
            .miter => {
                // The offset lines' meeting point, when within the limit; a cap otherwise. A
                // reach within the zone of the limit is within it, as any two lengths that
                // close are one: a corner whose miter reaches exactly the limit (a third of a
                // turn with the limit 2) is otherwise mitered or capped by a rounding, which
                // a turn of the sheet moves (the fuzzer, 2026-11-18: 124.04 against 124.48).
                // A corner whose tangents are opposite within the angular tolerance turns back
                // on itself, a cusp: no meeting point, capped. Its offset lines are 2·delta
                // apart, so the zone's early return does not catch it, and their meeting point
                // went by the rounding of the tangents: an exact reversal capped in place, and
                // the sheet turned 0.014 and moved 2e5 out mitered 4.1e6 long (its tangents'
                // cross 1e-11, past `PARALLEL`), the 2D chain fuzzer's find dh, 2026-11-22
                //
                // The reach is the tangents' (the offset lines meet `|delta| / cos(θ/2)` from
                // the corner, θ the turn), not the distance to the meeting point, which is
                // rounded at the sheet's coordinates: a triangle's apex reaching the limit
                // and the zone less 3e-11 was mitered in place and capped moved to
                // (3e5, -2e5), 0.58 of area apart (the audit of 2026-12-06, D3)
                const across = 1 + vec.dot2(t1, t2);
                const cusp = try self.decide(.angle(across, self.tol.angle), piece, CUSP) == .same;
                //
                // The meeting point is `miterPoint`'s, from the corner along the normals'
                // sum, never the two lines' crossing, whose rounding grew as the sheet's
                // coordinates over the turn's sine (1e-4 for a turn of 1e-6 at 3e5, past
                // the zone: audit 6, item 11). It is asked only past both decisions: a cusp
                // (`across`, which is also `|n1 + n2|² / 2`, within the angular tolerance of
                // 0, or at it to rounding, refused) is capped, and a reach past the limit
                // (`across` under about 2 / limit²) is capped, so its denominator is never
                // near 0 and the point never far; a corner straight on (`across` 2) never
                // comes here, its offsets' ends within the zone
                if (!cusp) {
                    const reach = @abs(delta) / @sqrt(across / 2);
                    if (try self.decide(.distance(reach, self.miter_limit * @abs(delta) + self.tol.zone, scale), piece, "a miter whose reach is the limit and the zone") == .same) {
                        const meet = miterPoint(v, t1, t2, delta, across);
                        try self.atCorner(v, &.{
                            out,
                            .{ .a = end1, .b = meet, .computed_at = .{ at_1, at_both } },
                            .{ .a = meet, .b = start2, .computed_at = .{ at_both, at_2 } },
                            back,
                        }, forward);
                        return;
                    }
                }
                try self.squareCap(piece, scale, out, t1, back, t2, turn > 0, forward);
            },
            .square => try self.squareCap(piece, scale, out, t1, back, t2, turn > 0, forward),
        }
    }

    /// `c`'s verdict, the same or apart; at the tolerance refused, naming the corner at the
    /// end of `piece`.
    fn decide(self: *Band, c: canonical.Comparison, piece: Piece, label: []const u8) Error!canonical.Verdict {
        const verdict = canonical.verdict(&.{c});
        if (verdict == .at_tolerance) return self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.vertex, @backingInt(piece.to)), .label = label, .measured = c.measured, .threshold = c.limit });
        return verdict;
    }

    /// The size the points about the corner `piece` and `next` share are rounded at: the
    /// corner's own and its arcs' circles' (`overlay.circleReach`), which the tangents are
    /// computed from, and what the ends of its lines were computed at (`types.Vertex.computed_at`: the
    /// circle may be gone), moved out by the offset. Lengths, which a turn keeps (find lj).
    fn cornerSize(self: *const Band, piece: Piece, next: Piece) f64 {
        return @max(overlay_mod.magnitude2(piece.b), piece.movedAt(1), next.movedAt(0)) + @abs(self.delta);
    }

    /// The corner capped: the line at the offset distance from the corner along the
    /// bisector of the two offsets, between its crossings with the offset lines extended.
    /// The bisector is square to the chord from the first offset's end to the second's,
    /// on the side the boundary turns away from (`left` when it turns left), not the two
    /// offsets' sum: at a cusp they are opposite, and their sum is nothing or a rounding
    /// pointing anywhere. A cap's end within the zone of its offset's end is that end, as
    /// two ends the zone apart are no join (`corner`), decided here and not by the welding,
    /// which keeps whichever point came first: a square cap 2e-5 out at a corner of 101°,
    /// each end 9.5e-6 past its offset's, kept the cap's end on one side where the next
    /// sweep came after it and the offset's where it came before, as the loop's first
    /// vertex fell; the edge between, 3 zones long, turned 16° by that, and a bevel 1.5
    /// out took 0.07 of area apart moved (the 2D chain fuzzer's find if, 2026-12-07).
    ///
    /// `out` runs from the corner to the first offset's end, `back` from the second's to it.
    fn squareCap(self: *Band, piece: Piece, scale: f64, out: InputEdge, t1: Vec2, back: InputEdge, t2: Vec2, left: bool, forward: bool) Error!void {
        const v = piece.b;
        const end1 = out.b;
        const start2 = back.a;
        const across = vec.perp2(vec.sub2(start2, end1));
        // `corner` keeps the two ends more than the zone apart
        const bisector = vec.normalized2(if (left) vec.scale2(across, -1) else across) orelse return;
        const on_cap = vec.addScaled2(v, bisector, @abs(self.delta));
        const along_cap = vec.perp2(bisector);
        const c1 = try self.capEnd(piece, scale, end1, linesMeet(end1, t1, on_cap, along_cap));
        const c2 = try self.capEnd(piece, scale, start2, linesMeet(start2, t2, on_cap, along_cap));
        const at_1 = out.computed_at[1];
        const at_2 = back.computed_at[0];
        const at_both = @max(at_1, at_2);
        try self.atCorner(v, &.{
            out,
            .{ .a = end1, .b = c1, .computed_at = .{ at_1, at_both } },
            .{ .a = c1, .b = c2, .computed_at = .{ at_both, at_both } },
            .{ .a = c2, .b = start2, .computed_at = .{ at_both, at_2 } },
            back,
        }, forward);
    }

    /// Where a cap meets the offset line through `end` (`meet`): `end` itself when parallel
    /// or within the zone of it, refused `at_tolerance` at the zone to rounding (D27).
    fn capEnd(self: *Band, piece: Piece, scale: f64, end: Vec2, meet: ?Vec2) Error!Vec2 {
        const at = meet orelse return end;
        if (try self.decide(.distance(vec.distance2(end, at), self.tol.zone, scale), piece, "a square cap whose end lies the zone past its offset's") == .same) return end;
        return at;
    }

    /// The join `edges` at corner `v`, from it out along the first piece's end and back in along
    /// the next one's start.
    fn atCorner(self: *Band, v: Vec2, edges: []const InputEdge, forward: bool) Error!void {
        try self.region(.join, .{ .corner = v }, .{ v, v }, edges, 0, edges.len - 1, forward);
    }

    /// Keeps the region `edges`, less what a part of the boundary nearer than `element`, whose
    /// ends are `ends`, holds of it (`cells.Cell`; no element: all of it). Its edges `first` and
    /// `last` are the sides it shares with its neighbours.
    fn region(self: *Band, kind: Kind, element: ?cells.Element, ends: [2]Vec2, edges: []const InputEdge, first: usize, last: usize, forward: bool) Error!void {
        const r: Region = .{ .piece = self.piece, .kind = kind, .forward = forward, .whole = .{ .start = @intCast(self.edges.items.len), .count = @intCast(edges.len), .sides = .{ @intCast(first), @intCast(last) } }, .element = element, .ends = ends };
        try self.edges.appendSlice(self.allocator, edges);
        try self.regions.append(self.allocator, r);
    }

    /// Cuts `r` by its margin, or leaves it whole where nothing is nearer by as much.
    fn cut(self: *Band, before: []const u32, next: []const u32, r: *Region) Error!void {
        const element = r.element orelse return;
        var its = cells.Cell.init(self.boundary, self.boundary.margin * std.math.pow(f64, WIDER, @floatFromInt(r.widened)), element, r.ends, self.edges.items[r.whole.start..][0..r.whole.count], r.whole.sides[0], r.whole.sides[1]);
        if (element == .line) {
            const z = self.boundary.edges[before[r.piece]];
            const y = self.boundary.edges[next[r.piece]];
            its.leanOver(.{ if (z.arc == null and !r.both[0]) z.a else null, if (y.arc == null and !r.both[1]) y.b else null });
        }
        its.cut();
        r.trimmed = if (its.trimmed) try self.keepCell(&its) else null;
    }

    fn keepCell(self: *Band, its: *const cells.Cell) Error!Loop {
        const loop = its.loop();
        const start: u32 = @intCast(self.edges.items.len);
        try self.edges.appendSlice(self.allocator, loop);
        try self.chords.resize(self.allocator, self.edges.items.len, false);
        var sides: [2]u32 = @splat(std.math.maxInt(u32));
        for (its.roles[0..loop.len], 0..) |role, i| {
            if (role == .chord) self.chords.set(start + i);
            if (role == .first) sides[0] = @intCast(i);
            if (role == .last) sides[1] = @intCast(i);
        }
        return .{ .start = start, .count = @intCast(loop.len), .sides = sides };
    }

    /// Settles which regions go in cut, before the overlay is given any: those whose chords are
    /// clear of everything else that goes in (`cells.findCrowded`). The chords are no part of the
    /// sketch, so nothing may hang on where one lies: a region with one that is not clear is cut
    /// again by a margin `WIDER` times as wide, the chord elsewhere (any margin above the least is as
    /// true), and after `MOST_WIDENED` times it goes in whole. Whole at once, its long sides
    /// crowded its neighbours, theirs the next, and a hundred crowded of 2,400 made all of them
    /// whole, their crossings the square of them (find un). Then the rest are asked again, until all
    /// are clear; each time round some are cut wider or fewer cut, so it ends. No limit on how often: a whole region can be
    /// refused where a cut one is made, and what one outline of the sheet asks would decide
    /// another's (the second review of find sa). Where a round
    /// outline is shrunk to its middle every region's cell ends there in a tip, hundreds within a
    /// few zones of each other, no weld holding them all, and all go in whole; and where the ends
    /// of a join's chord fell half a zone either side of two sweeps' sides crossing across from
    /// it, at a corner nearly straight, each side was drawn to the other's place, a hole a zone
    /// wide between them.
    fn settleCuts(self: *Band, next: []const u32, options: *const diagnostics.Options) Error!void {
        const allocator = self.allocator;
        const rs = self.regions.items;
        if (!(self.boundary.reach > self.boundary.margin)) return;
        var size: f64 = 0;
        for (self.edges.items) |e| size = @max(size, overlay_mod.magnitude2(e.a));
        const rounding = canonical.roundingAt(size);
        try self.atSides(next, rounding, findBoth);
        const before = try allocator.alloc(u32, next.len);
        defer allocator.free(before);
        for (next, 0..) |after, i| before[after] = @intCast(i);
        for (rs) |*r| try self.cut(before, next, r);
        const crowded = try allocator.alloc(bool, rs.len);
        defer allocator.free(crowded);
        var placed = std.ArrayList(cells.Placed).empty;
        defer placed.deinit(allocator);
        while (true) {
            try options.checkCancel();
            for (rs) |*r| r.left_out = .{ false, false };
            if (!self.anyTrimmed()) return;
            try self.atSides(next, rounding, joinSides);
            placed.clearRetainingCapacity();
            for (rs, 0..) |r, i| {
                const loop = r.loop();
                for (0..loop.count) |k| {
                    const at = loop.start + k;
                    const chord = self.chords.isSet(at);
                    if (isLeftOut(r, k)) continue;
                    try placed.append(allocator, .{ .edge = self.edges.items[at], .region = @intCast(i), .chord = chord });
                }
            }
            @memset(crowded, false);
            if (!try cells.findCrowded(allocator, placed.items, self.tol.zone, rounding, crowded)) return;
            for (rs, crowded) |*r, near| {
                if (!near) continue;
                if (r.widened == MOST_WIDENED) {
                    r.trimmed = null;
                    continue;
                }
                r.widened += 1;
                try self.cut(before, next, r);
            }
        }
    }

    fn anyTrimmed(self: *const Band) bool {
        for (self.regions.items) |r| if (r.trimmed != null) return true;
        return false;
    }

    /// Whether edge `k` of `r`'s loop is a side that goes in with neither of its two regions.
    fn isLeftOut(r: Region, k: usize) bool {
        for (r.loop().sides, r.left_out) |side, out| if (out and side == k) return true;
        return false;
    }

    /// Notes side `i` of `x` and side `j` of `y` where they are one side both regions have, given to
    /// each to rounding: an arc's sweep and its corner's join compute it each their own way.
    fn findBoth(self: *Band, x: *Region, i: usize, y: *Region, j: usize, rounding: f64) void {
        const s = self.edges.items[x.whole.start + x.whole.sides[i]];
        const t = self.edges.items[y.whole.start + y.whole.sides[j]];
        if (!cells.sameEdge(s, t, rounding)) return;
        x.both[i] = true;
        y.both[j] = true;
    }

    /// Calls `pair` with the two regions at each side shared, and which of its sides that is.
    fn atSides(self: *Band, next: []const u32, rounding: f64, comptime pair: fn (*Band, *Region, usize, *Region, usize, f64) void) Error!void {
        const rs = self.regions.items;
        // Each piece's sweep, and its corner's join
        const none = std.math.maxInt(u32);
        const sweeps = try self.allocator.alloc(u32, next.len);
        defer self.allocator.free(sweeps);
        const joins = try self.allocator.alloc(u32, next.len);
        defer self.allocator.free(joins);
        @memset(joins, none);
        for (rs, 0..) |r, i| switch (r.kind) {
            .sweep => sweeps[r.piece] = @intCast(i),
            .join => joins[r.piece] = @intCast(i),
            .past_centre => {},
        };
        for (sweeps, joins, next) |sweep_at, join_at, after| {
            const start = &rs[sweeps[after]];
            if (join_at == none) {
                // With no join the two sides are one where the boundary runs straight on
                pair(self, &rs[sweep_at], 1, start, 0, rounding);
                continue;
            }
            pair(self, &rs[sweep_at], 1, &rs[join_at], 0, rounding);
            pair(self, &rs[join_at], 1, start, 0, rounding);
        }
    }

    /// Side `i` of `x` and side `j` of `y`, one side two regions have, where either region is cut:
    /// both cut at the farther place, and left out of both. They run opposite ways, so the winding
    /// is the same without them, and the two regions are one across it. The nearer cut's end moves
    /// out along the side, so that its region leaves out less than it may and nothing more.
    fn joinSides(self: *Band, x: *Region, i: usize, y: *Region, j: usize, _: f64) void {
        if (!x.both[i] or (x.trimmed == null and y.trimmed == null)) return;
        const p = self.farEnd(x, i);
        const q = self.farEnd(y, j);
        const v = x.ends[i];
        if (vec.distance2(v, p) < vec.distance2(v, q)) self.moveEnd(x, i, q) else self.moveEnd(y, j, p);
        x.left_out[i] = true;
        y.left_out[j] = true;
    }

    /// Where `r`'s side `i` ends, away from its element.
    fn farEnd(self: *const Band, r: *const Region, i: usize) Vec2 {
        const e = self.edges.items[r.loop().start + r.loop().sides[i]];
        return if (overlay_mod.sameBits(e.a, r.ends[i])) e.b else e.a;
    }

    /// Moves the end of `r`'s side `i` to `p`, and the chord that starts there with it.
    fn moveEnd(self: *Band, r: *const Region, i: usize, p: Vec2) void {
        const loop = r.trimmed orelse return;
        const k = loop.sides[i];
        const its = self.edges.items[loop.start..][0..loop.count];
        if (overlay_mod.sameBits(its[k].a, r.ends[i])) {
            its[k].b = p;
            its[(k + 1) % loop.count].a = p;
        } else {
            its[k].a = p;
            its[(k + loop.count - 1) % loop.count].b = p;
        }
    }

    /// Gives `r` to the overlay, as given when `forward`, else each edge turned around in the
    /// opposite order. An edge whose ends weld to one vertex is nothing (the overlay drops it),
    /// so a loop may have degenerate edges.
    fn add(self: *Band, r: Region) Error!void {
        const loop = r.loop();
        for (0..loop.count) |k| {
            const i = if (r.forward) k else loop.count - 1 - k;
            if (isLeftOut(r, i)) continue;
            const e = self.edges.items[loop.start + i];
            try self.edge(if (r.forward) e else reversed(e));
        }
    }

    fn reversed(e: InputEdge) InputEdge {
        return e.reversed();
    }

    fn edge(self: *Band, e: InputEdge) Error!void {
        self.o.addEdge(e) catch |err| return boolean.mapError(self.diag, err);
    }
};

/// Which way the boundary turns where `piece` meets `next` (only the sign counts): the
/// overlay's rule (`overlay.turnAt`), the tangents' cross, and at a cusp the curves'
/// order about the corner (a round join at a cusp left out in
/// place, the cross 0, and put in on the sheet turned, a rounding above 0; the fuzzer,
/// 2026-11-14, 13.81 against 16.98).
fn turnAt(piece: Piece, next: Piece, tol: Tolerance) f64 {
    return overlay_mod.turnAt(piece.b, piece.a, piece.arc, piece.endTangent(), next.b, next.arc, next.startTangent(), tol);
}

/// Where the offsets by `delta` of two lines through `v` along unit tangents `t1` and `t2`
/// meet, a miter's tip: `v + delta·(n1 + n2) / (1 + n1·n2)`, `n` each tangent's right
/// normal and `across` = `1 + t1·t2` = `1 + n1·n2`. The tip lies on the normals' bisector
/// at `delta / cos(θ/2)` from the corner (θ the turn), and every term is the tangents'
/// and `delta`'s, so it is rounded at the corner's coordinates and the reach, whatever
/// the turn; the two lines' crossing (`linesMeet`) divides by the turn's sine. `across`
/// must be clear of 0 (`Band.corner` asks it past the cusp and the limit).
pub fn miterPoint(v: Vec2, t1: Vec2, t2: Vec2, delta: f64, across: f64) Vec2 {
    const n1: Vec2 = .{ t1[1], -t1[0] };
    const n2: Vec2 = .{ t2[1], -t2[0] };
    return vec.addScaled2(v, vec.add2(n1, n2), delta / across);
}

/// Where the line through `p` along `u` meets the one through `q` along `v`; null when
/// parallel (a square cap's ends, `Band.squareCap`).
fn linesMeet(p: Vec2, u: Vec2, q: Vec2, v: Vec2) ?Vec2 {
    const denominator = vec.cross2(u, v);
    if (@abs(denominator) <= PARALLEL) return null;
    const t = vec.cross2(vec.sub2(q, p), v) / denominator;
    return vec.addScaled2(p, u, t);
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the sketch");
}
