//! The convex hull of sketches (docs/architecture.md §7.5): the exact hull of their
//! vertices and arcs, its boundary the arcs' own circles where they lie on it, joined by
//! segments on lines supporting both ends. Turned or mirrored, the sketches give the same
//! hull turned or mirrored: no axis of the frame decides any part of it.
//!
//! The hull is the upper envelope of the elements' support functions over the circle of
//! directions (Rappaport's hull of discs, Devillers and Golin's envelope; the research
//! notes `hull-of-arcs.md`, 2026-12-11). Four steps, each decision in one place:
//!
//! 1. Elements, from provenance, no number asked: one element per circle record (a run of
//!    the record's arcs), so a seam or a smooth vertex is no end of anything; only convex
//!    arcs of outer loops (an arc whose face lies inside its circle; a concave arc's or a
//!    hole's interior is never on the hull); each vertex a point whose domain of
//!    directions is the circle less the domains of the runs' chains it ends (it never
//!    competes with its own arcs, whichever side of their circle the rounding put it; with
//!    another chain of the same circle it competes as with any arc, find kd), a vertex a
//!    run passes through no element at all. A run's end whose own vertex lies strictly
//!    inside its circle (an exact sign) ends at the arc's own end instead, the circle's
//!    point along `v − c`, a point with the vertex's cone beside it (`Walk.addEnds`): the
//!    run's height at its domain's end is that point's, so nothing passes over it unseen
//!    (find jj). An element's support along `n` is `c·n + r` on its domain.
//! 2. D27 before the walk, on heights (`Walk.bind`): an element whose circle reaches past
//!    a larger run's circle by no more than the zone (a vertex the zone off an arc, the
//!    bump √(2rδ) long; a circle touching another from inside, find ix's) is bound to it,
//!    its domain losing the run's, where it is above the circle at none of the run's
//!    domain ends; at the zone to rounding refused `at_tolerance`. One that crosses an end
//!    would stand above it alone, and binds only as a point of the arcs (a vertex ending
//!    no run, within the zone of the arcs themselves: no element), else stays one (find
//!    jk). Then the elements inside the hull of the vertices (less the points of arcs) are
//!    no candidates (exact).
//! 3. The walk (`Walk.walk`), exact, with no window: the current element is the exact
//!    maximum just past the walk's direction. The next event, the earliest turning
//!    counter-clockwise, is the current's domain ending, or another element overtaking it:
//!    at the line supporting both (`predicates.tangentSign`), or at its own domain's start
//!    where it is above already. Where it happens the new current is the maximum just past
//!    it, by value, then slope, then the larger radius, then the first element: exact
//!    signs of the given numbers, a total order fixed by the geometry, so a turn changes
//!    nothing and a mirror picks the mirror image. No two supporting lines are compared
//!    with each other (two square roots): two lines from the current are ordered by where
//!    each element is above the current, an arc of directions centred on the element's
//!    greatest lead (`Walk.order`). The walk closes within twice its elements and domain
//!    ends (asserted; not closing is a bug, not an input).
//! 4. Points last, then D27 on the output (`Walk.outline`): tangent points in floating
//!    point, a run's end's point where its domain ends there, and an arc piece whose
//!    sagitta over its own chord is within the zone is that chord; at the zone to rounding
//!    refused. Points against lines are left to the sheet's build (D28's fourth
//!    exception). The outline is filled as `primitives.outlines` fills one
//!    (`sketch_boolean.evenOddEdges`), the overlay welding what lies within the zone.

const std = @import("std");
const vec = @import("../math/vec.zig");
const predicates = @import("../math/predicates.zig");
const trig = @import("../math/trig.zig");
const canonical = @import("../geometry/canonical.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const body_mod = @import("../topology/body.zig");
const smooth_mod = @import("../topology/smooth.zig");
const traverse = @import("../topology/traverse.zig");
const work = @import("../work.zig");
const scan = @import("../spatial/scan.zig");
const Bvh = @import("../spatial/bvh.zig").Bvh;
const Box3 = @import("../geometry/types.zig").Box3;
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
/// The events the walk may take per element and per domain end, and more: the envelope of
/// partial support functions has fewer pieces (asserted).
const EVENTS_PER_PIECE = 4;
const EVENTS_SLACK = 16;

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
        try w.collect(sheet);
    }
    w.tol = tol;
    try w.bind();
    try w.choose();
    try options.checkCancel();
    try w.walk();
    if (w.pieces.items.len < 2 and !w.whole()) return degenerate(diag, w.pieces.items.len);
    var edges = std.ArrayList(overlay.InputEdge).empty;
    defer edges.deinit(allocator);
    try w.outline(&edges);
    if (edges.items.len < 2) return degenerate(diag, edges.items.len);
    var sheet = try sketch_boolean.evenOddEdges(allocator, tol, &.{edges.items}, diag);
    errdefer sheet.deinit();
    if (sheet.isEmpty()) return degenerate(diag, w.pieces.items.len);
    return sheet;
}

fn degenerate(diag: *Diagnostics, count: usize) Error {
    return diag.fail(error.Degenerate, .{ .code = .empty_input, .label = "the hull: fewer than three points off one line", .measured = @floatFromInt(count), .threshold = 3 });
}

/// An end of a domain interval: its direction, and the point (an element) it points at
/// from the run's centre where the interval ends at the run's own vertex: that vertex, or
/// the arc's own end on its circle where the vertex lies inside it (`Walk.addEnds`).
const End = struct { at: Arrow, vertex: u32 = NONE };

/// A domain interval, counter-clockwise from `from` to `to`: the element supports the hull
/// just past each direction from `from` on, and not past `to`.
const Interval = struct { from: End, to: End };

/// A chain of a run's arcs that a vertex ends: the run, and its chain's interval.
const Own = struct { run: u32, interval: u32 };

/// A convex arc of an outer loop: its sheet vertices, their points, and their elements
/// (`NONE` for a smooth vertex).
const Arc = struct { from: u32, to: u32, a: Vec2, b: Vec2, elem_a: u32, elem_b: u32 };

fn endingAt(arcs: []const Arc, v: u32) ?usize {
    for (arcs, 0..) |arc, i| if (arc.to == v) return i;
    return null;
}

fn startingAt(arcs: []const Arc, used: []const bool, v: u32) ?usize {
    for (arcs, used, 0..) |arc, u, i| if (!u and arc.from == v) return i;
    return null;
}

/// A vertex (radius 0) or a run of a circle record's convex arcs: its centre and radius,
/// its domain of directions (`full`, or its intervals), and a run's arcs (their ends,
/// counter-clockwise).
const Element = struct {
    c: Vec2,
    r: f64 = 0,
    run: bool = false,
    full: bool = true,
    intervals: std.ArrayList(Interval) = .empty,
    pieces: std.ArrayList([2]Vec2) = .empty,
    /// The runs' chains this vertex ends (a vertex's own arcs).
    own: std.ArrayList(Own) = .empty,
    /// Whether the walk asks it.
    candidate: bool = true,
    /// A vertex's point (`Walk.points`), and whether it is a point of some run's arcs
    /// (`Walk.bind`): no element, nor a point of the vertices' hull.
    point: u32 = NONE,
    of_arcs: bool = false,
    /// What a vertex's point was computed at (`types.Vertex.computed_at`).
    computed_at: f64 = 0,

    fn empty(self: Element) bool {
        return !self.full and self.intervals.items.len == 0;
    }

    fn deinit(self: *Element, allocator: std.mem.Allocator) void {
        self.intervals.deinit(allocator);
        self.pieces.deinit(allocator);
        self.own.deinit(allocator);
    }
};

