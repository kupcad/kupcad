//! What a construction knows together, decided together (docs/architecture.md §5.1): the
//! interner's set calls (`Interner.lineSet`, `Interner.planeSet`). The interner asked one
//! record at a time keeps the first that is the same, by a relation that is one-sided over
//! an extent (a kept line must hold the new piece's ends, a kept plane the new face's
//! corners, never the other way), so which is asked first decides whether two are one, and
//! the constructions ask in the order of loops a mirror reverses: a notch's two edges on
//! one line, one end lifted half the zone, were one record in place (the far edge's line
//! kept, holding the near edge's ends) and two mirrored in x (the near edge's tilted line
//! kept, the far edge's ends 1.5 zones off it); extruded, 19 lines and 8 planes in place and
//! 21 and 9 mirrored (2026-12-09).
//!
//! One rule for lines and planes (`Set`). Two items are linked when either's own record
//! holds the other (`canonical.holdsPiece` for a straight piece: parallel within the angle,
//! both ends within the zone; `holdsFace` for a planar face: parallel within the angle,
//! every corner within the zone), the links joined into groups, each decided once with
//! every member held, as OCCT's `BOPTools_AlgoTools::MakeVertex` makes one vertex of a
//! connected group and the hull's face asks for its plane once with all its corners: of
//! the members' own records that hold the whole group, the one nearest it. For lines that
//! is `canonical.nearestLine`, one owner with the line a run takes (`simplify.hold`): the
//! records within `canonical.tieToRounding` of the least largest distance, one record
//! the group's, two or more records a tie (two lines as near, or one line to rounding
//! given from two origins or ways: S16, finds ju and kf). For planes, the least largest
//! distance; two or more as near to the rounding at the largest coordinate the tolerance
//! takes (`canonical.tieToRounding`) that are not exactly one record, a tie, as every
//! coplanar group is (the least member's before, S16; planes one to rounding the nearest
//! member's until 2026-12-30, which of them the rounding said).
//! A tie takes the one record it names whatever the order: for lines the line through the
//! group's two farthest ends, its way `canonical.unoriented` (site 32's rule, D28; OCCT's
//! `ShapeUpgrade_UnifySameDomain` `MergeSubSeq`), for planes the middle plane, the tied
//! normals' sum at the tied planes' mean height (D28's third exception), refused
//! `at_tolerance` where it does not hold the group. A group no
//! member's record holds whole keeps each member's own, alike in every order (OCCT shares a
//! curve or a surface only by construction). A link at the tolerance to rounding between
//! two groups, and a group whose record hangs on a comparison at it, are refused
//! `at_tolerance` (D27): one computation would join them, another not.

const std = @import("std");
const vec = @import("../math/vec.zig");
const predicates = @import("../math/predicates.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const canonical = @import("../geometry/canonical.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const bvh = @import("bvh.zig");
const scan = @import("scan.zig");
const work = @import("../work.zig");
const Vec3 = vec.Vec3;
const Line = curves.Line;
const Plane = surfaces.Plane;
const Frame = geometry.Frame;
const Box3 = geometry.Box3;

/// How far from the least and the greatest of a group's ends along its line, in reaches
/// (the zone and the widest band), its two farthest ends lie: every end lies within a
/// reach of the line, so a pair with an end farther in is shorter than the extremes'
/// (`farthest`).
const EXTREME_REACHES: f64 = 4;
/// How far past the zone the search for an item a record may hold reaches, in the widest
/// bands: one for the comparison's band, one for the search's own rounding.
const SEARCH_BANDS: f64 = 2;
/// A plane group of this many faces or more is measured through a tree of their boxes
/// (`Corners`); fewer, each over all.
const TREE_FROM = 32;
/// The rounding of a corner's distance from a plane, and of that measured in another frame
/// (`Corners`), of the corners' size: some twenty operations, each within half a last place.
const FRAME_ROUNDING: f64 = 64 * std.math.floatEps(f64);
/// How far the chord about a record's direction the search takes is widened past the
/// rounding of the angle's measure and of the directions made unit (each 1e-15 or less):
/// what the search's bound rests on (`Index`), and far under what would add an item.
const DIRECTION_SLACK: f64 = 1e-12;
/// The most a record's direction may differ from unit length for the search by direction:
/// past it the search asks every item, as a scan does (`Index.init`).
const MAX_DIRECTION_DEVIATION: f64 = 1e-6;
/// The largest chord the search by direction takes; past it (an angular tolerance of
/// about 0.005) every item is asked.
const MAX_DIRECTION_CHORD: f64 = 0.1;
/// A direction cell's width in chords: the box a query takes about a direction, a chord
/// each side, spans at most two cells along each axis.
const DIRECTION_CELL_CHORDS: f64 = 4;
/// No item: a tree's node whose items are not known to be of one group (`Index.groups`).
const MIXED: u32 = std.math.maxInt(u32);
/// The most direction cells a set's grid has an item (every cell a count, so a lookup is
/// an index): a smaller set's cells are widened until it holds.
const DIRECTION_CELLS_PER_ITEM: usize = 32;
/// How much a set's cells are widened at a time, and the widest they get: the cells about
/// a direction and about its reverse, a chord and a cell past each, stay apart (a unit
/// direction lies 0.577 or more from its reverse along some axis), so no item is met
/// twice.
const DIRECTION_CELL_GROWTH: f64 = 1.25;
const MAX_DIRECTION_CELL: f64 = 0.25;
/// The items of one direction cell past which they are searched by a tree of their boxes,
/// not one by one: many parallel items (a prism's uprights, a polyhedron's edges along one
/// way round its rings).
const TREE_CELL: usize = 16;

pub const Error = error{
    OutOfMemory,
    /// A link or a group's record at the tolerance to rounding (`Decided.refused` says
    /// what was measured).
    AtTolerance,
};

/// A straight piece from its first end to its second, the two distinct.
pub const Piece = [2]Vec3;

/// A planar face asking for its plane: the plane of `frame` (`z` its unit normal) holding
/// `holds`, its corners (at least one).
pub const Face = struct { frame: Frame, holds: []const Vec3 };

/// A set's records, decided at once (`Set.decide`): one per group decided one, and one
/// per item of every other; each item's, an index into `records`, the records in the order
/// of the items that first take them.
pub fn Decided(comptime Record: type) type {
    return struct {
        records: std.ArrayList(Record) = .empty,
        of: std.ArrayList(u32) = .empty,
        /// What the last `AtTolerance` measured.
        refused: ?canonical.Comparison = null,

        pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            self.records.deinit(allocator);
            self.of.deinit(allocator);
            self.* = undefined;
        }
    };
}

/// The lines of `pieces` at `tol`, into `out` (replacing what it held).
pub fn lines(allocator: std.mem.Allocator, tol: Tolerance, pieces: []const Piece, out: *Decided(Line)) Error!void {
    return Set(LineKind).decide(allocator, tol, pieces, out);
}

