//! What a probe is written with (docs/developing.md): a program of many drawn cases, each built
//! by the kernel and reported as a line, run and compared by `core/scripts/locus-probe.py`.
//! It has names for the public functions, the moves and draws the cases are made of, and `Probe`,
//! which grades each result by the checker and the overlap rules and measures it. exact.zig has
//! the measures that judge it. example.zig is a probe to copy.
//!
//! It uses only what `root.zig` gives, so one probe builds over two commits.

const std = @import("std");
pub const locus = @import("locus");
pub const exact = @import("exact.zig");
pub const regions = @import("regions.zig");
pub const convex = @import("convex.zig");
pub const shapes = @import("shapes.zig");

pub const Vec2 = locus.math.vec.Vec2;
pub const Vec3 = locus.math.vec.Vec3;
pub const Affine = locus.math.mat.Affine;
pub const Body = locus.Body;
pub const Diagnostics = locus.Diagnostics;
pub const Tolerance = locus.Tolerance;
pub const primitives = locus.construct.primitives;
pub const sweep = locus.construct.sweep;
pub const hull = locus.construct.hull.hull;
pub const transform = locus.construct.transform.transform;
pub const Edge = primitives.OutlineEdge;

/// The allocator probes use: they are measured, not checked for leaks.
pub const allocator = std.heap.smp_allocator;
/// KupCAD's default zone, and the tolerance over it.
pub const ZONE = 1e-5;
pub const TOLERANCE = Tolerance.fromZone(ZONE);
/// Distances about each limit, in zones: under, at to rounding, and over the zone, the
/// intersection tolerance (2) and a boolean's least feature (4).
pub const LADDER = [_]f64{ 0.5, 0.99, 1.0, 1.01, 1.5, 1.99, 2.0, 2.01, 3.0, 3.99, 4.0, 4.01, 6.0 };

/// The union, difference or intersection of two solids.
pub fn boolean(a: *const Body, b: *const Body, op: locus.boolean.pipeline.Op, diag: *Diagnostics) locus.Error!Body {
    return locus.boolean.pipeline.boolean(allocator, a, b, op, .{}, diag, null);
}

/// The sheet of one outline of lines and arcs.
pub fn sheet(edges: []const Edge, diag: *Diagnostics) locus.Error!Body {
    return primitives.outlines(allocator, TOLERANCE, &.{edges}, diag);
}

// --- moves ---

/// A placement a case is asked in again. A mirror and a quarter turn round nothing, the
/// others round every coordinate.
pub const Move = struct { name: []const u8, affine: Affine };

pub const MOVES = [_]Move{
    .{ .name = "place", .affine = .identity },
    .{ .name = "quarter", .affine = .rotate(.{ 0, 0, 1 }, std.math.pi / 2.0) },
    .{ .name = "mirror_x", .affine = .mirror(.{ 1, 0, 0 }) },
    .{ .name = "mirror_y", .affine = .mirror(.{ 0, 1, 0 }) },
    .{ .name = "turned", .affine = .rotate(.{ 0, 0, 1 }, 0.7) },
    .{ .name = "tilted", .affine = .rotate(.{ 0.36, 0.48, 0.8 }, 2.1) },
    .{ .name = "far", .affine = .translate(.{ 3e5, -2e5, 1e5 }) },
};

/// `p` in the plane, moved: only for the moves that keep the plane (not `tilted` or `far`).
pub fn flat(move: *const Affine, p: Vec2) Vec2 {
    const q = move.point(.{ p[0], p[1], 0 });
    return .{ q[0], q[1] };
}

/// The arc about `c` from angle `from`, turned by `turn`: for the kernel, and for exact.zig.
pub const Turned = struct {
    c: Vec2,
    r: f64,
    from: f64,
    turn: f64,

    pub fn at(self: Turned, angle: f64) Vec2 {
        return .{ self.c[0] + self.r * @cos(self.from + angle), self.c[1] + self.r * @sin(self.from + angle) };
    }

    pub fn edge(self: Turned) Edge {
        return .{ .a = self.at(0), .b = self.at(self.turn), .arc = .{ .c = self.c, .r = self.r, .ccw = self.turn > 0 } };
    }

    pub fn judged(self: Turned) exact.Edge {
        return .{ .a = self.at(0), .b = self.at(self.turn), .c = self.c, .r = self.r, .turn = self.turn };
    }
};

