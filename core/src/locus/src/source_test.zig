//! The rules every source file under src/ follows, checked by reading the files (so they
//! run natively, not under WebAssembly): the layers and what each may import (the layout
//! table of docs/architecture.md §4), the float mode and no fused multiply-add where
//! topology is decided (§6), and no host services (file system, threads, process, printing:
//! §4's targets). Tests and test helpers may import anything; root.zig is the top and
//! has no rule.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const producers_test = @import("producers_test.zig");
const geometry_types = @import("geometry/types.zig");

/// What the files under `path` (relative to src/; a directory ends in `/`) may import besides
/// std, builtin, the build's named modules and BASE: paths under these prefixes. A file
/// follows the rule with the longest `path` it is under.
const Rule = struct { path: []const u8, may_import: []const []const u8 };

/// What every layer may import: the leaves nothing depends on.
const BASE = [_][]const u8{ "math/", "tolerance.zig", "diagnostics.zig", "parallel.zig", "work.zig" };
/// The operations, one layer: each may use the others.
const OPERATIONS = [_][]const u8{ "sketch/", "construct/", "intersect/", "measure/", "query/", "mesh/" };
const MODEL = [_][]const u8{ "topology/", "spatial/", "geometry/" };

const RULES = [_]Rule{
    .{ .path = "math/", .may_import = &.{} },
    .{ .path = "tolerance.zig", .may_import = &.{} },
    .{ .path = "diagnostics.zig", .may_import = &.{} },
    .{ .path = "parallel.zig", .may_import = &.{} },
    .{ .path = "work.zig", .may_import = &.{} },
    .{ .path = "geometry/", .may_import = &.{"geometry/"} },
    .{ .path = "topology/", .may_import = &.{ "topology/", "spatial/", "geometry/" } },
    .{ .path = "spatial/", .may_import = &.{ "spatial/", "geometry/" } },
    // An operation may import io/ for its trace (io/trace.zig); io imports no operation
    .{ .path = "sketch/", .may_import = &([_][]const u8{"io/"} ++ OPERATIONS ++ MODEL) },
    .{ .path = "construct/", .may_import = &([_][]const u8{"io/"} ++ OPERATIONS ++ MODEL) },
    .{ .path = "intersect/", .may_import = &([_][]const u8{"io/"} ++ OPERATIONS ++ MODEL) },
    .{ .path = "measure/", .may_import = &([_][]const u8{"io/"} ++ OPERATIONS ++ MODEL) },
    .{ .path = "query/", .may_import = &([_][]const u8{"io/"} ++ OPERATIONS ++ MODEL) },
    .{ .path = "mesh/", .may_import = &([_][]const u8{"io/"} ++ OPERATIONS ++ MODEL) },
    .{ .path = "io/", .may_import = &([_][]const u8{"io/"} ++ MODEL) },
    .{ .path = "boolean/", .may_import = &([_][]const u8{ "boolean/", "io/" } ++ OPERATIONS ++ MODEL) },
    .{ .path = "local/", .may_import = &([_][]const u8{ "local/", "io/" } ++ OPERATIONS ++ MODEL) },
};

/// The boolean's phases in their order (docs/architecture.md §7.4, boolean/pipeline.zig):
/// each may import only those before it, so the tables flow one way.
const BOOLEAN_PHASES = [_][]const u8{ "boolean/pave.zig", "boolean/imprint.zig", "boolean/classify.zig", "boolean/select.zig", "boolean/simplify.zig", "boolean/pipeline.zig" };

/// The directories where topology is decided: no `@mulAdd` there, so every platform rounds
/// each product and sum the same way (§6, determinism).
const NO_FMA = [_][]const u8{ "intersect/", "boolean/", "sketch/", "mesh/" };

/// What a library that runs in a browser, a CLI and another program's process never touches
/// (§4): the host's file system, threads, process and console. `std.Io` is the 0.17 file
/// and process interface; printing is the host's decision, Locus returns diagnostics.
const HOST_SERVICES = [_][]const u8{ "std.fs.", "std.Thread", "std.process", "std.posix", "std.Io.Dir", "std.Io.File", "std.debug.print", "std.log" };

/// Where a tolerance may be written as a number: tolerance.zig and diagnostics.zig define
/// them, geometry/canonical.zig the bands decisions are taken at, math/ holds numerical
/// constants of its own. Everywhere else a comparison goes through a body's `Tolerance`
/// (README rule 3) or canonical's bands, and an epsilon written as a number (`1e-9`,
/// `2.5E-7`, `0.001`) stands only as a named constant at the top of its file, before its
/// first function, with a doc comment saying what it is (research/brepkit-booleans.md,
/// idea 10: brepkit's 3,000 literals show how fast they spread once marchers arrive).
const EPSILON_FREE_EXEMPT = [_][]const u8{ "math/", "tolerance.zig", "diagnostics.zig", "geometry/canonical.zig" };

/// Where topology is decided against the tolerance: the boolean, the intersectors, the
/// checker, the 2D kernel (the overlay's cuts, welds and order, the offset's corners). A
/// named epsilon there is a tolerance, which belongs to tolerance.zig or canonical's bands,
/// unless it decides no distance against the tolerance: those are listed in
/// `NAMED_EPSILONS`, each with why.
const DECIDING = [_][]const u8{ "boolean/", "intersect/", "topology/check.zig", "sketch/" };

/// The named epsilons of `DECIDING`'s files and why each is no tolerance.
const NAMED_EPSILONS = [_]struct { path: []const u8, name: []const u8, reason: []const u8 }{
    .{ .path = "sketch/offset.zig", .name = "PARALLEL", .reason = "a guard of `linesMeet`'s denominator (the cross of two unit directions), under which a square cap's side has no meeting point with its offset line and the cap ends at the offset's end; whether a cap's end moves is decided by its distance against the zone (`Band.decide`), and a miter's tip is `miterPoint`'s, no crossing" },
    .{ .path = "sketch/overlay.zig", .name = "SPAN_SLACK", .reason = "how far past an arc's end, in angle, an extreme of its circle still widens the broad phase's box (`boxOf`): a box only adds candidate pairs, each then decided exactly (`cutPair`), and the slack covers the rounding of the span's angles, so an extreme at an end is never left out" },
};

/// The kinds a switch decides geometry by: a switch over one of them names each kind in an
/// arm of its own, so a kind added (M5's, M6's) is a compile error at every site that must
/// decide it, never handled as another kind by a default arm (vcad's tessellator flattened
/// its curved faces through one; research/vcad-foundations.md, item 4).
const KIND_ENUMS = .{ geometry_types.CurveKind, geometry_types.SurfaceKind, geometry_types.PCurveKind };