/// A direction: an arrow (a domain end, the start), or the outward normal of the line
/// supporting element `[0]` and element `[1]` where the second takes over counter-
/// clockwise (`predicates.tangentSign`).
const Dir = union(enum) {
    arrow: Arrow,
    tangent: [2]u32,
};

/// An event of the walk: its direction, the element whose domain end or start it is or
/// that overtakes the current there (`owner`), the vertex an arrow points at where it is
/// the owner's own, and for an overtake at a supporting line whether the element is below
/// the current just past the walk's direction (`first`: this is where it first passes) or
/// above it there but not defined (`again`: it falls behind and passes again here).
const Event = struct {
    dir: Dir,
    owner: u32 = NONE,
    vertex: u32 = NONE,
    kind: Kind = .arrow,

    const Kind = enum { arrow, first, again };
};

/// Where an element supports the hull, and what that point was computed at
/// (`types.Vertex.computed_at`).
const Support = struct { p: Vec2, computed_at: f64 };

/// A piece of the hull: element `elem` from event `from` to event `to`.
const Piece = struct { elem: u32, from: Event, to: Event };

const Order = enum { before, same, after };

/// Where element `b` is above element `x`: nowhere, everywhere, or on an arc of directions
/// between their supporting lines (`interval`, centred on `b`'s greatest lead over `x`).
const Above = enum { none, all, interval };

/// The runs an element may be bound to (`Walk.bind`): those whose circle, the zone wider, holds its
/// centre, since an element reaches past a circle by no less than its centre does.
const Runs = struct {
    tree: Bvh,
    /// The element of each box.
    of: []u32,
    found: std.ArrayList(u32) = .empty,
    failed: bool = false,

    fn init(allocator: std.mem.Allocator, tol: Tolerance, elements: []const Element) Error!Runs {
        var boxes: std.ArrayList(Box3) = .empty;
        defer boxes.deinit(allocator);
        var of: std.ArrayList(u32) = .empty;
        errdefer of.deinit(allocator);
        for (elements, 0..) |e, i| {
            if (!e.run or e.empty()) continue;
            const c = vec.Vec3{ e.c[0], e.c[1], 0 };
            // The zone, and as much again for what is at it to rounding
            try boxes.append(allocator, (Box3{ .min = c, .max = c }).inflated(e.r + 2 * tol.zone));
            try of.append(allocator, @intCast(i));
        }
        const owned = try of.toOwnedSlice(allocator);
        errdefer allocator.free(owned);
        return .{ .tree = try Bvh.build(allocator, boxes.items), .of = owned };
    }

    fn deinit(self: *Runs, allocator: std.mem.Allocator) void {
        self.tree.deinit(allocator);
        allocator.free(self.of);
        self.found.deinit(allocator);
    }

    /// The runs near `p`, in the elements' order.
    fn about(self: *Runs, allocator: std.mem.Allocator, p: Vec2) Error![]const u32 {
        if (scan.scanning()) return self.of;
        self.found.clearRetainingCapacity();
        const Ask = struct {
            runs: *Runs,
            allocator: std.mem.Allocator,
            fn visit(ask: @This(), item: u32) bool {
                ask.runs.found.append(ask.allocator, ask.runs.of[item]) catch {
                    ask.runs.failed = true;
                    return false;
                };
                return true;
            }
        };
        const at = vec.Vec3{ p[0], p[1], 0 };
        self.tree.query(.{ .min = at, .max = at }, Ask{ .runs = self, .allocator = allocator }, Ask.visit);
        if (self.failed) return error.OutOfMemory;
        std.mem.sort(u32, self.found.items, {}, std.sort.asc(u32));
        return self.found.items;
    }
};

