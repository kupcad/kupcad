//! Whether a mesh keeps the walls of its body (docs/architecture.md §7.7): two faces near
//! each other, a wall's two sides or the sides of a narrow gap, are each cut by its own
//! chords, and where the chords bow as much as the faces are apart, the two meshes lie on
//! one another or cross, however right each is by itself (find qj: a wall 14 high and 0.24
//! thick, turned whole, was two sheets of the same triangles, a solid of no volume). A
//! face's own polygon sees nothing of it; a planar cap between the two would, its outline
//! crossing itself, so it is whole turns, closed shells and solids inside one another.
//! `tessellate.Near` refines what is found, and says so where refining does not help.
//!
//! Two rules, asked of every two faces whose meshes come near (`neighbours.zig`):
//! * **The meshes neither cross nor lie on one another**: no two triangles of the two pass
//!   through each other by more than the zone, or cover a common area of one plane where the
//!   faces are farther apart than that.
//! * **What is between the two keeps its thickness**, the wall of the body or the gap beside it
//!   (`Kind`): from the middle of each triangle along its normal, to either side, to the nearest
//!   face that looks back at it (`OPPOSED`), the meshes' distance and the surfaces' own there differ
//!   by no more than `SHARE` (a gap only where the meshes' is the narrower), besides what a wall between two alike polygons loses at any thickness
//!   (a tube of `segments: 6` is a hexagon in a hexagon). It is the mean over the part of the two
//!   surfaces where chords of this resolution could tell (`Neighbours.reach`), each place by its area
//!   and its thickness: a wall thin at one place of many may lose more than that there (an eccentric
//!   bush, a ball off the middle of a ball). Every face of the two counts (a seam cuts no wall in
//!   two), and no place alone: beside an edge where two faces part at no angle (a cusp) the share is
//!   the same however fine the mesh.
//!
//! What breaks one is told by the direction to refine: a triangle's middle stands off its
//! surface by its spread in `u` and in `v`, and the wall's error by the difference of the
//! two faces' in each, so a tube's circles, which bow alike, are left as they are.

