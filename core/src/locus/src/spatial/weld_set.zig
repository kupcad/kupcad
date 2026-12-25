//! Points within a radius of each other welded as a set (docs/architecture.md §7.3, the
//! audit of 2026-12-07, W2; Leo 2026-12-07): the points are joined through any two within
//! the radius into components, and each component is one point, at the centre of the
//! smallest circle holding its points, so which point came first, a placement, a mirror or
//! the operands' order, picks nothing, and neither does how many of them are one point to
//! rounding (find ij, 2026-12-09). OCCT's `BOPAlgo_PaveFiller::PerformVV` welds a list of
//! vertices so (`BOPTools_AlgoTools::MakeVertex`, the smallest ball holding them), as
//! Segal's merged vertex is the smallest sphere holding its parents
//! (research/consistent-tolerances.md). The points lie in one plane of z (the overlay's
//! points, z 0), and the circle is in it. Points of an earlier stage are
//! fixed and never move (OCCT's `TreatNewVertices` welds only the new ones): a new point
//! takes the nearest within the radius of it, and the new points within the radius of none
//! are welded among themselves. Two fixed points as near one new point, or a second at the
//! radius to rounding, are no refusal: a new point is a crossing of two edges, and a fixed
//! vertex within the radius of it is within the radius of both edges, so each is cut at
//! every such vertex by the vertex's own distance (`Overlay.cutPass`), whichever of them
//! the crossing takes. Refused, a bevel's crossing midway between its two corners to within
//! 1.8e-11 was made in place and `below_feature_size` 3e5 out, where a coordinate's rounding
//! is more than that (find la). A component whose points are not all within the radius of
//! where it stands is refused (Leo's rule for sub-zone clusters: refuse, never
//! chain-merge). Components standing within the radius of each other, or of a fixed point, are
//! joined in turn, until none are: what is welded is the radius apart.