const Walk = struct {
    allocator: std.mem.Allocator,
    diag: *Diagnostics,
    tol: Tolerance = undefined,
    elements: std.ArrayList(Element) = .empty,
    /// Every vertex's point, for the hull of the vertices.
    points: std.ArrayList(Vec2) = .empty,
    candidates: std.ArrayList(u32) = .empty,
    /// Where every candidate is a corner of the vertices' hull defined all round, each element's
    /// next corner about it, the one element that overtakes it; else empty.
    next: []u32 = &.{},
    pieces: std.ArrayList(Piece) = .empty,

    fn deinit(self: *Walk) void {
        for (self.elements.items) |*e| e.deinit(self.allocator);
        self.elements.deinit(self.allocator);
        self.points.deinit(self.allocator);
        self.candidates.deinit(self.allocator);
        self.pieces.deinit(self.allocator);
        self.allocator.free(self.next);
    }

    // Step 1: the elements, by provenance

    /// The sketch's vertices as points (a smooth vertex none: a place the build chose on
    /// its circle), its convex arcs of outer loops as runs, one a circle record.
    fn collect(self: *Walk, sheet: *const Body) Error!void {
        const allocator = self.allocator;
        const at = try allocator.alloc(u32, sheet.vertices.items.len);
        defer allocator.free(at);
        var smooth = try smooth_mod.Smooth.init(allocator, sheet);
        defer smooth.deinit(allocator);
        for (sheet.vertices.items, at, 0..) |v, *index, i| {
            index.* = NONE;
            if (v.tombstone) continue;
            const p = sheet.geometry.point(v.point);
            const point: u32 = @intCast(self.points.items.len);
            try self.points.append(allocator, .{ p[0], p[1] });
            if (smooth.at(@fromBackingInt(@intCast(i)))) continue;
            index.* = @intCast(self.elements.items.len);
            try self.elements.append(allocator, .{ .c = .{ p[0], p[1] }, .point = point, .computed_at = v.computed_at });
        }
        // The convex arcs of the outer loops (the face to an arc's left inside its
        // circle), by circle record
        var runs = std.AutoArrayHashMapUnmanaged(u32, std.ArrayList(Arc)).empty;
        defer {
            for (runs.values()) |*list| list.deinit(allocator);
            runs.deinit(allocator);
        }
        var shells = traverse.Shells.init(sheet);
        while (shells.next() catch return corrupt(self.diag)) |s| {
            var faces = traverse.Faces.init(sheet, s);
            while (faces.next() catch return corrupt(self.diag)) |f| {
                const down = try sketch_boolean.facesDown(sheet, f, self.diag);
                var it = traverse.Coedges.init(sheet, sheet.face(f).first_loop);
                while (it.next() catch return corrupt(self.diag)) |ci| {
                    const e = sheet.edge(sheet.coedge(ci).edge);
                    switch (sheet.geometry.curve(e.curve)) {
                        .line => {},
                        .circle => {
                            if (e.start == e.end) return self.diag.fail(error.NotRepresentable, .{ .code = .not_implemented, .label = "a sketch arc that is a whole circle on one vertex" });
                            // The way that has the face on its left
                            const given = try sketch_boolean.inputEdge(sheet, ci, self.diag);
                            const input = if (down) given.reversed() else given;
                            if (!input.arc.?.ccw) continue;
                            const from = if (down) sheet.coedgeEnd(ci) else sheet.coedgeStart(ci);
                            const to = if (down) sheet.coedgeStart(ci) else sheet.coedgeEnd(ci);
                            const gop = try runs.getOrPut(allocator, @bitCast(e.curve));
                            if (!gop.found_existing) gop.value_ptr.* = .empty;
                            try gop.value_ptr.append(allocator, .{
                                .from = @backingInt(from),
                                .to = @backingInt(to),
                                .a = input.a,
                                .b = input.b,
                                .elem_a = at[@backingInt(from)],
                                .elem_b = at[@backingInt(to)],
                            });
                        },
                        .ellipse, .nurbs => return self.diag.fail(error.NotRepresentable, .{ .code = .not_implemented, .label = "a sketch edge that is neither a line nor an arc" }),
                    }
                }
            }
        }
        for (runs.keys(), runs.values()) |key, arcs| {
            const circle = sheet.geometry.curve(@bitCast(key)).circle;
            try self.addRun(.{ circle.c[0], circle.c[1] }, circle.r, arcs.items);
        }
        try self.addEnds();
    }

    /// Each run's ends where its own vertex lies strictly inside its circle (the exact sign
    /// of `|v − c| − r`): the arc's own end, the circle's point along `v − c` (in floating
    /// point, as a tangent point), a point with the vertex's cone, which the run's interval
    /// ends at instead. The run's height at its domain's end is that point's, so past it
    /// the point stands until something overtakes it, exactly; a vertex the rounding put
    /// under its circle, with another element between them along the end's direction, was
    /// the arc's end, and the hull turned right there (find jj). A vertex on or outside its
    /// circle holds the circle's point there (above it within a quarter turn), as it is.
    fn addEnds(self: *Walk) Error!void {
        const allocator = self.allocator;
        const count = self.elements.items.len;
        for (0..count) |ri| {
            if (!self.elements.items[ri].run) continue;
            for (0..self.elements.items[ri].intervals.items.len) |k| for ([_]bool{ false, true }) |at_to| {
                const run = self.elements.items[ri];
                const iv = run.intervals.items[k];
                const end = if (at_to) iv.to else iv.from;
                if (end.vertex == NONE) continue;
                const v = self.elements.items[end.vertex];
                const radial = Arrow{ .to = v.c, .from = run.c };
                if (!(predicates.directionSign(radial, radial, 0, run.r) < 0)) continue;
                var point: Element = .{ .c = vec.addScaled2(run.c, unitOf(radial), run.r), .point = @intCast(self.points.items.len), .computed_at = circleReach(run) };
                try self.points.append(allocator, point.c);
                const index: u32 = @intCast(self.elements.items.len);
                point.own.appendSlice(allocator, v.own.items) catch |err| {
                    point.deinit(allocator);
                    return err;
                };
                self.elements.append(allocator, point) catch |err| {
                    point.deinit(allocator);
                    return err;
                };
                const ends = &self.elements.items[ri].intervals.items[k];
                if (at_to) ends.to.vertex = index else ends.from.vertex = index;
            };
        }
    }

    /// A run of a circle's convex arcs: its arcs joined where one ends at the vertex the
    /// next starts at (a smooth vertex, or a vertex of other edges: a point of the arc, no
    /// element), each chain an interval of directions, a chain closing on itself the whole
    /// circle; each vertex at a chain's end a vertex of the run.
    fn addRun(self: *Walk, c: Vec2, r: f64, arcs: []const Arc) Error!void {
        const allocator = self.allocator;
        const index: u32 = @intCast(self.elements.items.len);
        var run: Element = .{ .c = c, .r = r, .run = true, .full = false };
        errdefer run.deinit(allocator);
        for (arcs) |arc| try run.pieces.append(allocator, .{ arc.a, arc.b });
        const used = try allocator.alloc(bool, arcs.len);
        defer allocator.free(used);
        @memset(used, false);
        // Chains from their heads (no arc ends where they start), then the cycles
        for ([_]bool{ true, false }) |heads_only| {
            for (arcs, 0..) |head, h| {
                if (used[h]) continue;
                if (heads_only and endingAt(arcs, head.from) != null) continue;
                used[h] = true;
                var last = h;
                while (startingAt(arcs, used, arcs[last].to)) |next| {
                    if (arcs[next].elem_a != NONE) self.elements.items[arcs[next].elem_a].candidate = false;
                    used[next] = true;
                    last = next;
                }
                if (!heads_only) {
                    // A cycle: the whole circle, its vertices points of it
                    if (head.elem_a != NONE) self.elements.items[head.elem_a].candidate = false;
                    run.full = true;
                    continue;
                }
                const own: Own = .{ .run = index, .interval = @intCast(run.intervals.items.len) };
                try run.intervals.append(allocator, .{
                    .from = .{ .at = .{ .to = head.a, .from = c }, .vertex = head.elem_a },
                    .to = .{ .at = .{ .to = arcs[last].b, .from = c }, .vertex = arcs[last].elem_b },
                });
                for ([_]u32{ head.elem_a, arcs[last].elem_b }) |v| {
                    if (v != NONE) try self.elements.items[v].own.append(allocator, own);
                }
            }
        }
        if (run.full) run.intervals.clearRetainingCapacity();
        try self.elements.append(allocator, run);
    }

    // Step 2: D27 before the walk

    /// Each vertex's domain the circle less its own chains' (`ownChain`: not the run's other
    /// chains, where the vertex is no end of the arcs, find kd); then D27 against each larger run
    /// (or an equal one listed first; by the runs' domains as collected, so the order binds
    /// nothing), at the zone to rounding refused. An element whose circle reaches past the
    /// run's circle by no more than the zone (`|c − c'| + r − R`, the bump's height, well
    /// conditioned; `onArc` was its case of a vertex) and is above it at none of the run's
    /// domain ends (exact signs: its bump lies over the run's arcs, or off them) is bound to
    /// it, its domain less the run's: what it loses is within that height of the arcs.
    /// Where it is above the circle at an end, its bump crosses the arcs' end, and less the
    /// run's domain it would stand above that end alone, the hull stepping down onto the
    /// arc there (find jk). It is then bound only as a point of the arcs (`pointOfArcs`):
    /// a vertex that ends no run, within the zone of the arcs themselves, is no element;
    /// anything else stays one, and the walk takes its tangent to the run, exactly.
    fn bind(self: *Walk) Error!void {
        const items = self.elements.items;
        for (items) |*e| {
            if (e.run or !e.candidate) continue;
            for (e.own.items) |own| {
                var chain = try self.ownChain(own);
                defer chain.deinit(self.allocator);
                try self.subtract(e, &chain);
            }
        }
        // The runs' domains as collected
        var originals = std.ArrayList(Element).empty;
        defer {
            for (originals.items) |*o| o.intervals.deinit(self.allocator);
            originals.deinit(self.allocator);
        }
        for (items) |e| {
            var copy: Element = .{ .c = e.c, .r = e.r, .run = e.run, .full = e.full };
            try copy.intervals.appendSlice(self.allocator, e.intervals.items);
            try originals.append(self.allocator, copy);
        }
        var runs = try Runs.init(self.allocator, self.tol, originals.items);
        defer runs.deinit(self.allocator);
        for (items, 0..) |*b, bi| {
            if (!b.candidate or b.empty()) continue;
            // Whether it is a point of some run's arcs, over every run it crosses the end of
            var of_arcs: canonical.Verdict = .apart;
            for (try runs.about(self.allocator, b.c)) |ai| {
                const a = originals.items[ai];
                work.add(.sketch_hull, 1);
                if (ai == bi) continue;
                if (b.r > a.r or (b.r == a.r and bi < ai)) continue;
                if (ownsRun(b, ai)) continue;
                const reach = vec.distance2(b.c, a.c) + b.r - a.r;
                const cmp = canonical.Comparison.distance(reach, self.tol.zone, @max(circleReach(a), circleReach(b.*)));
                const verdict = canonical.verdict(&.{cmp});
                if (verdict == .apart) continue;
                if (crossesEnd(self.tol, &a, b)) {
                    if (!b.run and b.own.items.len == 0) of_arcs = canonical.either(of_arcs, self.pointOfArcs(&a, b.c));
                    continue;
                }
                switch (verdict) {
                    .apart => unreachable,
                    .same => try self.subtract(b, &a),
                    .at_tolerance => return self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "a vertex or an arc of the hull within the zone of a larger arc's circle, the zone to rounding", .measured = reach, .threshold = self.tol.zone }),
                }
            }
            switch (of_arcs) {
                .apart => {},
                .same => {
                    b.full = false;
                    b.intervals.clearRetainingCapacity();
                    b.of_arcs = true;
                },
                .at_tolerance => |cmp| return self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "a vertex of the hull within the zone of an arc's end, the zone to rounding", .measured = cmp.measured, .threshold = self.tol.zone }),
            }
        }
        for (items) |*e| {
            if (e.empty()) e.candidate = false;
        }
    }

    /// The chain `own` names as an element of its own: its run's circle, and that chain's
    /// interval alone (the whole circle where the run closes on itself). A vertex ending
    /// one chain of a circle is no end of its other chains: less the whole run, it stood
    /// above the gap to the next chain alone, and where that chain began the hull stepped
    /// down onto its circle, turning right (find kd: a vertex the rounding put outside its
    /// circle, its tangent to the next chain left to the walk, exactly).
    fn ownChain(self: *const Walk, own: Own) Error!Element {
        const run = self.elements.items[own.run];
        var chain: Element = .{ .c = run.c, .r = run.r, .run = true, .full = run.full };
        if (!run.full) try chain.intervals.append(self.allocator, run.intervals.items[own.interval]);
        return chain;
    }

    /// Whether point `p`, outside run `a`'s circle, lies within the zone of its arcs (OCCT's
    /// vertex on an edge: by its projection within the edge's range, else on the edge's end
    /// vertex): its height off the circle where its direction from the centre lies in the
    /// run's domain (its foot on an arc), else its distance to the nearer of the arcs' own
    /// ends on the circle (`c + r·unit`, as `addEnds` takes them). Its distance to the arcs
    /// is continuous across an end, so one comparison decides it, and the hull without it
    /// is short of it by that distance at most.
    fn pointOfArcs(self: *const Walk, a: *const Element, p: Vec2) canonical.Verdict {
        var distance: f64 = std.math.inf(f64);
        if (defined(self.elements.items, a, .{ .arrow = .{ .to = p, .from = a.c } })) {
            distance = vec.distance2(p, a.c) - a.r;
        } else for (a.intervals.items) |iv| for ([_]Arrow{ iv.from.at, iv.to.at }) |end| {
            distance = @min(distance, vec.distance2(p, vec.addScaled2(a.c, unitOf(end), a.r)));
        };
        return canonical.verdict(&.{canonical.Comparison.distance(distance, self.tol.zone, @max(circleReach(a.*), overlay.magnitude2(p)))});
    }

    /// Element `b`'s domain less element `a`'s: cut at every end of either, each piece kept
    /// where `b` is defined and `a` is not (exact orders of the ends' arrows).
    fn subtract(self: *Walk, b: *Element, a: *const Element) Error!void {
        if (a.empty() or b.empty()) return;
        if (a.full) {
            b.full = false;
            b.intervals.clearRetainingCapacity();
            return;
        }
        var cuts = std.ArrayList(End).empty;
        defer cuts.deinit(self.allocator);
        for ([_]*const Element{ b, a }) |e| {
            if (e.full) continue;
            for (e.intervals.items) |iv| {
                try cuts.append(self.allocator, iv.from);
                try cuts.append(self.allocator, iv.to);
            }
        }
        const ref = cuts.items[0].at;
        std.mem.sort(End, cuts.items, ArrowSort{ .ref = ref }, ArrowSort.lessThan);
        // One cut per direction
        var unique = std.ArrayList(End).empty;
        defer unique.deinit(self.allocator);
        for (cuts.items) |cut| {
            if (unique.items.len > 0 and sameDirection(unique.items[unique.items.len - 1].at, cut.at)) continue;
            try unique.append(self.allocator, cut);
        }
        if (unique.items.len > 1 and sameDirection(unique.items[0].at, unique.items[unique.items.len - 1].at)) _ = unique.pop();
        var result = std.ArrayList(Interval).empty;
        errdefer result.deinit(self.allocator);
        const n = unique.items.len;
        const kept = try self.allocator.alloc(bool, n);
        defer self.allocator.free(kept);
        for (unique.items, kept) |cut, *keep| {
            const d = Dir{ .arrow = cut.at };
            keep.* = defined(self.elements.items, b, d) and !defined(self.elements.items, a, d);
        }
        var all = true;
        for (kept) |k| all = all and k;
        if (all) {
            b.full = true;
            b.intervals.clearRetainingCapacity();
            return;
        }
        for (0..n) |i| {
            if (!kept[i] or kept[(i + n - 1) % n]) continue;
            var j = i;
            while (kept[(j + 1) % n]) j = (j + 1) % n;
            try result.append(self.allocator, .{ .from = ownEnd(b, unique.items[i]), .to = ownEnd(b, unique.items[(j + 1) % n]) });
        }
        b.intervals.deinit(self.allocator);
        b.intervals = result;
        b.full = false;
    }

    /// The elements the walk asks: none with an empty domain; no vertex inside the hull of
    /// the vertices, nor a run inside it by its radius (exact; the vertices are the input,
    /// so what is strictly inside them is off the hull).
    fn choose(self: *Walk) Error!void {
        // The vertices but those that are points of arcs: the hull is short of them
        const kept = try self.allocator.alloc(bool, self.points.items.len);
        defer self.allocator.free(kept);
        @memset(kept, true);
        for (self.elements.items) |e| if (e.of_arcs) {
            kept[e.point] = false;
        };
        var points = std.ArrayList(Vec2).empty;
        defer points.deinit(self.allocator);
        for (self.points.items, kept) |p, k| if (k) try points.append(self.allocator, p);
        const ring = try hullOf(self.allocator, points.items);
        defer self.allocator.free(ring);
        // Each corner of theirs, and the first element there
        var corners = std.AutoArrayHashMapUnmanaged([2]u64, u32).empty;
        defer corners.deinit(self.allocator);
        for (ring) |p| try corners.put(self.allocator, .{ @bitCast(p[0]), @bitCast(p[1]) }, NONE);
        var alone = ring.len >= 3;
        for (self.elements.items, 0..) |*e, i| {
            if (!e.candidate) continue;
            const corner = if (e.run) null else corners.getPtr(.{ @bitCast(e.c[0]), @bitCast(e.c[1]) });
            if (!e.run and corner == null) e.candidate = false;
            if (e.run and ring.len >= 3 and insideRing(ring, e.c, e.r)) e.candidate = false;
            if (!e.candidate) continue;
            try self.candidates.append(self.allocator, @intCast(i));
            alone = alone and !e.run and e.full;
            if (corner) |first| first.* = @min(first.*, @as(u32, @intCast(i)));
        }
        const about = corners.values();
        for (about) |i| alone = alone and i != NONE;
        if (!alone or scan.scanning()) return;
        self.next = try self.allocator.alloc(u32, self.elements.items.len);
        @memset(self.next, NONE);
        for (about, 0..) |i, k| self.next[i] = about[(k + 1) % about.len];
    }

    // Step 3: the walk

    /// The walk round the hull counter-clockwise from `START`: the current element the
    /// maximum just past the walk's direction, each event's new current the maximum just
    /// past it, until the walk passes `START` again.
    fn walk(self: *Walk) Error!void {
        const start: Event = .{ .dir = .{ .arrow = START } };
        const first = self.maxAt(start.dir) orelse return;
        var current = first;
        var phi = start;
        var intervals: usize = 0;
        for (self.candidates.items) |i| intervals += self.elements.items[i].intervals.items.len;
        const limit = EVENTS_PER_PIECE * (self.candidates.items.len + intervals) + EVENTS_SLACK;
        while (true) {
            std.debug.assert(self.pieces.items.len <= limit);
            const next = self.nextEvent(current, phi) orelse {
                // Nothing ends or passes the current: it is the hull alone
                std.debug.assert(self.pieces.items.len == 0);
                try self.pieces.append(self.allocator, .{ .elem = current, .from = start, .to = start });
                return;
            };
            if (self.arrowBefore(current, phi.dir, next, START)) {
                // Past `START` within the current's piece: the first piece is the current's
                // from `START`, so it runs from `phi`
                std.debug.assert(current == first);
                if (self.pieces.items.len == 0) {
                    try self.pieces.append(self.allocator, .{ .elem = current, .from = start, .to = start });
                } else self.pieces.items[0].from = phi;
                return;
            }
            if (self.along(next, START)) {
                // At `START`: the last piece ends where the first begins
                std.debug.assert(self.maxAt(next.dir) == first);
                try self.pieces.append(self.allocator, .{ .elem = current, .from = phi, .to = start });
                return;
            }
            try self.pieces.append(self.allocator, .{ .elem = current, .from = phi, .to = next });
            current = if (self.next.len > 0) next.owner else self.maxAt(next.dir) orelse unreachable;
            phi = next;
        }
    }

    /// Whether the hull is one element all round (a disc alone).
    fn whole(self: *const Walk) bool {
        if (self.pieces.items.len != 1) return false;
        const e = self.elements.items[self.pieces.items[0].elem];
        return e.run and e.full;
    }

    /// The candidate supporting the hull just past `dir`: the greatest by `aboveAt` among
    /// those defined there.
    fn maxAt(self: *const Walk, dir: Dir) ?u32 {
        var best: ?u32 = null;
        for (self.candidates.items) |i| {
            if (!defined(self.elements.items, &self.elements.items[i], dir)) continue;
            if (best == null or self.aboveAt(i, best.?, dir)) best = i;
        }
        return best;
    }

    /// The next event from element `x`, the maximum just past `phi`: its domain's end, or
    /// the earliest overtake by another candidate; null where neither comes. Of corners alone the
    /// next about the vertices' hull is asked, no other: the walk of a gear's 12,800 asked each of
    /// every other (find uw).
    fn nextEvent(self: *const Walk, x: u32, phi: Event) ?Event {
        work.add(.sketch_hull, 1);
        if (self.next.len > 0) return self.entry(x, self.next[x], phi.dir);
        var best: ?Event = self.domainEnd(x, phi.dir);
        for (self.candidates.items) |b| {
            if (b == x) continue;
            work.add(.sketch_hull, 1);
            const e = self.entry(x, b, phi.dir) orelse continue;
            if (best == null or self.order(x, phi.dir, e, best.?) == .before) best = e;
        }
        return best;
    }

    /// Where element `x`'s domain interval holding the walk's direction ends.
    fn domainEnd(self: *const Walk, x: u32, phi: Dir) ?Event {
        const e = &self.elements.items[x];
        if (e.full) return null;
        for (e.intervals.items) |iv| {
            if (inInterval(self.elements.items, iv, phi)) return .{ .dir = .{ .arrow = iv.to.at }, .owner = x, .vertex = iv.to.vertex };
        }
        unreachable;
    }

    /// The first direction past `phi` where element `b` is defined and above the current
    /// `x` just past it: where its domain starts within the arc it is above `x` on, or the
    /// line supporting both where `b` takes over, when `b` is defined there.
    fn entry(self: *const Walk, x: u32, b: u32, phi: Dir) ?Event {
        const eb = &self.elements.items[b];
        switch (self.above(x, b)) {
            .none => return null,
            .all => {
                // Above everywhere, so not defined just past `phi`: where its domain
                // starts next
                var best: ?Event = null;
                for (eb.intervals.items) |iv| {
                    const e: Event = .{ .dir = .{ .arrow = iv.from.at }, .owner = b, .vertex = iv.from.vertex };
                    if (best == null or arrowOrder(self.elements.items, phi, iv.from.at, best.?.dir.arrow) == .before) best = e;
                }
                return best;
            },
            .interval => {},
        }
        const m = Arrow{ .to = eb.c, .from = self.elements.items[x].c };
        const tangent: Event = .{ .dir = .{ .tangent = .{ x, b } }, .owner = b };
        if (!self.aboveAt(b, x, phi)) {
            // Below just past `phi`: it first passes at the supporting line, and every
            // start of its domain on the arc it is above comes later
            if (defined(self.elements.items, eb, tangent.dir)) return withKind(tangent, .first);
            return self.firstStart(x, b, m, null);
        }
        // Above just past `phi` but not defined there: a start before it falls behind,
        // else the supporting line where it passes again, else a start after that (the
        // first on the arc, all past `phi` now behind)
        if (self.firstStart(x, b, m, phi)) |e| return e;
        if (defined(self.elements.items, eb, tangent.dir)) return withKind(tangent, .again);
        return self.firstStart(x, b, m, null);
    }

    /// The first start of element `b`'s domain on the arc of directions it is above `x` on
    /// (the arc centred on `m`), past `past` on that arc where given (positions on the arc
    /// read from `m`, the arc shorter than a turn), as an event.
    fn firstStart(self: *const Walk, x: u32, b: u32, m: Arrow, past: ?Dir) ?Event {
        const eb = &self.elements.items[b];
        var best: ?Event = null;
        for (eb.intervals.items) |iv| {
            const s = Dir{ .arrow = iv.from.at };
            if (!self.aboveAt(b, x, s)) continue;
            if (past) |p| if (angleOrder(self.elements.items, m, p, s) != .before) continue;
            if (best == null or angleOrder(self.elements.items, m, s, best.?.dir) == .before) best = .{ .dir = s, .owner = b, .vertex = iv.from.vertex };
        }
        return best;
    }

    /// Where element `b` is above element `x` (`aboveAt`'s order).
    fn above(self: *const Walk, x: u32, b: u32) Above {
        const ex = self.elements.items[x];
        const eb = self.elements.items[b];
        if (predicates.outerTangents(ex.c, ex.r, eb.c, eb.r)) return .interval;
        // One within the other (or one element twice): the larger, or the first
        if (eb.r != ex.r) return if (eb.r > ex.r) .all else .none;
        return if (b < x) .all else .none;
    }

    /// The order of two events past `phi` from the current `x`. Arrows are ordered
    /// exactly; an arrow and a supporting line by where the line's element is above `x`;
    /// two supporting lines by where the second's element is above `x` at the first's
    /// line, or by its greatest lead (or least) lying before the first line (the two never
    /// compared with each other, which would take two square roots).
    fn order(self: *const Walk, x: u32, phi: Dir, a: Event, b: Event) Order {
        switch (a.dir) {
            .arrow => |sa| switch (b.dir) {
                .arrow => |sb| return arrowOrder(self.elements.items, phi, sa, sb),
                .tangent => return self.arrowAgainst(x, phi, sa, b),
            },
            .tangent => switch (b.dir) {
                .arrow => |sb| return flip(self.arrowAgainst(x, phi, sb, a)),
                .tangent => return self.lines(x, phi, a, b),
            },
        }
    }

    /// The order of arrow `s` and supporting-line event `t` past `phi`.
    fn arrowAgainst(self: *const Walk, x: u32, phi: Dir, s: Arrow, t: Event) Order {
        if (position(self.elements.items, phi, .{ .arrow = s }) == 4) return .after;
        const b = t.owner;
        const at = Dir{ .arrow = s };
        const v = self.value(b, x, at);
        const m = self.lead(x, b);
        switch (t.kind) {
            .first => {
                // `phi` lies where `b` is below; the line is where that arc ends
                if (v > 0) return .after;
                if (v == 0) return if (self.slope(b, x, at) > 0) .same else .after;
                return if (angleOrder(self.elements.items, m.left().left(), phi, at) == .before) .before else .after;
            },
            .again => {
                // `phi` lies where `b` is above; the line is where it passes again
                if (v > 0) return if (angleOrder(self.elements.items, m, at, phi) == .before) .after else .before;
                if (v == 0) return if (self.slope(b, x, at) > 0) .same else .before;
                return .before;
            },
            .arrow => unreachable,
        }
    }

    /// The order of two supporting-line events `a` and `b` past `phi`.
    fn lines(self: *const Walk, x: u32, phi: Dir, a: Event, b: Event) Order {
        const v = self.value(b.owner, x, a.dir);
        const m = self.lead(x, b.owner);
        switch (b.kind) {
            .first => {
                // `b` passes at its line and stays above to its other line: `a`'s line on
                // that arc comes after; else `b`'s whole arc lies before `a`'s line when
                // its centre does
                if (v > 0) return .after;
                if (v == 0) return if (self.slope(b.owner, x, a.dir) > 0) .same else .after;
                return if (self.arrowBefore(x, phi, a, m)) .after else .before;
            },
            .again => {
                // `b` is above from `phi` to its other line, then below, then passes again:
                // `a`'s line where `b` is above comes after only past the arc it is below on
                if (v > 0) return if (self.arrowBefore(x, phi, a, m.left().left())) .after else .before;
                if (v == 0) return if (self.slope(b.owner, x, a.dir) > 0) .same else .before;
                return .before;
            },
            .arrow => unreachable,
        }
    }

    /// Whether arrow `w` lies strictly between `phi` and event `a`'s direction.
    fn arrowBefore(self: *const Walk, x: u32, phi: Dir, a: Event, w: Arrow) bool {
        const at = Dir{ .arrow = w };
        if (position(self.elements.items, phi, at) == 4) return false;
        switch (a.dir) {
            .arrow => |sa| return arrowOrder(self.elements.items, phi, w, sa) == .before,
            .tangent => {},
        }
        const v = self.value(a.owner, x, at);
        const m = self.lead(x, a.owner);
        switch (a.kind) {
            // From `phi` to the line, `a`'s element is below: there, past `phi`
            .first => return v < 0 and angleOrder(self.elements.items, m.left().left(), phi, at) == .before,
            // From the line to `phi`, it is above: not there
            .again => {
                if (v > 0) return angleOrder(self.elements.items, m, phi, at) == .before;
                if (v == 0) return self.slope(a.owner, x, at) < 0;
                return true;
            },
            .arrow => unreachable,
        }
    }

    /// The direction of element `b`'s greatest lead over `x`, the centre of the arc it is
    /// above `x` on.
    fn lead(self: *const Walk, x: u32, b: u32) Arrow {
        return .{ .to = self.elements.items[b].c, .from = self.elements.items[x].c };
    }

    /// Whether element `k` is above element `j` just past `dir`: the greater value there,
    /// else the greater slope, else the larger radius (circles touching one line at one
    /// point: the larger holds the smaller on both sides), else the first (one element
    /// twice). Exact, a total order fixed by the geometry.
    fn aboveAt(self: *const Walk, k: u32, j: u32, dir: Dir) bool {
        const v = self.value(k, j, dir);
        if (v != 0) return v > 0;
        const s = self.slope(k, j, dir);
        if (s != 0) return s > 0;
        const rk = self.elements.items[k].r;
        const rj = self.elements.items[j].r;
        if (rk != rj) return rk > rj;
        return k < j;
    }

    /// The sign of element `k`'s support less element `j`'s along `dir`.
    fn value(self: *const Walk, k: u32, j: u32, dir: Dir) f64 {
        const ek = self.elements.items[k];
        const ej = self.elements.items[j];
        return self.signAt(dir, .{ .to = ek.c, .from = ej.c }, ek.r, ej.r);
    }

    /// The sign of the derivative of element `k`'s support less element `j`'s along `dir`
    /// turning counter-clockwise: `(c_k − c_j)·n⊥`.
    fn slope(self: *const Walk, k: u32, j: u32, dir: Dir) f64 {
        const ek = self.elements.items[k];
        const ej = self.elements.items[j];
        return self.signAt(dir, .{ .to = ek.c, .from = ej.c, .turn = .right }, 0, 0);
    }

    /// The sign of `w·n + m₁ − m₂`, `n` the unit vector along `dir`.
    fn signAt(self: *const Walk, dir: Dir, w: Arrow, m1: f64, m2: f64) f64 {
        return signAlong(self.elements.items, dir, w, m1, m2);
    }

    /// Whether event `ev` lies along arrow `w`.
    fn along(self: *const Walk, ev: Event, w: Arrow) bool {
        return switch (ev.dir) {
            .arrow => |s| sameDirection(s, w),
            .tangent => signAlong(self.elements.items, ev.dir, w.left(), 0, 0) == 0 and signAlong(self.elements.items, ev.dir, w, 0, 0) > 0,
        };
    }

    // Step 4: points last, D27 on the output

    /// The hull's outline: each run's piece an arc on its circle (its chord where its
    /// sagitta is within the zone; at the zone to rounding refused), each step between two
    /// elements the segment between their supports there.
    fn outline(self: *const Walk, edges: *std.ArrayList(overlay.InputEdge)) Error!void {
        const items = self.elements.items;
        const pieces = self.pieces.items;
        if (self.whole()) {
            const e = items[pieces[0].elem];
            for (e.pieces.items) |p| try edges.append(self.allocator, .{ .a = p[0], .b = p[1], .arc = .{ .c = e.c, .r = e.r, .ccw = true } });
            return;
        }
        for (pieces, 0..) |piece, i| {
            const e = items[piece.elem];
            const entry_point = self.support(piece.elem, piece.from, true);
            const exit = self.support(piece.elem, piece.to, false);
            // The first piece runs on past `START` where the walk set it from the lap's
            // last event (`walk`)
            const wraps = i == 0 and !isStart(piece.from);
            if (e.run and !samePoint(entry_point.p, exit.p)) try self.arcOrChord(e, piece, wraps, entry_point, exit, edges);
            const next = pieces[(i + 1) % pieces.len];
            const landing = self.support(next.elem, piece.to, true);
            if (!samePoint(exit.p, landing.p)) try edges.append(self.allocator, .{ .a = exit.p, .b = landing.p, .computed_at = .{ exit.computed_at, landing.computed_at } });
        }
    }

    /// Run `e`'s piece from `a` to `b`: an arc, or its chord where its sagitta over it,
    /// `2r·sin²(Δθ/4)` for the piece's turn `Δθ`, is within the zone. The turn is the
    /// walk's, from `START` to the piece's end less from `START` to its start (`fromStart`),
    /// a whole turn more where it runs on past `START` (`wraps`): which lap a direction is
    /// on is the walk's order, exact, never the sign of a rounded angle. Read as the angle
    /// between the ends' normals and wrapped where it came out below 0, a piece of no turn
    /// whose normals rounded a hair the wrong way round (−5.6e-17) was a whole turn, its
    /// sagitta the diameter, and an arc went out with its ends 8.9e-16 apart and its end
    /// behind its start: nearly the whole circle, by the overlay's reading of its extent
    /// (a ring of three arcs hulled twice, find ja's family, the review of 2026-12-15).
    fn arcOrChord(self: *const Walk, e: Element, piece: Piece, wraps: bool, from: Support, to: Support, edges: *std.ArrayList(overlay.InputEdge)) Error!void {
        const a = from.p;
        const b = to.p;
        const computed_at = [2]f64{ from.computed_at, to.computed_at };
        const lap: f64 = if (wraps) 2 * std.math.pi else 0;
        const turn = self.fromStart(piece.to, true) + lap - self.fromStart(piece.from, false);
        const quarter = @sin(turn / 4);
        const sagitta = 2 * e.r * quarter * quarter;
        const cmp = canonical.Comparison.distance(sagitta, self.tol.zone, @max(circleReach(e), overlay.magnitude2(a), overlay.magnitude2(b)));
        switch (canonical.verdict(&.{cmp})) {
            .apart => try edges.append(self.allocator, .{ .a = a, .b = b, .arc = .{ .c = e.c, .r = e.r, .ccw = true }, .computed_at = computed_at }),
            .same => try edges.append(self.allocator, .{ .a = a, .b = b, .computed_at = computed_at }),
            .at_tolerance => return self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "an arc of the hull whose sagitta over its chord is the zone to rounding", .measured = sagitta, .threshold = self.tol.zone }),
        }
    }

    /// The turn counter-clockwise from `START` to event `ev`'s direction, in [0, 2π]: the
    /// half turn it lies in exact (`position`), and within it the angle between the unit
    /// vectors, as precise as they are. The start event is no turn, or a whole turn where
    /// a piece ends there (`at_end`). Two directions a hair apart in one half turn differ
    /// by a hair either way round, never by a whole turn.
    fn fromStart(self: *const Walk, ev: Event, at_end: bool) f64 {
        if (isStart(ev)) return if (at_end) 2 * std.math.pi else 0;
        const s = unitOf(START);
        const n = self.unit(ev.dir);
        const between = trig.atan2(@abs(s[0] * n[1] - s[1] * n[0]), vec.dot2(s, n));
        return switch (position(self.elements.items, .{ .arrow = START }, ev.dir)) {
            1 => between,
            2 => std.math.pi,
            3 => 2 * std.math.pi - between,
            else => 0,
        };
    }

    /// Where element `k` supports the hull along event `ev`'s direction, its piece starting
    /// there (`entering`) or ending: a vertex itself; a run's end's point where the
    /// direction is that end of an interval of its domain (exact: its own vertex, or the
    /// arc's own end where that lies inside the circle); else the circle's point along the
    /// direction's unit vector. Which element's event it is decides nothing: a vertex
    /// outside its circle whose domain ends where its own chain starts handed over by its
    /// own event, and the run started at the circle's point, a step of the vertex's height
    /// the build welded halfway, where the frame mirrored ended the run at the vertex
    /// (find kd's family).
    fn support(self: *const Walk, k: u32, ev: Event, entering: bool) Support {
        const items = self.elements.items;
        const e = items[k];
        if (!e.run) return .{ .p = e.c, .computed_at = e.computed_at };
        switch (ev.dir) {
            .arrow => |w| for (e.intervals.items) |iv| {
                const end = if (entering) iv.from else iv.to;
                if (end.vertex != NONE and sameDirection(end.at, w)) return .{ .p = items[end.vertex].c, .computed_at = items[end.vertex].computed_at };
            },
            .tangent => {},
        }
        return .{ .p = vec.addScaled2(e.c, self.unit(ev.dir), e.r), .computed_at = self.tangentAt(e, ev.dir) };
    }

    /// What the point of run `e`'s circle along `dir` is computed at: its circle's reach, and for
    /// a line supporting two elements the other's too, a circle's reach or a vertex's own.
    fn tangentAt(self: *const Walk, e: Element, dir: Dir) f64 {
        var at = circleReach(e);
        switch (dir) {
            .arrow => {},
            .tangent => |both| for (both) |i| {
                const x = self.elements.items[i];
                at = @max(at, if (x.run) circleReach(x) else x.computed_at);
            },
        }
        return at;
    }

    /// The unit vector along `dir`, in floating point.
    fn unit(self: *const Walk, dir: Dir) Vec2 {
        return switch (dir) {
            .arrow => |v| unitOf(v),
            .tangent => |t| normal(self.elements.items[t[0]], self.elements.items[t[1]]),
        };
    }
};