const std = @import("std");
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const surfaces = @import("../geometry/surfaces.zig");
const predicates = @import("../math/predicates.zig");
const canonical = @import("../geometry/canonical.zig");
const body_mod = @import("../topology/body.zig");
const types = @import("../topology/types.zig");
const neighbours = @import("neighbours.zig");
const bvh = @import("../spatial/bvh.zig");
const work = @import("../work.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Box3 = geometry.Box3;
const Bvh = bvh.Bvh;
const Body = body_mod.Body;
const Neighbours = neighbours.Neighbours;

/// The most of its thickness a wall may gain or lose to the chords, as a mean over the part
/// of it they could thin.
pub const SHARE: f64 = 0.1;
/// A direction is refined with the one that errs most when it errs by this much of it.
const ALSO: f64 = 0.25;
/// A triangle's middle, by its corners' weights.
const THIRD: [3]f64 = @splat(1.0 / 3.0);
/// The least cosine between a face's outward normal and the reverse of another's for the two to be
/// the sides of a wall: 45°. Past it they are a corner's, whose sides run together at any thickness:
/// a cap by the rim it ends at was read as a wall as thin as the rim is near, and a ring turned part
/// of the way cut eight times over for it.
const OPPOSED: f64 = 0.7;
/// The least cosine between a triangle's normal and its surface's for the one to stand for the
/// other: the coarsest circle, of 8 segments, turns 22.5° to either side.
const FACES: f64 = 0.5;
/// How far past a triangle's side a line still meets it, as a weight: two triangles' common
/// side is of both.
const ON_SIDE: f64 = 1e-9;
/// The least square of the cosine between two directions that run one way (`alike`).
const ONE_WAY: f64 = 0.9;

/// The mesh as the rules read it. `uv` holds each triangle's corners on its face's surface
/// (NaN for a flat triangle of a fold, which no rule reads).
pub const View = struct {
    body: *const Body,
    positions: []const Vec3,
    triangles: []const [3]u32,
    uv: []const [3]Vec2,
    sheets: []const Sheet,
    /// The directions the boxes are along, and the positions seen along them (`Frame`): the
    /// positions themselves along the coordinates' own, as `find` is handed them.
    frame: Frame = .{},
    seen: []const Vec3,
};

/// The directions a mesh's boxes are along: the part's own. A sheet's long thin triangles lie along
/// its axis, and in boxes askew to it each is in a thousand others' (find sw: 71,204 triangles in
/// 3 s level, and 21 s leaning). A part that is level keeps the coordinates' own.
pub const Frame = struct {
    axes: ?[3]Vec3 = null,

    fn of(view: View) Frame {
        const z = directionOf(view, null) orelse return .{};
        for (z) |c| if (@abs(c) == 1) return .{};
        const x = directionOf(view, z) orelse vec.perpendicular(z);
        const y = vec.normalized(vec.cross(z, x)) orelse return .{};
        return .{ .axes = .{ vec.cross(y, z), y, z } };
    }

    /// The axis or the normal of the sheet of most triangles that has one, or of those square to `to`.
    fn directionOf(view: View, to: ?Vec3) ?Vec3 {
        var most: u32 = 0;
        var out: ?Vec3 = null;
        for (view.sheets) |s| {
            if (s.count <= most) continue;
            const d = switch (view.body.geometry.surface(view.body.face(s.face).surface)) {
                .nurbs => continue,
                .extrusion => |surface| surface.d,
                inline else => |surface| surface.frame.z,
            };
            if (to) |z| if (@abs(vec.dot(d, z)) > view.body.tol.angleSine()) continue;
            most = s.count;
            out = d;
        }
        return out;
    }

    pub fn see(self: Frame, p: Vec3) Vec3 {
        const axes = self.axes orelse return p;
        return .{ vec.dot(axes[0], p), vec.dot(axes[1], p), vec.dot(axes[2], p) };
    }

    /// The place seen at `p`.
    pub fn back(self: Frame, p: Vec3) Vec3 {
        const axes = self.axes orelse return p;
        return vec.add(vec.scale(axes[0], p[0]), vec.add(vec.scale(axes[1], p[1]), vec.scale(axes[2], p[2])));
    }
};

/// A face of the mesh: its triangles, and how far its chords may bow at the resolution asked
/// for, before any refinement (`Pair.reach` stays as the mesh is refined).
pub const Sheet = struct {
    face: types.FaceIndex,
    first: u32,
    count: u32,
    bow: f64,
    /// What of `bow` is about the axis the face turns about, 0 for one that turns about none.
    round: f64,
    /// What two polygons alike cut as this face is keep of the distance between them: the
    /// cosine of half the turn a chord takes, each way.
    keeps: f64,
    /// Whether the mesh is the face itself: a plane between straight edges.
    exact: bool,
};

/// What is between two faces: the body, or the space beside it.
pub const Kind = enum { wall, gap };

/// Two faces (by sheet) whose meshes break a rule.
pub const Fault = struct {
    sheets: [2]u32,
    what: What,
    /// The mean error of the thickness, as a share of it, and the most it may be.
    off: f64,
    allowed: f64,
    /// Which directions of each face to refine, `u` and `v`.
    refine: [2][2]bool,

    /// The worst first: material that is not the body's shape, and then a gap narrower than the
    /// body's.
    pub const What = enum {
        /// The two cross or lie on one another.
        crossing,
        /// The wall between them has not its thickness.
        wall,
        /// The gap between them is narrower than the body's: every wall is the body's.
        gap,

        /// Whether the mesh has material the body has not, or lacks some it has.
        pub fn material(self: What) bool {
            return self != .gap;
        }
    };
};

/// A triangle as the rules read it.
const Corner3 = [3]Vec3;

/// Every two faces of the mesh that break a rule, in the order of their sheets, appended to
/// `faults`.
pub fn find(allocator: std.mem.Allocator, mesh: View, faults: *std.ArrayList(Fault)) error{OutOfMemory}!void {
    const n = mesh.sheets.len;
    for (mesh.sheets) |s| {
        if (!s.exact) break;
    } else return;
    var view = mesh;
    view.frame = .of(mesh);
    const seen: []Vec3 = if (view.frame.axes != null) try allocator.alloc(Vec3, mesh.positions.len) else &.{};
    defer allocator.free(seen);
    for (seen, mesh.positions[0..seen.len]) |*to, p| to.* = view.frame.see(p);
    if (view.frame.axes != null) view.seen = seen;
    var near = try Neighbours.init(allocator, view);
    defer near.deinit(allocator);
    var pairs: std.ArrayList([2]u32) = .empty;
    defer pairs.deinit(allocator);
    try near.pairs(allocator, &pairs);
    if (pairs.items.len == 0) return;
    work.add(.wall_pairs, pairs.items.len);
    const trees = try allocator.alloc(?Bvh, n);
    @memset(trees, null);
    defer {
        for (trees) |*t| if (t.*) |*tree| tree.deinit(allocator);
        allocator.free(trees);
    }
    const read = try allocator.alloc(Measured, pairs.items.len);
    defer allocator.free(read);
    for (pairs.items, read) |p, *m| m.* = .of(view, p);
    var walk: Walk = .{ .allocator = allocator, .view = view, .near = &near, .trees = trees, .zone = view.body.tol.zone, .pairs = pairs.items, .read = read };
    try walk.crossings();
    try walk.thicknesses();
    // Each pair's part of its wall: a surface is one side of it however many faces it has
    var by_surfaces: std.AutoHashMapUnmanaged([3]u32, Wall) = .empty;
    defer by_surfaces.deinit(allocator);
    for (read) |m| for (std.enums.values(Kind)) |kind| {
        const entry = try by_surfaces.getOrPutValue(allocator, m.key(kind), .{});
        entry.value_ptr.add(m, kind);
    };
    for (pairs.items, read) |p, m| {
        var fault: Fault = .{ .sheets = p, .what = .crossing, .off = 0, .allowed = m.allowed, .refine = @splat(@splat(false)) };
        var thin: ?Kind = null;
        for (std.enums.values(Kind)) |kind| {
            const wall = by_surfaces.get(m.key(kind)).?;
            if (!(wall.off() > wall.allowed)) continue;
            // A piece of the wall that errs little is left to those that err most
            if (!mark(&fault.refine, m.err[@backingInt(kind)], wall.most) and wall.most > 0) continue;
            if (thin == null) thin = kind;
            fault.off = @max(fault.off, wall.off());
            fault.allowed = @max(fault.allowed, wall.allowed);
        }
        if (m.crossing) {
            if (thin == null) _ = mark(&fault.refine, m.cross_err, mostOf(m.cross_err));
        } else fault.what = switch (thin orelse continue) {
            .wall => .wall,
            .gap => .gap,
        };
        try faults.append(allocator, fault);
    }
}

/// The first fault of the worst kind.
pub fn worst(faults: []const Fault) Fault {
    var out = faults[0];
    for (faults[1..]) |fault| if (@backingInt(fault.what) < @backingInt(out.what)) {
        out = fault;
    };
    return out;
}

/// Marks the directions that err near the most, `most`; whether any does.
fn mark(refine: *[2][2]bool, err: [2][2]f64, most: f64) bool {
    var any = false;
    for (err, refine) |f, *r| for (f, r) |e, *yes| {
        const errs = most > 0 and e >= ALSO * most;
        yes.* = yes.* or errs;
        any = any or errs;
    };
    return any;
}

/// What a pair of faces adds to the wall and to the gap between their surfaces, each by `Kind`: by
/// its two sides, twice the volume and what the chords change of it, each side's own reading; what
/// errs by side and direction, and at the crossings alone.
const Measured = struct {
    /// The two sides' surfaces, the lesser first where the faces are the other way about.
    surfaces: [2]u32,
    swapped: bool,
    allowed: f64,
    volume: [2][2]f64 = @splat(@splat(0)),
    off: [2][2]f64 = @splat(@splat(0)),
    err: [2][2][2]f64 = @splat(@splat(@splat(0))),
    crossing: bool = false,
    cross_err: [2][2]f64 = @splat(@splat(0)),

    fn of(view: View, pair: [2]u32) Measured {
        const a = view.sheets[pair[0]];
        const b = view.sheets[pair[1]];
        const ids = [2]u32{ @bitCast(view.body.face(a.face).surface), @bitCast(view.body.face(b.face).surface) };
        const swapped = ids[1] < ids[0];
        return .{ .surfaces = if (swapped) .{ ids[1], ids[0] } else ids, .swapped = swapped, .allowed = SHARE + 1 - @min(a.keeps, b.keeps) };
    }

    fn key(self: Measured, kind: Kind) [3]u32 {
        return .{ self.surfaces[0], self.surfaces[1], @backingInt(kind) };
    }
};

/// The wall between two surfaces, or the gap, over every pair of faces on them.
const Wall = struct {
    allowed: f64 = 0,
    volume: [2]f64 = .{ 0, 0 },
    changed: [2]f64 = .{ 0, 0 },
    /// The most a pair errs by in one direction.
    most: f64 = 0,

    fn add(self: *Wall, m: Measured, kind: Kind) void {
        self.allowed = @max(self.allowed, m.allowed);
        for (m.volume[@backingInt(kind)], m.off[@backingInt(kind)], 0..) |volume, changed, side| {
            const k = if (m.swapped) 1 - side else side;
            self.volume[k] += volume;
            self.changed[k] += changed;
        }
        self.most = @max(self.most, mostOf(m.err[@backingInt(kind)]));
    }

    /// The mean error of its thickness, as a share of it, from the side that errs more.
    fn off(self: Wall) f64 {
        var most: f64 = 0;
        for (self.volume, self.changed) |volume, changed| if (volume > 0) {
            most = @max(most, changed / volume);
        };
        return most;
    }
};

fn mostOf(err: [2][2]f64) f64 {
    return @max(@max(err[0][0], err[0][1]), @max(err[1][0], err[1][1]));
}

/// The nearest face to either side of a triangle that looks back at it.
const Hits = [2]?Hit;
/// A place across a wall or a gap from a triangle's middle: on triangle `triangle` of the other
/// sheet of pair `pair`, of which the walk's is side `side`, `at` along the triangle's normal in the
/// mesh and `exact` between the two surfaces.
const Hit = struct { pair: u32, side: u1, triangle: u32, at: f64, exact: f64 };

/// The pairs asked both rules.
const Walk = struct {
    allocator: std.mem.Allocator,
    view: View,
    near: *const Neighbours,
    /// Each sheet's triangles, built when a pair first needs them.
    trees: []?Bvh,
    zone: f64,
    pairs: []const [2]u32,
    read: []Measured,

    // The walk of one sheet beside another: the pair, which side of it, their surfaces
    pair: u32 = 0,
    side: u1 = 0,
    reach: f64 = 0,
    own: Sheet = undefined,
    surface: surfaces.Surface = undefined,
    beyond: surfaces.Surface = undefined,
    /// The sheet its triangles are held against.
    against: Sheet = undefined,
    /// Whether the two are cut alike about the axis they turn about, and the normal of the one that
    /// is a plane square to it.
    turned: bool = false,
    level: ?Vec3 = null,
    /// What each triangle of the walk's sheet has met so far, and those that met any.
    hits: []Hits = &.{},
    met: std.ArrayList(u32) = .empty,
    failed: bool = false,

    // The walk of one triangle
    from: usize = 0,
    ids: [3]u32 = undefined,
    triangle: Corner3 = undefined,
    middle: Vec3 = undefined,
    normal: Vec3 = undefined,
    doubled: f64 = 0,
    here: surfaces.Sample = undefined,
    at: Vec2 = undefined,
    /// The face's outward normal at its surface there.
    outward: Vec3 = undefined,
    /// The triangle of the other sheet that this one crosses.
    crossed: ?u32 = null,

    /// Asks each two triangles of each pair once whether they are in each other's way.
    fn crossings(self: *Walk) error{OutOfMemory}!void {
        for (0..self.pairs.len) |i| {
            const boxes = self.begin(@intCast(i), 0);
            if (!boxes[0].overlaps(boxes[1])) continue;
            try self.need();
            self.trees[self.pairs[i][0]].?.query(boxes[1], self, askCrossing);
        }
    }

    /// Asks each triangle how far from it the nearest face to either side is, over every pair its
    /// sheet is of, and lays each to the pair it is met in.
    fn thicknesses(self: *Walk) error{OutOfMemory}!void {
        const Beside = struct { sheet: u32, pair: u32, side: u1 };
        var beside: std.ArrayList(Beside) = .empty;
        defer beside.deinit(self.allocator);
        var most: usize = 0;
        for (self.pairs, 0..) |p, i| {
            // Two that lose alike keep what is between them, and none is that near
            if (self.near.reach(p[0], p[1]) <= self.zone) continue;
            for (p[0..if (p[0] == p[1]) 1 else 2], 0..) |sheet, side| {
                try beside.append(self.allocator, .{ .sheet = sheet, .pair = @intCast(i), .side = @intCast(side) });
                most = @max(most, self.view.sheets[sheet].count);
            }
        }
        std.mem.sort(Beside, beside.items, {}, struct {
            fn less(_: void, a: Beside, b: Beside) bool {
                return a.sheet < b.sheet or (a.sheet == b.sheet and a.pair < b.pair);
            }
        }.less);
        self.hits = try self.allocator.alloc(Hits, most);
        defer self.allocator.free(self.hits);
        @memset(self.hits, .{ null, null });
        defer self.met.deinit(self.allocator);
        for (beside.items, 0..) |b, i| {
            const boxes = self.begin(b.pair, b.side);
            try self.need();
            self.trees[b.sheet].?.query(boxes[1 - @as(usize, b.side)].inflated(self.reach), self, askThickness);
            if (self.failed) return error.OutOfMemory;
            if (i + 1 < beside.items.len and beside.items[i + 1].sheet == b.sheet) continue;
            for (self.met.items) |item| {
                for (self.hits[item]) |hit| if (hit) |h| self.lay(item, h);
                self.hits[item] = .{ null, null };
            }
            self.met.clearRetainingCapacity();
        }
    }

    /// Turns to side `side` of pair `i`; the boxes of its two.
    fn begin(self: *Walk, i: u32, side: u1) [2]Box3 {
        const p = self.pairs[i];
        self.pair = i;
        self.side = side;
        self.reach = self.near.reach(p[0], p[1]);
        self.own = self.view.sheets[p[side]];
        self.against = self.view.sheets[p[1 - side]];
        self.surface = self.surfaceOf(self.own);
        self.beyond = self.surfaceOf(self.against);
        self.turned = self.near.turnAlike(p[0], p[1]);
        self.level = null;
        if (self.turned) for ([_]surfaces.Surface{ self.surface, self.beyond }) |s| if (s == .plane) {
            self.level = s.plane.frame.z;
        };
        return .{ self.near.places[p[0]].box, self.near.places[p[1]].box };
    }

    /// The way `d` from a place on the one face of the pair to one on the other, less what a chord
    /// about their axis lies nearer it: a plane square to the axis has no such chord to lose it with,
    /// and is as far from the other's as from its profile.
    fn way(self: *const Walk, d: Vec3) Vec3 {
        const along = self.level orelse return d;
        return vec.scale(along, vec.dot(d, along));
    }

    fn surfaceOf(self: *const Walk, s: Sheet) surfaces.Surface {
        return self.view.body.geometry.surface(self.view.body.face(s.face).surface);
    }

    /// Whether the pair is one sheet against itself.
    fn itself(self: *const Walk) bool {
        return self.pairs[self.pair][0] == self.pairs[self.pair][1];
    }

    /// The trees of the pair's two.
    fn need(self: *Walk) error{OutOfMemory}!void {
        for (self.pairs[self.pair]) |sheet| {
            if (self.trees[sheet] != null) continue;
            const s = self.view.sheets[sheet];
            const boxes = try self.allocator.alloc(Box3, s.count);
            defer self.allocator.free(boxes);
            for (boxes, s.first..) |*box, i| {
                box.* = .empty;
                for (self.view.triangles[i]) |v| box.grow(self.view.seen[v]);
            }
            self.trees[sheet] = try Bvh.build(self.allocator, boxes);
        }
    }

    fn corners(self: *const Walk, i: u32) Corner3 {
        const t = self.view.triangles[i];
        return .{ self.view.positions[t[0]], self.view.positions[t[1]], self.view.positions[t[2]] };
    }

    /// Turns to triangle `item` of the walk's sheet; false for a sliver, which has no normal.
    fn turnTo(self: *Walk, item: u32) bool {
        const i = self.own.first + item;
        self.from = i;
        self.ids = self.view.triangles[i];
        self.triangle = self.corners(i);
        const cross = vec.cross(vec.sub(self.triangle[1], self.triangle[0]), vec.sub(self.triangle[2], self.triangle[0]));
        self.doubled = vec.length(cross);
        if (thinner(self.triangle, self.doubled, self.zone)) return false;
        self.normal = vec.scale(cross, 1 / self.doubled);
        self.middle = middleOf3(self.triangle);
        self.at = middleOf(self.view.uv[i]);
        self.here = self.surface.sample(self.at[0], self.at[1]);
        return true;
    }

    fn askCrossing(self: *Walk, item: u32) bool {
        if (!self.turnTo(item)) return true;
        var box = Box3.empty;
        for (self.ids) |v| box.grow(self.view.seen[v]);
        self.crossed = null;
        self.trees[self.pairs[self.pair][1]].?.query(box, self, visitCrossing);
        const other = self.crossed orelse return true;
        const out = &self.read[self.pair];
        out.crossing = true;
        const uv = self.view.uv[self.from];
        const its = self.view.uv[other];
        if (std.math.isNan(uv[0][0]) or std.math.isNan(its[0][0])) return true;
        const at = middleOf(its);
        const there = self.beyond.sample(at[0], at[1]);
        blame(&out.cross_err, 0, self.doubled, self.turned, self.here, stand(self.here, uv, THIRD, self.middle, self.normal), there, stand(there, its, THIRD, middleOf3(self.corners(other)), self.normal));
        return true;
    }

    fn visitCrossing(self: *Walk, item: u32) bool {
        const i = self.against.first + item;
        const alone = self.itself();
        if (alone and i <= self.from) return true;
        const t = self.corners(i);
        // A sliver along an edge covers nothing, and its plane is its rounding's
        if (thinner(t, vec.length(vec.cross(vec.sub(t[1], t[0]), vec.sub(t[2], t[0]))), self.zone)) return true;
        // Within one face, neighbours fold no further than the surface does
        if (alone and self.sharesCorner(i)) return true;
        switch (crossing(self.triangle, self.normal, t, self.zone)) {
            .none => return true,
            .through => {},
            // Two faces within the zone of each other there, a cusp's first zones, are one place
            .cover => if (self.facesApart(i, t) <= self.zone) return true,
        }
        self.crossed = i;
        return false;
    }

    fn sharesCorner(self: *const Walk, i: u32) bool {
        for (self.view.triangles[i]) |x| for (self.ids) |y| if (x == y) return true;
        return false;
    }

    /// How far apart the two faces are at the middle of the walk's triangle, `t` (triangle `i` of
    /// the other sheet) in its plane, along the one's normal: where a triangle is a long sliver,
    /// its places along it are its rounding's. None for a fold's, nor at a pole.
    fn facesApart(self: *const Walk, i: u32, t: Corner3) f64 {
        const its = at2(self.view.uv[i], weights(t, self.middle));
        if (std.math.isNan(self.view.uv[self.from][0][0]) or std.math.isNan(its[0])) return 0;
        const out = outwardAt(self.view.body, self.own.face, self.here) orelse return 0;
        return @abs(heightOver(self.surface, self.at, self.here, out, self.way(vec.sub(self.beyond.sample(its[0], its[1]).p, self.here.p))));
    }

    fn askThickness(self: *Walk, item: u32) bool {
        if (!self.turnTo(item) or !self.stands()) return true;
        const had = self.hits[item];
        // Seen along other directions, a place is off by its rounding
        const grow = if (self.view.frame.axes == null) 0 else canonical.roundingAt(vec.length(self.middle) + self.reach);
        self.trees[self.pairs[self.pair][1 - self.side]].?.querySegment(self.view.frame.see(self.middle), self.view.frame.see(self.normal), -self.reach, self.reach, grow, self, visitThickness);
        if (had[0] == null and had[1] == null and (self.hits[item][0] != null or self.hits[item][1] != null)) self.met.append(self.allocator, item) catch {
            self.failed = true;
            return false;
        };
        return true;
    }

    /// Whether the walk's triangle stands for its surface: not a sliver between points of one edge,
    /// which stands across it and is no side of a wall, nor a fold's.
    fn stands(self: *Walk) bool {
        if (std.math.isNan(self.view.uv[self.from][0][0])) return false;
        self.outward = outwardAt(self.view.body, self.own.face, self.here) orelse return false;
        return @abs(vec.dot(self.outward, self.normal)) >= FACES;
    }

    fn visitThickness(self: *Walk, item: u32) bool {
        const i = self.against.first + item;
        if (i == self.from or (self.itself() and self.sharesCorner(i))) return true;
        if (std.math.isNan(self.view.uv[i][0][0])) return true;
        const t = self.corners(i);
        const cross = vec.cross(vec.sub(t[1], t[0]), vec.sub(t[2], t[0]));
        const slope = vec.dot(cross, self.normal);
        if (slope == 0) return true;
        const at = vec.dot(vec.sub(t[0], self.middle), cross) / slope;
        const end = vec.addScaled(self.middle, self.normal, at);
        const w = weights(t, end);
        if (!(@min(w[0], @min(w[1], w[2])) >= -ON_SIDE)) return true;
        const uv = at2(self.view.uv[i], w);
        const there = self.beyond.sample(uv[0], uv[1]);
        // The surfaces tell whether it looks back, as a sliver between points of one edge may face
        // any way, and is no side either
        const out = outwardAt(self.view.body, self.against.face, there) orelse return true;
        if (-vec.dot(out, self.outward) < OPPOSED or @abs(vec.dot(out, cross)) < FACES * vec.length(cross)) return true;
        // From the meshes' distance to the surfaces' by what the chords stand off at either end
        const moved = self.way(vec.sub(vec.sub(there.p, end), vec.sub(self.here.p, self.middle)));
        const lean = vec.dot(self.outward, self.normal);
        const exact = at + heightOver(self.surface, self.at, self.here, self.outward, moved) / lean;
        if (@abs(exact) > self.reach) return true;
        const kind: Kind = if ((exact > 0) == (lean > 0)) .gap else .wall;
        // Past the middle of the circle a face curls round at, it is across a bore, as wide as its
        // chords make any circle: the hole a ring turned part of the way leaves about the axis
        // was a gap no refinement kept, its sides running together
        const side: f64 = if (kind == .gap) 1 else -1;
        if (@abs(exact) * @max(curl(self.here, vec.scale(self.outward, side)), curl(there, vec.scale(out, side))) > 1) return true;
        const hit = &self.hits[self.from - self.own.first][@backingInt(kind)];
        if (hit.* == null or @abs(exact) < @abs(hit.*.?.exact)) hit.* = .{ .pair = self.pair, .side = self.side, .triangle = i, .at = at, .exact = exact };
        return true;
    }

    /// Lays what triangle `item` of the walk's sheet met to the wall or the gap of that pair.
    fn lay(self: *Walk, item: u32, hit: Hit) void {
        // Two faces within the zone of each other there, a cusp's first zones, are one place
        if (@abs(hit.exact) <= self.zone) return;
        _ = self.begin(hit.pair, hit.side);
        if (!self.turnTo(item) or !self.stands()) return;
        const facing = vec.dot(self.outward, self.normal);
        const kind: usize = @backingInt(@as(Kind, if ((hit.exact > 0) == (facing > 0)) .gap else .wall));
        const out = &self.read[hit.pair];
        out.volume[kind][hit.side] += self.doubled * @abs(hit.exact);
        // A gap the chords only widen parts the two all the more, by no more than the resolution's
        // own: it is right as it is. One they narrow may close
        const off = if (kind == @backingInt(Kind.gap)) (hit.exact - hit.at) * std.math.sign(hit.exact) else @abs(hit.at - hit.exact);
        // Off by no more than the zone, it is as near as the body itself says
        if (off <= self.zone) return;
        out.off[kind][hit.side] += self.doubled * off;
        // By direction: what the two stand off by in each, less what they share
        const end = vec.addScaled(self.middle, self.normal, hit.at);
        const its = self.view.uv[hit.triangle];
        const w = weights(self.corners(hit.triangle), end);
        const at = at2(its, w);
        const there = self.beyond.sample(at[0], at[1]);
        const along = if (facing < 0) vec.scale(self.outward, -1) else self.outward;
        blame(&out.err[kind], hit.side, self.doubled, self.turned, self.here, stand(self.here, self.view.uv[self.from], THIRD, self.middle, along), there, stand(there, its, w, end, along));
    }
};

fn middleOf(uv: [3]Vec2) Vec2 {
    return at2(uv, THIRD);
}

fn at2(uv: [3]Vec2, w: [3]f64) Vec2 {
    return .{ w[0] * uv[0][0] + w[1] * uv[1][0] + w[2] * uv[2][0], w[0] * uv[0][1] + w[1] * uv[1][1] + w[2] * uv[2][1] };
}

fn middleOf3(t: Corner3) Vec3 {
    return vec.scale(vec.add(vec.add(t[0], t[1]), t[2]), 1.0 / 3.0);
}

/// The outward unit normal of face `f` at a sample of its surface; null where it has none (a pole).
fn outwardAt(body: *const Body, f: types.FaceIndex, s: surfaces.Sample) ?Vec3 {
    const n = vec.normalized(vec.cross(s.du, s.dv)) orelse return null;
    return if (body.face(f).same_sense) n else vec.scale(n, -1);
}

/// One over the radius of the tightest circle, of those along `u` and along `v`, a surface curls
/// round at the sample to the side of its unit normal `n`; 0 for one that curls to that side nowhere.
fn curl(s: surfaces.Sample, n: Vec3) f64 {
    const uu = vec.dot(s.du, s.du);
    const vv = vec.dot(s.dv, s.dv);
    return @max(0, @max(if (uu > 0) vec.dot(s.duu, n) / uu else 0, if (vv > 0) vec.dot(s.dvv, n) / vv else 0));
}

/// How far aside of the sample `p` lies, in `u` and in `v`.
fn aside(s: surfaces.Sample, p: Vec3) Vec2 {
    const d = vec.sub(p, s.p);
    const uu = vec.dot(s.du, s.du);
    const vv = vec.dot(s.dv, s.dv);
    return .{ if (uu > 0) vec.dot(d, s.du) / uu else 0, if (vv > 0) vec.dot(d, s.dv) / vv else 0 };
}

/// The height along the normal `n` of a place `d` from the sample at `uv` over the surface below it,
/// which bends away where the place lies aside. The surface is asked there, not told by its curve here: at the tip of an ellipse a wall thick that changes faster than any place is far.
fn heightOver(surface: surfaces.Surface, uv: Vec2, s: surfaces.Sample, n: Vec3, d: Vec3) f64 {
    const at = aside(s, vec.add(s.p, d));
    return vec.dot(vec.sub(vec.add(s.p, d), surface.eval(uv[0] + at[0], uv[1] + at[1])), n);
}

/// How far the point `p` of a triangle, at weights `w` of its corners `uv` on the surface,
/// stands off it along `n` by the corners' spread in `u` and in `v`: half the second
/// derivative times the spread's mean square, less what `p` lies aside of the sample, and half of
/// what the surface twists between the two to each. What it lies aside is laid to the direction
/// whose spread moved it there: the middle of a cone's or a ring's chord about the axis lies aside
/// along the profile, however fine that is cut.
fn stand(s: surfaces.Sample, uv: [3]Vec2, w: [3]f64, p: Vec3, n: Vec3) [2]f64 {
    const m = at2(uv, w);
    const d = aside(s, p);
    const first = [2]Vec3{ s.du, s.dv };
    const second = [2]Vec3{ s.duu, s.dvv };
    var spread: [2]f64 = .{ 0, 0 };
    for (uv, w) |c, k| for (0..2) |i| {
        spread[i] += k * (c[i] - m[i]) * (c[i] - m[i]);
    };
    var off: [2]f64 = undefined;
    for (&off, second, spread) |*o, bend, square| o.* = 0.5 * vec.dot(bend, n) * square;
    for (0..2) |j| {
        const less = 0.5 * vec.dot(second[j], n) * d[j] * d[j];
        const push = [2]f64{ @abs(vec.dot(second[0], first[j])) * spread[0], @abs(vec.dot(second[1], first[j])) * spread[1] };
        const all = push[0] + push[1];
        for (&off, push, 0..) |*o, by, i| {
            const share = if (all > 0) by / all else @as(f64, @floatFromInt(@intFromBool(i == j)));
            o.* -= less * share;
        }
    }
    // A twisted patch bends along neither, only between the two: each is as much to blame
    var both = -d[0] * d[1];
    for (uv, w) |c, k| both += k * (c[0] - m[0]) * (c[1] - m[1]);
    const twist = 0.5 * vec.dot(s.duv, n) * both;
    return .{ off[0] + twist, off[1] + twist };
}

/// The weights of `p` over triangle `t`, `p` in its plane.
fn weights(t: Corner3, p: Vec3) [3]f64 {
    const n = vec.cross(vec.sub(t[1], t[0]), vec.sub(t[2], t[0]));
    const d = vec.dot(n, n);
    const a = vec.dot(vec.cross(vec.sub(t[1], p), vec.sub(t[2], p)), n) / d;
    const b = vec.dot(vec.cross(vec.sub(t[2], p), vec.sub(t[0], p)), n) / d;
    return .{ a, b, 1 - a - b };
}

/// Lays what a wall is off by at a place to the two faces' directions: `own` and `its`, how far
/// the two meshes stand off there by `u` and by `v`. Where the two faces run the same way, only
/// what they differ by, laid to each by its share: what both bow by alike thins nothing. And
/// nothing to `u` of two that are cut alike about one axis (`turned`), whose bows there differ by
/// their rounding, more than a thin wall is thick: a crescent of 0.008 turned 30000 from its axis had
/// its turn cut 32 times finer before its profile was cut at all.
fn blame(err: *[2][2]f64, side: usize, weight: f64, turned: bool, here: surfaces.Sample, own: [2]f64, there: surfaces.Sample, its: [2]f64) void {
    const way = alike(here, there);
    for (@intFromBool(turned)..2) |k| {
        const j = if (way == .across) 1 - k else k;
        const a = @abs(own[k]);
        const b = @abs(its[j]);
        if (a + b == 0) continue;
        const e = if (way == .neither) a + b else @abs(its[j] - own[k]);
        err[side][k] += weight * e * a / (a + b);
        err[1 - side][j] += weight * e * b / (a + b);
    }
}

const Alike = enum { along, across, neither };

/// Whether two surfaces' `u` run one way at a place, or the one's `u` along the other's `v`.
fn alike(a: surfaces.Sample, b: surfaces.Sample) Alike {
    if (oneWay(a.du, b.du) or oneWay(a.dv, b.dv)) return .along;
    if (oneWay(a.du, b.dv) or oneWay(a.dv, b.du)) return .across;
    return .neither;
}

fn oneWay(a: Vec3, b: Vec3) bool {
    const c = vec.dot(a, b);
    return c * c > ONE_WAY * vec.dot(a, a) * vec.dot(b, b);
}

/// Whether triangle `t`, twice its area `doubled`, is no higher than the zone.
fn thinner(t: Corner3, doubled: f64, zone: f64) bool {
    const l = @max(vec.distance(t[0], t[1]), @max(vec.distance(t[1], t[2]), vec.distance(t[2], t[0])));
    return !(doubled > zone * l);
}

/// How two triangles are in each other's way.
const Crossing = enum { none, through, cover };

/// Whether triangles `a` (of unit normal `n`) and `b` pass through each other by more than `zone`
/// or cover a common area of one plane. By how far the one would have to move to part from the
/// other, the least they overlap by along either's normal or across a side of each: two that meet
/// at a common corner or side part by no move at all, however far each reaches past the other's
/// plane.
fn crossing(a: Corner3, n: Vec3, b: Corner3, zone: f64) Crossing {
    const over = reachOver(b, a[0], n);
    const flat = canonical.roundingAt(vec.length(a[0]) + vec.distance(a[0], a[1]));
    if (over[0] >= -flat and over[1] <= flat) return if (coverEachOther(a, b, n)) .cover else .none;
    if (over[0] >= -zone or over[1] <= zone) return .none;
    const m = vec.normalized(vec.cross(vec.sub(b[1], b[0]), vec.sub(b[2], b[0]))) orelse return .none;
    const under = reachOver(a, b[0], m);
    if (under[0] >= -zone or under[1] <= zone) return .none;
    for (0..3) |i| for (0..3) |j| {
        // Level sides have the two normals' own readings, or the triangles are one plane's
        const across = vec.normalized(vec.cross(vec.sub(a[(i + 1) % 3], a[i]), vec.sub(b[(j + 1) % 3], b[j]))) orelse continue;
        const own = reachOver(a, a[0], across);
        const its = reachOver(b, a[0], across);
        if (@min(own[1] - its[0], its[1] - own[0]) <= zone) return .none;
    };
    return .through;
}

/// The least and the most a triangle's corners reach along unit `way` from `o`.
fn reachOver(t: Corner3, o: Vec3, way: Vec3) [2]f64 {
    const h = [3]f64{ vec.dot(vec.sub(t[0], o), way), vec.dot(vec.sub(t[1], o), way), vec.dot(vec.sub(t[2], o), way) };
    return .{ @min(h[0], @min(h[1], h[2])), @max(h[0], @max(h[1], h[2])) };
}

/// Whether two triangles of one plane of normal `n` cover a common area: no side of either
/// has the other on its far side.
fn coverEachOther(a: Corner3, b: Corner3, n: Vec3) bool {
    const axis = vec.maxAxis(.{ @abs(n[0]), @abs(n[1]), @abs(n[2]) });
    const x = (axis + 1) % 3;
    const y = (axis + 2) % 3;
    var p: [2][3]Vec2 = undefined;
    for (a, &p[0]) |q, *o| o.* = .{ q[x], q[y] };
    for (b, &p[1]) |q, *o| o.* = .{ q[x], q[y] };
    for (0..2) |i| {
        const t = p[i];
        const way = predicates.orient2d(t[0], t[1], t[2]);
        if (way == 0) return false;
        for (0..3) |k| {
            var out = true;
            for (p[1 - i]) |q| out = out and predicates.orient2d(t[k], t[(k + 1) % 3], q) * way <= 0;
            if (out) return false;
        }
    }
    return true;
}
