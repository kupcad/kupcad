//! The faces about a piece of an edge (docs/architecture.md §7.4): one record of the order each
//! operand has them in (`Fans`), and that order of both together (`pair`). The one owner of the
//! question: the classification asks beside which of the other operand's wedges of material a
//! fragment leaves a piece (`Fans.beside`), the assembly which two kept faces bound one solid where
//! solids touch along an edge (`pair`).
//!
//! An operand is a valid solid, so the wedges of material between its faces about a piece share
//! none of it: sorted by their middles they are in its own order, however thin one is (a knife), or
//! the space between two (a crack), and whatever the turn between two faces rounds to. Of the two
//! operands' faces together the classes say the order: a face outside the other operand lies in
//! one of the spaces between its wedges, one inside it in a wedge, and a face of both is one place
//! in both. The turns choose only among the orders that hold to all of that. OCCT orders the faces
//! about an edge by a point of each off the edge (`BOPTools_AlgoTools::GetFaceOff`), and classifies
//! a face on such an edge by the same reading (`IsInternalFace`).

const std = @import("std");
const vec = @import("../math/vec.zig");
const trig = @import("../math/trig.zig");
const types = @import("../topology/types.zig");
const canonical = @import("../geometry/canonical.zig");
const in_face = @import("../query/in_face.zig");
const pave = @import("pave.zig");
const work = @import("../work.zig");
const Paves = pave.Paves;
const Vec3 = vec.Vec3;

const TURN = 2 * std.math.pi;

/// The material of an operand between two of its faces about a piece: the two along an edge of it,
/// or a face a section runs in, its two sides.
pub const Wedge = struct {
    /// `none` for a section.
    edge: types.EdgeIndex,
    /// Turning about the piece from its lesser merged vertex toward its greater (right-handed), the
    /// face the material starts at, whose boundary comes back along the piece, and the one it ends
    /// at, whose boundary goes along it.
    faces: [2]types.FaceIndex,
    /// The edge's own line, or the section's, from the lesser merged vertex to the greater.
    along: Vec3,
    /// How far about the piece the material turns, and the angle of its middle.
    width: f64,
    middle: f64,

    /// Whether the edge is convex: the material turns less than half way.
    pub fn convex(self: Wedge) bool {
        return self.width < std.math.pi;
    }

    /// The angle of the face the material starts at.
    fn start(self: Wedge) f64 {
        return @mod(self.middle - self.width / 2, TURN);
    }

    fn startsBefore(_: void, x: Wedge, y: Wedge) bool {
        return x.start() < y.start();
    }

    fn lessThan(_: void, x: Wedge, y: Wedge) bool {
        if (x.middle != y.middle) return x.middle < y.middle;
        return @backingInt(x.faces[0]) < @backingInt(y.faces[0]);
    }
};

/// The angles of directions about a piece, from its lesser merged vertex to its greater.
const Axis = struct {
    along: Vec3,
    x: Vec3,
    y: Vec3,

    /// Null for a piece of no length.
    fn of(paves: *const Paves, ends: [2]u32) ?Axis {
        const d = vec.normalized(vec.sub(paves.point(ends[1]), paves.point(ends[0]))) orelse return null;
        const x = vec.perpendicular(d);
        return .{ .along = d, .x = x, .y = vec.cross(d, x) };
    }

    /// From 0 to a whole turn.
    fn angle(self: Axis, d: Vec3) f64 {
        return @mod(trig.atan2(vec.dot(d, self.y), vec.dot(d, self.x)), TURN);
    }
};