/// Whether `ev` is the walk's start (`walk`): the one event no element owns.
fn isStart(ev: Event) bool {
    return ev.owner == NONE;
}

fn withKind(e: Event, kind: Event.Kind) Event {
    var out = e;
    out.kind = kind;
    return out;
}

fn flip(o: Order) Order {
    return switch (o) {
        .before => .after,
        .after => .before,
        .same => .same,
    };
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the sketch");
}

/// The sign of `w·n + m₁ − m₂`, `n` the unit vector along `dir` (exact).
fn signAlong(items: []const Element, dir: Dir, w: Arrow, m1: f64, m2: f64) f64 {
    return switch (dir) {
        .arrow => |v| predicates.directionSign(v, w, m1, m2),
        .tangent => |t| {
            const a = items[t[0]];
            const b = items[t[1]];
            return predicates.tangentSign(a.c, a.r, b.c, b.r, w, m1, m2);
        },
    };
}

/// Where arrow-or-line `d` lies counter-clockwise from `ref` (an arrow, or a line when `d`
/// is an arrow): 1 within the half turn, 2 opposite, 3 past the half turn, 4 along it (a
/// whole turn on: what comes last).
fn position(items: []const Element, ref: Dir, d: Dir) u3 {
    const across = crossOf(items, ref, d);
    if (across > 0) return 1;
    if (across < 0) return 3;
    return if (dotOf(items, ref, d) > 0) 4 else 2;
}