/// The switches over a kind that keep an `else` arm, by file and the switch's subject as
/// written, each with why. An arm that refuses every kind it was not written for
/// (`not_implemented`) decides a new kind rightly too.
const ELSE_ARMS = [_]struct { path: []const u8, subject: []const u8, reason: []const u8 }{
    .{ .path = "intersect/planar_faces.zig", .subject = "body.geometry.curve(e.curve)", .reason = "`addFace`: the overlay takes lines and arcs; any other edge of a planar face is refused (not_implemented, M5)" },
    .{ .path = "sketch/boolean.zig", .subject = "sheet.geometry.curve(e.curve)", .reason = "`inputEdge`: a sketch's edges are lines and arcs; any other is refused (not_implemented)" },
};

/// The kept guards (Leo, 2026-12-09; 2026-12-22, find ky): `canonical.sameLine`'s key and
/// `canonical.samePlane`'s origin, angle and key, which no construction puts at their band
/// alone since the interner's set calls, a partial turn's caps among them
/// (geometry/canonical.zig says why at each), kept as plain D27 comparisons for a caller
/// to come and held by cases of their own (geometry/canonical_test.zig): the functions
/// that ask them, found by their calls through `canonical.`, the name every file imports
/// it by.
const GUARDED = [_][]const u8{ "sameLine", "samePlane" };
/// Every call of a `GUARDED` function outside canonical.zig and the tests, one entry each,
/// with why it puts the kept guard at its band alone nowhere. A new call is listed once a
/// band case (boolean/band_test.zig, as "a plane whose key alone…") reaches the guard from
/// it, or once it is shown never to reach it alone.
const GUARD_CALLERS = [_]struct { path: []const u8, callee: []const u8, reason: []const u8 }{
    .{ .path = "spatial/intern.zig", .callee = "sameLine", .reason = "`Interner.line`, a line asked one at a time: the primitives' (none near another) and the hull's edges, never parallel within the zone of a kept line; what a construction knows together goes through `lineSet`, linked by `holdsPiece`, which has no key" },
    .{ .path = "spatial/intern.zig", .callee = "samePlane", .reason = "`Interner.plane`, a plane asked one at a time: an extrusion's cap, a primitive's face, a box's face with its corners, each parallel to a kept plane exactly by its construction (its origin's height the keys' distance, the angle 0) or apart from it by the angle; faces asking with corners (a polyhedron's, a hull's, an extrusion's sides, a partial turn's caps since find ky's review) go through `planeSet`, linked by `planeHolds` and the angle" },
    .{ .path = "construct/hull.zig", .callee = "sameLine", .reason = "`straightThrough`: a point against its neighbours' line, the key measured from the neighbour both lines pass through" },
};

/// The standard library's inverse trigonometry goes through math/trig.zig, whose barrier
/// keeps the wasm32 backend from a constant it cannot select (the file says how).
const TRIG_THROUGH_BARRIER = [_][]const u8{ "std.math.atan2(", "std.math.atan(" };
const TRIG_BARRIER = "math/trig.zig";

/// Test helpers that aren't named `*_test.zig`: like tests, they may import anything.
const TEST_HELPERS = [_][]const u8{
    // The malformed corpus's list, the files embedded (checker tests and fuzz seeds)
    "fixtures/malformed.zig",
    // The tests' boolean results written as STEP with `-Dstep-corpus` (only tests import it)
    "boolean/step_corpus.zig",
    // The test families' allocator without stack traces (only tests import it)
    "test_alloc.zig",
    // The test families' moves (only tests import it)
    "test_moves.zig",
    // A body renumbered, its entities in a shuffled order (only tests import it)
    "test_renumber.zig",
    // A 2D operation's inputs reordered, given in a shuffled order (only tests import it)
    "test_reorder.zig",
    // Bodies with free-form geometry built by hand for tests (only tests import it)
    "construct/test_bodies.zig",
    // The checks and measures the test files share (only tests import it)
    "test_helpers.zig",
    // Distances and centroids in f128, the owners' judge (only tests import it)
    "test_exact.zig",
};

const MAX_SOURCE = 1 << 22;

/// This file names what the rules forbid.
const SELF = "source_test.zig";

/// Where the long string literals a finding is told by are: the codes' descriptions.
const DESCRIPTIONS = "diagnostics.zig";

fn phaseOf(path: []const u8) ?usize {
    for (BOOLEAN_PHASES, 0..) |phase, i| if (std.mem.eql(u8, path, phase)) return i;
    return null;
}

fn ruleFor(path: []const u8) ?Rule {
    var found: ?Rule = null;
    for (RULES) |rule| {
        if (!std.mem.startsWith(u8, path, rule.path)) continue;
        if (found == null or rule.path.len > found.?.path.len) found = rule;
    }
    return found;
}

fn isTest(path: []const u8) bool {
    if (std.mem.endsWith(u8, path, "_test.zig")) return true;
    for (TEST_HELPERS) |h| if (std.mem.eql(u8, path, h)) return true;
    return false;
}

/// `import` (a path relative to the file at `path`, both under src/) as a path under src/,
/// in `buf`; null when it leaves src/.
fn resolve(buf: []u8, path: []const u8, import: []const u8) ?[]const u8 {
    var parts: [32][]const u8 = undefined;
    var len: usize = 0;
    var dirs = std.mem.splitScalar(u8, std.fs.path.dirnamePosix(path) orelse "", '/');
    while (dirs.next()) |dir| {
        if (dir.len == 0) continue;
        parts[len] = dir;
        len += 1;
    }
    var steps = std.mem.splitScalar(u8, import, '/');
    while (steps.next()) |step| {
        if (std.mem.eql(u8, step, ".")) continue;
        if (std.mem.eql(u8, step, "..")) {
            if (len == 0) return null;
            len -= 1;
            continue;
        }
        parts[len] = step;
        len += 1;
    }
    var w: std.Io.Writer = .fixed(buf);
    for (parts[0..len], 0..) |part, i| {
        if (i > 0) w.writeByte('/') catch return null;
        w.writeAll(part) catch return null;
    }
    return w.buffered();
}

/// Every `.zig` file under src/ with its source, through `visit(path, source)`.
fn walkSources(visit: *const fn (path: []const u8, source: []const u8) anyerror!void) !void {
    var dir = try std.Io.Dir.cwd().openDir(testing.io, @import("test_paths").locus_dir ++ "/src", .{ .iterate = true });
    defer dir.close(testing.io);
    var walker = try dir.walk(testing.allocator);
    defer walker.deinit();
    while (try walker.next(testing.io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.path, ".zig")) continue;
        // As the rules name it: Windows walks `legacy\math.zig`
        const path = try testing.allocator.dupe(u8, entry.path);
        defer testing.allocator.free(path);
        std.mem.replaceScalar(u8, path, '\\', '/');
        const source = try dir.readFileAlloc(testing.io, entry.path, testing.allocator, .limited(MAX_SOURCE));
        defer testing.allocator.free(source);
        try visit(path, source);
    }
}

var violations: usize = 0;

