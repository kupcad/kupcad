//! A hashed grid over points for welding (RTCD §7.1.3, §12.1, docs/architecture.md §5.1):
//! each point goes into the cell its coordinates fall in, cells are chained through
//! `next`, and a query visits the cells its radius-box overlaps in a fixed order. With a
//! cell at least `2 · radius` wide a query box overlaps at most eight cells (a welder's
//! are `WELD_CELL_RADII` radii wide). The grid keeps only indices; the caller keeps the
//! points and tells the grid what they are.

const std = @import("std");
const vec = @import("../math/vec.zig");
const scan = @import("scan.zig");
const canonical = @import("../geometry/canonical.zig");
const Vec3 = vec.Vec3;

pub const Error = error{
    OutOfMemory,
    /// A coordinate too large for the cell size: `x + cell == x` in `f64`, so the point
    /// could not be placed (the scale guard of diagnostics.zig catches this earlier).
    OutOfRange,
};

/// How much wider than twice the query radius a cell may be asked for, in rounding.
const CELL_SLACK: f64 = 1e-9;
/// Cells beyond this many from the origin overflow the cell index.
const MAX_CELL: f64 = 1e15;
/// A welder's cell, in radii (its reach: the radius and any margin). Twice is the least
/// that keeps a query to eight cells, and there a query's box is a cell wide and nearly
/// always straddles two cells on every axis; at eight it straddles two on an axis a
/// quarter of the time, about two cells a query, and a cell holds more points only where
/// points come within a few radii of each other, which a weld at the zone keeps rare.
/// What a query finds does not depend on it: every point within its reach is visited and
/// measured (a 4,000-face polyhedron's build made 17,858 weld queries, eight lookups each,
/// a fifth of its time; at four radii 0.6 ms of its 10 less, at eight 0.4 ms more,
/// 2026-11-22).
const WELD_CELL_RADII: f64 = 8;

const Cell = struct { x: i64, y: i64, z: i64 };

/// Odd constants spreading a cell's three coordinates over 64 bits before they are mixed
/// (the 64-bit golden ratio and MurmurHash3's two finaliser multipliers).
const CELL_SPREAD = [3]u64{ 0x9E3779B97F4A7C15, 0xFF51AFD7ED558CCD, 0xC4CEB9FE1A85EC53 };

/// Hashes a cell, and compares them. The coordinates are spread by odd multipliers, summed
/// and mixed by MurmurHash3's 64-bit finaliser, whose every output bit depends on every
/// input bit: the map takes its slot from the low bits and its fingerprint from the high
/// ones. A cell is three small integers, near ones queried together, and a byte hash over
/// them cost a weld query more than its eight lookups (the welder a fifth of a 4,000-face
/// polyhedron's build, 2026-11-22). Only where a cell lands depends on it: a query visits
/// its cells in a fixed order and each chain in insertion order.
const CellContext = struct {
    pub fn hash(_: CellContext, c: Cell) u64 {
        var h = @as(u64, @bitCast(c.x)) *% CELL_SPREAD[0] +% @as(u64, @bitCast(c.y)) *% CELL_SPREAD[1] +% @as(u64, @bitCast(c.z)) *% CELL_SPREAD[2];
        h ^= h >> 33;
        h *%= 0xFF51AFD7ED558CCD;
        h ^= h >> 33;
        h *%= 0xC4CEB9FE1A85EC53;
        h ^= h >> 33;
        return h;
    }
    pub fn eql(_: CellContext, a: Cell, b: Cell) bool {
        return a.x == b.x and a.y == b.y and a.z == b.z;
    }
};