/// The sign of `a × b`, one of the two an arrow (exact).
fn crossOf(items: []const Element, a: Dir, b: Dir) f64 {
    return switch (a) {
        .arrow => |v| switch (b) {
            .arrow => |u| predicates.directionSign(u, v.left(), 0, 0),
            .tangent => signAlong(items, b, v.left(), 0, 0),
        },
        .tangent => switch (b) {
            .arrow => |u| -signAlong(items, a, u.left(), 0, 0),
            .tangent => unreachable,
        },
    };
}

/// The sign of `a · b`, one of the two an arrow (exact).
fn dotOf(items: []const Element, a: Dir, b: Dir) f64 {
    return switch (a) {
        .arrow => |v| switch (b) {
            .arrow => |u| predicates.directionSign(u, v, 0, 0),
            .tangent => signAlong(items, b, v, 0, 0),
        },
        .tangent => switch (b) {
            .arrow => |u| signAlong(items, a, u, 0, 0),
            .tangent => unreachable,
        },
    };
}

/// The order of arrows `a` and `b` counter-clockwise past `phi` (a direction along `phi`
/// coming last).
fn arrowOrder(items: []const Element, phi: Dir, a: Arrow, b: Arrow) Order {
    const pa = position(items, phi, .{ .arrow = a });
    const pb = position(items, phi, .{ .arrow = b });
    if (pa != pb) return if (pa < pb) .before else .after;
    if (pa % 2 == 0) return .same;
    const across = predicates.directionSign(b, a.left(), 0, 0);
    if (across > 0) return .before;
    if (across < 0) return .after;
    return .same;
}