fn checkLayers(path: []const u8, source: []const u8) !void {
    if (isTest(path)) return;
    const rule = ruleFor(path) orelse {
        // The top (root.zig, and check.zig over it) has no rule; anything else outside one
        // is a new file the layout doesn't know
        if (std.mem.eql(u8, path, "root.zig") or std.mem.eql(u8, path, "check.zig") or std.mem.eql(u8, path, SELF)) return;
        std.debug.print("src/{s} is outside every layer of the layout\n", .{path});
        violations += 1;
        return;
    };
    const open = "@import(\"";
    var at: usize = 0;
    while (std.mem.findPos(u8, source, at, open)) |start| {
        const name_start = start + open.len;
        const name_end = std.mem.findScalarPos(u8, source, name_start, '"') orelse break;
        at = name_end;
        const import = source[name_start..name_end];
        if (!std.mem.endsWith(u8, import, ".zig")) continue; // std, builtin, named modules
        var buf: [256]u8 = undefined;
        const target = resolve(&buf, path, import) orelse {
            std.debug.print("src/{s} imports \"{s}\", outside src/\n", .{ path, import });
            violations += 1;
            continue;
        };
        var allowed = false;
        for (rule.may_import) |prefix| allowed = allowed or std.mem.startsWith(u8, target, prefix);
        for (BASE) |prefix| allowed = allowed or std.mem.startsWith(u8, target, prefix);
        if (!allowed) {
            std.debug.print("src/{s} imports src/{s}, which the {s} layer may not\n", .{ path, target, rule.path });
            violations += 1;
        }
        if (phaseOf(path)) |from| if (phaseOf(target)) |to| if (to >= from) {
            std.debug.print("src/{s} imports src/{s}, a phase of the boolean after it\n", .{ path, target });
            violations += 1;
        };
    }
}

test "Layers: every file under src/ imports only what the layout lets its layer" {
    if (builtin.cpu.arch == .wasm32) return error.SkipZigTest;
    violations = 0;
    try walkSources(checkLayers);
    try testing.expectEqual(@as(usize, 0), violations);
}

fn checkFloat(path: []const u8, source: []const u8) !void {
    if (std.mem.eql(u8, path, SELF)) return;
    // Strict is Zig's default and the only mode Locus runs in: nothing loosens it
    if (std.mem.find(u8, source, "@setFloatMode(.optimized)") != null) {
        std.debug.print("src/{s} sets the optimized float mode\n", .{path});
        violations += 1;
    }
    for (NO_FMA) |dir| {
        if (!std.mem.startsWith(u8, path, dir)) continue;
        if (std.mem.find(u8, source, "@mulAdd") != null) {
            std.debug.print("src/{s} uses @mulAdd, which decides topology differently per platform\n", .{path});
            violations += 1;
        }
    }
}

test "Floats: no file loosens the strict float mode, and none that decides topology fuses a multiply-add" {
    if (builtin.cpu.arch == .wasm32) return error.SkipZigTest;
    violations = 0;
    try walkSources(checkFloat);
    try testing.expectEqual(@as(usize, 0), violations);
}

fn checkTrig(path: []const u8, source: []const u8) !void {
    if (isTest(path) or std.mem.eql(u8, path, SELF) or std.mem.eql(u8, path, TRIG_BARRIER)) return;
    for (TRIG_THROUGH_BARRIER) |call| {
        if (std.mem.find(u8, source, call) != null) {
            std.debug.print("src/{s} calls {s}: use math/trig.zig's, which the wasm32 backend compiles\n", .{ path, call });
            violations += 1;
        }
    }
}

test "Trigonometry: no file but math/trig.zig calls the standard library's atan or atan2" {
    if (builtin.cpu.arch == .wasm32) return error.SkipZigTest;
    violations = 0;
    try walkSources(checkTrig);
    try testing.expectEqual(@as(usize, 0), violations);
}

/// Every string literal of a file but diagnostics.zig (whose descriptions
/// `MAX_FINDING_BYTES` takes the longest of) at most `MAX_LABEL_BYTES`: a finding's label is
/// one of them, and a host's buffer for a finding is that long and no longer.
fn checkLiterals(path: []const u8, source: []const u8) !void {
    if (isTest(path) or std.mem.eql(u8, path, SELF) or std.mem.eql(u8, path, DESCRIPTIONS)) return;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var number: usize = 0;
    while (lines.next()) |line| {
        number += 1;
        var i: usize = 0;
        while (i < line.len) : (i += 1) {
            if (line[i] == '/' and i + 1 < line.len and line[i + 1] == '/') break;
            if (line[i] != '"') continue;
            // The literal's bytes, an escape counted as one
            var bytes: usize = 0;
            i += 1;
            while (i < line.len and line[i] != '"') : (i += 1) {
                if (line[i] == '\\') i += 1;
                bytes += 1;
            }
            if (bytes > @import("diagnostics.zig").MAX_LABEL_BYTES) {
                std.debug.print("src/{s}:{d}: a string literal of {d} bytes, past MAX_LABEL_BYTES: a finding's label is cut where a host keeps it\n", .{ path, number, bytes });
                violations += 1;
            }
        }
    }
}

test "Labels: no string literal but a code's description is longer than a finding's label may be" {
    if (builtin.cpu.arch == .wasm32) return error.SkipZigTest;
    violations = 0;
    try walkSources(checkLiterals);
    try testing.expectEqual(@as(usize, 0), violations);
}

fn checkHostServices(path: []const u8, source: []const u8) !void {
    if (isTest(path) or std.mem.eql(u8, path, SELF)) return;
    for (HOST_SERVICES) |service| {
        if (std.mem.find(u8, source, service) != null) {
            std.debug.print("src/{s} uses {s}: Locus touches no file system, thread, process or console\n", .{ path, service });
            violations += 1;
        }
    }
}

/// What a file's named epsilons met so far are (`NAMED_EPSILONS` seen), for the stale
/// entries' check.
var named_seen: [NAMED_EPSILONS.len]bool = undefined;