// --- draws ---

/// Draws of a fixed width, so that every platform draws the same cases.
pub const Draw = struct {
    prng: std.Random.DefaultPrng,

    /// The draws of case `k`: its own, so one case can be run again alone.
    pub fn of(seed: u64, k: u64) Draw {
        return .{ .prng = .init(seed *% 0x9e3779b97f4a7c15 +% k) };
    }

    pub fn below(self: *Draw, n: u64) u64 {
        return self.prng.random().uintLessThan(u64, n);
    }

    pub fn between(self: *Draw, lo: f64, hi: f64) f64 {
        return lo + (hi - lo) * self.prng.random().float(f64);
    }

    /// A size between `lo` and `hi`, every decade as likely.
    pub fn size(self: *Draw, lo: f64, hi: f64) f64 {
        return lo * @exp(self.between(0, 1) * @log(hi / lo));
    }

    pub fn pick(self: *Draw, comptime T: type, from: []const T) T {
        return from[@intCast(self.below(from.len))];
    }

    pub fn shuffle(self: *Draw, comptime T: type, items: []T) void {
        if (items.len < 2) return;
        var i = items.len - 1;
        while (i > 0) : (i -= 1) std.mem.swap(T, &items[i], &items[@intCast(self.below(i + 1))]);
    }
};

// --- the report ---

/// The parts of a name in one, until the next (one thread asks).
pub fn name(parts: []const []const u8) []const u8 {
    const held = struct {
        var text: [64]u8 = undefined;
    };
    var used: usize = 0;
    for (parts, 0..) |part, i| {
        if (i > 0) {
            held.text[used] = ' ';
            used += 1;
        }
        @memcpy(held.text[used..][0..part.len], part);
        used += part.len;
    }
    return held.text[0..used];
}

/// What a case should come to, by a calculation that is not the kernel's. `within` is how far
/// off it may be, in the measure's own unit.
pub const Want = union(enum) {
    /// Nothing is known: graded by the kernel's rules alone.
    unknown,
    volume: struct { is: f128, within: f64 },
    area: struct { is: f128, within: f64 },
    /// It should be refused, whatever the code.
    refused,
};

pub const Probe = struct {
    seed: u64 = 1,
    count: u64 = 1000,
    /// Only this case, when given.
    only: ?u64 = null,

    /// Reads `SEED COUNT [CASE]` from the command line.
    pub fn init(args: std.process.Init.Minimal) !Probe {
        // Windows gives the command line whole, to be split into memory
        var it = try std.process.Args.Iterator.initAllocator(args.args, allocator);
        defer it.deinit();
        _ = it.next();
        var self: Probe = .{};
        if (it.next()) |a| self.seed = try std.fmt.parseInt(u64, a, 10);
        if (it.next()) |a| self.count = try std.fmt.parseInt(u64, a, 10);
        if (it.next()) |a| self.only = try std.fmt.parseInt(u64, a, 10);
        return self;
    }

    pub fn asks(self: Probe, k: u64) bool {
        return if (self.only) |o| o == k else true;
    }

    /// Reports one build of case `k`, asked the way `way` (a move, an order), and frees it.
    /// `family` names what was drawn. A line: `@`, family, case, way, outcome, code, vertices,
    /// edges, faces, volume, area, how far off `want` in units of what it allows (`-` when
    /// nothing is known).
    pub fn report(self: Probe, family: []const u8, k: u64, way: []const u8, built: locus.Error!Body, diag: *Diagnostics, want: Want) void {
        _ = self;
        var body = built catch |err| {
            const code = if (diag.first()) |f| @tagName(f.code) else @errorName(err);
            return line(family, k, way, "refused", code, .{}, .{}, null);
        };
        defer body.deinit();
        const counts = body.counts();
        const size: Size = .{ .v = counts.vertices, .e = counts.edges, .f = counts.faces };
        const measured = measure(&body);
        if (fault(&body)) |code| return line(family, k, way, "invalid", code, size, measured, null);
        const off: ?f128 = switch (want) {
            .unknown => null,
            .volume => |w| @abs(measured.volume - w.is) / w.within,
            .area => |w| @abs(measured.area - w.is) / w.within,
            .refused => std.math.inf(f128),
        };
        // Written so that a measure that is not a number is wrong too
        const wrong = if (off) |o| !(o <= 1) else false;
        line(family, k, way, if (wrong) "wrong" else "sound", if (want == .refused) "should_be_refused" else "ok", size, measured, off);
    }

    const Size = struct { v: usize = 0, e: usize = 0, f: usize = 0 };

    fn line(family: []const u8, k: u64, way: []const u8, outcome: []const u8, code: []const u8, size: Size, m: Measured, off: ?f128) void {
        std.debug.print("@\t{s}\t{d}\t{s}\t{s}\t{s}\t{d}\t{d}\t{d}\t{e}\t{e}\t", .{ family, k, way, outcome, code, size.v, size.e, size.f, m.volume, m.area });
        if (off) |o| std.debug.print("{e:.3}\n", .{@as(f64, @floatCast(o))}) else std.debug.print("-\n", .{});
    }
};