/// The planes of `faces` at `tol`, into `out` (replacing what it held).
pub fn planes(allocator: std.mem.Allocator, tol: Tolerance, faces: []const Face, out: *Decided(Plane)) Error!void {
    return Set(PlaneKind).decide(allocator, tol, faces, out);
}

/// A record holding an item: its comparisons, and the largest distance of the item's
/// points from it with that distance's band. Once a comparison is apart the record holds
/// nothing whatever the rest say (`canonical.Tally`), and an apart record's distance is
/// read nowhere (`Set.decideGroup` reads the same and the at-tolerance records'), so the
/// measuring stops there: an item's points are measured only once its direction is
/// parallel, and a group's members only while each holds.
const Held = struct {
    tally: canonical.Tally = .{},
    stray: f64 = 0,
    band: f64 = 0,

    fn distance(self: *Held, c: canonical.Comparison) void {
        self.tally.add(c);
        if (c.measured > self.stray) {
            self.stray = c.measured;
            self.band = c.band;
        }
    }
};

/// Straight pieces and their lines.
const LineKind = struct {
    const Item = Piece;
    const Record = Line;

    /// A piece's own record: the line through its middle, the same whichever end comes
    /// first (`Line.throughMiddle`, as `primitives.Builder.straight` draws one alone).
    fn own(item: Item) Record {
        return Line.throughMiddle(item[0], item[1]).?;
    }

    /// `line` holding `piece` of direction `d` (`canonical.holdsPiece`), its ends not
    /// measured where the directions are apart (`Held`).
    fn holds(line: Record, piece: Item, d: Vec3, tol: Tolerance, held: *Held) void {
        held.tally.add(canonical.parallel(line.d, d, tol));
        if (held.tally.apart) return;
        const scale = canonical.magnitude(&.{ line.o, piece[0], piece[1] });
        const c = canonical.holdsPiece(line, d, piece[0], piece[1], scale, tol);
        held.distance(c[1]);
        held.distance(c[2]);
    }

    fn direction(record: Record) Vec3 {
        return record.d;
    }

    fn box(item: Item) Box3 {
        var b = Box3.ofPoint(item[0]);
        b.grow(item[1]);
        return b;
    }

    /// The points of the item a record holding it passes within the zone of, each of them.
    fn heldPoints(item: *const Item) []const Vec3 {
        return item;
    }

    /// Where the record passes `base`, from it: alike for the pieces of one line, wherever on it.
    fn across(record: Record, base: Vec3) Vec3 {
        const from = vec.sub(record.o, base);
        return vec.addScaled(from, record.d, -vec.dot(from, record.d));
    }

    /// The two ways square to the line, along which a search by it is thin.
    fn thin(record: Record) [2]Vec3 {
        const u = vec.perpendicular(record.d);
        return .{ u, vec.cross(record.d, u) };
    }

    /// The search for the items a line may hold: its stretch over the whole set's box,
    /// past it by the reach.
    const Query = bvh.Segment;

    /// `line`'s search over the whole set's box `all`, `reach` past it.
    fn query(all: Box3, line: Record, reach: f64) Query {
        var lo = std.math.inf(f64);
        var hi = -std.math.inf(f64);
        for (0..8) |k| {
            const corner: Vec3 = .{
                if (k & 1 == 0) all.min[0] else all.max[0],
                if (k & 2 == 0) all.min[1] else all.max[1],
                if (k & 4 == 0) all.min[2] else all.max[2],
            };
            const t = line.project(corner);
            lo = @min(lo, t);
            hi = @max(hi, t);
        }
        return bvh.Segment.init(line.o, line.d, lo - reach, hi + reach);
    }

    /// Whether the search passes through `grown` (an item's box, grown by the reach).
    fn meets(grown: Box3, q: Query) bool {
        return q.meets(grown);
    }

    /// The items of `tree` whose boxes, grown by `reach`, the search passes through, those
    /// under a node `past` passes over left out.
    fn inTree(tree: *const bvh.Bvh, q: Query, reach: f64, ctx: anytype, comptime visit: fn (@TypeOf(ctx), u32) bool, comptime past: fn (@TypeOf(ctx), u32) bool) void {
        tree.querySegmentPast(q.origin, q.dir, q.lo, q.hi, reach, ctx, visit, past);
    }

    /// The stretch a group's records are ranked over and a tie's line drawn through: the
    /// group's farthest ends (`farthest`), `record` a line holding every end within a reach.
    const Span = [2]Vec3;

    fn span(allocator: std.mem.Allocator, scratch: *Scratch, tol: Tolerance, items: []const Item, members: []const u32, record: Record) Error!Span {
        return farthest(allocator, scratch, tol, items, members, record.d);
    }

    /// The line a tie names: through the group's farthest ends (`span`), as a run's two
    /// lines tied take the line through its ends (site 32's rule, D28; `simplify.hold`),
    /// its direction `canonical.unoriented`: the group's ends have no first, so neither the
    /// members' order nor the way each runs turns it. None where the ends coincide
    /// (`farthest`).
    fn tie(allocator: std.mem.Allocator, scratch: *Scratch, tol: Tolerance, items: []const Item, members: []const u32, tied: []const u32, best: Record, ends: Span) Error!?Record {
        _ = allocator;
        _ = scratch;
        _ = tol;
        _ = items;
        _ = members;
        _ = tied;
        _ = best;
        var line = Line.centred(ends[0], ends[1]) orelse return null;
        line.d = canonical.unoriented(line.d);
        return line;
    }

    /// Whether each of `members` is a record holding the whole group within rounding, told without
    /// measuring each against every piece: how far the ends lie off the longest member's line, and
    /// each record off that line at both ends of its stretch, past which it is nowhere farther
    /// between them, bound every measure. True only where measuring finds every member `same` and
    /// all tied (`canonical.tieToRounding`); false says nothing.
    fn flat(tol: Tolerance, items: []const Item, own_of: []const Record, members: []const u32) bool {
        var longest = members[0];
        var length: f64 = 0;
        for (members) |m| {
            const l = vec.distance(items[m][0], items[m][1]);
            if (l > length) {
                length = l;
                longest = m;
            }
        }
        const about = own_of[longest];
        var lo = std.math.inf(f64);
        var hi = -std.math.inf(f64);
        var off: f64 = 0;
        for (members) |m| for (items[m]) |p| {
            const at = about.project(p);
            lo = @min(lo, at);
            hi = @max(hi, at);
            off = @max(off, canonical.lineOffset(about, p));
        };
        // As `PlaneKind.flat`: the angle's four times, and half the band for the bound
        const angle = canonical.Comparison.angle(0, tol.angle);
        for (members) |m| {
            const line = own_of[m];
            if (!(4 * canonical.parallel(about.d, line.d, tol).measured <= (angle.limit - angle.band) / 2)) return false;
            const most = off + @max(canonical.lineOffset(line, about.eval(lo)), canonical.lineOffset(line, about.eval(hi)));
            if (!(most <= canonical.largestBand(tol) / 2)) return false;
        }
        return true;
    }

    /// The group's two ends farthest apart, from among those within `EXTREME_REACHES` of
    /// the least and the greatest along `d`, the direction of a line holding every end
    /// within a reach: a pair with an end farther in is shorter than those two by more
    /// than the reach across can add (every end in a strip two reaches wide). A group
    /// spanning less than twice that takes every end on both sides. Pairs exactly as long
    /// are a tie no order breaks: each side's ends of them (the lesser along `d` and the
    /// greater) stand at their middle, each coordinate summed correctly rounded
    /// (`centroid`), as site 33's tied ends collapse into their middle (D28); taken by a
    /// strict `>`, the pair met first in member order stood for the group. The two
    /// coincide only where a longest pair lies across the line exactly (a group no longer
    /// along it than across), which no line through its ends stands for (`tie`).
    fn farthest(allocator: std.mem.Allocator, scratch: *Scratch, tol: Tolerance, items: []const Item, members: []const u32, d: Vec3) Error![2]Vec3 {
        var lo = std.math.inf(f64);
        var hi = -std.math.inf(f64);
        for (members) |m| for (items[m]) |p| {
            lo = @min(lo, vec.dot(p, d));
            hi = @max(hi, vec.dot(p, d));
        };
        const margin = EXTREME_REACHES * (tol.zone + canonical.widestBand(tol));
        const every = hi - lo <= 2 * margin;
        // The longest, exactly
        var longest: f64 = -1;
        for (members) |a| for (items[a]) |p| {
            if (!every and vec.dot(p, d) > lo + margin) continue;
            for (members) |b| for (items[b]) |q| {
                if (!every and vec.dot(q, d) < hi - margin) continue;
                longest = @max(longest, vec.distance(p, q));
            };
        };
        // Each side's distinct ends of the pairs that long
        const sides = &scratch.sides;
        for (sides) |*side| side.clearRetainingCapacity();
        for (members) |a| for (items[a]) |p| {
            if (!every and vec.dot(p, d) > lo + margin) continue;
            for (members) |b| for (items[b]) |q| {
                if (!every and vec.dot(q, d) < hi - margin) continue;
                if (vec.distance(p, q) != longest) continue;
                const first: usize = if (vec.dot(p, d) <= vec.dot(q, d)) 0 else 1;
                try addDistinct(allocator, &sides[first], p);
                try addDistinct(allocator, &sides[1 - first], q);
            };
        };
        return .{ try centroid(allocator, scratch, sides[0].items), try centroid(allocator, scratch, sides[1].items) };
    }

    fn addDistinct(allocator: std.mem.Allocator, points: *std.ArrayList(Vec3), p: Vec3) Error!void {
        for (points.items) |q| if (std.meta.eql(p, q)) return;
        try points.append(allocator, p);
    }
};