/// The wedges of each operand about every piece that has more than one of the two's, in their order
/// about it: nothing is asked about a piece only one edge runs along. A piece is two consecutive paves
/// of an edge, or a section segment, by its merged vertices, the lesser first. An operand has
/// several edges along one where solids of it touch there.
pub const Fans = struct {
    const Key = struct { operand: u1, ends: [2]u32 };
    wedges: std.ArrayList(Wedge) = .empty,
    /// `wedges[start..][0..count]`.
    pieces: std.AutoHashMapUnmanaged(Key, [2]u32) = .empty,

    /// A wedge of a piece, its turn not yet measured.
    const Held = struct {
        key: Key,
        edge: types.EdgeIndex,
        faces: [2]types.FaceIndex,
        /// Whether the edge's line runs from the lesser merged vertex.
        up: bool,

        /// A piece's together, each operand's, its edges first.
        fn lessThan(_: void, x: Held, y: Held) bool {
            if (!std.meta.eql(x.key.ends, y.key.ends)) return vec.pairBefore({}, x.key.ends, y.key.ends);
            if (x.key.operand != y.key.operand) return x.key.operand < y.key.operand;
            if ((x.edge == .none) != (y.edge == .none)) return y.edge == .none;
            return vec.pairBefore({}, .{ @backingInt(x.faces[0]), @backingInt(x.faces[1]) }, .{ @backingInt(y.faces[0]), @backingInt(y.faces[1]) });
        }
    };

    pub fn build(allocator: std.mem.Allocator, paves: *const Paves) error{OutOfMemory}!Fans {
        var self: Fans = .{};
        errdefer self.deinit(allocator);
        var held: std.ArrayList(Held) = .empty;
        defer held.deinit(allocator);
        for (paves.operands, 0..) |body, k| {
            const operand: u1 = @intCast(k);
            for (paves.edge_paves[k], 0..) |list, i| {
                if (list.items.len < 2) continue;
                const e: types.EdgeIndex = .of(i);
                const first = body.edge(e).coedge;
                if (first == .none or body.coedge(first).partner == .none) continue;
                const f = body.loop(body.coedge(first).loop).face;
                const g = body.loop(body.coedge(body.coedge(first).partner).loop).face;
                // The face whose boundary comes back along the edge, and the one whose goes along
                const faces = if (body.coedge(first).same_sense) [2]types.FaceIndex{ g, f } else .{ f, g };
                for (list.items[0 .. list.items.len - 1], list.items[1..]) |u, w| {
                    const up = u.vertex < w.vertex;
                    try held.append(allocator, .{
                        .key = .{ .operand = operand, .ends = .{ @min(u.vertex, w.vertex), @max(u.vertex, w.vertex) } },
                        .edge = e,
                        .faces = if (up) faces else .{ faces[1], faces[0] },
                        .up = up,
                    });
                }
            }
            for (paves.sections[k], 0..) |list, g| for (list.items) |ends| {
                try held.append(allocator, .{ .key = .{ .operand = operand, .ends = ends }, .edge = .none, .faces = @splat(.of(g)), .up = true });
            };
        }
        std.mem.sort(Held, held.items, {}, Held.lessThan);
        var start: usize = 0;
        while (start < held.items.len) {
            const key = held.items[start].key;
            var end = start + 1;
            while (end < held.items.len and std.meta.eql(held.items[end].key, key)) end += 1;
            defer start = end;
            const shared = (start > 0 and std.meta.eql(held.items[start - 1].key.ends, key.ends)) or (end < held.items.len and std.meta.eql(held.items[end].key.ends, key.ends));
            if (end - start == 1 and !shared) continue;
            const first = self.wedges.items.len;
            if (Axis.of(paves, key.ends)) |axis| for (held.items[start..end]) |h| {
                // A section along an edge of its own face is that edge's piece
                if (h.edge == .none and for (self.wedges.items[first..]) |w| {
                    if (std.mem.indexOfScalar(types.FaceIndex, &w.faces, h.faces[0]) != null) break true;
                } else false) continue;
                try self.wedges.append(allocator, measured(paves, h, axis));
            };
            try partCrossed(allocator, self.wedges.items[first..], paves.tol.angle);
            std.mem.sort(Wedge, self.wedges.items[first..], {}, Wedge.lessThan);
            if (self.wedges.items.len > first) try self.pieces.put(allocator, key, .{ @intCast(first), @intCast(self.wedges.items.len - first) });
        }
        return self;
    }

    pub fn deinit(self: *Fans, allocator: std.mem.Allocator) void {
        self.wedges.deinit(allocator);
        self.pieces.deinit(allocator);
    }

    /// `h` with its turn: about the edge's own line, as the operand has it (D28), whatever way its
    /// piece between two merged vertices runs, and placed about the piece.
    fn measured(paves: *const Paves, h: Held, axis: Axis) Wedge {
        const body = paves.operands[h.key.operand];
        const along = if (h.edge == .none) axis.along else switch (body.geometry.curve(body.edge(h.edge).curve)) {
            .line => |l| if (h.up) l.d else vec.neg(l.d),
            .circle, .ellipse, .nurbs => axis.along,
        };
        const n_start = in_face.outwardNormal(body, h.faces[0], .{ 0, 0 });
        const from = vec.cross(along, n_start);
        const to = vec.cross(in_face.outwardNormal(body, h.faces[1], .{ 0, 0 }), along);
        const width = if (h.faces[0] == h.faces[1]) std.math.pi else @mod(trig.atan2(vec.dot(vec.cross(from, to), along), vec.dot(from, to)), TURN);
        return .{
            .edge = h.edge,
            .faces = h.faces,
            .along = along,
            .width = width,
            .middle = @mod(axis.angle(vec.cross(axis.along, n_start)) + width / 2, TURN),
        };
    }

    /// Takes two or more `wedges` of one operand that lie over one another, as the operand's edges pair
    /// its faces, as the turns of the faces pair them: each start with the next end. Solids that share
    /// a line have a turn about it between them, so wedges past a whole turn together (the angular
    /// tolerance more) are of a solid that crosses itself there, its edges joined two and two across
    /// the line: two boxes of a heap met along a strip 1e-5 high that became one line, each box's top
    /// or bottom joined to the other's side, and every union of the two with a third was refused
    /// `pinched` (2027-01-01). Left as they are where the turns do not alternate.
    fn partCrossed(allocator: std.mem.Allocator, wedges: []Wedge, angle: f64) error{OutOfMemory}!void {
        var sum: f64 = 0;
        for (wedges) |w| sum += w.width;
        if (wedges.len < 2 or sum <= TURN + angle) return;
        std.mem.sort(Wedge, wedges, {}, Wedge.startsBefore);
        const ends = try allocator.alloc(struct { face: types.FaceIndex, width: f64 }, wedges.len);
        defer allocator.free(ends);
        for (wedges, ends, 0..) |w, *nearest, i| {
            nearest.* = .{ .face = w.faces[1], .width = w.width };
            for (wedges) |other| {
                const width = @mod(other.start() + other.width - w.start(), TURN);
                if (width < nearest.width) nearest.* = .{ .face = other.faces[1], .width = width };
            }
            if (nearest.width > @mod(wedges[(i + 1) % wedges.len].start() - w.start(), TURN)) return;
        }
        for (wedges, ends) |*w, end| {
            w.middle = @mod(w.start() + end.width / 2, TURN);
            w.faces[1] = end.face;
            w.width = end.width;
        }
    }

    /// Operand `operand`'s wedges about the piece between merged vertices `x` and `y`, by their
    /// middles; none where it has none.
    pub fn of(self: *const Fans, operand: u1, x: u32, y: u32) []const Wedge {
        const range = self.pieces.get(.{ .operand = operand, .ends = .{ @min(x, y), @max(x, y) } }) orelse return &.{};
        return self.wedges.items[range[0]..][0..range[1]];
    }

    /// Whether one of `sides` about the piece `ends` is the twin of `side`, or the other side of its
    /// wedge.
    pub fn needed(self: *const Fans, ends: [2]u32, side: Side, sides: []const Side) bool {
        const other = for (self.of(side.operand, ends[0], ends[1])) |w| {
            if (@backingInt(w.faces[@intFromBool(!side.back)]) == side.face) break @backingInt(w.faces[@intFromBool(side.back)]);
        } else null;
        for (sides) |s| {
            if (side.inside == null and s.fragment == side.twin) return true;
            if (s.operand == side.operand and s.back != side.back and s.face == other) return true;
        }
        return false;
    }

    /// Of those, the ones direction `into` lies between, by their middles: the wedge that holds it
    /// is one of the two, or both bound the space that does. One wedge alone is both.
    pub fn beside(self: *const Fans, paves: *const Paves, operand: u1, x: u32, y: u32, into: Vec3) [2]?*const Wedge {
        const wedges = self.of(operand, x, y);
        if (wedges.len == 0) return .{ null, null };
        if (wedges.len == 1) return .{ &wedges[0], null };
        const at = Axis.of(paves, .{ @min(x, y), @max(x, y) }).?.angle(into);
        const next = std.sort.partitionPoint(Wedge, wedges, at, before);
        return .{ &wedges[(next + wedges.len - 1) % wedges.len], &wedges[next % wedges.len] };
    }

    fn before(at: f64, w: Wedge) bool {
        return w.middle < at;
    }
};