/// The order of directions `a` and `b` (one of them an arrow) by their signed turn from
/// `centre`, both within a half turn of it either way.
fn angleOrder(items: []const Element, centre: Arrow, a: Dir, b: Dir) Order {
    const sa = crossOf(items, .{ .arrow = centre }, a);
    const sb = crossOf(items, .{ .arrow = centre }, b);
    if (sa != sb) return if (sa < sb) .before else .after;
    if (sa == 0) return .same;
    const across = crossOf(items, a, b);
    if (across > 0) return .before;
    if (across < 0) return .after;
    return .same;
}

/// Whether element `e` ends a chain of run `run`'s.
fn ownsRun(e: *const Element, run: u32) bool {
    for (e.own.items) |own| if (own.run == run) return true;
    return false;
}

/// Whether two arrows point one way (exact).
fn sameDirection(a: Arrow, b: Arrow) bool {
    return predicates.directionSign(b, a.left(), 0, 0) == 0 and predicates.directionSign(b, a, 0, 0) > 0;
}

/// Whether element `e` is defined just past `dir`.
fn defined(items: []const Element, e: *const Element, dir: Dir) bool {
    if (e.full) return true;
    for (e.intervals.items) |iv| if (inInterval(items, iv, dir)) return true;
    return false;
}

/// Whether element `b` is above run `a`'s circle along an end of `a`'s domain, its height
/// over the circle there (`(c_b − c_a)·n + r_b − r_a`) past a tie to rounding
/// (`canonical.tieToRounding`, a choice that refuses nothing, so alike wherever the sketch
/// lies): within it, the step the bound element leaves at that end is a rounding.
fn crossesEnd(tol: Tolerance, a: *const Element, b: *const Element) bool {
    if (a.full) return false;
    for (a.intervals.items) |iv| for ([_]Arrow{ iv.from.at, iv.to.at }) |end| {
        const height = vec.dot2(vec.sub2(b.c, a.c), unitOf(end)) + b.r - a.r;
        if (height > 0 and !canonical.tieToRounding(tol, height, 0)) return true;
    };
    return false;
}

