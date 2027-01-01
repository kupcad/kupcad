//! Whether a sheet's faces overlap (docs/architecture.md §9.1, level 2): the rule M0 left
//! to an intersector, for sheets now. Each face of a sheet is valid on its own, and two
//! faces in shells of their own over one region pass every rule of the checker (the
//! fuzzer's lens of 2026-11-12: a face over the face around it); the sheet overlaid with
//! itself (§7.3) winds once about every region of it, or not at all, and an overlap is a
//! region it winds about twice (or a face facing the other way, the other sign). The rule
//! needs the overlay, which the checker may not import (§4, the checker imports no
//! operation), so it lives beside the overlay and runs where sheets are graded: the
//! fuzzer's chains, the sketch tests, and a sheet taken from outside the kernel before
//! any operation or the mesher reads it (the kernel's own sheets are the overlay's).
//!
//! The same overlay finds where the sheet meets itself: its edges meet only at its
//! vertices, so every point the overlay makes past the sheet's own (a crossing, or a touch
//! within the zone, of two of its edges or one with itself) is a fault, the face's rings
//! not simple, as the mesher names it. OCCT's `BOPAlgo_CheckerSI` is its intersector run
//! on one shape; this is the overlay's decisions (coincidence first, D27's band) asked of
//! one sheet, never a second measure of nearness (Leo, 2026-11-16: two circles touching
//! with no vertex there passed the checker, and the mesher was the first to refuse).
//!
//! Nor do two of its edges run along one stretch of a line or a circle (`runTwice`): asked of the
//! curves' records, which say so where the overlay's map need not.

