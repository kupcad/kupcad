//! The convex hull of sketches (docs/architecture.md §7.5): the exact hull of their
//! vertices and arcs, its boundary the arcs' own circles where they lie on it, joined by
//! segments on lines supporting both ends (tangent to an arc, or through a vertex). Turned
//! or mirrored, the sketches give the same hull turned or mirrored: no axis of the frame
//! decides any part of it (it took each arc's extreme points along the axes before,
//! 2026-12-11, and a disc turned gave another polygon).
//!
//! Each vertex is a point and each arc a circle limited to its range, from its
//! counter-clockwise first vertex to its last (a point is a circle of radius 0). The hull's
//! support along a direction `n` is the greatest of theirs, `c·n + r` (an arc's only within
//! its range, where its vertices carry it outside), and the walk follows it round
//! counter-clockwise (the gift wrap of Rappaport's hull of circles, an arc limited to its
//! range): from the element supporting the hull at the current direction, the next is the
//! one whose support passes it first, on the line supporting both
//! (`predicates.tangentSign`), or the arc's own last vertex where its range ends, or from a
//! vertex the arc it starts (its own first vertex, on its circle by construction, decides
//! by no tangent). A circle may pass, fall behind and pass again (a small one beside a
//! large, two circles crossing where an arc starts), so the order of two candidates is read
//! from where each passes, not from one line alone. Every decision is a sign of the given
//! numbers, exact (`predicates.tangentSign`, `predicates.directionSign`,
//! `predicates.outerTangents`): which element passes which, whether a line's direction lies
//! within an arc's range; no two supporting lines of circles are compared with each other,
//! which would take two square roots, only each with a direction of the given numbers. The
//! walk ends where a step comes again (every line supporting two elements is passed once
//! round).
//!
//! Ties (`canonical.tieToRounding`, choices alike wherever the sketch lies): an element
//! past the hull's line at the walk's direction by no more than that rounding is on it (a
//! tangent point a hull made, kept as a vertex; an arc's own vertex; a round join's arc and
//! the next, touching), taken at once when it lies ahead on the line past the rounding, and
//! otherwise passing again later, as an element behind does; two elements on one line at
//! one place to rounding, or two arcs leaving a vertex one way to rounding (circles touching
//! there), go to the larger radius (it holds the other there), then the first element; two
//! candidates each on the other's line to that rounding are ordered by the same tie, never
//! by the sign of a rounding (`Walk.oneLine`), and an element on the line at the walk's
//! direction there or ahead is taken at once. A smooth vertex (`topology/smooth.zig`) is
//! no candidate: the walk passes it from the arc arriving to the arc leaving.
//!
//! The zone (D27): a vertex within the zone of an arc's circle within its range, other than
//! its own, is on it and no corner of the hull (a bump of height `δ` on an arc is two
//! segments `√(2rδ)` long, ill-conditioned in the point's rounding); an arc whose piece of
//! the hull passes the line from where the hull leaves the element before to where it
//! lands on the one after by no more than the zone (or, between two passes of one circle,
//! passes that circle so) is left off, the walk taken again without that step; each at the
//! zone to rounding refused `at_tolerance`. The piece is a run of one circle's arcs passed
//! at the vertices between them, with their own end vertices where the walk comes or goes
//! there (`Walk.leaveOff`): wherever a seam or a vertex splits it, one piece. Points
//! against lines are left to the sheet's build, as the hull of points always was (its
//! straight runs, D28's fourth exception).
//! The outline is filled as `primitives.outlines` fills one (`sketch_boolean.evenOddEdges`):
//! the overlay welds what lies within the zone and keeps each arc on a circle of its centre
//! and radius, so a full circle alone is itself.

const std = @import("std");
const vec = @import("../math/vec.zig");
const predicates = @import("../math/predicates.zig");
const trig = @import("../math/trig.zig");
const canonical = @import("../geometry/canonical.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const body_mod = @import("../topology/body.zig");
const smooth_mod = @import("../topology/smooth.zig");
const overlay = @import("overlay.zig");
const sketch_boolean = @import("boolean.zig");
const Body = body_mod.Body;
const Vec2 = vec.Vec2;
const Arrow = predicates.Arrow;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

const NONE: u32 = std.math.maxInt(u32);
/// The direction the walk starts at: down. Any would do; the walk ends where it began.
const START = Arrow{ .to = .{ 0, -1 } };
/// How many steps the walk may take per element, and more, before it is refused: each
/// line supporting two elements is passed once, so a walk that has not closed by then went
/// round more than once (a step taken against rounding).
const STEPS_PER_ELEMENT = 4;
const STEPS_SLACK = 16;
/// How many times the walk is taken again with a step left off (an arc within the zone of
/// its neighbours' line), per arc, and more, before it is refused.
const ROUNDS_SLACK = 8;

/// The hull of the sketches together, as a sheet; the inputs untouched. Fewer than three
/// distinct points, or all on a line, with no arc, is `error.Degenerate`.
pub fn hull(allocator: std.mem.Allocator, sheets: []const *const Body, options: diagnostics.Options, diag: *Diagnostics) Error!Body {
    try diagnostics.input.nonEmpty(diag, "sheets", sheets.len);
    try options.checkCancel();
    var tol = options.tolerance orelse sheets[0].tol;
    var w: Walk = .{ .allocator = allocator, .diag = diag };
    defer w.deinit();
    for (sheets) |sheet| {
        if (sheet.kind != .sheet) return diag.fail(error.InvalidInput, .{ .code = .empty_input, .label = "an operand: a sheet" });
        if (options.tolerance == null) tol = tol.merge(sheet.tol);
        try collect(allocator, sheet, &w.elements, diag);
    }
    w.tol = tol;
    try w.choose();
    var rounds: usize = 0;
    while (true) : (rounds += 1) {
        try options.checkCancel();
        if (rounds > w.arcs + ROUNDS_SLACK) return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "the hull's arcs within the zone of their neighbours' lines, left off one after another without end" });
        try w.walk();
        if (!try w.leaveOff()) break;
    }
    if (w.steps.items.len < 2) return degenerate(diag, w.steps.items.len);
    var edges = std.ArrayList(overlay.InputEdge).empty;
    defer edges.deinit(allocator);
    try w.outline(&edges);
    if (edges.items.len < 2) return degenerate(diag, edges.items.len);
    var sheet = try sketch_boolean.evenOddEdges(allocator, tol, &.{edges.items}, diag);
    errdefer sheet.deinit();
    if (sheet.isEmpty()) return degenerate(diag, w.steps.items.len);
    return sheet;
}