const std = @import("std");
const vec = @import("../math/vec.zig");
const canonical = @import("../geometry/canonical.zig");
const grid = @import("grid.zig");
const work = @import("../work.zig");
const diagnostics = @import("../diagnostics.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

/// How far past a circle a point may lie and still be in it, and how near to collinear
/// three points are taken as on a line, in ulps of the component's reach from its least
/// point: the rounding of the circle's centre and radius, computed from those offsets.
const ENCLOSING_ULPS: f64 = 16;

pub const Error = error{
    OutOfMemory,
    /// A coordinate too large for the grid's cells.
    OutOfRange,
    /// Two points, or a point and where its component stands, the radius apart to within
    /// rounding (D27): welded or not as the rounding falls.
    AtTolerance,
    /// A component not within the radius of one point: its smallest circle wider than the
    /// radius, or holding two fixed points.
    NotOnePoint,
};

/// The code each refusal is reported with (`overlay.refusal`, which names it): the one
/// order the refusals of a set of decisions are ranked by (`diagnostics.Outranking`).
pub fn codeOf(err: Error) diagnostics.Code {
    return switch (err) {
        error.OutOfMemory => .limit_exceeded,
        error.OutOfRange => .too_large_for_tolerance,
        error.AtTolerance => .at_tolerance,
        error.NotOnePoint => .below_feature_size,
    };
}

/// A set of decisions' refusals, the first by `Code.outranks` reported.
const Refused = diagnostics.Outranking(Error, codeOf);

/// The welding's working memory, kept between welds at one radius (an overlay's inputs,
/// then its passes' crossings), so a weld of a few points allocates nothing new.
pub const Welder = struct {
    radius: f64,
    /// The points met so far but exact copies, in a grid reaching the radius and a band
    /// (at most the radius); each cell item's point (`cell_point`).
    cells: grid.Grid,
    cell_point: std.ArrayList(u32) = .empty,
    /// Each point's component (union-find, the lesser root standing for both), and the
    /// earlier point it is an exact copy of (itself when none).
    root: std.ArrayList(u32) = .empty,
    copy_of: std.ArrayList(u32) = .empty,
    near: std.ArrayList(u32) = .empty,
    /// The pairs at the radius to rounding: refused when they end in two components (the
    /// outcome hung on the rounding), not when others join them anyway.
    at_band: std.ArrayList([2]u32) = .empty,
    place: std.ArrayList(Vec3) = .empty,
    by_root: std.ArrayList(u32) = .empty,
    members: std.ArrayList(u32) = .empty,
    stands: std.ArrayList(Vec3) = .empty,
    stand_root: std.ArrayList(u32) = .empty,
    stand_cells: grid.Grid,

    pub fn init(radius: f64) Welder {
        return .{ .radius = radius, .cells = grid.Grid.forReach(2 * radius), .stand_cells = grid.Grid.forReach(2 * radius) };
    }

    pub fn deinit(self: *Welder, allocator: std.mem.Allocator) void {
        self.cells.deinit(allocator);
        self.cell_point.deinit(allocator);
        self.root.deinit(allocator);
        self.copy_of.deinit(allocator);
        self.near.deinit(allocator);
        self.at_band.deinit(allocator);
        self.place.deinit(allocator);
        self.by_root.deinit(allocator);
        self.members.deinit(allocator);
        self.stands.deinit(allocator);
        self.stand_root.deinit(allocator);
        self.stand_cells.deinit(allocator);
        self.* = undefined;
    }

    /// Welds `points`, the first `fixed` of them an earlier stage's: `of[i]` is the index
    /// point `i` is welded to, among the fixed points (`of[i] < fixed`, a fixed point its
    /// own) and then the places appended to `out` (`fixed + k` for the `k`-th appended), one
    /// per component without a fixed point, in the order of their least member. A caller
    /// whose `out` holds the fixed points as its first `fixed` reads `of` as indices into
    /// it. A point the exact copy of an earlier one is that one (an outline's corner ends
    /// two edges), counted once. Distances against the radius are decided at D27's band of
    /// the larger of the points' own size and `size` (a flattened plane's coordinates',
    /// `Overlay.source_size`), the band at most the radius.
    pub fn weld(self: *Welder, allocator: std.mem.Allocator, points: []const Vec3, fixed: usize, size: f64, of: []u32, out: *std.ArrayList(Vec3)) Error!void {
        const n = points.len;
        const radius = self.radius;
        std.debug.assert(of.len == n and fixed <= n);
        self.cells.clearRetainingCapacity();
        self.cell_point.clearRetainingCapacity();
        self.at_band.clearRetainingCapacity();
        try self.root.resize(allocator, n);
        try self.copy_of.resize(allocator, n);
        const root = self.root.items;
        const copy_of = self.copy_of.items;
        for (root, copy_of, 0..) |*r, *c, i| {
            r.* = @intCast(i);
            c.* = @intCast(i);
        }
        // The fixed points, then each new one against the points before it: each pair
        // once, none of two fixed points
        for (points[0..fixed], 0..) |p, i| try self.addCell(allocator, @intCast(i), p);
        var joins = false;
        for (fixed..n) |i| {
            try within(allocator, &self.cells, points[i], 2 * radius, &self.near);
            for (self.near.items) |*k| k.* = self.cell_point.items[k.*];
            std.mem.sort(u32, self.near.items, {}, std.sort.asc(u32));
            const copy = for (self.near.items) |j| {
                if (std.mem.eql(f64, &points[j], &points[i])) break j;
            } else null;
            if (copy) |j| {
                copy_of[i] = j;
                continue;
            }
            // The nearest fixed point within the radius takes it, whichever others are as
            // near, or at the radius, to rounding (the file's notes); else the new points
            // within the radius not taken by a fixed point join it
            var taken: ?u32 = null;
            const at_band = self.at_band.items.len;
            for (self.near.items) |j| {
                if (j >= fixed) break;
                switch (decide(points[i], points[j], radius, size)) {
                    .same => if (taken == null or vec.distance(points[i], points[j]) < vec.distance(points[i], points[taken.?])) {
                        taken = j;
                    },
                    .at_tolerance => try self.at_band.append(allocator, .{ @intCast(i), j }),
                    .apart => {},
                }
            }
            if (taken) |j| {
                self.at_band.shrinkRetainingCapacity(at_band);
                unite(root, @intCast(i), j);
                joins = true;
            } else for (self.near.items) |j| {
                if (j < fixed or componentOf(root, j) < fixed) continue;
                switch (decide(points[i], points[j], radius, size)) {
                    .same => {
                        unite(root, @intCast(i), j);
                        joins = true;
                    },
                    .at_tolerance => try self.at_band.append(allocator, .{ @intCast(i), j }),
                    .apart => {},
                }
            }
            try self.addCell(allocator, @intCast(i), points[i]);
        }
        // No two within the radius: each point its own, those at it to rounding refused
        if (!joins) {
            if (self.at_band.items.len > 0) return error.AtTolerance;
            var placed: u32 = @intCast(fixed);
            for (of, copy_of, 0..) |*o, c, i| {
                if (i < fixed) {
                    o.* = @intCast(i);
                } else if (c != i) {
                    o.* = of[c];
                } else {
                    o.* = placed;
                    placed += 1;
                    try out.append(allocator, points[i]);
                }
            }
            return;
        }
        try self.components(allocator, points, fixed, size);
        // The fixed points their own; each new component's place appended
        try self.by_root.resize(allocator, n);
        const index_of = self.by_root.items;
        var placed: u32 = 0;
        for (root, copy_of, 0..) |r, c, i| {
            if (r != i or c != i or i < fixed) continue;
            index_of[i] = @as(u32, @intCast(fixed)) + placed;
            placed += 1;
            try out.append(allocator, self.place.items[i]);
        }
        for (of, copy_of) |*o, c| {
            const r = root[c];
            o.* = if (r < fixed) r else index_of[r];
        }
    }

    fn addCell(self: *Welder, allocator: std.mem.Allocator, point: u32, p: Vec3) Error!void {
        try self.cells.insert(allocator, @intCast(self.cell_point.items.len), p);
        try self.cell_point.append(allocator, point);
    }

    /// Each component placed (`place`, by its root) and refused where its points are not
    /// all within the radius of it; components standing within the radius of another's
    /// place, or of a fixed point of no component but its own, joined, until none are.
    /// `root` flattened at the end.
    fn components(self: *Welder, allocator: std.mem.Allocator, points: []const Vec3, fixed: usize, size: f64) Error!void {
        const n = points.len;
        const radius = self.radius;
        const root = self.root.items;
        const copy_of = self.copy_of.items;
        try self.place.resize(allocator, n);
        const place = self.place.items;
        while (true) {
            // The points but copies grouped by component, each component in index order
            self.by_root.clearRetainingCapacity();
            for (root, copy_of, 0..) |_, c, i| {
                root[i] = componentOf(root, @intCast(i));
                if (c == i) try self.by_root.append(allocator, @intCast(i));
            }
            const by_root = self.by_root.items;
            std.mem.sort(u32, by_root, root, byRoot);
            // Each component and each member decided on its own, in the points' order: their
            // refusals gathered, the first by `Code.outranks` reported (`codeOf`), so a
            // member past the radius is refused as such whichever member comes first
            var refused: Refused = .{};
            var start: usize = 0;
            while (start < by_root.len) {
                const r = root[by_root[start]];
                var end = start + 1;
                while (end < by_root.len and root[by_root[end]] == r) end += 1;
                defer start = end;
                const group = by_root[start..end];
                place[r] = standing(allocator, points, fixed, group, &self.members) catch |err| {
                    try refused.caught(err);
                    continue;
                };
                for (group) |m| switch (decide(points[m], place[r], radius, size)) {
                    .same => {},
                    .at_tolerance => try refused.caught(error.AtTolerance),
                    .apart => try refused.caught(error.NotOnePoint),
                };
            }
            for (self.at_band.items) |pair| {
                if (root[pair[0]] != root[pair[1]]) try refused.caught(error.AtTolerance);
            }
            try refused.settle();
            // Components standing within the radius of another's place, or of a fixed
            // point of no component but its own, joined; at it to rounding refused
            self.stands.clearRetainingCapacity();
            self.stand_root.clearRetainingCapacity();
            self.stand_cells.clearRetainingCapacity();
            for (root, copy_of, 0..) |r, c, i| {
                if (r != i or c != i) continue;
                try self.stand_cells.insert(allocator, @intCast(self.stands.items.len), place[r]);
                try self.stands.append(allocator, place[r]);
                try self.stand_root.append(allocator, r);
            }
            var joined = false;
            for (self.stands.items, self.stand_root.items, 0..) |p, r, k| {
                // A component standing at a fixed point is that point: met from the others
                if (r < fixed) continue;
                try within(allocator, &self.stand_cells, p, 2 * radius, &self.near);
                for (self.near.items) |l| {
                    if (l == k) continue;
                    const other = self.stand_root.items[l];
                    // Two new components' places once
                    if (other >= fixed and l < k) continue;
                    switch (decide(p, self.stands.items[l], radius, size)) {
                        .same => {
                            unite(root, r, other);
                            joined = true;
                        },
                        .at_tolerance => return error.AtTolerance,
                        .apart => {},
                    }
                }
            }
            if (!joined) break;
        }
        for (root, 0..) |_, i| root[i] = componentOf(root, @intCast(i));
    }
};

/// `Welder.weld` once, its memory freed after.
pub fn weld(allocator: std.mem.Allocator, points: []const Vec3, fixed: usize, radius: f64, size: f64, of: []u32, out: *std.ArrayList(Vec3)) Error!void {
    var welder = Welder.init(radius);
    defer welder.deinit(allocator);
    return welder.weld(allocator, points, fixed, size, of, out);
}

/// Points joined through any two within `radius` of each other (`<=`, no band) into
/// components, each one point at the centre of the smallest circle holding its points
/// (`standing`); `of[i]` the index of its place among those appended to `out` (0 the
/// first appended), one per component in the order of its least member. Never refused, neither at the radius to rounding nor
/// for a component wider than it: for points whose place decides nothing, an overlay's
/// seams (`Overlay.weldByCircle`), every grouping of which gives the same map once its
/// circle is cut at each and merged (`Overlay.mergeSmooth`). Refused there, one circle
/// given twice in halves, the copy's seams a chord of the zone from the first's, was
/// refused where seams far apart built (the review of 2026-12-15, its case D).
pub fn joinWithin(allocator: std.mem.Allocator, points: []const Vec3, radius: f64, of: []u32, out: *std.ArrayList(Vec3)) error{OutOfMemory}!void {
    const n = points.len;
    std.debug.assert(of.len == n);
    if (n == 0) return;
    const order = try allocator.alloc(u32, n);
    defer allocator.free(order);
    const root = try allocator.alloc(u32, n);
    defer allocator.free(root);
    for (order, root, 0..) |*o, *r, i| {
        o.* = @intCast(i);
        r.* = @intCast(i);
    }
    // Each pair within the radius once, swept by x
    std.mem.sort(u32, order, points, lesser);
    for (order, 0..) |i, k| {
        for (order[k + 1 ..]) |j| {
            if (points[j][0] - points[i][0] > radius) break;
            work.add(.weld_near, 1);
            if (vec.distance(points[i], points[j]) <= radius) unite(root, i, j);
        }
    }
    for (root, 0..) |*r, i| r.* = componentOf(root, @intCast(i));
    // Each component's members, by root then index
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sort(u32, order, @as([]const u32, root), byRoot);
    const index_of = try allocator.alloc(u32, n);
    defer allocator.free(index_of);
    var members: std.ArrayList(u32) = .empty;
    defer members.deinit(allocator);
    var start: usize = 0;
    var placed: u32 = 0;
    while (start < n) {
        const r = root[order[start]];
        var end = start + 1;
        while (end < n and root[order[end]] == r) end += 1;
        defer start = end;
        index_of[r] = placed;
        placed += 1;
        const place = standing(allocator, points, 0, order[start..end], &members) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };
        try out.append(allocator, place);
    }
    for (of, root) |*o, r| o.* = index_of[r];
}

