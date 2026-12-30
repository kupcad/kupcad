//! Which two faces of a mesh may be in each other's way (docs/architecture.md §7.7): the pairs
//! `walls.zig` asks its rules of, and how far apart two may be and their chords still matter
//! (`Neighbours.reach`).
//!
//! Faces turned about one axis have boxes in one another's however far apart they run, 400 rings
//! every one of them in every other's. Seen in their half plane beside the axis they lie apart, as
//! their profiles do, and no two are nearer in space than there: so the faces of one axis are
//! compared there (`Place.meridian`), and only those of different axes by their boxes in space, axis
//! with axis first. And two such faces cut at the same angles about it lose alike to the chords
//! about it: a polygon in a polygon, whose distance is the profiles'. What those bow by is no part
//! of the pair's reach (`Grid`).

const std = @import("std");
const trig = @import("../math/trig.zig");
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const types = @import("../topology/types.zig");
const bvh = @import("../spatial/bvh.zig");
const walls = @import("walls.zig");
const Vec3 = vec.Vec3;
const Box3 = geometry.Box3;
const Bvh = bvh.Bvh;
const Body = body_mod.Body;
const View = walls.View;
const Sheet = walls.Sheet;

const NONE: u32 = std.math.maxInt(u32);
/// The side of the cells axes are looked for in, in zones: any well over the zone does.
const AXIS_CELL: f64 = 1024;
/// How near a grid's line an angle is on it, as a share of the grid's step: the angles' rounding.
const ON_GRID: f64 = 1e-6;

/// A line faces turn about: the point of it nearest the mesh's middle, a unit direction, and the
/// direction its angles are told from.
const Axis = struct {
    at: Vec3,
    along: Vec3,
    zero: Vec3,

    /// How far round the axis unit `d`, square to it, is.
    fn angle(self: Axis, d: Vec3) f64 {
        return trig.atan2(vec.dot(vec.cross(self.along, self.zero), d), vec.dot(self.zero, d));
    }
};

/// The angles about its axis a face is cut at: every `step` from `phase`, no triangle past one
/// step, and its two ends.
const Grid = struct {
    step: f64,
    phase: f64,
    ends: [2]f64,

    fn holds(self: Grid, angle: f64) bool {
        const k = wrapped(angle - self.phase) / self.step;
        return @abs(k - @round(k)) <= ON_GRID;
    }

    /// Whether the two cut the angles both have at the same places.
    fn alike(self: Grid, other: Grid) bool {
        if (@abs(self.step - other.step) > ON_GRID * self.step or !self.holds(other.phase)) return false;
        return self.endsAt(other) and other.endsAt(self);
    }

    /// Whether the ends of `other` cut nothing here that is not cut already.
    fn endsAt(self: Grid, other: Grid) bool {
        const slack = ON_GRID * self.step;
        for (other.ends) |e| {
            const past = @mod(e - self.ends[0], 2 * std.math.pi);
            const inside = past > slack and past < self.ends[1] - self.ends[0] - slack;
            if (inside and !self.holds(e)) return false;
        }
        return true;
    }
};

/// Where a sheet of the mesh is.
pub const Place = struct {
    /// Along the directions of `walls.Frame`.
    box: Box3 = .empty,
    /// The axis its face turns about (a plane, square to one), by its place in the groups.
    group: u32 = NONE,
    /// Its triangles in the half plane beside that axis: how far along it, 0, how far from it.
    meridian: Box3 = .empty,
    /// The angles its chords are cut at about the axis; null where they follow no grid.
    grid: ?Grid = null,
};