/// Planar faces and their planes.
const PlaneKind = struct {
    const Item = Face;
    const Record = Plane;

    fn own(item: Item) Record {
        return .{ .frame = item.frame };
    }

    /// `plane` holding the face `item` of normal `n`: parallel within the angle, and every
    /// corner within the zone (`canonical.planeHolds`), no corner measured past one apart
    /// (`Held`).
    fn holds(plane: Record, item: Item, n: Vec3, tol: Tolerance, held: *Held) void {
        held.tally.add(canonical.parallel(plane.frame.z, n, tol));
        for (item.holds) |p| {
            if (held.tally.apart) return;
            held.distance(canonical.planeHolds(plane, p, tol));
        }
    }

    fn direction(record: Record) Vec3 {
        return record.frame.z;
    }

    fn box(item: Item) Box3 {
        var b = Box3.empty;
        for (item.holds) |p| b.grow(p);
        return b;
    }

    /// The points of the item a record holding it passes within the zone of, each of them.
    fn heldPoints(item: *const Item) []const Vec3 {
        return item.holds;
    }

    /// Where the record passes `base`, from it: alike for the faces of one plane, wherever on it.
    fn across(record: Record, base: Vec3) Vec3 {
        return vec.scale(record.frame.z, vec.dot(vec.sub(record.frame.origin, base), record.frame.z));
    }

    /// The way square to the plane, along which a search by it is thin.
    fn thin(record: Record) [2]Vec3 {
        return .{ record.frame.z, vec.ZERO3 };
    }

    /// The search for the items a plane may hold: the plane itself.
    const Query = struct { origin: Vec3, normal: Vec3 };

    fn query(all: Box3, plane: Record, reach: f64) Query {
        _ = all;
        _ = reach;
        return .{ .origin = plane.frame.origin, .normal = plane.frame.z };
    }

    /// Whether the plane meets `grown` (an item's box, grown by the reach).
    fn meets(grown: Box3, q: Query) bool {
        return bvh.planeMeetsBox(grown, q.origin, q.normal);
    }

    /// The items of `tree` whose boxes, grown by `reach`, the plane meets, those under a node
    /// `past` passes over left out.
    fn inTree(tree: *const bvh.Bvh, q: Query, reach: f64, ctx: anytype, comptime visit: fn (@TypeOf(ctx), u32) bool, comptime past: fn (@TypeOf(ctx), u32) bool) void {
        tree.queryPlanePast(q.origin, q.normal, reach, ctx, visit, past);
    }

    /// Whether each of `members` is a record holding the whole group within rounding, told
    /// without measuring each against every corner: the angle of each plane to one of them
    /// and its greatest height over the corners' box about that one bound both measures.
    /// True only where measuring finds every member `same` and all tied
    /// (`canonical.tieToRounding`); false says nothing.
    fn flat(tol: Tolerance, items: []const Item, members: []const u32) bool {
        // About the member of the largest box: a sliver's plane is tilted by its rounding,
        // and the box about it is thick
        var widest = members[0];
        var width: f64 = 0;
        for (members) |m| {
            const w = box(items[m]).extent();
            if (w > width) {
                width = w;
                widest = m;
            }
        }
        const about = items[widest].frame;
        const axes = [3]Vec3{ about.x, vec.cross(about.z, about.x), about.z };
        var over = Box3.empty;
        for (members) |m| for (items[m].holds) |p| {
            const d = vec.sub(p, about.origin);
            over.grow(.{ vec.dot(d, axes[0]), vec.dot(d, axes[1]), vec.dot(d, axes[2]) });
        };
        const half = vec.scale(over.size(), 0.5);
        const mid = over.center();
        var centre = about.origin;
        for (axes, 0..) |axis, k| centre = vec.addScaled(centre, axis, mid[k]);
        // Two members each within a chord of `about` are within two of one another: four
        // times its `1 − cos`
        const angle = canonical.Comparison.angle(0, tol.angle);
        for (members) |m| {
            const n = items[m].frame.z;
            if (!(4 * canonical.parallel(about.z, n, tol).measured <= (angle.limit - angle.band) / 2)) return false;
            var most = @abs(own(items[m]).height(centre));
            for (axes, 0..) |axis, k| most += half[k] * @abs(vec.dot(n, axis));
            // Half the band for the bound, the rest for its rounding (a few units of the
            // coordinates' last place, of which the band is `AT_TOLERANCE_ULPS` at the largest)
            if (!(most <= canonical.largestBand(tol) / 2)) return false;
        }
        return true;
    }

    /// The plane a tie names: the middle plane of the tied planes, their normals summed, each
    /// turned the way the first's faces (the record faces as its faces ask it, which way a face
    /// takes it is its sense, `Builder.facingPlane`), at their mean height, taken at the centroid
    /// of the group's corners (`centroid`), so neither the members' order nor a mirror moves it.
    /// A corner's height over it is the mean of its heights over the tied planes, so it holds the
    /// group no worse than they do. Through the centroid itself, the group's corners that lie off
    /// a plane all the tied ones are drew the plane from them, by up to 0.4 zones, and it held no
    /// longer a corner on the other side.
    fn tie(allocator: std.mem.Allocator, scratch: *Scratch, items: []const Item, members: []const u32, tied: []const u32) Error!Record {
        var sum = vec.ZERO3;
        for (tied) |m| {
            const n = items[m].frame.z;
            sum = vec.add(sum, if (vec.dot(n, items[tied[0]].frame.z) < 0) vec.neg(n) else n);
        }
        const normal = vec.normalized(sum).?;
        scratch.points.clearRetainingCapacity();
        for (members) |m| try scratch.points.appendSlice(allocator, items[m].holds);
        const centre = try centroid(allocator, scratch, scratch.points.items);
        // Each tied plane's foot under the centroid, along its own normal: the same whichever
        // way it faces
        scratch.points.clearRetainingCapacity();
        for (tied) |m| try scratch.points.append(allocator, vec.scale(items[m].frame.z, own(items[m]).height(centre)));
        const off = vec.dot(try centroid(allocator, scratch, scratch.points.items), normal);
        return .{ .frame = Frame.fromAxis(vec.addScaled(centre, normal, -off), normal) };
    }
};