/// Where a component stands: at its fixed point, a component holding two refused; else
/// at the centre of the smallest circle holding its points (`smallestCircle`). Not their
/// centroid, which weighs each point by how many of the component's points lie on it: a
/// bevel's end and an arc's moved end, one point computed two ways, 2e-17 apart at
/// (5, 0), were two points of three there and one bit for bit 2e5 out, so the vertex stood
/// a third of the way to the third point in place and halfway moved, 1.3e-6 apart; the
/// edge after it, 3.8e-5 long, turned 0.03 rad, and grown 1.5 with bevels the sheet was
/// 2.6e-3 larger moved (the 2D chain fuzzer's find ij, 2026-12-09). The smallest circle
/// is the points' extent alone: a copy, exact or to rounding, moves it by its rounding at
/// most, and a mirror, a turn or a shift moves it with the points. Two points stand at
/// their middle, as the paves' two-point balls do.
fn standing(allocator: std.mem.Allocator, points: []const Vec3, fixed: usize, group: []const u32, members: *std.ArrayList(u32)) Error!Vec3 {
    var fixed_member: ?u32 = null;
    for (group) |m| {
        if (m >= fixed) continue;
        if (fixed_member != null) return error.NotOnePoint;
        fixed_member = m;
    }
    if (fixed_member) |m| return points[m];
    if (group.len == 1) return points[group[0]];
    members.clearRetainingCapacity();
    try members.appendSlice(allocator, group);
    std.mem.sort(u32, members.items, points, lesser);
    const base = points[members.items[0]];
    const centre = smallestCircle(points, members.items);
    return .{ base[0] + centre[0], base[1] + centre[1], base[2] };
}