/// A fragment along a piece (`pair`).
pub const Side = struct {
    operand: u1,
    face: u32,
    fragment: u32,
    /// Whether its boundary comes back along the piece, from the greater merged vertex to the
    /// lesser: its operand's material starts at it (`Wedge.faces`).
    back: bool,
    /// Whether it lies in the other operand's material; null for one on a face of the other.
    inside: ?bool,
    /// That one's twin, the other operand's fragment there.
    twin: u32,
    /// Its use in the result, null for a fragment the result drops, and whether it is turned over
    /// there.
    use: ?u32,
    flipped: bool,
    /// Its angle about the piece, from 0 to a whole turn (`pair` measures it).
    angle: f64 = 0,

    fn lessThan(_: void, x: Side, y: Side) bool {
        return x.order(y) == .lt;
    }

    fn order(x: Side, y: Side) std.math.Order {
        if (x.operand != y.operand) return std.math.order(x.operand, y.operand);
        if (x.face != y.face) return std.math.order(x.face, y.face);
        return std.math.order(@intFromBool(x.back), @intFromBool(y.back));
    }
};

/// How `pair` ends: the uses paired, or no order of the faces as the operands and the classes have
/// them, or two that are as near the turns to rounding and pair them differently.
pub const Paired = enum { paired, none, tied };