/// The sheets of a mesh as they lie beside one another.
pub const Neighbours = struct {
    view: View,
    places: []Place,
    zone: f64,

    pub fn init(allocator: std.mem.Allocator, view: View) error{OutOfMemory}!Neighbours {
        const places = try allocator.alloc(Place, view.sheets.len);
        errdefer allocator.free(places);
        for (view.sheets, places) |s, *p| {
            p.* = .{};
            for (view.triangles[s.first..][0..s.count]) |t| for (t) |v| p.box.grow(view.seen[v]);
        }
        return .{ .view = view, .places = places, .zone = view.body.tol.zone };
    }

    pub fn deinit(self: *Neighbours, allocator: std.mem.Allocator) void {
        allocator.free(self.places);
        self.* = undefined;
    }

    /// Every two sheets that may break a rule of each other, the lesser first, in their order, and
    /// each that may of itself.
    pub fn pairs(self: *Neighbours, allocator: std.mem.Allocator, out: *std.ArrayList([2]u32)) error{OutOfMemory}!void {
        var axes = try self.group(allocator);
        defer axes.deinit(allocator);
        var gather: Gather = .{ .allocator = allocator, .of = self, .out = out };
        try self.within(allocator, axes.items.len, &gather);
        try self.between(allocator, axes.items.len, &gather);
        if (gather.failed) return error.OutOfMemory;
        for (self.view.sheets, 0..) |s, i| if (nearItself(self.view.body, s)) try out.append(allocator, .{ @intCast(i), @intCast(i) });
        std.mem.sort([2]u32, out.items, {}, struct {
            fn less(_: void, a: [2]u32, b: [2]u32) bool {
                return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
            }
        }.less);
    }

    /// How far apart two sheets may be and their chords still matter: past it, the most the two may
    /// bow at the resolution is within `walls.SHARE` of what is between them.
    pub fn reach(self: *const Neighbours, a: u32, b: u32) f64 {
        const s = self.view.sheets[a];
        const t = self.view.sheets[b];
        const shared = if (self.turnAlike(a, b)) s.round + t.round else 0;
        return (s.bow + t.bow - shared) / walls.SHARE;
    }

    /// Whether two sheets of one axis lose alike to their chords about it. A plane square to the
    /// axis loses nothing towards it: what a chord moves nearer the axis stays as far along it.
    pub fn turnAlike(self: *const Neighbours, a: u32, b: u32) bool {
        const p = self.places[a];
        const q = self.places[b];
        if (p.group == NONE or p.group != q.group) return false;
        const g = p.grid orelse return q.grid != null and self.isPlane(a);
        const h = q.grid orelse return self.isPlane(b);
        return g.alike(h);
    }

    fn isPlane(self: *const Neighbours, i: u32) bool {
        return self.view.body.geometry.surface(self.view.body.face(self.view.sheets[i].face).surface) == .plane;
    }

    /// Whether the two may break a rule: not both their faces themselves, nor pieces of one
    /// surface that comes near itself nowhere, and within reach.
    fn may(self: *const Neighbours, a: u32, b: u32) bool {
        const s = self.view.sheets[a];
        const t = self.view.sheets[b];
        if (s.count == 0 or t.count == 0 or (s.exact and t.exact)) return false;
        const p = self.places[a];
        const q = self.places[b];
        const far = self.reach(a, b);
        if (p.group != NONE and p.group == q.group and !p.meridian.inflated(far + self.zone).overlaps(q.meridian)) return false;
        if (!p.box.inflated(far).overlaps(q.box)) return false;
        const body = self.view.body;
        return !body.face(s.face).surface.eql(body.face(t.face).surface) or nearItself(body, s);
    }

    /// The most sheet `i` adds to a pair's reach.
    fn ownReach(self: *const Neighbours, i: usize) f64 {
        return self.view.sheets[i].bow / walls.SHARE;
    }

    /// Groups the sheets by the axis they turn about, and places those of an axis of two or more in
    /// the half plane beside it.
    fn group(self: *Neighbours, allocator: std.mem.Allocator) error{OutOfMemory}!std.ArrayList(Axis) {
        var whole = Box3.empty;
        for (self.places) |p| whole = Box3.merge(whole, p.box);
        const middle = self.view.frame.back(whole.center());
        var axes: std.ArrayList(Axis) = .empty;
        errdefer axes.deinit(allocator);
        var members: std.ArrayList(u32) = .empty;
        defer members.deinit(allocator);
        // The axes met so far by the cell of their point, those of one cell a list
        var cells: std.AutoHashMapUnmanaged([3]i64, u32) = .empty;
        defer cells.deinit(allocator);
        var next: std.ArrayList(u32) = .empty;
        defer next.deinit(allocator);
        const cell = AXIS_CELL * self.zone;
        for (self.view.sheets, self.places) |s, *p| {
            if (s.count == 0) continue;
            const own = axisOf(self.view.body, s, middle) orelse continue;
            p.group = find: {
                // Its cell and those a zone may take it to
                var low: [3]i64 = undefined;
                var high: [3]i64 = undefined;
                for (0..3) |k| {
                    low[k] = std.math.lossyCast(i64, @floor((own.at[k] - self.zone) / cell));
                    high[k] = std.math.lossyCast(i64, @floor((own.at[k] + self.zone) / cell));
                }
                var c = low;
                while (true) {
                    var at = cells.get(c) orelse NONE;
                    while (at != NONE) : (at = next.items[at]) {
                        const known = axes.items[at];
                        const lean = vec.length(vec.cross(known.along, own.along));
                        if (vec.distance(known.at, own.at) <= self.zone and lean * whole.extent() <= self.zone) break :find at;
                    }
                    const k = for (0..3) |k| {
                        if (c[k] < high[k]) break k;
                    } else break;
                    c[k] += 1;
                    for (0..k) |j| c[j] = low[j];
                }
                const new: u32 = @intCast(axes.items.len);
                for (&c, own.at) |*k, x| k.* = std.math.lossyCast(i64, @floor(x / cell));
                try axes.append(allocator, own);
                try members.append(allocator, 0);
                const entry = try cells.getOrPutValue(allocator, c, NONE);
                try next.append(allocator, entry.value_ptr.*);
                entry.value_ptr.* = new;
                break :find new;
            };
            members.items[p.group] += 1;
        }
        for (0.., self.places) |i, *p| if (p.group != NONE) {
            if (members.items[p.group] < 2) {
                p.group = NONE;
            } else self.placeBeside(i, axes.items[p.group]);
        };
        return axes;
    }

    /// The sheet's place in the half plane beside its axis, and its grid about it.
    fn placeBeside(self: *Neighbours, i: usize, axis: Axis) void {
        const p = &self.places[i];
        const s = self.view.sheets[i];
        for (self.view.triangles[s.first..][0..s.count]) |t| {
            var out: [3]Vec3 = undefined;
            var square: [3]f64 = undefined;
            for (t, &out, &square) |v, *o, *r| {
                const d = vec.sub(self.view.positions[v], axis.at);
                const h = vec.dot(d, axis.along);
                o.* = vec.addScaled(d, axis.along, -h);
                r.* = vec.dot(o.*, o.*);
                p.meridian.grow(.{ h, 0, @sqrt(r.*) });
            }
            // No nearer the axis than the nearest corner, less what the widest side bows towards it
            const nearest = @min(square[0], @min(square[1], square[2]));
            var turn: f64 = 1;
            for (0..3) |k| {
                const j = (k + 1) % 3;
                const both = @sqrt(square[k] * square[j]);
                turn = @min(turn, if (both > 0) vec.dot(out[k], out[j]) / both else 0);
            }
            p.meridian.grow(.{ p.meridian.min[0], 0, if (turn > 0) @sqrt(nearest * (1 + turn) / 2) else 0 });
        }
        p.grid = self.gridOf(s, axis);
    }

    /// The grid a sheet turned about `axis` is cut at; null for a plane, and where it follows none.
    fn gridOf(self: *const Neighbours, s: Sheet, axis: Axis) ?Grid {
        const frame = switch (self.view.body.geometry.surface(self.view.body.face(s.face).surface)) {
            .plane, .extrusion, .nurbs => return null,
            inline else => |surface| surface.frame,
        };
        const surface = self.view.body.geometry.surface(self.view.body.face(s.face).surface);
        const uv = self.view.uv[s.first..][0..s.count];
        var step: f64 = 0;
        var from: f64 = 0;
        var ends: [2]f64 = .{ std.math.inf(f64), -std.math.inf(f64) };
        for (uv) |t| {
            const lo = @min(t[0][0], @min(t[1][0], t[2][0]));
            const hi = @max(t[0][0], @max(t[1][0], t[2][0]));
            if (hi - lo > step) {
                step = hi - lo;
                from = lo;
            }
            ends = .{ @min(ends[0], lo), @max(ends[1], hi) };
        }
        if (!(step > 0)) return null;
        for (uv) |t| for (t) |c| {
            const k = (c[0] - from) / step;
            if (@abs(k - @round(k)) <= ON_GRID or c[0] == ends[0] or c[0] == ends[1] or std.math.isNan(k)) continue;
            // A corner at a pole has no angle of its own
            if (vec.length(surface.sample(c[0], c[1]).du) <= self.zone) continue;
            return null;
        };
        const zero = axis.angle(frame.x);
        const way: f64 = if (vec.dot(frame.turn(), axis.along) > 0) 1 else -1;
        const a = zero + way * ends[0];
        const b = zero + way * ends[1];
        return .{ .step = step, .phase = zero + way * from, .ends = .{ @min(a, b), @max(a, b) } };
    }

    /// The pairs of one axis, by their places beside it.
    fn within(self: *const Neighbours, allocator: std.mem.Allocator, count: usize, gather: *Gather) error{OutOfMemory}!void {
        const lists = try Lists.init(allocator, self.places, count);
        defer lists.deinit(allocator);
        var boxes: std.ArrayList(Box3) = .empty;
        defer boxes.deinit(allocator);
        for (0..count) |g| {
            const items = lists.of(g);
            if (items.len == 0) continue;
            boxes.clearRetainingCapacity();
            for (items) |i| try boxes.append(allocator, self.places[i].meridian.inflated(self.ownReach(i) + self.zone));
            var tree = try Bvh.build(allocator, boxes.items);
            defer tree.deinit(allocator);
            gather.items = .{ items, items };
            tree.selfPairs(gather, Gather.visit);
        }
    }

    /// The pairs of different axes or none, by their boxes: an axis's sheets are one item until
    /// another item comes near.
    fn between(self: *const Neighbours, allocator: std.mem.Allocator, count: usize, gather: *Gather) error{OutOfMemory}!void {
        const lists = try Lists.init(allocator, self.places, count);
        defer lists.deinit(allocator);
        // The axes' sheets first, then each of none by itself
        var units: std.ArrayList([]const u32) = .empty;
        defer units.deinit(allocator);
        for (0..count) |g| if (lists.of(g).len > 0) try units.append(allocator, lists.of(g));
        const alone = lists.of(count);
        for (0..alone.len) |i| try units.append(allocator, alone[i..][0..1]);
        const trees = try allocator.alloc(?Bvh, units.items.len);
        @memset(trees, null);
        defer {
            for (trees) |*t| if (t.*) |*tree| tree.deinit(allocator);
            allocator.free(trees);
        }
        const boxes = try allocator.alloc(Box3, units.items.len);
        defer allocator.free(boxes);
        for (units.items, boxes) |unit, *box| {
            box.* = .empty;
            for (unit) |i| box.* = Box3.merge(box.*, self.grown(i));
        }
        var tree = try Bvh.build(allocator, boxes);
        defer tree.deinit(allocator);
        var near: std.ArrayList([2]u32) = .empty;
        defer near.deinit(allocator);
        var plain: Gather = .{ .allocator = allocator, .of = null, .out = &near };
        tree.selfPairs(&plain, Gather.visit);
        if (plain.failed) return error.OutOfMemory;
        for (near.items) |pair| {
            const a = units.items[pair[0]];
            const b = units.items[pair[1]];
            if (a.len == 1 and b.len == 1) {
                gather.items = .{ a, b };
                _ = gather.visit(0, 0);
                continue;
            }
            for (pair) |u| if (trees[u] == null) {
                const own = try allocator.alloc(Box3, units.items[u].len);
                defer allocator.free(own);
                for (units.items[u], own) |i, *box| box.* = self.grown(i);
                trees[u] = try Bvh.build(allocator, own);
            };
            gather.items = .{ a, b };
            trees[pair[0]].?.queryPairs(&trees[pair[1]].?, gather, Gather.visit);
        }
    }

    fn grown(self: *const Neighbours, i: usize) Box3 {
        const box = self.places[i].box;
        return if (box.isEmpty()) box else box.inflated(self.ownReach(i));
    }
};

