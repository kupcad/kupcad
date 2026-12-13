//! Locus's fingerprint across platforms (the research of 2026-12-13: springrep's CI runs on
//! five platforms "a result that turns on the last bit of a sine", cadrs writes a hash of
//! each result's exact body bytes per commit): a fixed sample of boolean chains, each
//! result's body JSON hashed (`io/body_json.hash`, the canonical bytes). The nightly runs it
//! with the edge matrix's full tier on Linux x86_64, macOS arm64 and wasm32 (wasmtime) with
//! `-Dfingerprint=true`, which prints a line per chain (`fingerprint `, its name, its hash
//! or its refusal's code); each platform's lines and the matrix's outcome summary make its
//! fingerprint file, and the files must be equal (.github/workflows/nightly.yml). A
//! difference is arithmetic that depends on the CPU, the libm or the build: a sine's last
//! bit, a fused multiply-add, an order of summation. A plain run builds every chain twice
//! and compares the hashes (one process must be deterministic before platforms can agree).
//!
//! The chains turn their solids by angles whose sines and cosines round (0.3 rad, one
//! radian, the golden angle), about skew axes, near and far out, so the sample reads every
//! coordinate's last bit; boxes and hulls, unions, differences and intersections, at two
//! zones.

const std = @import("std");
const testing = std.testing;
const talloc = @import("test_alloc.zig");
const vec = @import("math/vec.zig");
const Affine = @import("math/mat.zig").Affine;
const Tolerance = @import("tolerance.zig").Tolerance;
const diagnostics = @import("diagnostics.zig");
const Body = @import("topology/body.zig").Body;
const body_json = @import("io/body_json.zig");
const pipeline = @import("boolean/pipeline.zig");
const helpers = @import("boolean/pipeline_test.zig");
const hull_mod = @import("construct/hull.zig");
const transform = @import("construct/transform.zig");
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;

/// Print the fingerprint's lines (`-Dfingerprint=true`, the nightly's).
const PRINT: bool = @import("test_paths").fingerprint;
/// The zones the chains are built at: the default one, and ten times it.
const ZONES = [_]f64{ 1e-5, 1e-4 };
/// The turns of the second and third solids, in radians: none, a plain one, one radian, the
/// golden angle.
const TURNS = [_]f64{ 0, 0.3, 1, std.math.pi * (3 - @sqrt(5.0)) };
/// The skew axes they turn about.
const AXES = [_]Vec3{ .{ 1, 2, 3 }, .{ -2, 1, 0.5 } };
/// Where the whole chain is moved to: in place, and far out (each coordinate's rounding
/// 3.7e-11 there).
const PLACES = [_]Vec3{ .{ 0, 0, 0 }, .{ 2.5e5, -1.5e5, 7e4 } };
/// The chain's solids before their turns: a box, a box across it, and the hull of points
/// about their corner.
const FIRST = [2]Vec3{ .{ 0, 0, 0 }, .{ 4, 3, 2 } };
const SECOND = [2]Vec3{ .{ 1.5, -1, 0.5 }, .{ 3, 5, 1.5 } };
const HULL = [_]Vec3{ .{ 3, 2, 1 }, .{ 5, 2.5, 1.2 }, .{ 3.5, 4, 0.8 }, .{ 4.2, 3.1, 3 }, .{ 3.9, 1.7, -0.4 }, .{ 5.1, 4.2, 2.6 } };
/// The middle the turns are about.
const MIDDLE: Vec3 = .{ 2, 1.5, 1 };
/// The chains' operations: the second solid's, then the hull's.
const OPS = [_][2]pipeline.Op{ .{ .@"union", .difference }, .{ .difference, .@"union" }, .{ .intersection, .@"union" }, .{ .@"union", .intersection } };

/// How a chain ended: its result's hash, or the code a step refused with.
const Ended = union(enum) { hash: u64, refused: diagnostics.Code };

/// The chain at `zone`, turned `turn` about `axis`, moved to `place`, its operations `ops`.
fn chain(zone: f64, turn: f64, axis: Vec3, place: Vec3, ops: [2]pipeline.Op) !Ended {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const t = Tolerance.fromZone(zone);
    const out = Affine.translate(place);
    const turned = out.compose(&Affine.rotateAbout(MIDDLE, vec.normalized(axis).?, turn));
    var first_shape = try helpers.boxAt(t, FIRST[0], FIRST[1]);
    defer first_shape.deinit();
    var first = try transform.transform(talloc.allocator(), &first_shape, &out, .{}, &diag);
    defer first.deinit();
    var second_shape = try helpers.boxAt(t, SECOND[0], SECOND[1]);
    defer second_shape.deinit();
    var second = try transform.transform(talloc.allocator(), &second_shape, &turned, .{}, &diag);
    defer second.deinit();
    var hull_shape = try hull_mod.hull(talloc.allocator(), t, &HULL, &diag);
    defer hull_shape.deinit();
    var hull = try transform.transform(talloc.allocator(), &hull_shape, &turned.compose(&Affine.rotateAbout(MIDDLE, vec.Z3, turn)), .{}, &diag);
    defer hull.deinit();
    var current = try first.clone(talloc.allocator());
    defer current.deinit();
    for ([_]*const Body{ &second, &hull }, ops) |other, op| {
        var next = pipeline.boolean(talloc.allocator(), &current, other, op, .{}, &diag, null) catch |err| {
            if (err == error.OutOfMemory) return err;
            return .{ .refused = if (diag.first()) |f| f.code else .unclassified };
        };
        defer next.deinit();
        std.mem.swap(Body, &current, &next);
    }
    return .{ .hash = try body_json.hash(talloc.allocator(), &current) };
}

test "fingerprint: a fixed sample of chains, turned by rounding angles about skew axes, near and far, ends alike run twice, its hashes printed for the nightly to compare across platforms" {
    talloc.begin();
    defer talloc.end();
    var made: usize = 0;
    for (ZONES) |zone| for (TURNS) |turn| for (AXES, 0..) |axis, ai| for (PLACES, 0..) |place, pi| for (OPS) |ops| {
        const ended = try chain(zone, turn, axis, place, ops);
        errdefer std.debug.print("zone {e}, turned {d} about axis {d}, place {d}, {t} then {t}: {any}\n", .{ zone, turn, ai, pi, ops[0], ops[1], ended });
        try testing.expectEqualDeep(ended, try chain(zone, turn, axis, place, ops));
        if (ended == .hash) made += 1;
        if (!PRINT) continue;
        switch (ended) {
            .hash => |h| std.debug.print("fingerprint zone {e} turn {d} axis {d} place {d} {t} {t}: {x:0>16}\n", .{ zone, turn, ai, pi, ops[0], ops[1], h }),
            .refused => |code| std.debug.print("fingerprint zone {e} turn {d} axis {d} place {d} {t} {t}: refused {t}\n", .{ zone, turn, ai, pi, ops[0], ops[1], code }),
        }
    };
    // Most chains are made: a sample of refusals would fingerprint little
    try testing.expect(made * 4 >= ZONES.len * TURNS.len * AXES.len * PLACES.len * OPS.len * 3);
}