/// The kept of `sides`, every fragment along the piece `ends` (the lesser merged vertex first) whose
/// face holds it in its plane, kept and dropped, two and two into `out`: each with the next about the
/// piece across its material in the result. About the piece each operand's are in its own order
/// (`Fans`), and each of them in the other's material or out of it as its class has it, a twin with
/// its twin. Of the orders that hold to both (any pairs every kept side), the one that turns the
/// faces least from their own angles, over every two of them it has the other way round.
///
/// The classes are read wherever the faces lie, along one another or not, and of the dropped as of
/// the kept. By the turns alone, a box's bottom 2e-5 over a hull's top and turned 1.8e-17 about
/// their edge came under it (find ef); by the corners of the fragments, a hull's face hinged on a
/// plate's end and crossing its plane beyond it (ha); by the turn of two faces of one operand, a
/// hull's bottom 0.0034 rad under a wall's top its edge lies on (ki); by the turn past the angular
/// tolerance, a block's top 0.0115 rad under a thin tip's in it (sn). Each was four coedges,
/// `NotValid`, as were a face in front of both sides of a knife, one of them dropped, and the sides
/// of two knives side by side (2027-01-01).
pub fn pair(allocator: std.mem.Allocator, fans: *const Fans, paves: *const Paves, ends: [2]u32, sides: []Side, out: *std.ArrayList([2]u32)) error{OutOfMemory}!Paired {
    const axis = Axis.of(paves, ends) orelse return .none;
    std.mem.sort(Side, sides, {}, Side.lessThan);
    const own = try allocator.alloc(Side, sides.len);
    defer allocator.free(own);
    var n: usize = 0;
    var split: usize = 0;
    for (0..2) |k| {
        for (fans.of(@intCast(k), ends[0], ends[1])) |w| for (w.faces, [2]bool{ true, false }) |f, back| {
            const key: Side = .{ .operand = @intCast(k), .face = @backingInt(f), .back = back, .fragment = 0, .inside = null, .twin = 0, .use = null, .flipped = false };
            const at = std.sort.binarySearch(Side, sides, key, Side.order) orelse continue;
            if (n == own.len) return .none;
            own[n] = sides[at];
            own[n].angle = axis.angle(vec.cross(in_face.outwardNormal(paves.operands[k], f, .{ 0, 0 }), if (back) vec.neg(axis.along) else axis.along));
            n += 1;
        };
        if (k == 0) split = n;
    }
    // A fragment along the piece that is no side of a wedge of its operand
    if (n != sides.len) return .none;
    return pairOrdered(allocator, own, split, out);
}