/// The sheets of each axis in turn, then those of none.
const Lists = struct {
    items: []u32,
    starts: []u32,

    fn init(allocator: std.mem.Allocator, places: []const Place, count: usize) error{OutOfMemory}!Lists {
        const items = try allocator.alloc(u32, places.len);
        errdefer allocator.free(items);
        const starts = try allocator.alloc(u32, count + 2);
        @memset(starts, 0);
        for (places) |p| starts[@min(p.group, count) + 1] += 1;
        for (1..starts.len) |i| starts[i] += starts[i - 1];
        for (0.., places) |i, p| {
            const at = &starts[@min(p.group, count)];
            items[at.*] = @intCast(i);
            at.* += 1;
        }
        // Each start has come to the next one's
        std.mem.copyBackwards(u32, starts[1..], starts[0 .. starts.len - 1]);
        starts[0] = 0;
        return .{ .items = items, .starts = starts };
    }

    fn deinit(self: Lists, allocator: std.mem.Allocator) void {
        allocator.free(self.items);
        allocator.free(self.starts);
    }

    fn of(self: Lists, i: usize) []const u32 {
        return self.items[self.starts[i]..self.starts[i + 1]];
    }
};

/// Appends the pairs a tree hands out, as `items` names them, that may break a rule (`of`).
const Gather = struct {
    allocator: std.mem.Allocator,
    of: ?*const Neighbours,
    out: *std.ArrayList([2]u32),
    items: ?[2][]const u32 = null,
    failed: bool = false,

    fn visit(self: *Gather, x: u32, y: u32) bool {
        const pair = if (self.items) |items| [2]u32{ items[0][x], items[1][y] } else [2]u32{ x, y };
        const sorted = [2]u32{ @min(pair[0], pair[1]), @max(pair[0], pair[1]) };
        if (self.of) |all| if (!all.may(sorted[0], sorted[1])) return true;
        self.out.append(self.allocator, sorted) catch {
            self.failed = true;
            return false;
        };
        return true;
    }
};