/// The centre of the smallest circle holding the points `members` (in order, the least
/// first), as an offset from the first: Welzl's algorithm, written as three loops (de
/// Berg et al., Computational Geometry, §4.7). The circle is unique, so the order the
/// points come in changes only its rounding; each is taken as an offset from the least,
/// whose differences a weld's points, within a few radii of each other, make exactly.
fn smallestCircle(points: []const Vec3, members: []const u32) Vec2 {
    const base = points[members[0]];
    var reach: f64 = 0;
    for (members) |m| {
        std.debug.assert(points[m][2] == base[2]);
        reach = @max(reach, vec.length2(offsetOf(points[m], base)));
    }
    const slack = ENCLOSING_ULPS * std.math.floatEps(f64) * reach;
    var circle: Circle = .{ .centre = vec.ZERO2, .radius = 0 };
    for (members[1..], 1..) |mi, i| {
        const pi = offsetOf(points[mi], base);
        if (circle.holds(pi, slack)) continue;
        // The smallest circle of the points so far with `pi` on it
        circle = .{ .centre = pi, .radius = 0 };
        for (members[0..i], 0..) |mj, j| {
            const pj = offsetOf(points[mj], base);
            if (circle.holds(pj, slack)) continue;
            // With `pi` and `pj` on it
            circle = Circle.through2(pi, pj);
            for (members[0..j]) |mk| {
                const pk = offsetOf(points[mk], base);
                if (circle.holds(pk, slack)) continue;
                circle = Circle.through3(pi, pj, pk, slack);
            }
        }
    }
    return circle.centre;
}