pub const Grid = struct {
    cell: f64,
    /// The first item of each occupied cell.
    first: std.HashMapUnmanaged(Cell, u32, CellContext, std.hash_map.default_max_load_percentage) = .empty,
    /// The item after each item in its cell's chain; `NONE` ends a chain.
    next: std.ArrayList(u32) = .empty,
    /// The cell each item was placed in.
    cells: std.ArrayList(Cell) = .empty,

    pub const NONE: u32 = std.math.maxInt(u32);

    /// A grid whose cells are `cell` wide (at least twice the query radius).
    pub fn init(cell: f64) Grid {
        return .{ .cell = cell };
    }

    /// A grid for queries within `reach`, its cells a welder's, `WELD_CELL_RADII` reaches
    /// wide.
    pub fn forReach(reach: f64) Grid {
        return init(WELD_CELL_RADII * reach);
    }

    pub fn deinit(self: *Grid, allocator: std.mem.Allocator) void {
        self.first.deinit(allocator);
        self.next.deinit(allocator);
        self.cells.deinit(allocator);
        self.* = undefined;
    }

    /// Room for `more` points, so placing them grows nothing (a set's records,
    /// `Interner.lineSet`).
    pub fn ensureUnusedCapacity(self: *Grid, allocator: std.mem.Allocator, more: usize) Error!void {
        try self.first.ensureUnusedCapacity(allocator, @intCast(more));
        try self.next.ensureUnusedCapacity(allocator, more);
        try self.cells.ensureUnusedCapacity(allocator, more);
    }

    /// Empties the grid, keeping its memory for the next points.
    pub fn clearRetainingCapacity(self: *Grid) void {
        self.first.clearRetainingCapacity();
        self.next.clearRetainingCapacity();
        self.cells.clearRetainingCapacity();
    }

    pub fn count(self: *const Grid) usize {
        return self.next.items.len;
    }

    fn cellOf(self: *const Grid, p: Vec3) Error!Cell {
        var out: Cell = undefined;
        inline for (.{ "x", "y", "z" }, 0..) |name, k| {
            const scaled = @floor(p[k] / self.cell);
            if (!(scaled - scaled == 0) or @abs(scaled) >= MAX_CELL) return error.OutOfRange;
            @field(out, name) = @intFromFloat(scaled);
        }
        return out;
    }

    /// Places item `index` (the next one: `index == count()`) at `p`.
    pub fn insert(self: *Grid, allocator: std.mem.Allocator, index: u32, p: Vec3) Error!void {
        std.debug.assert(index == self.next.items.len);
        const cell = try self.cellOf(p);
        try self.next.ensureUnusedCapacity(allocator, 1);
        try self.cells.ensureUnusedCapacity(allocator, 1);
        const entry = try self.first.getOrPut(allocator, cell);
        if (!entry.found_existing) entry.value_ptr.* = NONE;
        // At the front of the chain: visited in reverse order of insertion, so a query
        // that wants the first kept item takes the minimum over the chain
        self.next.appendAssumeCapacity(entry.value_ptr.*);
        self.cells.appendAssumeCapacity(cell);
        entry.value_ptr.* = index;
    }

    /// Calls `visit(ctx, index)` for every item whose cell overlaps the box of radius
    /// `radius` about `p`, cells in a fixed order; `visit` returns false to stop. The
    /// caller tests the distance itself. The cells answer a box at most a cell wide (eight
    /// cells at most); a wider one, which no caller's cells are sized for, visits every
    /// item in index order, as a full scan does, not the cells it spans, which grow as its
    /// width over the cell's cubed (brepkit's `pave_vertex_index` answers only queries
    /// within its cell, research/brepkit-booleans.md, idea 4). So does a test's reference
    /// scan (`scan.zig`). Every point whose distance from `p`, as measured, is
    /// within `radius` is visited: the box reaches the radius and its rounding (D27's band
    /// at the radius; a measured distance may round below the coordinates' difference), a
    /// point within the box has coordinates between its corners', and a cell is taken from
    /// a coordinate monotonically.
    pub fn query(self: *const Grid, p: Vec3, radius: f64, ctx: anytype, comptime visit: fn (@TypeOf(ctx), u32) bool) Error!void {
        const reach = radius + canonical.roundingAt(radius);
        const lo = try self.cellOf(vec.sub(p, .{ reach, reach, reach }));
        const hi = try self.cellOf(vec.add(p, .{ reach, reach, reach }));
        if (scan.scanning() or !(radius * 2.0 <= self.cell * (1.0 + CELL_SLACK))) {
            for (0..self.next.items.len) |item| if (!visit(ctx, @intCast(item))) return;
            return;
        }
        var x = lo.x;
        while (x <= hi.x) : (x += 1) {
            var y = lo.y;
            while (y <= hi.y) : (y += 1) {
                var z = lo.z;
                while (z <= hi.z) : (z += 1) {
                    var item = self.first.get(.{ .x = x, .y = y, .z = z }) orelse NONE;
                    while (item != NONE) : (item = self.next.items[item]) {
                        if (!visit(ctx, item)) return;
                    }
                }
            }
        }
    }
};