fn checkEpsilons(path: []const u8, source: []const u8) !void {
    if (isTest(path) or std.mem.eql(u8, path, SELF)) return;
    for (EPSILON_FREE_EXEMPT) |prefix| if (std.mem.startsWith(u8, path, prefix)) return;
    const deciding = for (DECIDING) |prefix| {
        if (std.mem.startsWith(u8, path, prefix)) break true;
    } else false;
    // Comments' and strings' contents blanked, so a number in prose or a label is no literal
    const code = try blanked(testing.allocator, source);
    defer testing.allocator.free(code);
    var lines = std.mem.splitScalar(u8, code, '\n');
    var originals = std.mem.splitScalar(u8, source, '\n');
    var number: usize = 1;
    var past_functions = false;
    // The top-level constant a line belongs to (its declaration may run over lines), with
    // whether it may hold an epsilon: before the first function, with a doc comment
    var constant: ?struct { name: []const u8, documented: bool, early: bool } = null;
    var depth: isize = 0;
    var doc_above = false;
    while (lines.next()) |line| : (number += 1) {
        const original = originals.next().?;
        const trimmed = std.mem.trimStart(u8, line, " ");
        const was_doc = doc_above;
        doc_above = std.mem.startsWith(u8, std.mem.trimStart(u8, original, " "), "///");
        if (std.mem.startsWith(u8, trimmed, "fn ") or std.mem.startsWith(u8, trimmed, "pub fn ") or std.mem.startsWith(u8, trimmed, "inline fn ") or std.mem.startsWith(u8, trimmed, "pub inline fn ") or std.mem.startsWith(u8, trimmed, "export fn ")) past_functions = true;
        if (depth == 0 and constant == null) {
            const decl: ?[]const u8 = if (std.mem.startsWith(u8, line, "const ")) line["const ".len..] else if (std.mem.startsWith(u8, line, "pub const ")) line["pub const ".len..] else null;
            if (decl) |rest| {
                var name_end: usize = 0;
                while (name_end < rest.len and isIdent(rest[name_end])) name_end += 1;
                const value = std.mem.trim(u8, rest[(std.mem.findScalar(u8, rest, '=') orelse rest.len - 1) + 1 ..], " ");
                const container = for ([_][]const u8{ "struct", "enum", "union", "opaque", "error{", "packed ", "extern ", "@import(" }) |kind| {
                    if (std.mem.startsWith(u8, value, kind)) break true;
                } else false;
                if (!container) constant = .{ .name = rest[0..name_end], .documented = was_doc, .early = !past_functions };
            }
        }
        for (line) |c| switch (c) {
            '{', '(', '[' => depth += 1,
            '}', ')', ']' => depth -= 1,
            else => {},
        };
        if (epsilonLiteral(line)) |literal| {
            if (constant) |named| {
                if (!named.early) {
                    std.debug.print("src/{s}:{d} names an epsilon ({s}) below the file's first function: named constants stand at the top\n", .{ path, number, literal });
                    violations += 1;
                } else if (!named.documented) {
                    std.debug.print("src/{s}:{d} names an epsilon ({s}) with no doc comment saying what it is\n", .{ path, number, literal });
                    violations += 1;
                } else if (deciding) {
                    const listed = for (NAMED_EPSILONS, 0..) |entry, k| {
                        if (std.mem.eql(u8, entry.path, path) and std.mem.eql(u8, entry.name, named.name)) {
                            named_seen[k] = true;
                            break true;
                        }
                    } else false;
                    if (!listed) {
                        std.debug.print("src/{s}:{d} names an epsilon ({s} = {s}) where topology is decided: a tolerance belongs to tolerance.zig or canonical's bands; a constant that decides no distance goes in NAMED_EPSILONS with why\n", .{ path, number, named.name, literal });
                        violations += 1;
                    }
                }
            } else {
                std.debug.print("src/{s}:{d} writes an epsilon as a number ({s}): {s}\n", .{ path, number, literal, std.mem.trim(u8, original, " ") });
                violations += 1;
            }
        }
        if (constant != null and depth == 0 and std.mem.endsWith(u8, std.mem.trimEnd(u8, line, " "), ";")) constant = null;
    }
}

/// The first number of `line` that reads as an epsilon: one with a negative exponent
/// (`1e-5`, `2.5E-7`), or a fraction under a hundredth written out (`0.001`); null when
/// none does.
fn epsilonLiteral(line: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        if (!std.ascii.isDigit(line[i]) or (i > 0 and (isIdent(line[i - 1]) or line[i - 1] == '.'))) continue;
        const start = i;
        while (i < line.len and (std.ascii.isDigit(line[i]) or line[i] == '_')) i += 1;
        const whole = line[start..i];
        var fraction: []const u8 = "";
        if (i + 1 < line.len and line[i] == '.' and std.ascii.isDigit(line[i + 1])) {
            const f = i + 1;
            i = f;
            while (i < line.len and (std.ascii.isDigit(line[i]) or line[i] == '_')) i += 1;
            fraction = line[f..i];
        }
        var negative_exponent = false;
        if (i + 2 < line.len and (line[i] == 'e' or line[i] == 'E') and line[i + 1] == '-' and std.ascii.isDigit(line[i + 2])) {
            negative_exponent = true;
            i += 2;
            while (i < line.len and std.ascii.isDigit(line[i])) i += 1;
        }
        const small_fraction = std.mem.eql(u8, whole, "0") and std.mem.startsWith(u8, fraction, "00") and std.mem.trim(u8, fraction, "0_").len > 0;
        if (negative_exponent or small_fraction) return line[start..i];
        if (i > start) i -= 1;
    }
    return null;
}

test "Tolerances: no file but tolerance.zig, diagnostics.zig, geometry/canonical.zig and math/ writes an epsilon as a number, but as a named constant at its top" {
    if (builtin.cpu.arch == .wasm32) return error.SkipZigTest;
    violations = 0;
    @memset(&named_seen, false);
    try walkSources(checkEpsilons);
    for (NAMED_EPSILONS, named_seen) |entry, seen| if (!seen) {
        std.debug.print("NAMED_EPSILONS lists {s} in src/{s}, which names no epsilon there\n", .{ entry.name, entry.path });
        violations += 1;
    };
    try testing.expectEqual(@as(usize, 0), violations);
    try testing.expectEqualStrings("1e-5", epsilonLiteral("    if (d < 1e-5) return;").?);
    try testing.expectEqualStrings("2.5e-7", epsilonLiteral("x = 2.5e-7 * y").?);
    try testing.expectEqualStrings("1.0E-12", epsilonLiteral("if (a <= 1.0E-12 * b) {").?);
    try testing.expectEqualStrings("0.001", epsilonLiteral("const slack = width * 0.001;").?);
    try testing.expect(epsilonLiteral("const e = base - x;") == null);
    try testing.expect(epsilonLiteral("value * 1e5") == null);
    try testing.expect(epsilonLiteral("lerp(a, b, 0.5); x = 0.25 * 2.0;") == null);
    try testing.expect(epsilonLiteral("const z = v.e1 - 0.0;") == null);
    try testing.expect(epsilonLiteral("item_2e_3 = 1;") == null);
}

test "Hosts: no file touches the file system, threads, the process or the console" {
    if (builtin.cpu.arch == .wasm32) return error.SkipZigTest;
    violations = 0;
    try walkSources(checkHostServices);
    try testing.expectEqual(@as(usize, 0), violations);
}

test "Layers: the boolean's phases import only the phases before them" {
    try testing.expectEqual(@as(?usize, 0), phaseOf("boolean/pave.zig"));
    try testing.expectEqual(@as(?usize, 5), phaseOf("boolean/pipeline.zig"));
    try testing.expectEqual(@as(?usize, null), phaseOf("boolean/section.zig"));
}

test "Layers: an import is resolved against its file, and the longest rule wins" {
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("geometry/nurbs.zig", resolve(&buf, "topology/check.zig", "../geometry/nurbs.zig").?);
    try testing.expectEqualStrings("math/vec.zig", resolve(&buf, "tolerance.zig", "math/vec.zig").?);
    try testing.expectEqualStrings("boolean/pave.zig", resolve(&buf, "boolean/pipeline.zig", "./pave.zig").?);
    try testing.expect(resolve(&buf, "math/vec.zig", "../../core/x.zig") == null);
    try testing.expectEqualStrings("construct/", ruleFor("construct/primitives.zig").?.path);
    try testing.expectEqualStrings("io/", ruleFor("io/step_write.zig").?.path);
    try testing.expect(ruleFor("root.zig") == null);
}