fn degenerate(diag: *Diagnostics, count: usize) Error {
    return diag.fail(error.Degenerate, .{ .code = .empty_input, .label = "the hull: fewer than three points off one line", .measured = @floatFromInt(count), .threshold = 3 });
}

/// A vertex (radius 0) or an arc of the sketches: its centre and radius, and an arc's
/// counter-clockwise first and last vertex, as indices of their point elements.
const Element = struct {
    c: Vec2,
    r: f64 = 0,
    start: u32 = NONE,
    end: u32 = NONE,
    /// Whether the walk asks it: not a point inside the hull of the points or within the
    /// zone of an arc it is no vertex of, nor a smooth vertex, nor an arc inside the hull
    /// of the points.
    candidate: bool = true,
    /// A smooth vertex (`topology/smooth.zig`): a place on its circle the build chose, which
    /// decides nothing; the walk passes it only from the arc arriving at it to the arc
    /// leaving it.
    smooth: bool = false,

    fn isArc(self: Element) bool {
        return self.start != NONE;
    }
};

/// The sketch's vertices as points, then its arcs (each vertex an element of its own, so
/// an arc's ends are the points it was built on).
fn collect(allocator: std.mem.Allocator, sheet: *const Body, elements: *std.ArrayList(Element), diag: *Diagnostics) Error!void {
    const at = try allocator.alloc(u32, sheet.vertices.items.len);
    defer allocator.free(at);
    var smooth = try smooth_mod.Smooth.init(allocator, sheet);
    defer smooth.deinit(allocator);
    for (sheet.vertices.items, at, 0..) |v, *index, i| {
        index.* = NONE;
        if (v.tombstone) continue;
        const p = sheet.geometry.point(v.point);
        index.* = @intCast(elements.items.len);
        try elements.append(allocator, .{ .c = .{ p[0], p[1] }, .smooth = smooth.at(@fromBackingInt(@intCast(i))) });
    }
    for (sheet.edges.items) |e| {
        if (e.flags.tombstone) continue;
        const curve = sheet.geometry.curve(e.curve);
        switch (curve) {
            // A segment's hull is its ends'
            .line => {},
            .circle => |circle| {
                if (e.start == e.end) return diag.fail(error.NotRepresentable, .{ .code = .not_implemented, .label = "a sketch arc that is a whole circle on one vertex" });
                const ccw = circle.ccwAbout(vec.Z3, true);
                const s = at[@backingInt(if (ccw) e.start else e.end)];
                const t = at[@backingInt(if (ccw) e.end else e.start)];
                try elements.append(allocator, .{ .c = .{ circle.c[0], circle.c[1] }, .r = circle.r, .start = s, .end = t });
            },
            else => return diag.fail(error.NotRepresentable, .{ .code = .not_implemented, .label = "a sketch edge that is neither a line nor an arc" }),
        }
    }
}

/// A direction: of an arrow (a vertex from its arc's centre, a centre from another, the
/// start), or the outward normal of the line supporting element `from` and element `to`
/// where `to` takes over counter-clockwise (`predicates.tangentSign`).
const Dir = union(enum) {
    arrow: Arrow,
    tangent: [2]u32,
};

/// How the walk passes from one element to the next: on the line supporting both, from an
/// arc to its own last vertex where its range ends, or from a vertex onto the arc it starts.
const Kind = enum { tangent, own_end, own_start };

const Step = struct {
    from: u32,
    to: u32,
    kind: Kind,
    /// The direction the next element supports the hull from.
    dir: Dir,
};

/// A step the walk may take from its element, and what decides its order (`Walk.arcPrefers`,
/// `Walk.precedes`): the sign of its support's lead at an arc's last direction, and the
/// direction its lead is greatest along (from an arc), or, for a circle already past the
/// element's support at the walk's direction where its arc is not (`wrapped`), the
/// direction its lead is least along, after which it passes again.
const Candidate = struct {
    step: Step,
    at_end: f64 = 0,
    most: Arrow = .{ .to = .{ 0, 0 } },
    wrapped: bool = false,
};