/// Whether `dir` lies in `iv`, its start included and its end not.
fn inInterval(items: []const Element, iv: Interval, dir: Dir) bool {
    const from = Dir{ .arrow = iv.from.at };
    const p = position(items, from, dir);
    if (p == 4) return true;
    const q = position(items, from, .{ .arrow = iv.to.at });
    if (p != q) return p < q;
    if (p % 2 == 0) return false;
    return crossOf(items, dir, .{ .arrow = iv.to.at }) > 0;
}

/// A cut of a domain as the end of an interval of `e`'s: its own vertex where it is one of
/// `e`'s ends.
fn ownEnd(e: *const Element, cut: End) End {
    if (!e.run) return .{ .at = cut.at };
    for (e.intervals.items) |iv| {
        if (sameDirection(iv.from.at, cut.at)) return iv.from;
        if (sameDirection(iv.to.at, cut.at)) return iv.to;
    }
    return .{ .at = cut.at };
}

/// Arrows ordered counter-clockwise from `ref` (exact).
const ArrowSort = struct {
    ref: Arrow,

    fn lessThan(self: ArrowSort, a: End, b: End) bool {
        const ref = Dir{ .arrow = self.ref };
        var pa = position(&.{}, ref, .{ .arrow = a.at });
        var pb = position(&.{}, ref, .{ .arrow = b.at });
        if (pa == 4) pa = 0;
        if (pb == 4) pb = 0;
        if (pa != pb) return pa < pb;
        if (pa % 2 == 0) return false;
        return predicates.directionSign(b.at, a.at.left(), 0, 0) > 0;
    }
};