/// Welds points: `find` gives the first kept point within `radius` of a query, `add`
/// keeps a new one, `atRadius` the first whose distance is `radius` to within `margin`
/// (neither clearly within it nor clearly beyond). Points are kept by the caller in
/// `points`; the grid indexes them.
pub const PointWelder = struct {
    grid: Grid,
    radius: f64,
    margin: f64 = 0,

    pub fn init(radius: f64) PointWelder {
        return .{ .grid = Grid.forReach(radius), .radius = radius };
    }

    /// A welder whose `atRadius` looks `margin` past `radius`: its cells that much wider.
    pub fn initWithMargin(radius: f64, margin: f64) PointWelder {
        return .{ .grid = Grid.forReach(radius + margin), .radius = radius, .margin = margin };
    }

    pub fn deinit(self: *PointWelder, allocator: std.mem.Allocator) void {
        self.grid.deinit(allocator);
    }

    const Search = struct {
        points: []const Vec3,
        p: Vec3,
        radius_sq: f64,
        best: u32 = Grid.NONE,

        fn visit(self: *Search, index: u32) bool {
            if (vec.distanceSq(self.points[index], self.p) <= self.radius_sq and index < self.best) self.best = index;
            return true;
        }
    };

    /// The index of the first kept point within `radius` of `p`, or null.
    pub fn find(self: *const PointWelder, points: []const Vec3, p: Vec3) Error!?u32 {
        var search = Search{ .points = points, .p = p, .radius_sq = self.radius * self.radius };
        try self.grid.query(p, self.radius, &search, Search.visit);
        return if (search.best == Grid.NONE) null else search.best;
    }

    const Edge = struct {
        points: []const Vec3,
        p: Vec3,
        radius: f64,
        margin: f64,
        best: u32 = Grid.NONE,

        fn visit(self: *Edge, index: u32) bool {
            const d = vec.distance(self.points[index], self.p);
            if (@abs(d - self.radius) <= self.margin and index < self.best) self.best = index;
            return true;
        }
    };

    /// The index of the first kept point whose distance from `p` is within `margin` of
    /// `radius`, or null.
    pub fn atRadius(self: *const PointWelder, points: []const Vec3, p: Vec3) Error!?u32 {
        return self.atRadiusBy(points, p, self.margin);
    }

    /// `atRadius` with a margin of the caller's, `margin` (at most the cells allow: a
    /// welder's cell is `WELD_CELL_RADII` radii wide).
    pub fn atRadiusBy(self: *const PointWelder, points: []const Vec3, p: Vec3, margin: f64) Error!?u32 {
        var search = Edge{ .points = points, .p = p, .radius = self.radius, .margin = margin };
        try self.grid.query(p, self.radius + margin, &search, Edge.visit);
        return if (search.best == Grid.NONE) null else search.best;
    }

    const Near = struct {
        points: []const Vec3,
        p: Vec3,
        reach_sq: f64,
        found: *std.ArrayList(u32),
        allocator: std.mem.Allocator,
        failed: bool = false,

        fn visit(self: *Near, index: u32) bool {
            if (vec.distanceSq(self.points[index], self.p) <= self.reach_sq) {
                self.found.append(self.allocator, index) catch {
                    self.failed = true;
                    return false;
                };
            }
            return true;
        }
    };

    /// Every kept point within `reach` of `p` (at most a little past `radius`), in
    /// ascending order, into `out`; under a test's reference scan (`scan.zig`) every kept
    /// point, so a caller whose records' sameness reaches past `reach` is found out.
    pub fn near(self: *const PointWelder, allocator: std.mem.Allocator, points: []const Vec3, p: Vec3, reach: f64, out: *std.ArrayList(u32)) Error!void {
        out.clearRetainingCapacity();
        const reach_sq = if (scan.scanning()) std.math.inf(f64) else reach * reach;
        var search = Near{ .points = points, .p = p, .reach_sq = reach_sq, .found = out, .allocator = allocator };
        try self.grid.query(p, reach, &search, Near.visit);
        if (search.failed) return error.OutOfMemory;
        std.mem.sort(u32, out.items, {}, std.sort.asc(u32));
    }

    /// Room for `more` points (`Grid.ensureUnusedCapacity`).
    pub fn ensureUnusedCapacity(self: *PointWelder, allocator: std.mem.Allocator, more: usize) Error!void {
        try self.grid.ensureUnusedCapacity(allocator, more);
    }

    /// Registers `points[index]`, the point just appended.
    pub fn add(self: *PointWelder, allocator: std.mem.Allocator, points: []const Vec3, index: u32) Error!void {
        try self.grid.insert(allocator, index, points[index]);
    }
};