// ---------------------------------------------------------------------------------------
// Producers: every public function that hands out a body returns through the closing rules

/// A closing step: what a producer's body passes before it is handed out (docs/
/// architecture.md §7.1, "one entry for every operation that makes a solid"): the
/// checker; the made solid's rules (`overlap.refuseMade`, the pinch test and `refuseNear`,
/// or `refuseNear` after the boolean's own pinch test); its gaps grown to where its edges
/// lie (`cover`); a sheet's rule (`sketch/overlap.check`).
const Closing = enum { checker, made_rules, cover, sheet_rule };
const Closings = std.EnumSet(Closing);

/// The functions that are a closing step, by file and name: reached by a call through the
/// file's import (`check.run(`) or within the file.
const CLOSING_STEPS = [_]struct { path: []const u8, name: []const u8, step: Closing }{
    .{ .path = "topology/check.zig", .name = "run", .step = .checker },
    .{ .path = "topology/check.zig", .name = "runFrom", .step = .checker },
    .{ .path = "query/overlap.zig", .name = "refuseMade", .step = .made_rules },
    .{ .path = "query/overlap.zig", .name = "refuseNear", .step = .made_rules },
    .{ .path = "topology/cover.zig", .name = "coverEdge", .step = .cover },
    .{ .path = "topology/cover.zig", .name = "coverBody", .step = .cover },
    .{ .path = "topology/cover.zig", .name = "coverLine", .step = .cover },
    .{ .path = "topology/cover.zig", .name = "carryLine", .step = .cover },
    .{ .path = "sketch/overlap.zig", .name = "check", .step = .sheet_rule },
};

/// What a made solid passes: the checker, the made solid's rules and its gaps covered.
const MADE: []const Closing = &.{ .checker, .made_rules, .cover };
/// What a body built from exact numbers passes: the checker (a box's, a sphere's and a torus's
/// features keep the minimum by it and their edges lie on their faces, so they take no made
/// solid's rules, as a cylinder and a cone do: architecture §7.1, `Builder.made`), and what a sheet the overlay made passes (its
/// edges meet only at its vertices by the overlay's construction, so the sheet rule, which
/// is that overlay asked again, is for sheets from outside the kernel).
const CHECKED: []const Closing = &.{.checker};

/// Every public function under src/ that hands out a body (`Body`, an array or slice of
/// them), with the closing steps it must reach, or none and the reason it hands out a body
/// without them. A new producer fails the test until it is listed here; one listed that
/// no longer exists fails it too.
const PRODUCERS = [_]struct { at: []const u8, must: []const Closing, reason: []const u8 = "" }{
    // The builders' finish: the closing step of every builder (check, then cover and the
    // made solid's rules when an operation made it of its input, `Builder.made`)
    .{ .at = "construct/primitives.zig:finish", .must = MADE },
    .{ .at = "construct/primitives.zig:finishWithVoids", .must = MADE },
    .{ .at = "construct/primitives.zig:box", .must = CHECKED },
    .{ .at = "construct/primitives.zig:cylinder", .must = MADE },
    .{ .at = "construct/primitives.zig:sphere", .must = CHECKED },
    .{ .at = "construct/primitives.zig:cone", .must = MADE },
    .{ .at = "construct/primitives.zig:torus", .must = CHECKED },
    .{ .at = "construct/primitives.zig:polygon", .must = CHECKED },
    .{ .at = "construct/primitives.zig:square", .must = CHECKED },
    .{ .at = "construct/primitives.zig:circle", .must = CHECKED },
    .{ .at = "construct/primitives.zig:polygonsEvenOdd", .must = CHECKED },
    .{ .at = "construct/primitives.zig:outlines", .must = CHECKED },
    .{ .at = "construct/primitives.zig:polyhedron", .must = MADE },
    .{ .at = "construct/hull.zig:hull", .must = MADE },
    .{ .at = "construct/hull.zig:hullOf", .must = MADE },
    .{ .at = "construct/sweep.zig:extrude", .must = MADE },
    .{ .at = "construct/sweep.zig:revolve", .must = MADE },
    .{ .at = "construct/transform.zig:transform", .must = MADE },
    .{ .at = "boolean/pipeline.zig:boolean", .must = MADE },
    .{ .at = "boolean/pipeline.zig:chain", .must = MADE },
    .{ .at = "boolean/trim.zig:trimByPlane", .must = MADE },
    .{ .at = "boolean/trim.zig:splitByPlane", .must = MADE },
    .{ .at = "boolean/section.zig:slice", .must = CHECKED },
    .{ .at = "sketch/boolean.zig:boolean", .must = CHECKED },
    .{ .at = "sketch/boolean.zig:evenOdd", .must = CHECKED },
    .{ .at = "sketch/boolean.zig:evenOddEdges", .must = CHECKED },
    .{ .at = "sketch/boolean.zig:build", .must = CHECKED },
    .{ .at = "sketch/hull.zig:hull", .must = CHECKED },
    .{ .at = "sketch/offset.zig:offset", .must = CHECKED },
    .{ .at = "construct/decompose.zig:decompose", .must = &.{}, .reason = "each part is whole solids of its input, its shells kept as they are: as valid as the input" },
    .{ .at = "topology/extract.zig:of", .must = &.{}, .reason = "whole shells of a body as they are: as valid as it, for a caller that takes whole solids" },
    .{ .at = "io/body_json.zig:load", .must = &.{}, .reason = "a reader: the body as written, which its caller grades as any body from outside the kernel (an operation checks its operands, `pipeline.validAt`)" },
    .{ .at = "topology/body.zig:init", .must = &.{}, .reason = "an empty body to build in" },
    .{ .at = "topology/body.zig:empty", .must = &.{}, .reason = "the empty body" },
    .{ .at = "topology/body.zig:clone", .must = &.{}, .reason = "a copy of a body, as valid as it" },
    .{ .at = "topology/beside.zig:place", .must = &.{}, .reason = "copies of bodies side by side, as valid as they where they lie apart, which the chain that asks knows; an operand of its next boolean" },
};

/// Words a call's name is never: what precedes `(` in a statement.
const NOT_CALLS = [_][]const u8{ "if", "while", "for", "switch", "catch", "return", "fn", "struct", "union", "enum", "orelse", "and", "or", "try", "error", "comptime", "inline", "align", "callconv", "addrspace", "linksection", "opaque", "packed", "extern" };

/// The kernel's files, read once: each one's code with comments' and strings' contents
/// blanked (so a name in a comment is no call), and what each of its names imports.
const SourceFile = struct {
    path: []const u8,
    code: []const u8,
    imports: std.StringHashMapUnmanaged([]const u8) = .empty,
};

