//! Mass properties (docs/architecture.md §7.6): the volume and the area of a body, summed
//! over its shells from the integrals over their faces (`topology/integrals.zig`, the one
//! measure of what a shell encloses, which the checker and `markVoids` take too), its centre of
//! mass by the same, and its genus by Euler–Poincaré over every shell, as the mesh engine counts
//! it: `1 − χ/2`.

const std = @import("std");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const integrals = @import("../topology/integrals.zig");
const vec = @import("../math/vec.zig");
const Compensated = @import("../math/area.zig").Compensated;
const Body = body_mod.Body;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// What a body measures: its volume (0 for a sheet), its area (a sheet's is its faces'),
/// and how far each may be off, an estimate made to err high (`integrals.shell`).
pub const Mass = struct {
    volume: f64,
    area: f64,
    volume_error: f64,
    area_error: f64,
};

/// The mass properties of `body`.
pub fn mass(body: *const Body, options: diagnostics.Options, diag: *Diagnostics) Error!Mass {
    try options.checkCancel();
    var total: integrals.Integrals = .{};
    var shells = traverse.Shells.init(body);
    while (shells.next() catch return corrupt(diag)) |s| {
        const terms = try integrals.shell(body, s, options, diag);
        total.volume += terms.volume;
        total.area += terms.area;
        total.volume_error += terms.volume_error;
        total.area_error += terms.area_error;
    }
    return .{
        .volume = if (body.kind == .sheet) 0 else total.volume,
        .area = total.area,
        .volume_error = if (body.kind == .sheet) 0 else total.volume_error,
        .area_error = total.area_error,
    };
}

/// Where a solid balances at a uniform density, and how far off that may be: an estimate made to
/// err high, as a volume's.
pub const Centre = struct { point: vec.Vec3, off: f64 };

/// The centre of mass of the solid `body`: its shells' first moments over its volume, a void's
/// taken away. It is the centre of a solid whose faces lie as near `body`'s as the volume promises
/// (`integrals.moments`), so a thin wide plate's is known less well along it than across: by how
/// far it reaches times what share of its thickness that is. Null where it encloses nothing, its
/// volume no more than its error.
pub fn centre(body: *const Body, options: diagnostics.Options, diag: *Diagnostics) Error!?Centre {
    try options.checkCancel();
    if (body.kind == .sheet) return null;
    // About the first shell's middle: each shell's own is about its own
    var about: ?vec.Vec3 = null;
    var volume: Compensated = .{};
    var volume_error: f64 = 0;
    var first: [3]Compensated = @splat(.{});
    var first_error: vec.Vec3 = vec.ZERO3;
    var shells = traverse.Shells.init(body);
    while (shells.next() catch return corrupt(diag)) |s| {
        const shell = try integrals.moments(body, s, options, diag);
        if (about == null) about = shell.about;
        const way = vec.sub(shell.about, about.?);
        volume.add(shell.volume);
        volume_error += shell.volume_error;
        for (&first, &first_error, shell.first, shell.first_error, way) |*sum, *all, moment, off, apart| {
            sum.add(moment);
            sum.add(shell.volume * apart);
            all.* += off + shell.volume_error * @abs(apart);
        }
    }
    const whole = volume.value();
    if (!(whole > volume_error)) return null;
    const from: vec.Vec3 = .{ first[0].value() / whole, first[1].value() / whole, first[2].value() / whole };
    const off = vec.addScaled(first_error, .{ @abs(from[0]), @abs(from[1]), @abs(from[2]) }, volume_error);
    return .{ .point = vec.add(about.?, from), .off = vec.length(off) / whole };
}

/// The genus of `body` as the mesh engine counts it over every shell at once: `1 − χ/2`
/// for χ the sum of the shells' Euler characteristics (a sphere 0, a torus 1, two
/// spheres −1); a sheet has none and answers 0. Degenerate edges are points of the
/// surface, not edges of the graph.
pub fn genus(body: *const Body, diag: *Diagnostics) Error!i32 {
    if (body.kind == .sheet) return 0;
    var chi: i64 = 0;
    var shells = traverse.Shells.init(body);
    while (shells.next() catch return corrupt(diag)) |s| {
        if (body.shell(s).kind == .sheet) continue;
        chi += shellCharacteristic(body, s) catch return corrupt(diag);
    }
    if (@mod(chi, 2) != 0) return diag.fail(error.NotValid, .{ .code = .euler_poincare, .entity = .of(.body, 0), .measured = @floatFromInt(chi) });
    return @intCast(1 - @divExact(chi, 2));
}

/// `V − E + F − (L − F)` of one shell, its vertices and edges counted once each through
/// its faces.
fn shellCharacteristic(body: *const Body, s: types.ShellIndex) !i64 {
    var faces_n: i64 = 0;
    var loops_n: i64 = 0;
    var vertex_seen = std.AutoHashMapUnmanaged(u32, void).empty;
    defer vertex_seen.deinit(body.allocator);
    var edge_seen = std.AutoHashMapUnmanaged(u32, void).empty;
    defer edge_seen.deinit(body.allocator);
    var faces = traverse.Faces.init(body, s);
    while (try faces.next()) |f| {
        faces_n += 1;
        var loops = traverse.Loops.init(body, f);
        while (try loops.next()) |l| {
            loops_n += 1;
            if (body.loop(l).vertex != .none) try vertex_seen.put(body.allocator, @backingInt(body.loop(l).vertex), {});
            var it = traverse.Coedges.init(body, l);
            while (try it.next()) |c| {
                const e = body.coedge(c).edge;
                if (!body.edge(e).flags.degenerate) try edge_seen.put(body.allocator, @backingInt(e), {});
                try vertex_seen.put(body.allocator, @backingInt(body.coedgeStart(c)), {});
            }
        }
    }
    const v: i64 = @intCast(vertex_seen.count());
    const e: i64 = @intCast(edge_seen.count());
    return v - e + faces_n - (loops_n - faces_n);
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