/// A plane group's corners in a tree of its faces' boxes, in a frame whose axis is their
/// normals' mean (a tilted side's faces have thick boxes in the model's frame, and every one
/// about a lifted corner's face), for how far the farthest lies from
/// each member's plane (`stray`): what measuring every corner tells (`Set.measure`), the boxes
/// that hold none as far passed over. A flat side of 7,440 triangles with one corner lifted a
/// hundredth of the zone, no tie to rounding (`PlaneKind.flat`), measured each plane over every
/// corner; so did a side whose every corner is off by a file's rounding (find sg, 2026-12-30).
const Corners = struct {
    tol: Tolerance,
    items: []const Face,
    members: []const u32,
    tree: bvh.Bvh,
    /// That frame, and the chord of the largest angle a member's normal makes with its axis
    about: Frame,
    chord: f64,
    /// How far a corner's distance from a plane may be off its measure in that frame
    slack: f64,

    /// Null for a group too small to gain by it, and for a test's reference scan.
    fn init(allocator: std.mem.Allocator, scratch: *Scratch, tol: Tolerance, items: []const Face, members: []const u32) Error!?Corners {
        if (members.len < TREE_FROM or scan.scanning()) return null;
        scratch.boxes.clearRetainingCapacity();
        const first = items[members[0]].frame;
        var sum = vec.ZERO3;
        for (members) |m| {
            const n = items[m].frame.z;
            sum = vec.add(sum, if (vec.dot(n, first.z) < 0) vec.neg(n) else n);
        }
        const about = Frame.fromAxis(first.origin, vec.normalized(sum) orelse return null);
        var chord: f64 = 0;
        var size: f64 = 0;
        for (members) |m| {
            var local = Box3.empty;
            for (items[m].holds) |p| local.grow(about.toLocal(p));
            try scratch.boxes.append(allocator, local);
            chord = @max(chord, chordOf(about.z, items[m].frame.z, tol));
            size = @max(size, canonical.magnitude(&.{items[m].frame.origin}), canonical.magnitude(items[m].holds));
        }
        return .{ .tol = tol, .items = items, .members = members, .tree = try .build(allocator, scratch.boxes.items), .about = about, .chord = chord, .slack = FRAME_ROUNDING * size };
    }

    fn deinit(self: *Corners, allocator: std.mem.Allocator) void {
        self.tree.deinit(allocator);
    }

    fn chordOf(a: Vec3, b: Vec3, tol: Tolerance) f64 {
        return @sqrt(2 * @max(0, canonical.parallel(a, b, tol).measured));
    }

    /// The largest distance from `plane`, a member's, of the group's corners, where the plane
    /// holds them all clear of every limit, or one of them is clearly past the zone; null where
    /// a comparison may be at its limit to rounding, or the plane's angle with a member's is
    /// not told clear of its limit by theirs with the axis: every corner is measured then.
    fn stray(self: *const Corners, plane: Plane) ?f64 {
        const angle = canonical.Comparison.angle(0, self.tol.angle);
        const most_chord = chordOf(self.about.z, plane.frame.z, self.tol) + self.chord;
        if (!(most_chord * most_chord / 2 <= (angle.limit - angle.band) / 2)) return null;
        const Far = struct {
            corners: *const Corners,
            plane: Plane,

            fn measure(ctx: @This(), k: u32) f64 {
                work.add(.set_steps, 1);
                var most: f64 = 0;
                for (ctx.corners.items[ctx.corners.members[k]].holds) |p| most = @max(most, @abs(ctx.plane.height(p)));
                return most;
            }
        };
        const near_zone = 2 * canonical.widestBand(self.tol);
        const origin = self.about.toLocal(plane.frame.origin);
        const normal = self.about.toLocalDir(plane.frame.z);
        const most = self.tree.farthestFromPlane(origin, normal, self.slack, self.tol.zone + near_zone, Far{ .corners = self, .plane = plane }, Far.measure);
        return if (@abs(most - self.tol.zone) <= near_zone) null else most;
    }
};

/// What a set's groups are decided in, kept from group to group (`Set.decide`): the
/// sums of a centroid, a plane tie's corners, a line group's ends by side, its candidates.
const Scratch = struct {
    values: std.ArrayList(f64) = .empty,
    partials: std.ArrayList(f64) = .empty,
    points: std.ArrayList(Vec3) = .empty,
    boxes: std.ArrayList(Box3) = .empty,
    sides: [2]std.ArrayList(Vec3) = .{ .empty, .empty },
    /// A line group's candidates for `canonical.nearestLine`, and the candidate each is
    lines: std.ArrayList(canonical.LineCandidate) = .empty,
    of: std.ArrayList(usize) = .empty,

    fn deinit(self: *Scratch, allocator: std.mem.Allocator) void {
        self.lines.deinit(allocator);
        self.of.deinit(allocator);
        self.values.deinit(allocator);
        self.partials.deinit(allocator);
        self.points.deinit(allocator);
        self.boxes.deinit(allocator);
        for (&self.sides) |*side| side.deinit(allocator);
    }
};