/// A circle in the plane of a component's points (`smallestCircle`).
const Circle = struct {
    centre: Vec2,
    radius: f64,

    fn holds(self: Circle, p: Vec2, slack: f64) bool {
        return vec.distance2(self.centre, p) <= self.radius + slack;
    }

    /// The smallest circle through two points: on their middle.
    fn through2(p: Vec2, q: Vec2) Circle {
        const centre = vec.scale2(vec.add2(p, q), 0.5);
        return .{ .centre = centre, .radius = vec.distance2(centre, p) };
    }

    /// The smallest circle with `p` and `q` on it holding `r`: through all three, or, three
    /// points on a line to the slack, through the two farthest apart (the circle through
    /// all three is then no smaller, and its centre far off).
    fn through3(p: Vec2, q: Vec2, r: Vec2, slack: f64) Circle {
        const b = vec.sub2(q, p);
        const c = vec.sub2(r, p);
        const across = vec.cross2(b, c);
        if (@abs(across) <= slack * @max(vec.length2(b), vec.length2(c))) {
            const pq = vec.distance2(p, q);
            const pr = vec.distance2(p, r);
            const qr = vec.distance2(q, r);
            if (pq >= pr and pq >= qr) return through2(p, q);
            return if (pr >= qr) through2(p, r) else through2(q, r);
        }
        const bb = vec.lengthSq2(b);
        const cc = vec.lengthSq2(c);
        const u: Vec2 = .{ (c[1] * bb - b[1] * cc) / (2 * across), (b[0] * cc - c[0] * bb) / (2 * across) };
        const centre = vec.add2(p, u);
        return .{ .centre = centre, .radius = @max(vec.distance2(centre, p), @max(vec.distance2(centre, q), vec.distance2(centre, r))) };
    }
};