/// `pair` of sides each at its angle about the piece, the first operand's in its own order, `split`
/// of them, then the second's in its own.
pub fn pairOrdered(allocator: std.mem.Allocator, own: []Side, split: usize, out: *std.ArrayList([2]u32)) error{OutOfMemory}!Paired {
    try cutAtWidest(allocator, own, split);
    var merge: Merge = .{ .allocator = allocator, .first = own[0..split], .second = own[split..] };
    defer merge.deinit();
    if (!try merge.run()) return .none;
    const tied = try merge.walkBack(false);
    try merge.pairs(out);
    if (!tied) return .paired;
    // The other way at every tie, which is the way the operands' order or a mirror would take: the
    // same pairs, or no telling
    var others: std.ArrayList([2]u32) = .empty;
    defer others.deinit(allocator);
    _ = try merge.walkBack(true);
    try merge.pairs(&others);
    std.mem.sort([2]u32, out.items, {}, vec.pairBefore);
    std.mem.sort([2]u32, others.items, {}, vec.pairBefore);
    // By their numbers: a fuzz build's `eql` has no `!=` for a pair
    return if (std.mem.eql(u32, @ptrCast(out.items), @ptrCast(others.items))) .paired else .tied;
}

/// Cuts the cycle about the piece at the widest turn between two neighbours of `own`, the angles
/// from there on, and each operand's sides (the first's `split` of them) from its first past it.
fn cutAtWidest(allocator: std.mem.Allocator, own: []Side, split: usize) error{OutOfMemory}!void {
    if (own.len == 0) return;
    const angles = try allocator.alloc(f64, own.len);
    defer allocator.free(angles);
    for (own, angles) |s, *a| a.* = s.angle;
    std.mem.sort(f64, angles, {}, std.sort.asc(f64));
    var widest = angles[0] + TURN - angles[angles.len - 1];
    var cut = angles[0] - widest / 2;
    for (angles[0 .. angles.len - 1], angles[1..]) |x, y| {
        if (y - x <= widest) continue;
        widest = y - x;
        cut = (x + y) / 2;
    }
    for (own) |*s| s.angle = @mod(s.angle - cut, TURN);
    for ([2][]Side{ own[0..split], own[split..] }) |list| {
        var at: usize = 0;
        var drop = -std.math.inf(f64);
        for (list, 0..) |s, i| {
            const fall = list[(i + list.len - 1) % list.len].angle - s.angle;
            if (fall <= drop) continue;
            drop = fall;
            at = i;
        }
        std.mem.rotate(Side, list, at);
    }
}