/// The centroid of `points` (one or more), each coordinate summed correctly rounded
/// (`predicates.roundedSum`), so neither their order nor a mirror moves it.
fn centroid(allocator: std.mem.Allocator, scratch: *Scratch, points: []const Vec3) Error!Vec3 {
    try scratch.values.resize(allocator, points.len);
    try scratch.partials.resize(allocator, points.len);
    const values = scratch.values.items;
    const partials = scratch.partials.items;
    var out: Vec3 = undefined;
    for (0..3) |axis| {
        for (values, points) |*v, p| v.* = p[axis];
        out[axis] = predicates.roundedSum(values, partials) / @as(f64, @floatFromInt(points.len));
    }
    return out;
}

/// The items a set's record may hold, by direction and then by box (`Set.link`): a record
/// holds an item only parallel to it within the angle, `1 − |cos|` within it and its band
/// (`canonical.parallel`), so the item's direction made unit lies within a chord of the
/// record's or of its reverse, √(2·(angle + band + rounding)), widened by the directions'
/// distance from unit length. The directions, each turned to the upper half (z ≥ 0, so a
/// direction and its reverse are one), are counted into the cells of a grid a few chords
/// wide over the half ball, each cell a range of the items by cell (a lookup an index, no
/// hash); a query visits the cells about the record's direction turned so, and about its
/// reverse where that reaches the upper half (a record within a chord of z = 0), and of
/// their items those whose boxes, each one point of its item (`Set.link`), grown by the reach,
/// the record's search meets: a record passes within the reach of every point of an item it
/// holds. One by one, or by a tree of a cell's boxes where it holds many. Every item it leaves is one
/// the record's direction is apart from, which holds nothing (`Held`), and every item it
/// gives one a tree of every box would: an index answers what a scan does (`scan.zig`),
/// which a test's reference scan asks of every item's box in index order, as the tree of
/// every box did (2026-12-10: asked through one tree, a sphere's faces each met a hundred
/// boxes, the planes of their neighbours, all apart by their angle).
///
/// Of a tree's items those in the asker's group already are passed over a node at a time
/// (`InCell.past`): one more link joins nothing, and groups only grow, so a node whose items
/// are all of one group stays so. A flat side of 12,800 triangles asked each one of all the
/// others (find sf, 2026-12-30).
fn Index(comptime Kind: type) type {
    return struct {
        const Self = @This();

        boxes: []const Box3,
        /// Each cell's first item in `order`, the next cell's its end (`cells + 1`).
        starts: []u32 = &.{},
        /// The items, by cell, each cell's in index order.
        order: []u32 = &.{},
        /// The trees of the cells holding more than `TREE_CELL` items, by cell.
        trees: std.ArrayList(bvh.Bvh) = .empty,
        /// Of each tree's nodes, an item of the one group all under it are of; `MIXED` where
        /// they are not, or are not known to be.
        groups: std.ArrayList([]u32) = .empty,
        tree_of: std.AutoHashMapUnmanaged(u32, u32) = .empty,
        /// The chord about a direction a query takes, a cell's width, the grid's least cell
        /// along x and y (z's is 0), and its cells along each axis.
        chord: f64 = 0,
        width: f64 = 0,
        low: [2]i64 = .{ 0, 0 },
        size: [3]i64 = .{ 0, 0, 0 },
        /// Directions the cells cannot answer for (too far from unit length, or an angle too
        /// wide): every item asked.
        every: bool = true,

        fn init(allocator: std.mem.Allocator, tol: Tolerance, own: []const Kind.Record, boxes: []const Box3) Error!Self {
            var self: Self = .{ .boxes = boxes };
            errdefer self.deinit(allocator);
            var deviation: f64 = 0;
            for (own) |record| {
                const off = @abs(vec.length(Kind.direction(record)) - 1);
                if (!(off <= MAX_DIRECTION_DEVIATION)) return self;
                deviation = @max(deviation, off);
            }
            // Not apart: `1 − |cos|` of the two as measured within the limit and its band
            const parallel = canonical.Comparison.angle(0, tol.angle);
            const chord = @sqrt(2 * (parallel.limit + parallel.band + DIRECTION_SLACK + 3 * deviation)) + DIRECTION_SLACK;
            if (!(chord <= MAX_DIRECTION_CHORD)) return self;
            self.every = false;
            self.chord = chord;
            // The cells over the half ball and a chord past it, widened for a small set
            self.width = DIRECTION_CELL_CHORDS * chord;
            var cells: usize = undefined;
            while (true) {
                const least = self.at(-1 - chord);
                const most = self.at(1 + chord);
                self.low = .{ least, least };
                self.size = .{ most - least + 1, most - least + 1, most + 1 };
                cells = @intCast(self.size[0] * self.size[1] * self.size[2]);
                if (cells <= DIRECTION_CELLS_PER_ITEM * @max(own.len, 1) or self.width * DIRECTION_CELL_GROWTH > MAX_DIRECTION_CELL) break;
                self.width *= DIRECTION_CELL_GROWTH;
            }
            // Each cell's count, then where its items end, then its items in index order
            // placed back from there
            self.starts = try allocator.alloc(u32, cells + 1);
            @memset(self.starts, 0);
            for (own) |record| self.starts[self.cellOf(unit(record))] += 1;
            var total: u32 = 0;
            for (self.starts) |*start| {
                total += start.*;
                start.* = total;
            }
            self.order = try allocator.alloc(u32, own.len);
            var i = own.len;
            while (i > 0) {
                i -= 1;
                const start = &self.starts[self.cellOf(unit(own[i]))];
                start.* -= 1;
                self.order[start.*] = @intCast(i);
            }
            for (0..cells) |k| {
                const items = self.order[self.starts[k]..self.starts[k + 1]];
                if (items.len <= TREE_CELL) continue;
                const cell_boxes = try allocator.alloc(Box3, items.len);
                defer allocator.free(cell_boxes);
                for (cell_boxes, items) |*b, item| b.* = boxes[item];
                try self.trees.ensureUnusedCapacity(allocator, 1);
                try self.groups.ensureUnusedCapacity(allocator, 1);
                try self.tree_of.put(allocator, @intCast(k), @intCast(self.trees.items.len));
                // Split by where the records pass, not by where along them the items lie: pieces of
                // two lines in turn (a comb's tips and floors) were in every node together, none
                // passed over, and each piece visited every other
                const passes = try allocator.alloc(Vec3, items.len);
                defer allocator.free(passes);
                const base = cell_boxes[0].center();
                for (passes, items) |*p, item| p.* = Kind.across(own[item], base);
                self.trees.appendAssumeCapacity(try bvh.Bvh.buildSplit(allocator, cell_boxes, .{ .points = passes, .least = tol.zone, .across = Kind.thin(own[items[0]]) }));
                const groups = try allocator.alloc(u32, self.trees.getLast().nodes.len);
                @memset(groups, MIXED);
                self.groups.appendAssumeCapacity(groups);
            }
            return self;
        }

        fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            for (self.trees.items) |*tree| tree.deinit(allocator);
            self.trees.deinit(allocator);
            for (self.groups.items) |groups| allocator.free(groups);
            self.groups.deinit(allocator);
            self.tree_of.deinit(allocator);
            allocator.free(self.order);
            allocator.free(self.starts);
            self.* = undefined;
        }

        /// A record's direction made unit, turned to the upper half.
        fn unit(record: Kind.Record) Vec3 {
            const d = vec.normalized(Kind.direction(record)).?;
            return if (d[2] < 0) vec.neg(d) else d;
        }

        /// The cell a coordinate falls in along an axis: over the width, floored (within
        /// ±(1 + chord) / width, which the chord and the angle's band bound).
        fn at(self: *const Self, x: f64) i64 {
            return @intFromFloat(@floor(x / self.width));
        }

        /// The cell of a unit direction in the upper half, by index.
        fn cellOf(self: *const Self, u: Vec3) usize {
            return self.index(self.at(u[0]), self.at(u[1]), self.at(u[2]));
        }

        fn index(self: *const Self, x: i64, y: i64, z: i64) usize {
            return @intCast((z * self.size[1] + (y - self.low[1])) * self.size[0] + (x - self.low[0]));
        }

        /// A cell's tree's visit: its items are the cell's range, in order.
        const InCell = struct {
            out: *std.ArrayList(u32),
            items: []const u32,
            tree: *const bvh.Bvh,
            groups: []u32,
            root: []u32,
            asker: u32,

            /// Whether every item under the node is of the asker's group. A node learns its
            /// group from its items, or from what its two children have learnt before it: a
            /// query more a level, and then a node's all are passed over at once.
            fn past(self: *const InCell, at_node: u32) bool {
                const group = &self.groups[at_node];
                if (group.* == MIXED) {
                    const node = self.tree.nodes[at_node];
                    if (node.isLeaf()) {
                        const first = self.items[self.tree.items[node.right]];
                        for (self.tree.items[node.right..][0..node.count]) |k| {
                            if (componentOf(self.root, self.items[k]) != componentOf(self.root, first)) return false;
                        }
                        group.* = first;
                    } else {
                        const left = self.groups[at_node + 1];
                        const right = self.groups[node.right];
                        if (left == MIXED or right == MIXED) return false;
                        if (componentOf(self.root, left) != componentOf(self.root, right)) return false;
                        group.* = left;
                    }
                }
                return componentOf(self.root, group.*) == componentOf(self.root, self.asker);
            }

            fn visit(self: *const InCell, k: u32) bool {
                self.out.appendAssumeCapacity(self.items[k]);
                return true;
            }
        };

        /// The items `record` (searching by `q`), item `asker`'s own, may hold, into `out`
        /// (room for every item), each once; some of `asker`'s group (`root`) are left out.
        fn near(self: *const Self, record: Kind.Record, q: Kind.Query, reach: f64, root: []u32, asker: u32, out: *std.ArrayList(u32)) void {
            if (scan.scanning() or self.every) {
                for (self.boxes, 0..) |b, j| {
                    work.add(.set_steps, 1);
                    if (Kind.meets(b.inflated(reach), q)) out.appendAssumeCapacity(@intCast(j));
                }
                return;
            }
            const u = unit(record);
            // About the direction and about its reverse: the cells either way are apart
            // (`MAX_DIRECTION_CELL`), so no item is met twice; no direction lies under
            // z = 0, nor past the grid
            for ([2]Vec3{ u, vec.neg(u) }) |d| {
                var lo: [3]i64 = undefined;
                var hi: [3]i64 = undefined;
                for (0..3) |axis| {
                    lo[axis] = self.at(d[axis] - self.chord);
                    hi[axis] = self.at(d[axis] + self.chord);
                }
                lo = .{ @max(lo[0], self.low[0]), @max(lo[1], self.low[1]), @max(lo[2], 0) };
                hi = .{ @min(hi[0], self.low[0] + self.size[0] - 1), @min(hi[1], self.low[1] + self.size[1] - 1), @min(hi[2], self.size[2] - 1) };
                var z = lo[2];
                while (z <= hi[2]) : (z += 1) {
                    var y = lo[1];
                    while (y <= hi[1]) : (y += 1) {
                        var x = lo[0];
                        while (x <= hi[0]) : (x += 1) {
                            const k = self.index(x, y, z);
                            const items = self.order[self.starts[k]..self.starts[k + 1]];
                            if (items.len > TREE_CELL) {
                                const t = self.tree_of.get(@intCast(k)).?;
                                const tree = &self.trees.items[t];
                                const in_cell: InCell = .{ .out = out, .items = items, .tree = tree, .groups = self.groups.items[t], .root = root, .asker = asker };
                                Kind.inTree(tree, q, reach, &in_cell, InCell.visit, InCell.past);
                                continue;
                            }
                            for (items) |j| {
                                work.add(.set_steps, 1);
                                if (Kind.meets(self.boxes[j].inflated(reach), q)) out.appendAssumeCapacity(j);
                            }
                        }
                    }
                }
            }
        }
    };
}