/// Whether a face may come near itself: a free-form one may curl back; a plane, a cylinder, a
/// cone, a sphere and a torus do not.
pub fn nearItself(body: *const Body, s: Sheet) bool {
    return switch (body.geometry.surface(body.face(s.face).surface)) {
        .plane, .cylinder, .cone, .sphere, .torus => false,
        .extrusion, .revolution, .nurbs => s.count > 0,
    };
}

/// The axis a sheet's face turns about, its point the nearest `middle`; a plane's is that of its
/// first circle. Null for a face of none.
fn axisOf(body: *const Body, s: Sheet, middle: Vec3) ?Axis {
    var zero: Vec3 = undefined;
    var at: Vec3 = undefined;
    var along: Vec3 = undefined;
    switch (body.geometry.surface(body.face(s.face).surface)) {
        .extrusion, .nurbs => return null,
        .plane => {
            const circle = firstCircle(body, s.face) orelse return null;
            at = circle.c;
            along = circle.normal();
            zero = circle.x;
        },
        inline else => |surface| {
            at = surface.frame.origin;
            along = surface.frame.z;
            zero = surface.frame.x;
        },
    }
    return .{ .at = vec.addScaled(at, along, vec.dot(vec.sub(middle, at), along)), .along = along, .zero = zero };
}

fn firstCircle(body: *const Body, f: types.FaceIndex) ?curves.Circle {
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return null) |l| {
        var coedges = traverse.Coedges.init(body, l);
        while (coedges.next() catch return null) |c| {
            const curve = body.geometry.curve(body.edge(body.coedge(c).edge).curve);
            if (curve == .circle) return curve.circle;
        }
    }
    return null;
}

/// An angle within half a turn of 0.
fn wrapped(angle: f64) f64 {
    return angle - 2 * std.math.pi * @round(angle / (2 * std.math.pi));
}