/// A function of a file: its name, its body (nested functions' included), whether it is
/// public and whether it hands out a body.
const Function = struct {
    file: usize,
    name: []const u8,
    body: []const u8,
    public: bool,
    hands_out: bool,
};

const Graph = struct {
    arena: std.heap.ArenaAllocator,
    files: std.ArrayList(SourceFile) = .empty,
    functions: std.ArrayList(Function) = .empty,
};

var graph: Graph = undefined;

fn isIdent(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

/// `source` with every comment's, string's and character's contents blanked, the same
/// length, so offsets agree.
fn blanked(allocator: std.mem.Allocator, source: []const u8) ![]u8 {
    const out = try allocator.dupe(u8, source);
    var i: usize = 0;
    while (i < out.len) {
        const c = out[i];
        const line_comment = c == '/' and i + 1 < out.len and out[i + 1] == '/';
        const line_string = c == '\\' and i + 1 < out.len and out[i + 1] == '\\';
        if (line_comment or line_string) {
            while (i < out.len and out[i] != '\n') : (i += 1) out[i] = ' ';
            continue;
        }
        if (c == '"' or c == '\'') {
            i += 1;
            while (i < out.len and out[i] != c and out[i] != '\n') : (i += 1) {
                if (out[i] == '\\' and i + 1 < out.len) {
                    out[i] = ' ';
                    i += 1;
                }
                out[i] = ' ';
            }
        }
        i += 1;
    }
    return out;
}

/// The index past the bracket closing the one at `open` (`(`, `{` or `[`), or null.
fn closing(code: []const u8, open: usize) ?usize {
    const o = code[open];
    const c: u8 = switch (o) {
        '(' => ')',
        '{' => '}',
        '[' => ']',
        else => return null,
    };
    var depth: usize = 0;
    var i = open;
    while (i < code.len) : (i += 1) {
        if (code[i] == o) depth += 1;
        if (code[i] == c) {
            depth -= 1;
            if (depth == 0) return i + 1;
        }
    }
    return null;
}

/// Whether a return type names a body by value (`Body`, `[2]Body`, `[]Body`,
/// `body_mod.Body`), not a pointer to one.
fn handsOutBody(ret: []const u8) bool {
    var at: usize = 0;
    while (std.mem.findPos(u8, ret, at, "Body")) |i| : (at = i + 4) {
        if (i + 4 < ret.len and isIdent(ret[i + 4])) continue;
        if (i > 0 and std.ascii.isAlphanumeric(ret[i - 1])) continue;
        var s = i;
        while (s > 0 and (isIdent(ret[s - 1]) or ret[s - 1] == '.')) s -= 1;
        while (s > 0 and ret[s - 1] == ' ') s -= 1;
        if (std.mem.endsWith(u8, ret[0..s], "const")) s -= "const".len;
        while (s > 0 and ret[s - 1] == ' ') s -= 1;
        if (s > 0 and ret[s - 1] == '*') continue;
        return true;
    }
    return false;
}

fn readFile(path: []const u8, source: []const u8) !void {
    if (isTest(path) or std.mem.eql(u8, path, SELF)) return;
    const allocator = graph.arena.allocator();
    const code = try blanked(allocator, source);
    var file: SourceFile = .{ .path = try allocator.dupe(u8, path), .code = code };
    // `const name = @import("x.zig")` (and `.Member` after it): `name` stands for x.zig
    var at: usize = 0;
    while (std.mem.findPos(u8, code, at, "@import(")) |i| {
        at = i + 8;
        const end = std.mem.findScalarPos(u8, source, at + 1, '"') orelse continue;
        const import = source[at + 1 .. end];
        if (!std.mem.endsWith(u8, import, ".zig")) continue;
        const line_start = if (std.mem.findScalarLast(u8, code[0..i], '\n')) |n| n + 1 else 0;
        const line = code[line_start..i];
        const decl = std.mem.find(u8, line, "const ") orelse continue;
        var name_end = decl + 6;
        while (name_end < line.len and isIdent(line[name_end])) name_end += 1;
        var buf: [256]u8 = undefined;
        const target = resolve(&buf, path, import) orelse continue;
        try file.imports.put(allocator, line[decl + 6 .. name_end], try allocator.dupe(u8, target));
    }
    const index = graph.files.items.len;
    try graph.files.append(allocator, file);
    // Every `fn name(…) … { … }`
    at = 0;
    while (std.mem.findPos(u8, code, at, "fn ")) |i| {
        at = i + 3;
        if (i > 0 and isIdent(code[i - 1])) continue;
        var name_end = at;
        while (name_end < code.len and isIdent(code[name_end])) name_end += 1;
        if (name_end == at or name_end >= code.len or code[name_end] != '(') continue;
        const params_end = closing(code, name_end) orelse continue;
        // The body's brace: past the return type (an inline error set's braces skipped)
        var j = params_end;
        const body_start: ?usize = while (j < code.len) : (j += 1) {
            if (code[j] == ';') break null;
            if (code[j] != '{') continue;
            if (std.mem.endsWith(u8, std.mem.trimEnd(u8, code[params_end..j], " "), "error")) {
                j = (closing(code, j) orelse break null) - 1;
                continue;
            }
            break j;
        } else null;
        const open = body_start orelse continue;
        const body_end = closing(code, open) orelse continue;
        const line_start = if (std.mem.findScalarLast(u8, code[0..i], '\n')) |n| n + 1 else 0;
        try graph.functions.append(allocator, .{
            .file = index,
            .name = code[at..name_end],
            .body = code[open..body_end],
            .public = std.mem.find(u8, code[line_start..i], "pub ") != null,
            .hands_out = handsOutBody(code[params_end..open]),
        });
    }
}

/// The functions a call to `name` in file `file` may reach: through an import's name
/// (`qualified`), the file's own, or (a method of a value, `x.name(`) the file's own and
/// the public ones of the files it imports.
fn callees(file: usize, receiver: ?[]const u8, name: []const u8, out: *std.ArrayList(usize), qualified: *bool) !void {
    const allocator = graph.arena.allocator();
    const f = graph.files.items[file];
    qualified.* = true;
    const target: ?[]const u8 = if (receiver) |r| f.imports.get(r) else f.path;
    if (target) |path| {
        for (graph.functions.items, 0..) |g, k| {
            if (std.mem.eql(u8, g.name, name) and std.mem.eql(u8, graph.files.items[g.file].path, path)) try out.append(allocator, k);
        }
        return;
    }
    qualified.* = false;
    for (graph.functions.items, 0..) |g, k| {
        if (!std.mem.eql(u8, g.name, name)) continue;
        const path = graph.files.items[g.file].path;
        if (g.file == file) {
            try out.append(allocator, k);
            continue;
        }
        if (!g.public) continue;
        var it = f.imports.valueIterator();
        while (it.next()) |imported| if (std.mem.eql(u8, imported.*, path)) {
            try out.append(allocator, k);
            break;
        };
    }
}

/// The closing steps function `start` reaches through its calls.
fn reached(start: usize) !Closings {
    const allocator = graph.arena.allocator();
    var steps: Closings = .empty;
    const seen = try allocator.alloc(bool, graph.functions.items.len);
    @memset(seen, false);
    var stack: std.ArrayList(usize) = .empty;
    try stack.append(allocator, start);
    seen[start] = true;
    var found: std.ArrayList(usize) = .empty;
    while (stack.pop()) |k| {
        const fun = graph.functions.items[k];
        const body = fun.body;
        var j: usize = 0;
        while (std.mem.findScalarPos(u8, body, j, '(')) |paren| {
            j = paren + 1;
            var s = paren;
            while (s > 0 and isIdent(body[s - 1])) s -= 1;
            const name = body[s..paren];
            if (name.len == 0 or (s > 0 and body[s - 1] == '@')) continue;
            if (std.ascii.isDigit(name[0])) continue;
            const keyword = for (NOT_CALLS) |w| {
                if (std.mem.eql(u8, w, name)) break true;
            } else false;
            if (keyword) continue;
            // The dotted chain before the name, its head an import's name or a value
            var receiver: ?[]const u8 = null;
            if (s > 0 and body[s - 1] == '.') {
                var h = s - 1;
                while (h > 0 and (isIdent(body[h - 1]) or body[h - 1] == '.')) h -= 1;
                var head_end = h;
                while (head_end < s and isIdent(body[head_end])) head_end += 1;
                receiver = body[h..head_end];
                if (receiver.?.len == 0) receiver = "";
            }
            found.clearRetainingCapacity();
            var qualified = false;
            try callees(fun.file, receiver, name, &found, &qualified);
            for (found.items) |c| {
                const callee = graph.functions.items[c];
                if (qualified) for (CLOSING_STEPS) |step| {
                    if (std.mem.eql(u8, step.name, callee.name) and std.mem.eql(u8, step.path, graph.files.items[callee.file].path)) steps.insert(step.step);
                };
                if (seen[c]) continue;
                seen[c] = true;
                try stack.append(allocator, c);
            }
        }
    }
    return steps;
}

test "Producers: every public function that hands out a body reaches the closing rules its kind takes, or is listed with the reason it needs none" {
    if (builtin.cpu.arch == .wasm32) return error.SkipZigTest;
    graph = .{ .arena = .init(testing.allocator) };
    defer graph.arena.deinit();
    try walkSources(readFile);
    var faults: usize = 0;
    for (graph.functions.items, 0..) |fun, k| {
        if (!fun.public or !fun.hands_out) continue;
        const path = graph.files.items[fun.file].path;
        const entry = for (PRODUCERS) |p| {
            const colon = std.mem.findScalar(u8, p.at, ':').?;
            if (std.mem.eql(u8, p.at[0..colon], path) and std.mem.eql(u8, p.at[colon + 1 ..], fun.name)) break p;
        } else {
            std.debug.print("src/{s}: {s} hands out a body and is in no list of PRODUCERS: list it with the closing steps it reaches\n", .{ path, fun.name });
            faults += 1;
            continue;
        };
        const steps = try reached(k);
        // The search tells a producer that closes from one that does not: a copy reaches
        // no closing step
        if (std.mem.eql(u8, entry.at, "topology/body.zig:clone")) try testing.expectEqual(@as(usize, 0), steps.count());
        for (entry.must) |step| if (!steps.contains(step)) {
            std.debug.print("src/{s}: {s} hands out a body without reaching the closing step {t}\n", .{ path, fun.name, step });
            faults += 1;
        };
        if (entry.must.len == 0 and entry.reason.len == 0) {
            std.debug.print("src/{s}: {s} is listed with no closing step and no reason\n", .{ path, fun.name });
            faults += 1;
        }
    }
    // No entry for a producer that is gone; each run by the behavioural test
    for (PRODUCERS) |p| {
        const exercised = for (producers_test.EXERCISED) |e| {
            if (std.mem.eql(u8, e, p.at)) break true;
        } else false;
        if (!exercised) {
            std.debug.print("PRODUCERS lists {s}, which producers_test.zig does not run (EXERCISED)\n", .{p.at});
            faults += 1;
        }
        const colon = std.mem.findScalar(u8, p.at, ':').?;
        const exists = for (graph.functions.items) |fun| {
            if (fun.public and fun.hands_out and std.mem.eql(u8, graph.files.items[fun.file].path, p.at[0..colon]) and std.mem.eql(u8, fun.name, p.at[colon + 1 ..])) break true;
        } else false;
        if (!exists) {
            std.debug.print("PRODUCERS lists {s}, which hands out no body\n", .{p.at});
            faults += 1;
        }
    }
    for (producers_test.EXERCISED) |e| {
        const listed = for (PRODUCERS) |p| {
            if (std.mem.eql(u8, e, p.at)) break true;
        } else false;
        if (!listed) {
            std.debug.print("producers_test.zig runs {s}, which PRODUCERS does not list\n", .{e});
            faults += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), faults);
    // A body by value or in an array, never a pointer to one
    try testing.expect(handsOutBody("Error!Body "));
    try testing.expect(handsOutBody("Error![2]Body "));
    try testing.expect(handsOutBody("Error![]body_mod.Body "));
    try testing.expect(!handsOutBody("Error!*Body "));
    try testing.expect(!handsOutBody("?*const body_mod.Body "));
    try testing.expect(!handsOutBody("Error!BodyIndex "));
}

// ---------------------------------------------------------------------------------------
// Kinds: no default arm decides a curve or surface kind

/// How many switches each `ELSE_ARMS` entry matched in the walk.
var else_arms_seen: [ELSE_ARMS.len]usize = undefined;

fn isKindName(name: []const u8) bool {
    inline for (KIND_ENUMS) |Kind| {
        for (std.meta.fieldNames(Kind)) |kind| if (std.mem.eql(u8, kind, name)) return true;
    }
    return false;
}

/// Whether the arms of a switch (its body between the braces, comments and strings
/// blanked) hold an `else` arm (not an `inline else`, which names each kind by its
/// payload's type) beside an arm that names a kind (`.line`, `.cylinder`, `.nurbs2`).
fn elseOverKind(arms: []const u8) bool {
    var has_else = false;
    var names_kind = false;
    var depth: usize = 0;
    var start: usize = 0;
    var arrow: ?usize = null;
    var i: usize = 0;
    while (i <= arms.len) : (i += 1) {
        const c: u8 = if (i < arms.len) arms[i] else ',';
        switch (c) {
            '{', '(', '[' => depth += 1,
            '}', ')', ']' => depth -|= 1,
            else => {},
        }
        if (depth != 0) continue;
        if (arrow == null and c == '=' and i + 1 < arms.len and arms[i + 1] == '>') arrow = i;
        if (c != ',') continue;
        const pattern = std.mem.trim(u8, arms[start .. arrow orelse i], " \t\r\n");
        if (std.mem.eql(u8, pattern, "else")) has_else = true;
        var k: usize = 0;
        while (k < pattern.len) : (k += 1) {
            if (pattern[k] != '.' or (k > 0 and (isIdent(pattern[k - 1]) or pattern[k - 1] == '.'))) continue;
            var end = k + 1;
            while (end < pattern.len and isIdent(pattern[end])) end += 1;
            if (isKindName(pattern[k + 1 .. end])) names_kind = true;
        }
        start = i + 1;
        arrow = null;
    }
    return has_else and names_kind;
}

fn checkElseArms(path: []const u8, source: []const u8) !void {
    if (std.mem.eql(u8, path, SELF)) return;
    const code = try blanked(testing.allocator, source);
    defer testing.allocator.free(code);
    var number: usize = 1;
    var counted: usize = 0;
    var at: usize = 0;
    while (std.mem.findPos(u8, code, at, "switch")) |i| {
        at = i + "switch".len;
        if (i > 0 and isIdent(code[i - 1])) continue;
        var open = at;
        while (open < code.len and code[open] == ' ') open += 1;
        if (open >= code.len or code[open] != '(') continue;
        const subject_end = closing(code, open) orelse continue;
        var brace = subject_end;
        while (brace < code.len and std.ascii.isWhitespace(code[brace])) brace += 1;
        if (brace >= code.len or code[brace] != '{') continue;
        const arms_end = closing(code, brace) orelse continue;
        if (!elseOverKind(code[brace + 1 .. arms_end - 1])) continue;
        const subject = std.mem.trim(u8, code[open + 1 .. subject_end - 1], " \t\r\n");
        const listed = for (ELSE_ARMS, 0..) |entry, k| {
            if (std.mem.eql(u8, entry.path, path) and std.mem.eql(u8, entry.subject, subject)) {
                else_arms_seen[k] += 1;
                break true;
            }
        } else false;
        if (!listed) {
            number += std.mem.count(u8, code[counted..i], "\n");
            counted = i;
            std.debug.print("src/{s}:{d} switches over a curve or surface kind ({s}) with an `else` arm: name each kind in an arm, or list a refusal in ELSE_ARMS with why\n", .{ path, number, subject });
            violations += 1;
        }
    }
}

test "Kinds: no switch over a curve, surface or pcurve kind has an `else` arm but those ELSE_ARMS lists" {
    if (builtin.cpu.arch == .wasm32) return error.SkipZigTest;
    violations = 0;
    @memset(&else_arms_seen, 0);
    try walkSources(checkElseArms);
    for (ELSE_ARMS, else_arms_seen) |entry, seen| if (seen != 1) {
        std.debug.print("ELSE_ARMS lists switch ({s}) in src/{s}, which {d} switches with an `else` arm over a kind match: one each\n", .{ entry.subject, entry.path, seen });
        violations += 1;
    };
    try testing.expectEqual(@as(usize, 0), violations);
    try testing.expect(elseOverKind("\n .line => |l| l,\n else => return null,\n"));
    try testing.expect(elseOverKind(" .plane, .cylinder => .{ .a = 1, .b = 2 }, else => {}, "));
    try testing.expect(elseOverKind(" .circle => if (a) b else c, else => unreachable "));
    try testing.expect(!elseOverKind(" .line => 1, .circle, .ellipse, .nurbs => 2, "));
    try testing.expect(!elseOverKind(" .line => 1, inline else => |x| x.y(), "));
    try testing.expect(!elseOverKind(" .none, .unbounded => continue, else => 3, "));
    try testing.expect(!elseOverKind(" .a => x.line, else => y.plane, "));
}

// ---------------------------------------------------------------------------------------
// Guards: the comparisons no construction reaches alone are asked only where listed

/// How many calls each `GUARD_CALLERS` entry matched in the walk.
var guard_callers_seen: [GUARD_CALLERS.len]usize = undefined;

/// The offset of the first call of `canonical.<callee>` in `code` (comments and strings
/// blanked) at or past `from`, the whole name on both sides; null when none is.
fn guardedCall(code: []const u8, from: usize, callee: []const u8) ?usize {
    var at = from;
    while (std.mem.findPos(u8, code, at, "canonical.")) |i| {
        at = i + "canonical.".len;
        if (i > 0 and (isIdent(code[i - 1]) or code[i - 1] == '.')) continue;
        if (!std.mem.startsWith(u8, code[at..], callee)) continue;
        const end = at + callee.len;
        if (end < code.len and isIdent(code[end])) continue;
        return i;
    }
    return null;
}

fn checkGuardCalls(path: []const u8, source: []const u8) !void {
    if (isTest(path) or std.mem.eql(u8, path, SELF) or std.mem.eql(u8, path, "geometry/canonical.zig")) return;
    const code = try blanked(testing.allocator, source);
    defer testing.allocator.free(code);
    for (GUARDED) |callee| {
        var at: usize = 0;
        while (guardedCall(code, at, callee)) |i| {
            at = i + 1;
            const listed = for (GUARD_CALLERS, 0..) |entry, k| {
                if (std.mem.eql(u8, entry.path, path) and std.mem.eql(u8, entry.callee, callee)) {
                    guard_callers_seen[k] += 1;
                    break true;
                }
            } else false;
            if (!listed) {
                const line = std.mem.count(u8, code[0..i], "\n") + 1;
                std.debug.print("src/{s}:{d} calls canonical.{s}, whose kept guards (sameLine's key, samePlane's origin, angle and key) no construction reaches alone: add a band case reaching it from this caller (boolean/band_test.zig), or show it cannot, and list the call in GUARD_CALLERS with why\n", .{ path, line, callee });
                violations += 1;
            }
        }
    }
}

test "Guards: every call of canonical's sameLine and samePlane is one GUARD_CALLERS lists with why it reaches the kept guard alone nowhere" {
    if (builtin.cpu.arch == .wasm32) return error.SkipZigTest;
    violations = 0;
    @memset(&guard_callers_seen, 0);
    try walkSources(checkGuardCalls);
    for (GUARD_CALLERS, guard_callers_seen) |entry, seen| if (seen != 1) {
        std.debug.print("GUARD_CALLERS lists a call of canonical.{s} in src/{s}, which calls it {d} times: one entry each\n", .{ entry.callee, entry.path, seen });
        violations += 1;
    };
    try testing.expectEqual(@as(usize, 0), violations);
    try testing.expectEqual(@as(?usize, 7), guardedCall("return canonical.sameLine(a, b);", 0, "sameLine"));
    try testing.expectEqual(@as(?usize, 13), guardedCall("const same = canonical.samePlane;", 0, "samePlane"));
    try testing.expect(guardedCall("self.samePlanes(diag); canonical.samePlanes(x)", 0, "samePlane") == null);
    try testing.expect(guardedCall("sameLine(body, a, b); simplify.sameLine(x)", 0, "sameLine") == null);
    try testing.expect(guardedCall("noncanonical.sameLine(x); p.canonical.sameLine(y)", 0, "sameLine") == null);
    try testing.expect(guardedCall("canonical.sameLine(x)", 1, "sameLine") == null);
}