/// The first of `points` along x, then y, then z: at one end of each of many like items, however
/// each lists its own (a star's sides run out and in by turns), so that those near each other in
/// a tree lie in small boxes.
fn firstPoint(points: []const Vec3) Vec3 {
    var first = points[0];
    for (points[1..]) |p| {
        if (vec.pointBefore(p, first)) first = p;
    }
    return first;
}

/// The root of `k`'s group, halving the path to it on the way (Tarjan's path halving):
/// every item still leads to the same root, so the groups and their least members are
/// those the links make, in near-constant time a find.
fn componentOf(root: []u32, k: u32) u32 {
    var r = k;
    while (root[r] != r) {
        root[r] = root[root[r]];
        r = root[r];
    }
    return r;
}

/// Joins the groups of `a` and `b`, the lesser root standing for both.
fn unite(root: []u32, a: u32, b: u32) void {
    const ra = componentOf(root, a);
    const rb = componentOf(root, b);
    if (ra != rb) root[@max(ra, rb)] = @min(ra, rb);
}

/// A link at the tolerance to rounding: item `a`'s record holding item `b` only to it.
const AtBand = struct {
    a: u32,
    b: u32,
    at: canonical.Comparison,

    /// By the record's item, then the held item's: the order a scan asks them in.
    fn before(_: void, x: AtBand, y: AtBand) bool {
        if (x.a != y.a) return x.a < y.a;
        return x.b < y.b;
    }
};