const Walk = struct {
    allocator: std.mem.Allocator,
    diag: *Diagnostics,
    tol: Tolerance = undefined,
    elements: std.ArrayList(Element) = .empty,
    /// The elements the walk asks, by index.
    candidates: std.ArrayList(u32) = .empty,
    /// The steps the walk leaves off (an arc within the zone of its neighbours' line).
    left_off: std.ArrayList(Step) = .empty,
    steps: std.ArrayList(Step) = .empty,
    arcs: usize = 0,

    fn deinit(self: *Walk) void {
        self.elements.deinit(self.allocator);
        self.candidates.deinit(self.allocator);
        self.left_off.deinit(self.allocator);
        self.steps.deinit(self.allocator);
    }

    /// The elements the walk asks: the points that are corners of the points' hull and lie
    /// within the zone of no arc they are not a vertex of, and the arcs not inside that hull
    /// by more than rounding (a choice of where to look only: what is left out lies inside
    /// the hull, or within the zone of it, D27's refusal at its band aside).
    fn choose(self: *Walk) Error!void {
        const items = self.elements.items;
        var points = std.ArrayList(Vec2).empty;
        defer points.deinit(self.allocator);
        for (items) |e| {
            if (e.isArc()) self.arcs += 1 else try points.append(self.allocator, e.c);
        }
        const ring = try hullOf(self.allocator, points.items);
        defer self.allocator.free(ring);
        var corners = std.AutoHashMapUnmanaged([2]u64, void).empty;
        defer corners.deinit(self.allocator);
        for (ring) |p| try corners.put(self.allocator, .{ @bitCast(p[0]), @bitCast(p[1]) }, {});
        for (items) |*e| {
            if (!e.isArc()) e.candidate = !e.smooth and corners.contains(.{ @bitCast(e.c[0]), @bitCast(e.c[1]) });
        }
        for (items) |*e| {
            if (e.isArc() and ring.len >= 3 and insideRing(ring, e.c, e.r)) e.candidate = false;
        }
        for (items, 0..) |*q, i| {
            if (q.isArc() or !q.candidate) continue;
            for (items) |a| {
                if (!a.isArc() or a.start == i or a.end == i) continue;
                if (try self.onArc(q.c, a)) {
                    q.candidate = false;
                    break;
                }
            }
        }
        for (items, 0..) |e, i| {
            if (e.candidate) try self.candidates.append(self.allocator, @intCast(i));
        }
    }

    /// Whether point `q` lies within the zone of arc `a`'s circle, its direction from the
    /// centre strictly within the arc's range; at the zone to rounding refused.
    fn onArc(self: *Walk, q: Vec2, a: Element) Error!bool {
        const off = @abs(vec.distance2(q, a.c) - a.r);
        const cmp = canonical.Comparison.distance(off, self.tol.zone, scaleOf(&.{ q, a.c }, a.r));
        if (off > cmp.limit + cmp.band) return false;
        const d = Dir{ .arrow = .{ .to = q, .from = a.c } };
        const alpha = self.first(a);
        if (self.quadrant(alpha, d) == 0 or !self.before(alpha, d, .{ .arrow = self.last(a) }, false)) return false;
        if (@abs(cmp.measured - cmp.limit) <= cmp.band) return self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "a vertex within the zone of an arc of the hull or outside it, the zone to rounding", .measured = off, .threshold = self.tol.zone });
        return true;
    }

    /// The walk round the hull counter-clockwise, from the element supporting it at
    /// `START`, until a step comes again: the steps from its first time on are the hull
    /// (each line supporting two elements is passed once round; the element at `START` is
    /// off the hull where a step onto it was left off, `leaveOff`).
    fn walk(self: *Walk) Error!void {
        self.steps.clearRetainingCapacity();
        var seen = std.AutoHashMapUnmanaged([3]u32, u32).empty;
        defer seen.deinit(self.allocator);
        var current: u32 = NONE;
        for (self.candidates.items) |i| {
            const e = self.elements.items[i];
            if (e.isArc() and !self.inRange(e, .{ .arrow = START })) continue;
            if (current == NONE or self.higher(i, current)) current = i;
        }
        if (current == NONE) return;
        var dir: Dir = .{ .arrow = START };
        const limit = STEPS_PER_ELEMENT * self.candidates.items.len + STEPS_SLACK;
        while (true) {
            if (self.steps.items.len > limit) return self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "the hull's walk, which did not close: elements on one line or circle to rounding" });
            const next = (if (self.elements.items[current].isArc()) self.fromArc(current, dir) else self.fromPoint(current, dir)) orelse return;
            const key = [3]u32{ next.from, next.to, @backingInt(next.kind) };
            if (seen.get(key)) |at| {
                const cycle = self.steps.items.len - at;
                std.mem.copyForwards(Step, self.steps.items[0..cycle], self.steps.items[at..]);
                self.steps.shrinkRetainingCapacity(cycle);
                return;
            }
            try seen.put(self.allocator, key, @intCast(self.steps.items.len));
            try self.steps.append(self.allocator, next);
            current = next.to;
            dir = next.dir;
        }
    }

    /// Whether element `a` supports `START` before element `b`: farther along it, or as far
    /// and first by the tie (`prefers`).
    fn higher(self: *const Walk, a: u32, b: u32) bool {
        const s = self.beyond(.{ .arrow = START }, a, b);
        if (s != 0) return s > 0;
        return self.prefers(a, b, .{ .arrow = START });
    }

    /// The next step from point `x`, the hull's support at `phi`: the candidate whose
    /// support passes the point's first turning on from `phi`. Every one passes within half
    /// a turn (a point's support is passed by another's on half the directions at least),
    /// so the first is the one beyond every other's line (de Berg's gift wrap).
    fn fromPoint(self: *const Walk, x: u32, phi: Dir) ?Step {
        const items = self.elements.items;
        var best: ?Candidate = null;
        var at_once: ?Candidate = null;
        for (self.candidates.items) |i| {
            if (i == x) continue;
            const a = items[i];
            var c: Candidate = undefined;
            if (a.isArc() and a.start == x) {
                if (self.isLeftOff(x, i, .own_start)) continue;
                // On its own first vertex an arc supports the hull from its range's start:
                // at `phi` to rounding (touching the arc the walk came along), there; within
                // its range past that, at once (the walk's direction past its start by a
                // rounding); else within the half turn on, or not at all
                const alpha = Dir{ .arrow = self.first(a) };
                if (!self.sameWay(alpha, phi, a.r)) {
                    if (self.inRange(a, phi) and self.quadrant(self.first(a), phi) != 0) return .{ .from = x, .to = i, .kind = .own_start, .dir = phi };
                    const across = self.cross(phi, alpha);
                    if (!(across > 0 or (across == 0 and self.signAt(phi, self.first(a), 0, 0) > 0))) continue;
                } else {
                    // At `phi` to rounding: it supports the hull there, at once, as an element
                    // on the line there does (not by the sign of a turn of a rounding against
                    // a candidate a half turn on, where the walk came from: find iz in place,
                    // the arc left out, its sheet's area past its hull's)
                    const now: Candidate = .{ .step = .{ .from = x, .to = i, .kind = .own_start, .dir = alpha } };
                    if (at_once == null or self.pointPrefers(x, now, at_once.?)) at_once = now;
                    continue;
                }
                c = .{ .step = .{ .from = x, .to = i, .kind = .own_start, .dir = alpha } };
            } else {
                if (a.isArc() and a.end == x) continue;
                if (self.isLeftOff(x, i, .tangent)) continue;
                if (!self.outer(x, i)) continue;
                const least = Arrow{ .to = items[x].c, .from = a.c };
                if (self.onLine(phi, i, x) and (self.ahead(phi, i, x) or (a.r > 0 and !self.ahead(phi, x, i)))) {
                    // On the line at `phi` to rounding, ahead on it (where the walk came from
                    // an arc's own vertex, or a tangent point copied as a vertex), or a circle
                    // touching it at the point's place: it passes at `phi`, at once (as in
                    // `fromArc`), whichever side of the line the rounding put it
                    const now: Candidate = .{ .step = .{ .from = x, .to = i, .kind = .tangent, .dir = .{ .tangent = .{ x, i } } } };
                    if (a.isArc() and !self.inRange(a, now.step.dir)) continue;
                    if (at_once == null or self.pointPrefers(x, now, at_once.?)) at_once = now;
                    continue;
                }
                var wrapped = false;
                if (self.beyond(phi, i, x) > 0) {
                    // Past the line at `phi` (behind on it, where the walk came from, or a
                    // circle past it where its arc is not): it falls behind and passes again
                    // within the half turn when its lead is least ahead
                    wrapped = self.cross(phi, .{ .arrow = least }) > 0;
                    if (!wrapped) continue;
                }
                const dir = Dir{ .tangent = .{ x, i } };
                if (a.isArc() and !self.inRange(a, dir)) continue;
                c = .{ .step = .{ .from = x, .to = i, .kind = .tangent, .dir = dir }, .most = least, .wrapped = wrapped };
            }
            if (best == null or self.pointPrefers(x, c, best.?)) best = c;
        }
        if (at_once) |c| return c.step;
        return if (best) |b| b.step else null;
    }

    /// Whether candidate `a` from point `x` comes before candidate `b`: it passes the
    /// point's support before `b`'s line (`precedes`), or by the tie on one line.
    fn pointPrefers(self: *const Walk, x: u32, a: Candidate, b: Candidate) bool {
        // Two arcs starting at the point one way to rounding (circles touching there, one
        // inside the other): a tie, whichever way the rounding turned them
        if (a.step.kind == .own_start and b.step.kind == .own_start and self.sameWay(a.step.dir, b.step.dir, @max(self.elements.items[a.step.to].r, self.elements.items[b.step.to].r))) return self.prefers(a.step.to, b.step.to, b.step.dir);
        if (self.oneLine(x, a, b)) return self.prefers(a.step.to, b.step.to, b.step.dir);
        const s = self.precedes(x, a, b.step.dir);
        if (s != 0) return s > 0;
        return self.prefers(a.step.to, b.step.to, b.step.dir);
    }

    /// The sign of whether candidate `a` from point `x` passes before direction `dir`,
    /// both within the half turn on from the walk's: an arc's own start by the turn between
    /// the two, another element by being beyond the line at `dir` (passed by then, as each
    /// passes for half a turn at least), a circle that passes again only past its least
    /// lead.
    fn precedes(self: *const Walk, x: u32, a: Candidate, dir: Dir) f64 {
        if (a.step.kind == .own_start) return self.cross(a.step.dir, dir);
        if (a.wrapped and !(self.cross(.{ .arrow = a.most }, dir) > 0)) return -1;
        return self.beyond(dir, a.step.to, x);
    }

    /// The next step from arc `x`, the hull's support at `phi` within its range: the
    /// candidate whose support passes the arc's first before the range's end, else the
    /// arc's own last vertex there. A circle may be passed and pass back again (a small
    /// one beside a large), so the order of two candidates is read from where each passes
    /// (`arcPrefers`), not from one line alone.
    fn fromArc(self: *const Walk, x: u32, phi: Dir) ?Step {
        const items = self.elements.items;
        const arc = items[x];
        const omega = Dir{ .arrow = self.last(arc) };
        var best: ?Candidate = null;
        var at_once: ?Candidate = null;
        for (self.candidates.items) |i| {
            if (i == x or i == arc.start or i == arc.end) continue;
            const a = items[i];
            if (self.isLeftOff(x, i, .tangent)) continue;
            if (!self.outer(x, i)) continue;
            const at_end = self.beyond(omega, i, x);
            const most = Arrow{ .to = a.c, .from = arc.c };
            const least = Arrow{ .to = arc.c, .from = a.c };
            const past = self.beyond(phi, i, x) > 0;
            if (past and self.onLine(phi, i, x) and self.ahead(phi, i, x)) {
                // On the arc's line at `phi` to rounding, ahead on it (as in `fromPoint`):
                // its line leaves the arc a hair before, at once; of several, the one past
                // the others' lines
                const now: Candidate = .{ .step = .{ .from = x, .to = i, .kind = .tangent, .dir = .{ .tangent = .{ x, i } } } };
                if (a.isArc() and !self.inRange(a, now.step.dir)) continue;
                if (at_once == null or self.pointPrefers(x, now, at_once.?)) at_once = now;
                continue;
            }
            // Else past the arc's support at `phi` (behind on its line, where the walk came
            // from, or a circle whose own arc is not there: an arc starting where this one
            // ends, two circles crossing there), it falls behind and passes again within
            // the range when its lead is least within it and it is ahead at the range's end
            const wrapped = past and at_end > 0 and self.quadrant(self.last(arc), .{ .arrow = least }) != 0 and self.before(self.last(arc), phi, .{ .arrow = least }, true);
            if (past and !wrapped) continue;
            if (!wrapped) {
                // Where its support passes the arc's: past the range's end, or wholly
                // within it
                if (at_end <= 0 and (self.quadrant(self.last(arc), .{ .arrow = most }) == 0 or !self.before(self.last(arc), phi, .{ .arrow = most }, true))) continue;
            }
            const dir = Dir{ .tangent = .{ x, i } };
            if (a.isArc() and !self.inRange(a, dir)) continue;
            const c: Candidate = .{ .step = .{ .from = x, .to = i, .kind = .tangent, .dir = dir }, .at_end = at_end, .most = if (wrapped) least else most, .wrapped = wrapped };
            if (best == null or self.arcPrefers(x, c, best.?)) best = c;
        }
        if (at_once) |c| return c.step;
        if (best) |b| return b.step;
        return .{ .from = x, .to = arc.end, .kind = .own_end, .dir = omega };
    }

    /// Whether candidate `a` from arc `x` passes before candidate `b`: its support already
    /// past the arc's on `b`'s line, or its whole passing over before `b`'s line.
    fn arcPrefers(self: *const Walk, x: u32, a: Candidate, b: Candidate) bool {
        if (self.oneLine(x, a, b)) return self.prefers(a.step.to, b.step.to, b.step.dir);
        const s = self.beyond(b.step.dir, a.step.to, x);
        if (a.wrapped) {
            // It passes again after its least lead: before `b`'s line only past that
            if (!self.before(self.last(self.elements.items[x]), .{ .arrow = a.most }, b.step.dir, true)) return false;
            if (s != 0) return s > 0;
            return self.prefers(a.step.to, b.step.to, b.step.dir);
        }
        if (s > 0) return true;
        const earlier = a.at_end <= 0 and self.before(self.last(self.elements.items[x]), .{ .arrow = a.most }, b.step.dir, true);
        if (earlier) return true;
        if (s < 0) return false;
        return self.prefers(a.step.to, b.step.to, b.step.dir);
    }

    /// Whether candidates `a` and `b` from element `x` pass on one line to rounding, each
    /// on the other's (`onLine`; neither passing again after falling behind): which comes
    /// first is the tie's (`prefers`), not the sign of a rounding. A tangent from a point
    /// landing where a circle is touched from inside by another (find ix's sheet, a vertex
    /// of four arcs) went to the inner circle by that sign, and the walk, inside the outer
    /// circle, never reached it.
    fn oneLine(self: *const Walk, x: u32, a: Candidate, b: Candidate) bool {
        if (a.wrapped or b.wrapped) return false;
        return self.onLine(b.step.dir, a.step.to, x) and self.onLine(a.step.dir, b.step.to, x);
    }

    /// The tie of two elements on one supporting line of direction `dir`: the one that
    /// touches it farther on counter-clockwise past rounding (`ahead`: the one that supports
    /// the hull just past it), then the larger radius (of two circles touching it at one point, it holds the
    /// other there), then the first element (identical elements).
    fn prefers(self: *const Walk, a: u32, b: u32, dir: Dir) bool {
        const ea = self.elements.items[a];
        const eb = self.elements.items[b];
        // At one place on the line to rounding (`ahead`), the radius decides
        if (self.ahead(dir, a, b)) return true;
        if (self.ahead(dir, b, a)) return false;
        if (ea.r != eb.r) return ea.r > eb.r;
        return a < b;
    }

    /// Whether step `on` takes the walk from the vertex step `off` ended an arc at onto an
    /// arc of the same circle (its centre and radius, the given numbers).
    fn continues(self: *const Walk, off: Step, on: Step) bool {
        if (off.kind != .own_end or on.kind != .own_start or on.from != off.to) return false;
        const a = self.elements.items[off.from];
        const b = self.elements.items[on.to];
        return a.r == b.r and a.c[0] == b.c[0] and a.c[1] == b.c[1];
    }

    fn isLeftOff(self: *const Walk, from: u32, to: u32, kind: Kind) bool {
        for (self.left_off.items) |s| {
            if (s.from == from and s.to == to and s.kind == kind) return true;
        }
        return false;
    }

    /// Leaves off the steps onto arcs whose piece of the hull passes the line between
    /// their neighbours by no more than the zone; whether any was. At the zone to rounding
    /// refused. Arcs of one circle the walk passes from one to the next at the vertex
    /// between them (a smooth vertex, a seam the build split the circle at where a turn
    /// moves it, or a vertex of other edges on the circle) are one piece of the hull, its
    /// neighbours the elements before and after the run: measured each against the vertex
    /// it ends at, a round corner's arc of 2e-5 split at its seam was left off in pieces,
    /// each within the zone of its own chord, where whole it was kept (find iy), and a
    /// tangent landing on an arc's last vertex by a rounding left off a piece of no length
    /// and the walk taken again went inside the circle (find ix).
    fn leaveOff(self: *Walk) Error!bool {
        const items = self.elements.items;
        const steps = self.steps.items;
        var any = false;
        for (steps, 0..) |s, i| {
            const y = items[s.to];
            if (!y.isArc()) continue;
            // A piece after the first of a run: measured with the run, from its first
            if (s.kind == .own_start and self.continues(steps[(i + steps.len - 1) % steps.len], s)) continue;
            // The run's last piece, on across each vertex where the next arc of the circle
            // starts; the whole hull one circle's run, nothing to measure
            var end = i;
            var taken: usize = 1;
            while (taken < steps.len and self.continues(steps[(end + 1) % steps.len], steps[(end + 2) % steps.len])) {
                end = (end + 2) % steps.len;
                taken += 2;
            }
            const after = steps[(end + 1) % steps.len];
            // Its neighbours: the elements the walk leaves for the run and lands on after
            // it, past the arcs' own vertices where it starts or ends there (on their
            // circle, part of the piece: a tangent landing on an arc's first vertex to
            // rounding, or on that vertex and on along the arc, is one piece of the hull)
            const leave = if (s.kind == .own_start) steps[(i + steps.len - 1) % steps.len] else s;
            const land = if (after.kind == .own_end) steps[(end + 2) % steps.len] else after;
            // The whole hull the run and its own vertices, nothing to measure
            if (taken + 1 + @intFromBool(s.kind == .own_start) + @intFromBool(after.kind == .own_end) > steps.len) continue;
            const p = items[leave.from];
            const n = items[land.to];
            const lead = (if (leave.from == land.to)
                // Between two passes of one circle: how far it passes that circle
                vec.distance2(y.c, p.c) + y.r - p.r
            else
                height(y, self.leaving(leave), self.landing(land), self.landing(s), self.leaving(after))) orelse continue;
            const cmp = canonical.Comparison.distance(lead, self.tol.zone, scaleOf(&.{ y.c, p.c, n.c }, @max(y.r, @max(p.r, n.r))));
            switch (canonical.verdict(&.{cmp})) {
                .apart => {},
                .same => {
                    try self.left_off.append(self.allocator, s);
                    any = true;
                },
                .at_tolerance => return self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "an arc of the hull within the zone of its neighbours' line or past it, the zone to rounding", .measured = lead, .threshold = self.tol.zone }),
            }
        }
        return any;
    }

    /// How far the piece of arc `y` from `from` to `to` passes the line from `a`, where the
    /// hull leaves the element before, to `b`, where it lands on the one after (both on
    /// the hull without the arc, so the piece lies within that far of it); null where the
    /// two are one point.
    fn height(y: Element, a: Vec2, b: Vec2, from: Vec2, to: Vec2) ?f64 {
        const t = vec.sub2(b, a);
        const len = vec.length2(t);
        if (!(len > 0)) return null;
        const n: Vec2 = .{ t[1] / len, -t[0] / len };
        // The piece's support along `n`: its circle's where `n` lies within its sweep, else
        // its farther end's
        const start = trig.atan2(from[1] - y.c[1], from[0] - y.c[0]);
        const sweep = @mod(trig.atan2(to[1] - y.c[1], to[0] - y.c[0]) - start, 2 * std.math.pi);
        const along = @mod(trig.atan2(n[1], n[0]) - start, 2 * std.math.pi);
        const support = if (along <= sweep) vec.dot2(y.c, n) + y.r else @max(vec.dot2(from, n), vec.dot2(to, n));
        return support - vec.dot2(a, n);
    }

    /// The hull's outline: each step's segment, where it has one, and each arc's piece
    /// between the step onto it and the step off it.
    fn outline(self: *const Walk, edges: *std.ArrayList(overlay.InputEdge)) Error!void {
        const items = self.elements.items;
        const steps = self.steps.items;
        for (steps, 0..) |s, i| {
            const entry = self.landing(s);
            if (s.kind == .tangent) {
                const leave = self.leaving(s);
                if (!samePoint(leave, entry)) try edges.append(self.allocator, .{ .a = leave, .b = entry });
            }
            const y = items[s.to];
            if (!y.isArc()) continue;
            const exit = self.leaving(steps[(i + 1) % steps.len]);
            if (samePoint(entry, exit)) continue;
            // A piece of no length whose ends rounded past each other reads as the whole
            // circle the other way: left out, the overlay welding its ends
            const turned = (entry[0] - y.c[0]) * (exit[1] - y.c[1]) - (entry[1] - y.c[1]) * (exit[0] - y.c[0]);
            if (vec.distance2(entry, exit) <= self.tol.zone and turned < 0) continue;
            try edges.append(self.allocator, .{ .a = entry, .b = exit, .arc = .{ .c = y.c, .r = y.r, .ccw = true } });
        }
    }

    /// Where step `s` arrives on its element.
    fn landing(self: *const Walk, s: Step) Vec2 {
        const items = self.elements.items;
        return switch (s.kind) {
            .tangent => touch(items[s.to], normal(items[s.from], items[s.to])),
            .own_end => items[s.to].c,
            .own_start => items[s.from].c,
        };
    }

    /// Where step `s` leaves its element.
    fn leaving(self: *const Walk, s: Step) Vec2 {
        const items = self.elements.items;
        return switch (s.kind) {
            .tangent => touch(items[s.from], normal(items[s.from], items[s.to])),
            .own_end => items[s.to].c,
            .own_start => items[s.from].c,
        };
    }

    // The predicates on directions, each a sign of the given numbers

    /// The sign of `w·n + m₁ − m₂`, `n` the unit vector along `dir`.
    fn signAt(self: *const Walk, dir: Dir, w: Arrow, m1: f64, m2: f64) f64 {
        return switch (dir) {
            .arrow => |v| predicates.directionSign(v, w, m1, m2),
            .tangent => |t| {
                const a = self.elements.items[t[0]];
                const b = self.elements.items[t[1]];
                return predicates.tangentSign(a.c, a.r, b.c, b.r, w, m1, m2);
            },
        };
    }

    /// The sign of how far element `a`'s support passes element `x`'s along `dir`.
    fn beyond(self: *const Walk, dir: Dir, a: u32, x: u32) f64 {
        const ea = self.elements.items[a];
        const ex = self.elements.items[x];
        return self.signAt(dir, .{ .to = ea.c, .from = ex.c }, ea.r, ex.r);
    }

    /// Whether element `a`'s support passes element `x`'s along `dir` by no more than the
    /// rounding at the largest coordinate the tolerance takes (`canonical.tieToRounding`, a
    /// choice, so alike wherever the sketch lies): on the line, which a step made (a
    /// tangent point kept as a vertex) puts it on to rounding.
    fn onLine(self: *const Walk, dir: Dir, a: u32, x: u32) bool {
        const ea = self.elements.items[a];
        const ex = self.elements.items[x];
        return canonical.tieToRounding(self.tol, vec.dot2(vec.sub2(ea.c, ex.c), self.unit(dir)) + ea.r - ex.r, 0);
    }

    /// Whether element `a`, on the line of normal `dir` through element `x`'s support,
    /// touches it farther on, the way the walk turns, than `x` does, past rounding (as
    /// `onLine`): two circles touching one another and the line at one point (a round
    /// join's arc and the next) are at one place.
    fn ahead(self: *const Walk, dir: Dir, a: u32, x: u32) bool {
        const ea = self.elements.items[a];
        const ex = self.elements.items[x];
        const n = self.unit(dir);
        const along = vec.dot2(vec.sub2(ea.c, ex.c), .{ -n[1], n[0] });
        if (canonical.tieToRounding(self.tol, along, 0)) return false;
        return self.signAt(dir, .{ .to = ex.c, .from = ea.c, .turn = .left }, 0, 0) > 0;
    }

    /// Whether directions `a` and `b` are one to rounding, as far as an arc of radius `r`
    /// is moved by the turn between them (`canonical.tieToRounding`, a choice).
    fn sameWay(self: *const Walk, a: Dir, b: Dir, r: f64) bool {
        const ua = self.unit(a);
        const ub = self.unit(b);
        return vec.dot2(ua, ub) > 0 and canonical.tieToRounding(self.tol, r * (ua[0] * ub[1] - ua[1] * ub[0]), 0);
    }

    /// The unit vector along `dir`, in floating point.
    fn unit(self: *const Walk, dir: Dir) Vec2 {
        return switch (dir) {
            .arrow => |v| unit: {
                const t = vec.sub2(v.to, v.from);
                const u: Vec2 = switch (v.turn) {
                    .none => t,
                    .left => .{ -t[1], t[0] },
                    .back => .{ -t[0], -t[1] },
                    .right => .{ t[1], -t[0] },
                };
                break :unit vec.scale2(u, 1 / vec.length2(u));
            },
            .tangent => |t| normal(self.elements.items[t[0]], self.elements.items[t[1]]),
        };
    }

    /// Whether elements `a` and `b` have outer supporting lines apart.
    fn outer(self: *const Walk, a: u32, b: u32) bool {
        const ea = self.elements.items[a];
        const eb = self.elements.items[b];
        return predicates.outerTangents(ea.c, ea.r, eb.c, eb.r);
    }

    /// The sign of `a × b`; one of the two an arrow (no decision here compares two lines
    /// supporting circles with each other, which would take two square roots).
    fn cross(self: *const Walk, a: Dir, b: Dir) f64 {
        return switch (a) {
            .arrow => |v| self.signAt(b, v.left(), 0, 0),
            .tangent => switch (b) {
                .arrow => |v| -self.signAt(a, v.left(), 0, 0),
                .tangent => unreachable,
            },
        };
    }

    /// Where `d` lies counter-clockwise from `ref`: 0 along it, 1 within the half turn, 2
    /// opposite, 3 past the half turn.
    fn quadrant(self: *const Walk, ref: Arrow, d: Dir) u3 {
        const across = self.signAt(d, ref.left(), 0, 0);
        if (across > 0) return 1;
        if (across < 0) return 3;
        return if (self.signAt(d, ref, 0, 0) > 0) 0 else 2;
    }

    /// Whether `a` comes strictly before `b` turning counter-clockwise from `ref`; with
    /// `ref_last`, `ref` itself is the last direction (the end of an arc's range).
    fn before(self: *const Walk, ref: Arrow, a: Dir, b: Dir, ref_last: bool) bool {
        var qa = self.quadrant(ref, a);
        var qb = self.quadrant(ref, b);
        if (ref_last and qa == 0) qa = 4;
        if (ref_last and qb == 0) qb = 4;
        if (qa != qb) return qa < qb;
        if (qa % 2 == 0) return false;
        return self.cross(a, b) > 0;
    }

    /// Whether `d` lies within arc `a`'s range, its ends included.
    fn inRange(self: *const Walk, a: Element, d: Dir) bool {
        return self.quadrant(self.first(a), d) == 0 or !self.before(self.first(a), .{ .arrow = self.last(a) }, d, false);
    }

    /// The direction of arc `a`'s first vertex from its centre.
    fn first(self: *const Walk, a: Element) Arrow {
        return .{ .to = self.elements.items[a.start].c, .from = a.c };
    }

    /// The direction of arc `a`'s last vertex from its centre.
    fn last(self: *const Walk, a: Element) Arrow {
        return .{ .to = self.elements.items[a.end].c, .from = a.c };
    }
};