pub const Measured = struct { volume: f64 = 0, area: f64 = 0 };

/// The kernel's own measures, not a number when it refuses to measure.
pub fn measure(body: *const Body) Measured {
    if (body.isEmpty()) return .{};
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const m = locus.measure.mass.mass(body, .{}, &diag) catch return .{ .volume = std.math.nan(f64), .area = std.math.nan(f64) };
    return .{ .volume = m.volume, .area = m.area };
}

/// What the kernel's own rules find wrong with a body it made: the checker at its highest
/// level, then the overlap rules. Null for a sound one.
pub fn fault(body: *const Body) ?[]const u8 {
    if (body.isEmpty()) return null;
    var report = locus.topology.check.run(allocator, body, .global) catch return "check_failed";
    defer report.deinit(allocator);
    if (report.first()) |f| return @tagName(f.code);
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    locus.query.overlap.check(allocator, body, .{}, &diag) catch |err| {
        return if (diag.first()) |f| @tagName(f.code) else @errorName(err);
    };
    return null;
}

test {
    _ = exact;
    _ = regions;
    _ = convex;
}

test "Probe: every shortcut a probe may call compiles and answers" {
    // The body of a function nobody calls is not compiled: `boolean` gave an argument too few
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(Turned);
    std.testing.refAllDecls(Draw);
    std.testing.refAllDecls(Probe);
    std.testing.refAllDecls(exact);
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var a = try primitives.box(allocator, TOLERANCE, 2, 2, 2, false, &diag);
    defer a.deinit();
    var b = try primitives.box(allocator, TOLERANCE, 2, 2, 2, true, &diag);
    defer b.deinit();
    var both = try boolean(&a, &b, .intersection, &diag);
    defer both.deinit();
    try std.testing.expectApproxEqAbs(1, measure(&both).volume, 1e-12);
}

test "Probe: a case draws the same alone as among the others, and a size keeps its bounds" {
    var a = Draw.of(7, 41);
    var b = Draw.of(7, 41);
    for (0..100) |_| {
        const x = a.size(1e-3, 1e6);
        try std.testing.expectEqual(x, b.size(1e-3, 1e6));
        try std.testing.expect(x >= 1e-3 and x <= 1e6 * (1 + 1e-12));
    }
    var c = Draw.of(7, 42);
    try std.testing.expect(a.below(1 << 60) != c.below(1 << 60));
}

test "Probe: a box is sound, two shells through each other are not" {
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var box = try primitives.box(allocator, TOLERANCE, 1, 2, 3, false, &diag);
    defer box.deinit();
    try std.testing.expectEqual(null, fault(&box));
    try std.testing.expectApproxEqAbs(6, measure(&box).volume, 1e-12);
    // A box whose top is pulled through its bottom
    const points = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ 1, 0, 1 }, .{ 1, 1, -1 }, .{ 0, 1, 1 } };
    const mesh = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 4, 5, 6 }, .{ 4, 6, 7 }, .{ 0, 1, 5 }, .{ 0, 5, 4 }, .{ 1, 2, 6 }, .{ 1, 6, 5 }, .{ 2, 3, 7 }, .{ 2, 7, 6 }, .{ 3, 0, 4 }, .{ 3, 4, 7 } };
    var crossed = primitives.polyhedron(allocator, TOLERANCE, &points, &mesh, &diag) catch return;
    defer crossed.deinit();
    try std.testing.expect(fault(&crossed) != null);
}