/// The two operands' sides about a piece merged, each operand's in its own order: a path over how
/// many of each are behind, the one that costs least (Dijkstra's), a step taken only where the
/// class of the side it takes holds.
const Merge = struct {
    allocator: std.mem.Allocator,
    first: []const Side,
    second: []const Side,
    reached: std.AutoHashMapUnmanaged(State, Reached) = .empty,
    queue: std.PriorityQueue(Entry, void, Entry.order) = .empty,
    /// The sides in their order, `walkBack`'s answer.
    merged: std.ArrayList(Side) = .empty,

    const State = [2]u32;
    /// One of the first operand's, a twin of each, or one of the second's: with the operands the other
    /// way round, the other way round.
    const STEPS = [3]State{ .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
    /// What a state costs, and the steps to it that cost that to rounding, a bit each.
    const Reached = struct { cost: f64, steps: u3 };
    const Entry = struct {
        cost: f64,
        state: State,

        fn order(_: void, x: Entry, y: Entry) std.math.Order {
            if (x.cost != y.cost) return std.math.order(x.cost, y.cost);
            // The farther on first, or every state as near would be gone through
            return std.math.order(y.state[0] + y.state[1], x.state[0] + x.state[1]);
        }
    };

    fn deinit(self: *Merge) void {
        self.reached.deinit(self.allocator);
        self.queue.deinit(self.allocator);
        self.merged.deinit(self.allocator);
    }

    /// Finds what each state near the least path costs; whether there is an order that holds.
    fn run(self: *Merge) error{OutOfMemory}!bool {
        const end: State = .{ @intCast(self.first.len), @intCast(self.second.len) };
        const band = canonical.roundingAt(TURN * @as(f64, @floatFromInt(end[0] + end[1])));
        try self.reached.put(self.allocator, .{ 0, 0 }, .{ .cost = 0, .steps = 0 });
        try self.queue.push(self.allocator, .{ .cost = 0, .state = .{ 0, 0 } });
        while (self.queue.pop()) |entry| {
            // Past the end by more than a tie, nothing changes
            if (self.reached.get(end)) |e| if (entry.cost > e.cost + band) break;
            work.add(.merge_about, 1);
            if (entry.cost > self.reached.get(entry.state).?.cost) continue;
            for (STEPS, 0..) |step, k| {
                const cost = entry.cost + (self.costOf(entry.state, step) orelse continue);
                const to: State = .{ entry.state[0] + step[0], entry.state[1] + step[1] };
                const slot = try self.reached.getOrPut(self.allocator, to);
                if (slot.found_existing and @abs(cost - slot.value_ptr.cost) <= band) {
                    slot.value_ptr.steps |= @as(u3, 1) << @intCast(k);
                    continue;
                }
                if (slot.found_existing and cost > slot.value_ptr.cost) continue;
                slot.value_ptr.* = .{ .cost = cost, .steps = @as(u3, 1) << @intCast(k) };
                try self.queue.push(self.allocator, .{ .cost = cost, .state = to });
            }
        }
        return self.reached.contains(end);
    }

    /// Fills `merged` with the least path, of steps as near to rounding the first of `STEPS`, or the
    /// last; whether there were any.
    fn walkBack(self: *Merge, last: bool) error{OutOfMemory}!bool {
        self.merged.clearRetainingCapacity();
        var tied = false;
        var at: State = .{ @intCast(self.first.len), @intCast(self.second.len) };
        while (at[0] + at[1] > 0) {
            const steps = self.reached.get(at).?.steps;
            tied = tied or @popCount(steps) > 1;
            const step = STEPS[if (last) 2 - @clz(steps) else @ctz(steps)];
            at = .{ at[0] - step[0], at[1] - step[1] };
            if (step[1] == 1) try self.merged.append(self.allocator, self.second[at[1]]);
            if (step[0] == 1) try self.merged.append(self.allocator, self.first[at[0]]);
        }
        std.mem.reverse(Side, self.merged.items);
        return tied;
    }

    /// What `step` from `at` turns the sides it takes from their own angles: over each of the other
    /// operand's not yet behind, how far that one comes before. Null where there is no such side, or
    /// it does not lie there.
    fn costOf(self: *const Merge, at: State, step: State) ?f64 {
        if (at[0] + step[0] > self.first.len or at[1] + step[1] > self.second.len) return null;
        if (step[0] + step[1] == 2) {
            const x = self.first[at[0]];
            const y = self.second[at[1]];
            if (x.inside != null or x.twin != y.fragment) return null;
            return early(x, self.second[at[1] + 1 ..]) + early(y, self.first[at[0] + 1 ..]);
        }
        const side, const others, const behind = if (step[0] == 1) .{ self.first[at[0]], self.second, at[1] } else .{ self.second[at[1]], self.first, at[0] };
        const inside = side.inside orelse return null;
        // In the other's material past a side it starts at
        if (others.len > 0 and inside != others[(behind + others.len - 1) % others.len].back) return null;
        return early(side, others[behind..]);
    }

    fn early(side: Side, ahead: []const Side) f64 {
        var sum: f64 = 0;
        for (ahead) |other| {
            if (other.angle >= side.angle) break;
            sum += side.angle - other.angle;
        }
        return sum;
    }

    /// Each kept side of `merged` that the result's material starts at with the next kept one. The
    /// classes alternate the two about the piece (`select.keep`).
    fn pairs(self: *const Merge, out: *std.ArrayList([2]u32)) error{OutOfMemory}!void {
        var open: ?u32 = null;
        var last: ?u32 = null;
        for (self.merged.items) |s| {
            const use = s.use orelse continue;
            if (s.back != s.flipped) {
                open = use;
            } else if (open) |u| {
                try out.append(self.allocator, .{ u, use });
                open = null;
            } else last = use;
        }
        if (open) |u| if (last) |w| try out.append(self.allocator, .{ u, w });
    }
};