/// `p` less `base` in the plane.
fn offsetOf(p: Vec3, base: Vec3) Vec2 {
    return .{ p[0] - base[0], p[1] - base[1] };
}

/// Whether `p` and `q` are one point: within `radius`, at it to D27's rounding at their
/// size (or `size`, the larger) the tolerance, the band at most the radius (past it the
/// radius is below the coordinates' rounding, and any two within twice it are refused).
fn decide(p: Vec3, q: Vec3, radius: f64, size: f64) canonical.Verdict {
    var c = canonical.Comparison.distance(vec.distance(p, q), radius, @max(canonical.magnitude(&.{ p, q }), size));
    c.band = @min(c.band, radius);
    return canonical.verdict(&.{c});
}

/// Every item of `cells` within `reach` of `p` (its cells' items; the caller measures),
/// in ascending order.
fn within(allocator: std.mem.Allocator, cells: *const grid.Grid, p: Vec3, reach: f64, out: *std.ArrayList(u32)) Error!void {
    out.clearRetainingCapacity();
    const Visit = struct {
        out: *std.ArrayList(u32),
        allocator: std.mem.Allocator,
        failed: bool = false,
        fn visit(self: *@This(), index: u32) bool {
            self.out.append(self.allocator, index) catch {
                self.failed = true;
                return false;
            };
            return true;
        }
    };
    var v: Visit = .{ .out = out, .allocator = allocator };
    try cells.query(p, reach, &v, Visit.visit);
    if (v.failed) return error.OutOfMemory;
    work.add(.weld_near, out.items.len);
    std.mem.sort(u32, out.items, {}, std.sort.asc(u32));
}

fn componentOf(root: []u32, k: u32) u32 {
    var r = k;
    while (root[r] != r) : (work.add(.weld_near, 1)) r = root[r];
    return r;
}

/// Joins the components of `a` and `b`, the lesser root standing for both.
fn unite(root: []u32, a: u32, b: u32) void {
    const ra = componentOf(root, a);
    const rb = componentOf(root, b);
    if (ra != rb) root[@max(ra, rb)] = @min(ra, rb);
}

fn byRoot(root: []const u32, x: u32, y: u32) bool {
    if (root[x] != root[y]) return root[x] < root[y];
    return x < y;
}

/// By x, then y, then z.
fn lesser(points: []const Vec3, x: u32, y: u32) bool {
    const p = points[x];
    const q = points[y];
    if (p[0] != q[0]) return p[0] < q[0];
    if (p[1] != q[1]) return p[1] < q[1];
    return p[2] < q[2];
}
