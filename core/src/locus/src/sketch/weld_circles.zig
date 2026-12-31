//! Circles the same within the zone welded as a set (`Overlay.weldCircles`), as `weld_set` welds
//! points: joined through any two that are one circle (`canonical.sameCircle`: the rims within the
//! zone of each other all round) into sets, and each set one circle, its centre the centre of the
//! smallest circle holding its members' centres and its radius the middle of their least and
//! greatest. So nothing hangs on which came first. Sets whose circles are the same are joined in
//! turn, until none are: no two circles of the outcome lie within the zone of each other.
//!
//! A circle is its centre and its radius together, decided once. The centres were welded first, and
//! the radii about each after: a circle alike to none took a centre up to the zone from its own, or
//! kept its own where that moved its rim past the zone, and two within the zone of each other
//! stayed two for a third beside them (find 748 and its kin, 2026-12-31).

const std = @import("std");
const vec = @import("../math/vec.zig");
const canonical = @import("../geometry/canonical.zig");
const geometry = @import("../geometry/types.zig");
const union_find = @import("../math/union_find.zig");
const Bvh = @import("../spatial/bvh.zig").Bvh;
const weld_set = @import("../spatial/weld_set.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const curves = @import("../geometry/curves.zig");
const Vec3 = vec.Vec3;
const Box3 = geometry.Box3;

pub const Error = weld_set.Error;
const Refused = diagnostics.Outranking(Error, weld_set.codeOf);

/// A circle of the plane as a point: its centre, and its radius.
pub const Round = Vec3;

/// Each of `given` as the circle its set is, into `out`; one alike to no other keeps its bits. No
/// two of `given` are the same to the bit.
///
/// Refused where a member is not the same circle as its set's (`NotOnePoint`, as a cluster of
/// points is), and where two are the same or not as the rounding falls (`AtTolerance`, D27).
pub fn weld(allocator: std.mem.Allocator, given: []const Round, tol: Tolerance, out: []Round) Error!void {
    std.debug.assert(out.len == given.len);
    @memcpy(out, given);
    if (given.len < 2) return;
    // Each circle's set, by its least member; the sets' circles stand in `out` at that member
    const root = try allocator.alloc(u32, given.len);
    defer allocator.free(root);
    union_find.alone(root);
    const members = try allocator.alloc(u32, given.len);
    defer allocator.free(members);
    const centres = try allocator.alloc(Vec3, given.len);
    defer allocator.free(centres);
    for (centres, given) |*c, g| c.* = .{ g[0], g[1], 0 };
    var sets: std.ArrayList(u32) = .empty;
    defer sets.deinit(allocator);
    try sets.ensureTotalCapacity(allocator, given.len);
    for (0..given.len) |i| sets.appendAssumeCapacity(@intCast(i));
    while (try joinAlike(allocator, sets.items, out, tol, root)) {
        for (members, 0..) |*m, i| {
            root[i] = union_find.rootOf(root, @intCast(i));
            m.* = @intCast(i);
        }
        std.mem.sort(u32, members, root, union_find.byRoot);
        sets.clearRetainingCapacity();
        var refused: Refused = .{};
        var from: usize = 0;
        while (from < members.len) {
            const r = root[members[from]];
            var to = from + 1;
            while (to < members.len and root[members[to]] == r) to += 1;
            defer from = to;
            sets.appendAssumeCapacity(r);
            if (to - from == 1) continue;
            const group = members[from..to];
            var least = std.math.inf(f64);
            var most = -std.math.inf(f64);
            for (group) |m| {
                least = @min(least, given[m][2]);
                most = @max(most, given[m][2]);
            }
            const c = weld_set.middleOf(centres, group);
            out[r] = .{ c[0], c[1], (least + most) / 2 };
            for (group) |m| switch (same(given[m], out[r], tol)) {
                .same => {},
                .at_tolerance => try refused.caught(error.AtTolerance),
                .apart => try refused.caught(error.NotOnePoint),
            };
        }
        try refused.settle();
    }
    for (out, root) |*o, r| o.* = out[r];
}

/// Joins the sets whose circles are the same; whether any were. Refused where two are at the
/// tolerance and no other joins them.
fn joinAlike(allocator: std.mem.Allocator, sets: []const u32, circles: []const Round, tol: Tolerance, root: []u32) Error!bool {
    const boxes = try allocator.alloc(Box3, sets.len);
    defer allocator.free(boxes);
    // Apart by any band the zone allows past twice the zone
    for (boxes, sets) |*box, s| {
        const p = circles[s];
        box.* = .{ .min = .{ p[0] - tol.zone, p[1] - tol.zone, p[2] - tol.zone }, .max = .{ p[0] + tol.zone, p[1] + tol.zone, p[2] + tol.zone } };
    }
    var tree = Bvh.build(allocator, boxes) catch return error.OutOfMemory;
    defer tree.deinit(allocator);
    const Visit = struct {
        allocator: std.mem.Allocator,
        sets: []const u32,
        circles: []const Round,
        tol: Tolerance,
        root: []u32,
        band: std.ArrayList([2]u32) = .empty,
        joined: bool = false,
        failed: bool = false,

        fn visit(self: *@This(), i: u32, j: u32) bool {
            const x = self.sets[i];
            const y = self.sets[j];
            switch (same(self.circles[x], self.circles[y], self.tol)) {
                .same => {
                    union_find.unite(self.root, x, y);
                    self.joined = true;
                },
                .at_tolerance => self.band.append(self.allocator, .{ x, y }) catch {
                    self.failed = true;
                    return false;
                },
                .apart => {},
            }
            return true;
        }
    };
    var v: Visit = .{ .allocator = allocator, .sets = sets, .circles = circles, .tol = tol, .root = root };
    defer v.band.deinit(allocator);
    tree.selfPairs(&v, Visit.visit);
    if (v.failed) return error.OutOfMemory;
    for (v.band.items) |pair| if (union_find.rootOf(root, pair[0]) != union_find.rootOf(root, pair[1])) return error.AtTolerance;
    return v.joined;
}

fn same(x: Round, y: Round, tol: Tolerance) canonical.Verdict {
    return canonical.verdict(&canonical.sameCircle(flat(x), flat(y), tol));
}

fn flat(x: Round) curves.Circle {
    return .{ .c = .{ x[0], x[1], 0 }, .x = vec.X3, .y = vec.Y3, .r = x[2] };
}