/// A member's record as the group's: its verdict over every member, and how far the
/// farthest point lies off it, with that distance's band.
const Candidate = struct { member: u32, verdict: canonical.Verdict, stray: f64, band: f64 };

/// The one rule of a set of items of `Kind` (the module's doc).
fn Set(comptime Kind: type) type {
    return struct {
        const Item = Kind.Item;
        const Record = Kind.Record;
        /// What a group's records come to.
        const Decision = union(enum) { separate, one: Record, refused: canonical.Comparison };

        fn decide(allocator: std.mem.Allocator, tol: Tolerance, items: []const Item, out: *Decided(Record)) Error!void {
            out.records.clearRetainingCapacity();
            out.of.clearRetainingCapacity();
            out.refused = null;
            const n = items.len;
            try out.of.resize(allocator, n);
            if (n == 0) return;
            const own = try allocator.alloc(Record, n);
            defer allocator.free(own);
            for (items, own) |item, *r| r.* = Kind.own(item);
            const root = try allocator.alloc(u32, n);
            defer allocator.free(root);
            for (root, 0..) |*r, i| r.* = @intCast(i);
            var at_band: std.ArrayList(AtBand) = .empty;
            defer at_band.deinit(allocator);
            try link(allocator, tol, items, own, root, &at_band);
            for (root, 0..) |*r, i| r.* = componentOf(root, @intCast(i));
            // A link at the tolerance between two groups: whether they are one hangs on it
            for (at_band.items) |x| {
                if (root[x.a] != root[x.b]) return refuse(out, x.at);
            }
            // Each group's members, by its least member (its root), then by index: counted
            // by root (`index_of` each root's count, then where its members start)
            const members = try allocator.alloc(u32, n);
            defer allocator.free(members);
            const index_of = try allocator.alloc(u32, n);
            defer allocator.free(index_of);
            @memset(index_of, 0);
            for (root) |r| index_of[r] += 1;
            var start: u32 = 0;
            for (index_of) |*at| {
                const count = at.*;
                at.* = start;
                start += count;
            }
            for (root, 0..) |r, i| {
                members[index_of[r]] = @intCast(i);
                index_of[r] += 1;
            }
            // Each group's record, by its root: one record, or none (each member its own)
            const decided = try allocator.alloc(?Record, n);
            defer allocator.free(decided);
            @memset(decided, null);
            var candidates: std.ArrayList(Candidate) = .empty;
            defer candidates.deinit(allocator);
            var tied: std.ArrayList(u32) = .empty;
            defer tied.deinit(allocator);
            var scratch: Scratch = .{};
            defer scratch.deinit(allocator);
            var lo: usize = 0;
            while (lo < n) {
                var hi = lo + 1;
                while (hi < n and root[members[hi]] == root[members[lo]]) hi += 1;
                if (hi - lo > 1) {
                    decided[root[members[lo]]] = switch (try decideGroup(allocator, tol, items, own, members[lo..hi], &candidates, &tied, &scratch)) {
                        .separate => null,
                        .one => |record| record,
                        .refused => |at| return refuse(out, at),
                    };
                }
                lo = hi;
            }
            // The records in the order of the items first taking them
            try out.records.ensureTotalCapacity(allocator, n);
            @memset(index_of, std.math.maxInt(u32));
            for (0..n) |i| {
                const g = root[i];
                if (decided[g]) |record| {
                    if (index_of[g] == std.math.maxInt(u32)) {
                        index_of[g] = @intCast(out.records.items.len);
                        out.records.appendAssumeCapacity(record);
                    }
                    out.of.items[i] = index_of[g];
                } else {
                    out.of.items[i] = @intCast(out.records.items.len);
                    out.records.appendAssumeCapacity(own[i]);
                }
            }
        }

        fn refuse(out: *Decided(Record), at: canonical.Comparison) Error {
            out.refused = at;
            return error.AtTolerance;
        }

        /// `record` holding the item `m` of the set.
        fn holding(tol: Tolerance, items: []const Item, own: []const Record, record: Record, m: u32, held: *Held) void {
            work.add(.set_steps, 1);
            Kind.holds(record, items[m], Kind.direction(own[m]), tol, held);
        }

        /// Joins every two items one of whose records holds the other (`root`, union-find,
        /// the lesser root standing for both), and lists the holdings at the tolerance to
        /// rounding. Each item's record is asked of the items one of whose points (`firstPoint`)
        /// it passes within the search's reach of: it holds an item only within the zone of
        /// all of them. Asked by the items' whole boxes, as a test's reference scan is, a star's
        /// sides each met those of all the teeth beside it, whose boxes lie across its line: a
        /// prism of 51,200 sides took 5.4 s, 3.4 times one of half as many (2026-12-31).
        fn link(allocator: std.mem.Allocator, tol: Tolerance, items: []const Item, own: []const Record, root: []u32, at_band: *std.ArrayList(AtBand)) Error!void {
            const n = items.len;
            const reach = tol.zone + SEARCH_BANDS * canonical.widestBand(tol);
            const boxes = try allocator.alloc(Box3, n);
            defer allocator.free(boxes);
            var all = Box3.empty;
            for (items, boxes) |*item, *b| {
                const whole = Kind.box(item.*);
                all = all.merge(whole);
                b.* = if (scan.scanning()) whole else Box3.ofPoint(firstPoint(Kind.heldPoints(item)));
            }
            var index = try Index(Kind).init(allocator, tol, own, boxes);
            defer index.deinit(allocator);
            var near: std.ArrayList(u32) = .empty;
            defer near.deinit(allocator);
            try near.ensureTotalCapacity(allocator, n);
            for (own, 0..) |record, i| {
                near.clearRetainingCapacity();
                index.near(record, Kind.query(all, record, reach), reach, root, @intCast(i), &near);
                for (near.items) |j| {
                    if (j == i) continue;
                    // Two items of one group already: whatever the record says joins
                    // nothing, and a link at the tolerance within a group refuses nothing
                    if (componentOf(root, @intCast(i)) == componentOf(root, j)) continue;
                    var held: Held = .{};
                    holding(tol, items, own, record, j, &held);
                    switch (held.tally.verdict()) {
                        .same => unite(root, @intCast(i), j),
                        .apart => {},
                        .at_tolerance => |c| try at_band.append(allocator, .{ .a = @intCast(i), .b = j, .at = c }),
                    }
                }
            }
            // The groups are the links' whatever order they are found in; the links at the
            // tolerance are read in a scan's order, the first between two groups refused
            std.mem.sort(AtBand, at_band.items, {}, AtBand.before);
        }

        /// `record` as the group's, its verdict over every member (`member` the one it is
        /// measured as).
        fn measure(tol: Tolerance, items: []const Item, own: []const Record, members: []const u32, member: u32, record: Record) Candidate {
            var held: Held = .{};
            for (members) |m| {
                holding(tol, items, own, record, m, &held);
                if (held.tally.apart) break;
            }
            return .{ .member = member, .verdict = held.tally.verdict(), .stray = held.stray, .band = held.band };
        }

        /// The record of a plane group whose members `tied` lie as near to rounding: the one
        /// they are where they are exactly one, else their middle plane (as a boolean's
        /// coplanar group takes, find kh: which of planes one to rounding is nearest is the
        /// rounding's to say).
        fn middleOf(allocator: std.mem.Allocator, scratch: *Scratch, items: []const Item, own: []const Record, members: []const u32, tied: []const u32) Error!Record {
            for (tied[1..]) |m| {
                if (!std.meta.eql(own[m], own[tied[0]])) return PlaneKind.tie(allocator, scratch, items, members, tied);
            }
            return own[tied[0]];
        }

        /// The group's one record; separate where no member's record holds the whole group
        /// (each member keeps its own); refused where the choice hangs on a comparison at
        /// the tolerance to rounding, or the record a tie names does not hold the group.
        fn decideGroup(allocator: std.mem.Allocator, tol: Tolerance, items: []const Item, own: []const Record, members: []const u32, candidates: *std.ArrayList(Candidate), tied: *std.ArrayList(u32), scratch: *Scratch) Error!Decision {
            // A flat side given as many faces: every member's record holds it and ties, told at
            // once and not by each measured over all (k² measures of k faces: find sf). A test's
            // reference scan measures them all
            if (Kind == PlaneKind and !scan.scanning() and PlaneKind.flat(tol, items, members)) {
                const named = try middleOf(allocator, scratch, items, own, members, members);
                if (measure(tol, items, own, members, members[0], named).verdict == .same) return .{ .one = named };
            }
            // As many pieces of one straight side, and the record what `canonical.nearestLine` would
            // name: the members' one record, else the line through the group's ends
            if (Kind == LineKind and !scan.scanning() and LineKind.flat(tol, items, own, members)) {
                const first = own[members[0]];
                const alike = for (members) |m| {
                    if (!std.meta.eql(own[m], first)) break false;
                } else true;
                const named: ?Record = if (alike) first else try Kind.tie(allocator, scratch, tol, items, members, members, first, try Kind.span(allocator, scratch, tol, items, members, first));
                if (named) |line| if (measure(tol, items, own, members, members[0], line).verdict == .same) return .{ .one = line };
            }
            candidates.clearRetainingCapacity();
            var corners: ?Corners = if (Kind == PlaneKind) try Corners.init(allocator, scratch, tol, items, members) else null;
            defer if (corners) |*c| c.deinit(allocator);
            for (members) |c| {
                if (Kind == PlaneKind) if (corners) |*all| if (all.stray(own[c])) |stray| {
                    try candidates.append(allocator, .{ .member = c, .verdict = if (stray < tol.zone) .same else .apart, .stray = stray, .band = 0 });
                    continue;
                };
                try candidates.append(allocator, measure(tol, items, own, members, c, own[c]));
            }
            // The nearest of the members' records holding the group over the group's
            // stretch, and whether the set as near is a tie: for lines
            // `canonical.nearestLine`'s, the one owner with `simplify.hold` (two records as
            // near are a tie, never the one asked first: the least member's, the audit of
            // 2026-12-14, S16; finds ju, kf); for planes every record as near to rounding
            var nearest: ?Candidate = null;
            var line_tie: ?Candidate = null;
            var ends: LineKind.Span = undefined;
            if (Kind == LineKind) {
                scratch.lines.clearRetainingCapacity();
                scratch.of.clearRetainingCapacity();
                for (candidates.items, 0..) |c, i| {
                    if (c.verdict != .same) continue;
                    if (scratch.lines.items.len == 0) ends = try Kind.span(allocator, scratch, tol, items, members, own[c.member]);
                    try scratch.lines.append(allocator, .{ .line = own[c.member], .height = c.stray });
                    try scratch.of.append(allocator, i);
                }
                if (scratch.lines.items.len > 0) {
                    const pick = canonical.nearestLine(tol, scratch.lines.items, ends);
                    nearest = candidates.items[scratch.of.items[pick.index]];
                    if (pick.other) |o| line_tie = candidates.items[scratch.of.items[o]];
                }
            } else for (candidates.items) |c| {
                if (c.verdict == .same and (nearest == null or c.stray < nearest.?.stray)) nearest = c;
            }
            const best = nearest orelse {
                for (candidates.items) |c| switch (c.verdict) {
                    .at_tolerance => |at| return .{ .refused = at },
                    else => {},
                };
                return .separate;
            };
            // A record holding the group only to rounding that may lie as near: which
            // record the group takes hangs on that rounding. The refusal is the
            // placement's (D27): `at` is the member's own comparison, at this placement's
            // band. `largestBand` (`tieToRounding`) only says whether the choice depends on
            // it: taken as holding, the member would join the as-near set the D28 tie rule
            // reads at that band (`canonical.nearestLine`, the planes' tied set) and the group
            // would take the tie's record, kept apart the nearest's own. A line holding a
            // piece's end at the zone exactly, its stray 1e-8 past the nearest's (which the
            // placement tells apart clearly): clearly inside the zone the group took the
            // tie's line through its ends, clearly outside the nearest member's, 3e-6
            // apart in direction (the inventory of 2026-12-16, item 4b). Not to be decided
            // at this placement's band alone: that would choose one of two records by a
            // rounding.
            for (candidates.items) |c| switch (c.verdict) {
                .at_tolerance => |at| if (c.stray - c.band <= best.stray or canonical.tieToRounding(tol, c.stray, best.stray)) return .{ .refused = at },
                else => {},
            };
            // The planes that tie with the nearest (a line's tie is `canonical.nearestLine`'s,
            // its record through the group's ends)
            tied.clearRetainingCapacity();
            var other = line_tie;
            if (Kind == PlaneKind) for (candidates.items) |c| {
                if (c.verdict != .same or !canonical.tieToRounding(tol, c.stray, best.stray)) continue;
                try tied.append(allocator, c.member);
                if (c.member != best.member and other == null) other = c;
            };
            const second = other orelse return .{ .one = own[best.member] };
            // A tie no measure breaks: the record it names, which must hold the group as a
            // member's does
            const apart = canonical.Comparison.distance(second.stray, best.stray, @max(second.stray, best.stray));
            const named = if (Kind == PlaneKind)
                try middleOf(allocator, scratch, items, own, members, tied.items)
            else
                try Kind.tie(allocator, scratch, tol, items, members, tied.items, own[best.member], ends) orelse return .{ .refused = apart };
            const held = measure(tol, items, own, members, best.member, named);
            return switch (held.verdict) {
                .same => .{ .one = named },
                .at_tolerance => |at| .{ .refused = at },
                .apart => .{ .refused = apart },
            };
        }
    };
}