/// The unit outward normal of the line supporting `a` and `b` where `b` takes over
/// counter-clockwise (`predicates.tangentSign`'s `n`), in floating point.
fn normal(a: Element, b: Element) Vec2 {
    const d = vec.sub2(b.c, a.c);
    const k = a.r - b.r;
    const dd = vec.dot2(d, d);
    const root = @sqrt(@max(dd - k * k, 0));
    return .{ (k * d[0] + root * d[1]) / dd, (k * d[1] - root * d[0]) / dd };
}

/// Where element `e` touches a line of outward normal `n` supporting it.
fn touch(e: Element, n: Vec2) Vec2 {
    if (e.r == 0) return e.c;
    return vec.addScaled2(e.c, n, e.r);
}

/// The size distances among these points and a radius are rounded at.
fn scaleOf(points: []const Vec2, r: f64) f64 {
    var m = r;
    for (points) |p| m = @max(m, @max(@abs(p[0]), @abs(p[1])));
    return m;
}

/// Whether the circle about `c` of radius `r` lies inside the counter-clockwise convex ring
/// by more than rounding from every side's line.
fn insideRing(ring: []const Vec2, c: Vec2, r: f64) bool {
    const margin = canonical.roundingAt(scaleOf(ring, 0) + scaleOf(&.{c}, r));
    for (ring, 0..) |p, i| {
        const q = ring[(i + 1) % ring.len];
        const side = vec.sub2(q, p);
        const len = vec.length2(side);
        const height = (side[0] * (c[1] - p[1]) - side[1] * (c[0] - p[0])) / len;
        if (!(height >= r + margin)) return false;
    }
    return true;
}