const std = @import("std");
const canonical = @import("../geometry/canonical.zig");
const geometry = @import("../geometry/types.zig");
const diagnostics = @import("../diagnostics.zig");
const checker = @import("../topology/check.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const overlay_mod = @import("overlay.zig");
const boolean = @import("boolean.zig");
const Body = body_mod.Body;
const Overlay = overlay_mod.Overlay;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// A stretch of a line or a circle a sheet's boundary runs more than once.
pub const Twice = struct {
    /// The two edges that run it, one and the same where it has two coedges.
    edges: [2]types.EdgeIndex,
    /// How long the stretch is, against the zone.
    long: canonical.Comparison,
};

/// The longest stretch of a line or a circle of `sheet` that two coedges of its boundary run, null
/// for none longer than the zone (to rounding it is given, at the tolerance). The sheet lies on one
/// side of each edge, so two edges along one stretch are the two sides of a strip of it, or of a gap
/// in it, with nothing between them. Found by the curves' records and the edges' ranges and not by
/// the overlay, whose map may hold a region between the two where the edges' ends lie off the curve:
/// of two arcs of one circle the one ended 1.1 zones off it and the other on it, and every rule of
/// the sheet and of its extrusion passed them (find strip6111). Two edges that meet end to end share
/// the end's vertex, and ends nearer than the zone to each other along the curve are one place.
pub fn runTwice(allocator: std.mem.Allocator, sheet: *const Body) error{OutOfMemory}!?Twice {
    const size = checker.extentOf(sheet);
    const zone = sheet.tol.zone;
    var ranges: std.ArrayList(Range) = .empty;
    defer ranges.deinit(allocator);
    var found: ?Twice = null;
    for (sheet.edges.items, 0..) |e, i| {
        if (e.flags.tombstone or e.flags.degenerate or e.coedge == .none) continue;
        const edge: types.EdgeIndex = .of(i);
        const per: f64 = switch (sheet.geometry.curve(e.curve)) {
            .line => 1,
            .circle => |circle| circle.r,
            // No sheet of the kernel's has any other
            .ellipse, .nurbs => continue,
        };
        if (sheet.coedge(e.coedge).partner != .none) keepLonger(&found, .{ edge, edge }, per * (e.t1 - e.t0), zone, size);
        const turns = e.curve.kind == .circle;
        const from = if (turns) @mod(e.t0, geometry.TWO_PI) else e.t0;
        try ranges.append(allocator, .{ .curve = @bitCast(e.curve), .from = from, .to = from + (e.t1 - e.t0), .per = per, .edge = edge });
        // Once more a turn on, for what runs over the circle's start
        if (turns) try ranges.append(allocator, .{ .curve = @bitCast(e.curve), .from = from + geometry.TWO_PI, .to = from + geometry.TWO_PI + (e.t1 - e.t0), .per = per, .edge = edge });
    }
    std.mem.sort(Range, ranges.items, {}, Range.lessThan);
    // Each range against the one before it on its curve that reaches farthest
    var farthest: ?Range = null;
    for (ranges.items) |r| {
        const before = farthest orelse {
            farthest = r;
            continue;
        };
        if (before.curve == r.curve) {
            if (before.edge != r.edge) keepLonger(&found, .{ before.edge, r.edge }, r.per * (@min(before.to, r.to) - r.from), zone, size);
            if (before.to >= r.to) continue;
        }
        farthest = r;
    }
    return found;
}

/// An edge's stretch of its curve, by the curve's parameter, `per` of it a length of 1.
const Range = struct {
    curve: u32,
    from: f64,
    to: f64,
    per: f64,
    edge: types.EdgeIndex,

    fn lessThan(_: void, x: Range, y: Range) bool {
        if (x.curve != y.curve) return x.curve < y.curve;
        if (x.from != y.from) return x.from < y.from;
        if (x.to != y.to) return x.to > y.to;
        return @backingInt(x.edge) < @backingInt(y.edge);
    }
};

/// Keeps in `found` the longer of it and a stretch `length` long of `edges`, one no longer than the
/// zone left out.
fn keepLonger(found: *?Twice, edges: [2]types.EdgeIndex, length: f64, zone: f64, size: f64) void {
    const long = canonical.Comparison.distance(length, zone, size);
    if (canonical.verdict(&.{long}) == .same) return;
    if (found.*) |kept| if (kept.long.measured >= length) return;
    found.* = .{ .edges = edges, .long = long };
}

/// Fails with `faces_overlap` (`error.NotValid`) when two faces of `sheet` lie over one
/// region, or faces face opposite ways, the measured value the winding found there; then
/// with `not_simple` when its edges meet anywhere but at its vertices, the measured value
/// how many points they meet at, or run along one stretch of a line or a circle (`runTwice`), the
/// measured value how long it is; a stretch the zone long to rounding stands.
pub fn check(allocator: std.mem.Allocator, sheet: *const Body, diag: *Diagnostics) Error!void {
    if (sheet.kind != .sheet) return diag.fail(error.InvalidInput, .{ .code = .empty_input, .label = "the body: a sheet" });
    if (sheet.isEmpty()) return;
    if (try runTwice(allocator, sheet)) |twice| {
        if (canonical.verdict(&.{twice.long}) == .apart) return diag.fail(error.NotValid, .{ .code = .not_simple, .entity = .of(.edge, @backingInt(twice.edges[0])), .label = "the sheet, two of whose edges run along one stretch of a line or a circle,", .measured = twice.long.measured, .threshold = twice.long.limit });
    }
    var o = Overlay.init(allocator, sheet.tol);
    defer o.deinit();
    _ = o.addInput() catch |e| return boolean.mapError(diag, e);
    try boolean.addSheet(&o, sheet, diag);
    o.run() catch |e| return boolean.mapError(diag, e);
    // Every region wound by one sign, once
    var sign: i32 = 0;
    for (0..o.faces.items.len) |f| {
        const w = o.windingOf(@intCast(f), 0);
        if (w == 0) continue;
        if (sign == 0) sign = std.math.sign(w);
        if (w != sign) return diag.fail(error.NotValid, .{ .code = .faces_overlap, .entity = .{ .kind = .body }, .label = "a region of the sheet", .measured = @floatFromInt(w), .threshold = @floatFromInt(sign) });
    }
    // Its edges meeting only at its vertices: any point past theirs, welded, is one the
    // cutting made
    const made = o.pointsMade();
    if (made > 0) return diag.fail(error.NotValid, .{ .code = .not_simple, .entity = .{ .kind = .body }, .label = "the sheet, two of whose edges meet away from its vertices (the measured value: the points they meet at),", .measured = @floatFromInt(made), .threshold = 0 });
}