/// The unit vector along arrow `v`, in floating point.
fn unitOf(v: Arrow) Vec2 {
    const t = vec.sub2(v.to, v.from);
    const u: Vec2 = switch (v.turn) {
        .none => t,
        .left => .{ -t[1], t[0] },
        .back => .{ -t[0], -t[1] },
        .right => .{ t[1], -t[0] },
    };
    return vec.scale2(u, 1 / vec.length2(u));
}

/// The unit outward normal of the line supporting `a` and `b` where `b` takes over
/// counter-clockwise (`predicates.tangentSign`'s `n`), in floating point.
fn normal(a: Element, b: Element) Vec2 {
    const d = vec.sub2(b.c, a.c);
    const k = a.r - b.r;
    const dd = vec.dot2(d, d);
    const root = @sqrt(@max(dd - k * k, 0));
    return .{ (k * d[0] + root * d[1]) / dd, (k * d[1] - root * d[0]) / dd };
}

/// The size an element's points are rounded at (`overlay.circleReach`).
fn circleReach(e: Element) f64 {
    return overlay.magnitude2(e.c) + e.r;
}

/// Whether the circle about `c` of radius `r` lies strictly inside the counter-clockwise
/// convex ring: inside every side's line by more than its radius (exact).
fn insideRing(ring: []const Vec2, c: Vec2, r: f64) bool {
    for (ring, 0..) |p, i| {
        const q = ring[(i + 1) % ring.len];
        const inward = Arrow{ .to = q, .from = p, .turn = .left };
        if (!(predicates.directionSign(inward, .{ .to = c, .from = p }, 0, r) > 0)) return false;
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