/// The convex hull of `points` counter-clockwise, by the monotone chain (de Berg §1.1),
/// the exact orientation predicate deciding each turn; collinear points on the hull are
/// left out. Owned by `allocator`.
pub fn hullOf(allocator: std.mem.Allocator, points: []const Vec2) Error![]Vec2 {
    const sorted = try allocator.dupe(Vec2, points);
    defer allocator.free(sorted);
    std.mem.sort(Vec2, sorted, {}, lexicographic);
    var ring = std.ArrayList(Vec2).empty;
    defer ring.deinit(allocator);
    // The lower chain, then the upper, each dropping what would turn right or go straight
    for (sorted) |p| {
        if (ring.items.len > 0 and samePoint(ring.items[ring.items.len - 1], p)) continue;
        while (ring.items.len >= 2 and predicates.orient2d(ring.items[ring.items.len - 2], ring.items[ring.items.len - 1], p) <= 0) _ = ring.pop();
        try ring.append(allocator, p);
    }
    const lower = ring.items.len;
    var i = sorted.len;
    while (i > 1) {
        i -= 1;
        const p = sorted[i - 1];
        if (samePoint(ring.items[ring.items.len - 1], p)) continue;
        while (ring.items.len > lower and predicates.orient2d(ring.items[ring.items.len - 2], ring.items[ring.items.len - 1], p) <= 0) _ = ring.pop();
        try ring.append(allocator, p);
    }
    // The upper chain ends where the lower began
    if (ring.items.len > 1) _ = ring.pop();
    return ring.toOwnedSlice(allocator);
}

fn lexicographic(_: void, a: Vec2, b: Vec2) bool {
    if (a[0] != b[0]) return a[0] < b[0];
    return a[1] < b[1];
}

fn samePoint(a: Vec2, b: Vec2) bool {
    return a[0] == b[0] and a[1] == b[1];
}
