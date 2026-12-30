const std = @import("std");
const testing = std.testing;
const VM = @import("../vm/vm.zig").VM;
const InterpretResult = @import("../vm/vm.zig").InterpretResult;
const chunk = @import("../vm/chunk.zig");
const Document = @import("../frontend/document.zig").Document;
const Compiler = @import("../compiler/compiler.zig").Compiler;
const registry = @import("registry.zig");
const kernel = @import("../kernel/kernel.zig");
const limits = @import("../core/limits.zig");
const ErrorKind = @import("../vm/error_kind.zig").ErrorKind;
const engine_config = @import("../core/engine_config.zig");
const test_support = @import("../test_support.zig");
const MemoryVfs = @import("../vfs/memory.zig").MemoryVfs;
const geom = @import("../core/geometry_handle.zig");
const Signature = @import("signature.zig").Signature;

const print = std.fmt.comptimePrint;
const MAX_SEGS = limits.MAX_SEGMENTS;
const MAX_COUNT = limits.MAX_PATTERN_COUNT;

const MAX_MATERIALIZE = limits.MAX_RANGE_MATERIALIZE;

const initVm = test_support.initVm;
const runOn = test_support.runOn;
const rescued = test_support.rescued;
const ScriptCase = test_support.ScriptCase;
const expectScripts = test_support.expectScripts;
const expectRuns = test_support.expectRuns;

const TETRA_PTS = "[[0,0,0],[1,0,0],[0,1,0],[0,0,1]]";
const TETRA_FACES = "[[0,1,2],[0,3,1],[0,2,3],[1,3,2]]";

test "Stdlib: Formalized Solid and Sketch classes generate identical primitive instances" {
    const alloc = testing.allocator;

    // 1. Verify thin global alias 'cube()' and static method 'Solid.cube()'
    const src_3d =
        \\c1 = cube(10)
        \\c2 = Solid.cube(10)
        \\[c1, c2]
    ;
    var doc_3d = try Document.parse(alloc, src_3d);
    defer doc_3d.deinit();

    var vm_3d = try VM.init(alloc, testing.io);
    defer vm_3d.deinit();
    try registry.registerStandardLibrary(&vm_3d);

    var chunk_3d = chunk.Chunk.init();
    defer chunk_3d.free(alloc);

    var comp_3d = Compiler.forDocument(alloc, &doc_3d, &chunk_3d, &vm_3d);
    defer comp_3d.deinit();

    try comp_3d.compile(doc_3d.tree.root);
    try testing.expectEqual(vm_3d.interpret(&chunk_3d), .ok);

    try testing.expect(vm_3d.stack_top > 0);
    const arr_3d = vm_3d.stack[0].asArray();
    try testing.expectEqual(@as(usize, 2), arr_3d.items.items.len);
    try testing.expect(arr_3d.items.items[0].isGeometry());
    try testing.expect(arr_3d.items.items[1].isGeometry());

    // 2. Verify thin global alias 'square()' and static method 'Sketch.square()'
    const src_2d =
        \\s1 = square(10)
        \\s2 = Sketch.square(10)
        \\[s1, s2]
    ;
    var doc_2d = try Document.parse(alloc, src_2d);
    defer doc_2d.deinit();

    var vm_2d = try VM.init(alloc, testing.io);
    defer vm_2d.deinit();
    try registry.registerStandardLibrary(&vm_2d);

    var chunk_2d = chunk.Chunk.init();
    defer chunk_2d.free(alloc);

    var comp_2d = Compiler.forDocument(alloc, &doc_2d, &chunk_2d, &vm_2d);
    defer comp_2d.deinit();

    try comp_2d.compile(doc_2d.tree.root);
    try testing.expectEqual(vm_2d.interpret(&chunk_2d), .ok);

    const arr_2d = vm_2d.stack[0].asArray();
    try testing.expectEqual(@as(usize, 2), arr_2d.items.items.len);
    try testing.expect(arr_2d.items.items[0].isCrossSection());
    try testing.expect(arr_2d.items.items[1].isCrossSection());
}

test "Stdlib: Instance export methods allow fluent method chaining and return receiver" {
    const alloc = testing.allocator;
    const tmp_stl = "test_chain_export.stl";
    var mem_vfs = MemoryVfs.init(alloc); // the export lands in memory, not in the working directory
    defer mem_vfs.deinit();

    const src =
        \\c = Solid.cube(10).translate(5, 0, 0).export_stl("test_chain_export.stl")
        \\c
    ;
    var doc = try Document.parse(alloc, src);
    defer doc.deinit();

    var vm = try VM.init(alloc, testing.io);
    defer vm.deinit();
    try registry.registerStandardLibrary(&vm);
    vm.vfs = mem_vfs.vfs();

    var out_chunk = chunk.Chunk.init();
    defer out_chunk.free(alloc);

    var comp = Compiler.forDocument(alloc, &doc, &out_chunk, &vm);
    defer comp.deinit();

    try comp.compile(doc.tree.root);
    try testing.expectEqual(vm.interpret(&out_chunk), .ok);

    // Verify receiver geometry was returned for chaining
    try testing.expect(vm.stack_top > 0);
    try testing.expect(vm.stack[0].isGeometry());

    // Verify file export was executed
    const written = try mem_vfs.vfs().readFile(alloc, tmp_stl);
    defer alloc.free(written);
    try testing.expect(written.len > 84);
}

test "Stdlib: global union() processes arrays into batch DAG nodes" {
    const alloc = testing.allocator;
    const src =
        \\a = cube(10)
        \\b = cube(10).translate(10, 0, 0)
        \\c = cube(10).translate(20, 0, 0)
        \\res = union([a, b, c])
        \\[res]
    ;
    var doc = try Document.parse(alloc, src);
    defer doc.deinit();

    var vm = try VM.init(alloc, testing.io);
    defer vm.deinit();
    try registry.registerStandardLibrary(&vm);

    var chunk_out = chunk.Chunk.init();
    defer chunk_out.free(alloc);

    var comp = Compiler.forDocument(alloc, &doc, &chunk_out, &vm);
    defer comp.deinit();

    try comp.compile(doc.tree.root);
    try testing.expectEqual(vm.interpret(&chunk_out), .ok);

    try testing.expect(vm.stack_top > 0);
    const arr = vm.stack[0].asArray();
    const res_geom = arr.items.items[0].asGeometry();

    // Verify DAG node correctly bypassed binary trees and flattened to batch_union_op
    const root_node = vm.dag_builder.nodes.items[res_geom.dag_idx];
    try testing.expectEqual(.batch_union_op, root_node.tag);

    // 3 cubes of 10x10x10 side-by-side -> exactly 3000 volume
    const handle = try vm.ensureConcrete(arr.items.items[0]);
    const vol = kernel.volume(handle);
    try testing.expectApproxEqAbs(@as(f64, 3000.0), vol, 1e-5);
}

test "Stdlib: variadic instance booleans flatten arguments and balance trees" {
    const alloc = testing.allocator;
    // Base is 0..20.
    // cut1 overlaps the top-right quadrant (10..20) -> 1000 volume removed
    // cut2 is at -10..0 -> 0 volume removed
    const src =
        \\base = cube(20)
        \\cut1 = cube(10).translate(10, 10, 10)
        \\cut2 = cube(10).translate(-10, -10, -10)
        \\res = base.difference(cut1, [cut2])
        \\[res]
    ;
    var doc = try Document.parse(alloc, src);
    defer doc.deinit();

    var vm = try VM.init(alloc, testing.io);
    defer vm.deinit();
    try registry.registerStandardLibrary(&vm);

    var chunk_out = chunk.Chunk.init();
    defer chunk_out.free(alloc);

    var comp = Compiler.forDocument(alloc, &doc, &chunk_out, &vm);
    defer comp.deinit();

    try comp.compile(doc.tree.root);
    try testing.expectEqual(vm.interpret(&chunk_out), .ok);

    try testing.expect(vm.stack_top > 0);
    const arr = vm.stack[0].asArray();
    const res_geom = arr.items.items[0].asGeometry();

    // One difference: the base minus the union of the cutters
    const root_node = vm.dag_builder.nodes.items[res_geom.dag_idx];
    try testing.expectEqual(.difference_op, root_node.tag);
    const cutters = vm.dag_builder.nodes.items[vm.dag_builder.getBinaryPayload(root_node).right];
    try testing.expectEqual(.batch_union_op, cutters.tag);

    // 8000 base volume - 1000 removed = 7000 final volume
    const handle = try vm.ensureConcrete(arr.items.items[0]);
    const vol = kernel.volume(handle);
    try testing.expectApproxEqAbs(@as(f64, 7000.0), vol, 1e-5);
}

test "Stdlib: difference removes every cutter, overlapping ones included" {
    // The cutters went into a balanced tree, (a - b) - (c - d): where c and d overlapped,
    // c's share of d came back into the result.
    try expectScripts(&.{
        .{ .src = "r = cube(10).difference(cube(6), cube(6).translate(3, 0, 0)).volume", .expected = .{ .num = 1000 - 324 } },
        .{ .src = "r = cube(10).difference([cube(6), cube(6).translate(3, 0, 0), cube(6).translate(0, 3, 0)]).volume", .expected = .{ .num = 1000 - 432 } },
        .{ .src = "r = square(10).difference(square(6), square(6).translate(3, 0)).extrude(1).volume", .expected = .{ .num = 100 - 54 } },
    });
}

test "Stdlib: meshHull dynamically gathers direct arguments and arrays into batch hull" {
    const alloc = testing.allocator;
    const src =
        \\a = cube(10).translate(-50, 0, 0)
        \\b = cube(10).translate(50, 0, 0)
        \\c = cube(10).translate(0, 50, 0)
        \\res = a.hull([b], c)
        \\[res]
    ;
    var doc = try Document.parse(alloc, src);
    defer doc.deinit();

    var vm = try VM.init(alloc, testing.io);
    defer vm.deinit();
    try registry.registerStandardLibrary(&vm);

    var chunk_out = chunk.Chunk.init();
    defer chunk_out.free(alloc);

    var comp = Compiler.forDocument(alloc, &doc, &chunk_out, &vm);
    defer comp.deinit();

    try comp.compile(doc.tree.root);
    try testing.expectEqual(vm.interpret(&chunk_out), .ok);

    try testing.expect(vm.stack_top > 0);
    const arr = vm.stack[0].asArray();
    const res_geom = arr.items.items[0].asGeometry();

    // Verify it correctly routed to the $O(1)$ Manifold Batch Hull wrapper
    const root_node = vm.dag_builder.nodes.items[res_geom.dag_idx];
    try testing.expectEqual(.batch_hull_op, root_node.tag);
}

// Input validation: user-supplied numbers must be rejected with a clean runtime
// error before they reach @intFromFloat (UB in ReleaseFast) or a kernel.
// These scripts only build DAG nodes (geometry is evaluated lazily), so a runtime
// error can only come from argument validation, not from a kernel.
// `Number::INFINITY` is +inf and `Number::NAN` is NaN (the VM traps `0.0 / 0.0` itself).

/// The DAG node the script's last value is, with its tag and the operands a batch node unions.
fn resultNode(vm: *VM) struct { tag: @import("../vm/dag.zig").DAGTag, operands: usize } {
    const node = vm.dag_builder.nodes.items[vm.stack[0].asGeometry().dag_idx];
    return .{ .tag = node.tag, .operands = if (node.tag == .batch_union_op) vm.dag_builder.getBatchUnionPayload(node).len else 0 };
}

test "Patterns: repeat_linear and repeat_polar union their copies in one batch" {
    // Each used to chain N − 1 binary unions, which the kernel ran one after another.
    const cases = [_]struct { src: []const u8, count: usize }{
        .{ .src = "cube(1).repeat_linear(300, [2, 0, 0])", .count = 300 },
        .{ .src = "cube(1).translate(5, 0, 0).repeat_polar(12)", .count = 12 },
        .{ .src = "cube(1).translate(5, 0, 0).repeat_polar(5, angle: 90)", .count = 5 },
    };
    for (cases) |case| {
        var vm = try initVm();
        defer vm.deinit();
        try testing.expectEqual(.ok, try runOn(&vm, case.src));
        const node = resultNode(&vm);
        try testing.expectEqual(.batch_union_op, node.tag);
        try testing.expectEqual(case.count, node.operands);
    }
    // One copy is the shape itself.
    var vm = try initVm();
    defer vm.deinit();
    try testing.expectEqual(.ok, try runOn(&vm, "cube(1).repeat_linear(1, [2, 0, 0])"));
    try testing.expectEqual(.cube, resultNode(&vm).tag);
}

/// Each script fails with an uncaught error of one of `kinds`. (`expectRuns(.runtime_error)`
/// accepted any failure, a typo in the script included, since the muted VM showed nothing.)
fn expectAllRaise(kinds: []const ErrorKind, sources: []const []const u8) !void {
    for (sources) |src| {
        var vm = try initVm();
        defer vm.deinit();
        const message = blk: {
            const result = try runOn(&vm, src);
            errdefer std.debug.print("script: {s}\n", .{src});
            try testing.expectEqual(.runtime_error, result);
            break :blk vm.last_error orelse return error.NoErrorRecorded;
        };
        errdefer std.debug.print("script: {s}\nerror: {s}\n", .{ src, message });
        const kind_name = message[0 .. std.mem.findScalar(u8, message, ':') orelse message.len];
        var matched = false;
        for (kinds) |kind| matched = matched or std.mem.eql(u8, @tagName(kind), kind_name);
        try testing.expect(matched);
    }
}

test "Stdlib: integer kwargs reject NaN, inf and out-of-i32 values" {
    try expectAllRaise(&.{ .ValueError, .RangeError, .TypeError }, &.{
        "cylinder(r: 1, h: 1, segments: 1e12)",
        "cylinder(r: 1, h: 1, segments: Number::INFINITY)",
        "cylinder(r: 1, h: 1, segments: Number::NAN)",
        "square(10).extrude(5, slices: -1e12)",
        "square(10).helix(slices: Number::NAN)",
        "regular_polygon(sides: 1e12, r: 5)",
        "regular_polygon(Number::INFINITY, 5)",
    });
}

test "Stdlib: sides: nil is a keyword not given, so a regular polygon is the default hexagon" {
    // regular_polygon assumed a count and crashed on `sides: nil` (found by the
    // generated-program fuzz test); a circle given it stays round.
    try expectScripts(&.{
        .{ .src = "r = regular_polygon(sides: nil).bbox.x_size == regular_polygon.bbox.x_size", .expected = .{ .boolean = true } },
        .{ .src = "r = circle(r: 1, sides: nil).bbox.x_size == circle(r: 1).bbox.x_size", .expected = .{ .boolean = true } },
    });
}

test "Stdlib: tessellation counts are capped at MAX_SEGMENTS" {
    try expectAllRaise(&.{.ValueError}, &.{
        print("cylinder(r: 1, h: 1, segments: {d})", .{MAX_SEGS + 1}),
        print("circle(r: 1, segments: {d})", .{MAX_SEGS + 1}),
        print("torus(10, 2, segments: {d})", .{MAX_SEGS + 1}),
        print("regular_polygon({d}, 5)", .{MAX_SEGS + 1}),
        print("regular_polygon(sides: {d})", .{MAX_SEGS + 1}),
        print("square(10).extrude(5, slices: {d})", .{MAX_SEGS + 1}),
        print("square(10).helix(slices: {d})", .{MAX_SEGS + 1}),
    });
    try expectRuns(.ok, &.{
        print("cylinder(r: 1, h: 1, segments: {d})", .{MAX_SEGS}),
        print("regular_polygon({d}, 5)", .{MAX_SEGS}),
        print("square(10).extrude(5, slices: {d})", .{MAX_SEGS}),
    });
}

test "Stdlib: an operation that multiplies its inputs is refused before the kernel runs it" {
    // The vertex limit used to apply only to the finished mesh, after the kernel had
    // allocated it (an allocation failure in the kernel aborts the process).
    const refused = struct {
        fn at(comptime name: []const u8, comptime verb: []const u8, comptime verts: usize, comptime limit: usize) []const u8 {
            return std.fmt.comptimePrint("GeometryError: {s} {s} {d} vertices, above the {d}-vertex limit; lower the resolution (segments:) or simplify the model", .{ name, verb, verts, limit });
        }
    }.at;
    const ESTIMATED = "would produce about";
    const cases = [_]struct { src: []const u8, limit: usize, expected: []const u8 }{
        .{ .src = comptime rescued("cube(1).minkowski(cube(1)).volume"), .limit = 50, .expected = refused("minkowski", ESTIMATED, 64, 50) },
        .{ .src = comptime rescued("square(10).extrude(5, slices: 20).volume"), .limit = 50, .expected = refused("extrude", ESTIMATED, 88, 50) },
        .{ .src = comptime rescued("square(10).translate(20, 0).revolve(segments: 30).volume"), .limit = 50, .expected = refused("revolve", ESTIMATED, 124, 50) },
        // A Solid shrunk is a Minkowski sum made inside the engine, with its own sphere, a
        // piece per triangle: unchecked, a cube shrunk with segments: 2048 took gigabytes.
        // Each is named as the script called it: a shell refused said `offset`, and an
        // offset outward `minkowski`.
        .{ .src = comptime rescued("cube(4).offset(-1, segments: 8).volume"), .limit = 500, .expected = refused("offset", ESTIMATED, 864, 500) },
        .{ .src = comptime rescued("cube(4).shell(1, segments: 8).volume"), .limit = 500, .expected = refused("shell", ESTIMATED, 864, 500) },
        .{ .src = comptime rescued("cube(4).round_edges(1, segments: 8).volume"), .limit = 500, .expected = refused("round_edges", ESTIMATED, 864, 500) },
        .{ .src = comptime rescued("cube(4).offset(1, segments: 8).volume"), .limit = 50, .expected = refused("offset", ESTIMATED, 144, 50) },
        // A sketch is within the limit as a solid is, and so are the sketches one boolean
        // is given together: it had none, and 10,000 copies of a fine circle took gigabytes
        .{ .src = comptime rescued("circle(1, segments: 64).area"), .limit = 50, .expected = refused("circle", "would produce about", 64, 50) },
        // A sketch with no count beforehand is counted once made
        .{ .src = comptime rescued("polygon((0...64).map { |i| [Math.cos(i * 0.09), Math.sin(i * 0.09)] }).area"), .limit = 50, .expected = refused("polygon", "produced", 64, 50) },
        .{ .src = comptime rescued("circle(1, segments: 20).repeat_linear(4, 3, 0).area"), .limit = 50, .expected = refused("union", ESTIMATED, 80, 50) },
        // Under the limit, the same operations run.
        .{ .src = comptime rescued("cube(1).minkowski(cube(1)).volume"), .limit = 100, .expected = "no error" },
        .{ .src = comptime rescued("square(10).extrude(5, slices: 5).volume"), .limit = 100, .expected = "no error" },
        .{ .src = comptime rescued("cube(4).offset(-1, segments: 8).volume"), .limit = 1000, .expected = "no error" },
        .{ .src = comptime rescued("cube(4).shell(1, segments: 8).volume"), .limit = 1000, .expected = "no error" },
        .{ .src = comptime rescued("circle(1, segments: 20).repeat_linear(4, 3, 0).area"), .limit = 100, .expected = "no error" },
        .{ .src = comptime rescued("circle(1, segments: 100).translate(5, 0).area"), .limit = 100, .expected = "no error" },
    };
    for (cases) |case| {
        errdefer std.debug.print("script: {s}\n", .{case.src});
        var vm = try initVm();
        defer vm.deinit();
        try vm.setConfig(.{ .max_vertices = case.limit });
        try testing.expectEqual(InterpretResult.ok, try runOn(&vm, case.src));
        try testing.expectEqualStrings(case.expected, vm.globals.get("r").?.asString().chars);
    }
}

test "Stdlib: auto-computed segment counts are clamped to MAX_SEGMENTS" {
    var vm = try initVm();
    defer vm.deinit();

    // A 0.1 degree min_angle asks for 3600 segments on a large circle.
    try testing.expectEqual(InterpretResult.ok, try runOn(&vm,
        \\CAD.config(resolution: { min_angle: 0.1, min_length: 0.01 })
        \\c = circle(r: 1000)
    ));
    const c = vm.globals.get("c") orelse return error.MissingGlobal;
    const node = vm.dag_builder.nodes.items[c.asCrossSection().dag_idx];
    try testing.expectEqual(MAX_SEGS, vm.dag_builder.getCirclePayload(node).segments);
}

test "Stdlib: CAD.config applies each setting and current_config reads it back" {
    var vm = try initVm();
    defer vm.deinit();
    try testing.expectEqual(InterpretResult.ok, try runOn(&vm,
        \\CAD.config(engine: :brep, tolerance: 1e-3, max_vertices: 1000,
        \\  resolution: { segments: 24, min_angle: 6, min_length: 0.5 },
        \\  manifold: { simplify_coplanar: true },
        \\  brep: { max_newton_trials: 20, max_marching_steps: 900 })
        \\r = "#{CAD.current_config}"
    ));
    // Read back with the keys CAD.config takes.
    try testing.expectEqualStrings(
        "{engine: :brep, tolerance: 0.001, resolution: {segments: 24, min_angle: 6, min_length: 0.5, chord: 0.02}, max_vertices: 1000, " ++
            "manifold: {simplify_coplanar: true}, brep: {max_newton_trials: 20, max_marching_steps: 900}}",
        vm.globals.get("r").?.asString().chars,
    );

    const config = vm.config();
    try testing.expectEqual(geom.EngineType.brep_native, config.engine);
    try testing.expectEqual(@as(u32, 24), config.resolution.segments);
    try testing.expectEqual(@as(usize, 1000), config.max_vertices);
}

test "Stdlib: a count that no integer holds says what is wrong, not the integer type's limits" {
    // These read "'segments' must be a finite integer in [-2147483648, 2147483647]".
    try expectScripts(&.{
        .{ .src = comptime rescued("cylinder(r: 1, h: 1, segments: 1e12)"), .expected = .{ .str = "ValueError: 'segments' is too large, got 1000000000000" } },
        .{ .src = comptime rescued("regular_polygon(-1e12, r: 1)"), .expected = .{ .str = "ValueError: 'sides' is too small, got -1000000000000" } },
        .{ .src = comptime rescued("circle(r: 1, segments: Number::NAN)"), .expected = .{ .str = "ValueError: 'segments' must be a finite number, got NaN" } },
        // Within the type, the real range is checked and named.
        .{ .src = comptime rescued("cylinder(r: 1, h: 1, segments: 5000)"), .expected = .{ .str = "ValueError: 'segments' must be between 0 and 2048, got 5000" } },
        .{ .src = comptime rescued("square(1).offset(1, segments: 5000)"), .expected = .{ .str = "ValueError: 'segments' must be between 0 and 2048, got 5000" } },
    });
}

test "Stdlib: a method the kernel refuses says why, not only that it could not" {
    // intersects? (and decompose, contains?, …) gave "the geometry kernel could not compute
    // a result" where the engine kept the reason (research/manifold-parity.md, P3); two
    // B-Rep cubes the intersection tolerance apart to rounding are refused (D27)
    var vm = try initVm();
    defer vm.deinit();
    try testing.expectEqual(InterpretResult.ok, try runOn(&vm, "CAD.config(engine: :brep)\na = cube(1)\nb = cube(1).translate(x: 1.00002)\n" ++ comptime rescued("a.intersects?(b)")));
    const r = vm.globals.get("r") orelse return error.MissingGlobal;
    try testing.expect(r.isString());
    const message = r.asString().chars;
    errdefer std.debug.print("{s}\n", .{message});
    try testing.expect(std.mem.startsWith(u8, message, "GeometryError: intersects? failed: "));
    try testing.expect(std.mem.indexOf(u8, message, "could not compute") == null);
}

test "Stdlib: geometry keeps the settings it was made under, wherever it is evaluated" {
    // Solid is evaluated lazily; it used to be built under the settings in force then,
    // so CAD.with_config was lost on anything measured or exported after the block.
    try expectScripts(&.{
        .{ .src = "a = nil\nCAD.with_config(engine: :brep) do\n  a = cube(10)\nend\n" ++ comptime rescued("a.project.area"), .expected = .{ .str = brepLacks(.project) } },
        .{ .src = "s = nil\nCAD.with_config(max_vertices: 10) do\n  s = sphere(r: 10)\nend\n" ++ comptime rescued("s.volume"), .expected = .{ .str = "GeometryError: sphere would produce about 258 vertices, above the 10-vertex limit; lower the resolution (segments:) or simplify the model" } },
        // After the block, the outer settings again.
        .{ .src = "CAD.with_config(engine: :brep) do\n  cube(1)\nend\nr = cube(10).volume", .expected = .{ .num = 1000 } },
        // CAD.config changes the settings for what comes after it, not for what came before.
        .{ .src = "a = cube(10)\nCAD.config(engine: :brep)\nr = a.volume", .expected = .{ .num = 1000 } },
        // Parts of two engines don't mix: min_gap answered 0.
        .{ .src = "m = cube(1)\nb = nil\nCAD.with_config(engine: :brep) do\n  b = cube(1)\nend\n" ++ comptime rescued("m.min_gap(b)"), .expected = .{ .str = "GeometryError: can't combine manifold and brep geometry in one operation" } },
    });
}

test "Stdlib: CAD.config rejects settings it doesn't have or can't use" {
    const cases = [_]struct { src: []const u8, expected: []const u8 }{
        // Unknown keys, including the settings that were removed.
        .{ .src = comptime rescued("CAD.config(tolerence: 1e-3)"), .expected = "ArgumentError: CAD.config does not take a keyword 'tolerence' (it accepts: engine, tolerance, resolution, max_vertices, manifold, brep)" },
        .{ .src = comptime rescued("CAD.config(manifold: { fixed_segments: 16 })"), .expected = "ArgumentError: CAD.config manifold does not take a keyword 'fixed_segments' (it accepts: simplify_coplanar)" },
        .{ .src = comptime rescued("CAD.config(brep: { chordal_deflection: 0.1 })"), .expected = "ArgumentError: CAD.config brep does not take a keyword 'chordal_deflection' (it accepts: max_newton_trials, max_marching_steps)" },
        .{ .src = comptime rescued("CAD.config(resolution: { fn: 8 })"), .expected = "ArgumentError: CAD.config resolution does not take a keyword 'fn' (it accepts: segments, min_angle, min_length, chord)" },
        // Wrong types.
        .{ .src = comptime rescued("CAD.config(engine: :openscad)"), .expected = "ValueError: CAD.config engine must be manifold or brep, got 'openscad'" },
        .{ .src = comptime rescued("CAD.config(tolerance: \"fine\")"), .expected = "TypeError: CAD.config expects a number for tolerance, got String" },
        .{ .src = comptime rescued("CAD.config(resolution: 16)"), .expected = "TypeError: CAD.config resolution expects a Map of settings, got Number" },
        .{ .src = comptime rescued("CAD.config(manifold: { simplify_coplanar: 1 })"), .expected = "TypeError: CAD.config manifold expects true or false for simplify_coplanar, got Number" },
        // Values no kernel can use (NaN, infinities and out-of-range counts used to be clamped silently).
        .{ .src = comptime rescued("CAD.config(tolerance: 0)"), .expected = "ValueError: CAD.config: tolerance must be a positive number" },
        .{ .src = comptime rescued("CAD.config(tolerance: Number::NAN)"), .expected = "ValueError: CAD.config expects a finite number for tolerance, got NaN" },
        .{ .src = comptime rescued("CAD.config(resolution: { segments: 2 })"), .expected = "ValueError: CAD.config: resolution segments must be 0 (automatic) or 3 to 2048" },
        .{ .src = comptime rescued("CAD.config(resolution: { segments: 2049 })"), .expected = "ValueError: CAD.config: resolution segments must be 0 (automatic) or 3 to 2048" },
        .{ .src = comptime rescued("CAD.config(resolution: { segments: -5 })"), .expected = "ValueError: 'segments' can't be negative, got -5" },
        .{ .src = comptime rescued("CAD.config(resolution: { segments: 1e12 })"), .expected = "ValueError: 'segments' is too large, got 1000000000000" },
        .{ .src = comptime rescued("CAD.config(max_vertices: Number::INFINITY)"), .expected = "ValueError: 'max_vertices' must be a finite number, got Infinity" },
        .{ .src = comptime rescued("CAD.config(resolution: { min_angle: 0 })"), .expected = "ValueError: CAD.config: resolution min_angle must be above 0 and at most 180 degrees" },
        .{ .src = comptime rescued("CAD.config(resolution: { min_length: -1 })"), .expected = "ValueError: CAD.config: resolution min_length must be a positive number" },
        .{ .src = comptime rescued("CAD.config(max_vertices: 0)"), .expected = "ValueError: CAD.config: max_vertices must be at least 1" },
        .{ .src = comptime rescued("CAD.config(brep: { max_newton_trials: 1001 })"), .expected = "ValueError: CAD.config: brep max_newton_trials must be 1 to 1000" },
        .{ .src = comptime rescued("CAD.config(brep: { max_marching_steps: 0 })"), .expected = "ValueError: CAD.config: brep max_marching_steps must be 1 to 100000" },
        // CAD.with_config shares the same parsing path, and runs nothing on an error.
        .{ .src = comptime rescued("CAD.with_config(tolerance: -1) do\n  raise \"ran\"\nend"), .expected = "ValueError: CAD.config: tolerance must be a positive number" },
    };
    for (cases) |case| {
        errdefer std.debug.print("script: {s}\n", .{case.src});
        var vm = try initVm();
        defer vm.deinit();
        try testing.expectEqual(InterpretResult.ok, try runOn(&vm, case.src));
        try testing.expectEqualStrings(case.expected, vm.globals.get("r").?.asString().chars);
        // Nothing of a rejected call is applied.
        try testing.expectEqual(engine_config.EngineConfig{}, vm.config());
    }
}

test "Stdlib: Array#slice follows Ruby arr[start, len] semantics" {
    const nil: ?[]const f64 = null;
    const Case = struct { args: []const u8, expected: ?[]const f64 };
    const cases = [_]Case{
        .{ .args = "0, 2", .expected = &.{ 1, 2 } },
        // Negative starts count from the end (used to panic in @intFromFloat).
        .{ .args = "-1, 2", .expected = &.{3} },
        .{ .args = "-3, 2", .expected = &.{ 1, 2 } },
        .{ .args = "-4, 1", .expected = nil },
        .{ .args = "-Number::INFINITY, 1", .expected = nil },
        // Lengths are clamped to what is available (1e12 used to over-allocate).
        .{ .args = "1, 1e12", .expected = &.{ 2, 3 } },
        .{ .args = "1, Number::INFINITY", .expected = &.{ 2, 3 } },
        // start == size is an empty slice; past the end is nil.
        .{ .args = "3, 1", .expected = &.{} },
        .{ .args = "4, 1", .expected = nil },
        .{ .args = "1e12, 1", .expected = nil },
        .{ .args = "Number::INFINITY, 1", .expected = nil },
        .{ .args = "0, -1", .expected = nil },
        .{ .args = "0, 0", .expected = &.{} },
        .{ .args = "1.9, 1.9", .expected = &.{2} },
    };
    for (cases) |case| {
        var src_buf: [128]u8 = undefined;
        const src = try std.mem.print(&src_buf, "r = [1, 2, 3].slice({s})", .{case.args});
        errdefer std.debug.print("script: {s}\n", .{src});
        var vm = try initVm();
        defer vm.deinit();
        try testing.expectEqual(InterpretResult.ok, try runOn(&vm, src));
        const r = vm.globals.get("r") orelse return error.MissingGlobal;
        const expected = case.expected orelse {
            try testing.expect(r.isNil());
            continue;
        };
        try testing.expect(r.isArray());
        const items = r.asArray().items.items;
        try testing.expectEqual(expected.len, items.len);
        for (expected, items) |e, item| try testing.expectEqual(e, item.asNumber());
    }
    try expectAllRaise(&.{ .ValueError, .TypeError, .ArgumentError }, &.{
        "[1, 2, 3].slice(Number::NAN, 1)",
        "[1, 2, 3].slice(0, Number::NAN)",
    });
}

test "Stdlib: dimensions and sweep parameters reject NaN and inf" {
    try expectAllRaise(&.{.ValueError}, &.{
        "cube(Number::NAN)",
        "sphere(Number::INFINITY)",
        "cylinder(r: Number::NAN, h: 1)",
        "square(10).extrude(Number::NAN)",
        "square(10).extrude(5, twist: Number::INFINITY)",
        "square(10).extrude(5, scale: Number::NAN)",
        "square(10).helix(Number::INFINITY)",
        "square(10).helix(5, Number::NAN)",
        "square(10).translate(x: 20).revolve(Number::NAN)",
        "square(10).loft(circle(r: 5), Number::INFINITY)",
    });
}

test "Stdlib: text tolerance cannot be vanishingly small" {
    try expectAllRaise(&.{.ValueError}, &.{
        // Degenerate: its square underflows to 0 in the Bezier flattening test.
        "text(\"A\", tolerance: 1e-300)",
        // The minimum is relative to the glyph size (0.05 is fine at the default size).
        "text(\"A\", size: 1000, tolerance: 0.05)",
    });
}

test "Stdlib: text is drawn as finely as the resolution draws circles" {
    // How many outline points a letter gets under `prefix`: its default tolerance used to
    // be 0.1 whatever the size and the resolution.
    const pointsOf = struct {
        fn count(comptime prefix: []const u8, comptime call: []const u8) !usize {
            var vm = try initVm();
            defer vm.deinit();
            try testing.expectEqual(InterpretResult.ok, try runOn(&vm, prefix ++ "t = " ++ call));
            return kernel.crossSectionNumVerts(try vm.ensureConcreteCrossSection(vm.globals.get("t").?));
        }
    }.count;
    const default = try pointsOf("", "text(\"o\")");
    try testing.expect(try pointsOf("CAD.config(resolution: { min_angle: 2, min_length: 0.1 })\n", "text(\"o\")") > default);
    try testing.expect(try pointsOf("CAD.config(resolution: { segments: 5 })\n", "text(\"o\")") < default);
    // An explicit tolerance still wins over the resolution.
    try testing.expectEqual(
        try pointsOf("", "text(\"o\", tolerance: 0.05)"),
        try pointsOf("CAD.config(resolution: { segments: 5 })\n", "text(\"o\", tolerance: 0.05)"),
    );
    // A resolution finer than the flattening floor uses the floor instead of failing.
    _ = try pointsOf("CAD.config(resolution: { segments: 2048 })\n", "text(\"o\", size: 1000)");
}

test "Stdlib: polyhedron and polygon path indices are bounds-checked" {
    try expectAllRaise(&.{ .IndexError, .ValueError, .TypeError }, &.{
        "polyhedron([[0,0,0],[1,0,0],[0,1,0],[0,0,1]], [[0,1,2],[0,3,1],[0,2,3],[-1,2,3]])",
        "polyhedron([[0,0,0],[1,0,0],[0,1,0],[0,0,1]], [[0,1,2],[0,3,1],[0,2,3],[4,2,3]])",
        "polyhedron([[0,0,0],[1,0,0],[0,1,0],[0,0,1]], [[0,1,2],[0,3,1],[0,2,3],[Number::NAN,2,3]])",
        "polygon([[0,0],[1,0],[0,1]], paths: [[0,1,-1]])",
        "polygon([[0,0],[1,0],[0,1]], paths: [[0,1,1.5]])",
        // An error in a later path used to free the uninitialised contour slots.
        "polygon([[0,0],[1,0],[0,1]], paths: [[0,1,2],[0,1,3]])",
    });
}

test "Stdlib: repeat counts reject NaN and values above MAX_PATTERN_COUNT" {
    try expectAllRaise(&.{ .ValueError, .RangeError }, &.{
        print("cube(1).repeat_linear({d}, [2, 0, 0])", .{MAX_COUNT + 1}),
        "cube(1).repeat_linear(Number::INFINITY, [2, 0, 0])",
        print("cube(1).repeat_polar({d})", .{MAX_COUNT + 1}),
        "cube(1).repeat_polar(Number::NAN)",
    });
    // Negative counts are a no-op (they used to panic in @intFromFloat to usize).
    try expectRuns(.ok, &.{
        "cube(1).repeat_linear(-5, [2, 0, 0])",
        "cube(1).repeat_polar(-5)",
    });
}

// --- Range iteration and Number#times/upto/downto ---

test "Stdlib: Range#to_a and #step follow Ruby's step semantics" {
    try expectScripts(&.{
        .{ .src = "r = (0..3).to_a", .expected = .{ .nums = &.{ 0, 1, 2, 3 } } },
        .{ .src = "r = (0...3).to_a", .expected = .{ .nums = &.{ 0, 1, 2 } } },
        .{ .src = "r = (0..0).to_a", .expected = .{ .nums = &.{0} } },
        .{ .src = "r = (0...0).to_a", .expected = .{ .nums = &.{} } },
        .{ .src = "r = (5..1).to_a", .expected = .{ .nums = &.{} } },
        .{ .src = "r = (-2..1).to_a", .expected = .{ .nums = &.{ -2, -1, 0, 1 } } },
        .{ .src = "r = (1..10).step(3).to_a", .expected = .{ .nums = &.{ 1, 4, 7, 10 } } },
        .{ .src = "r = (0...9).step(3).to_a", .expected = .{ .nums = &.{ 0, 3, 6 } } },
        .{ .src = "r = (10..1).step(-3).to_a", .expected = .{ .nums = &.{ 10, 7, 4, 1 } } },
        .{ .src = "r = (10...0).step(-5).to_a", .expected = .{ .nums = &.{ 10, 5 } } },
        .{ .src = "r = (1..5).step(-1).to_a", .expected = .{ .nums = &.{} } },
        .{ .src = "r = (0..1).step(0.25).to_a", .expected = .{ .nums = &.{ 0, 0.25, 0.5, 0.75, 1 } } },
        // 0.3 / 0.1 is 2.9999999999999996: the epsilon allowance keeps the end value.
        .{ .src = "r = (0..0.3).step(0.1).to_a", .expected = .{ .nums = &.{ 0, 0.1, 0.2, 0.3 } } },
        .{ .src = "r = (0...0.3).step(0.1).to_a", .expected = .{ .nums = &.{ 0, 0.1, 0.2 } } },
        .{ .src = "r = (0..3).map { |i| i * i }", .expected = .{ .nums = &.{ 0, 1, 4, 9 } } },
        .{ .src = "r = []\n(0...3).each { |i| r.push(i) }", .expected = .{ .nums = &.{ 0, 1, 2 } } },
        .{ .src = "r = []\n(0..2).each { |i| (0..1).each { |j| r.push(i * 10 + j) } }", .expected = .{ .nums = &.{ 0, 1, 10, 11, 20, 21 } } },
    });
}

test "Stdlib: Range query methods" {
    try expectScripts(&.{
        .{ .src = "r = (0..3).size", .expected = .{ .num = 4 } },
        .{ .src = "r = (0...3).length", .expected = .{ .num = 3 } },
        .{ .src = "r = (5..1).count", .expected = .{ .num = 0 } },
        .{ .src = "r = (0..3).include?(3)", .expected = .{ .boolean = true } },
        .{ .src = "r = (0...3).include?(3)", .expected = .{ .boolean = false } },
        .{ .src = "r = (0..3).include?(1.5)", .expected = .{ .boolean = true } },
        .{ .src = "r = (0..3).include?(-1)", .expected = .{ .boolean = false } },
        .{ .src = "r = (0..3).include?(\"1\")", .expected = .{ .boolean = false } },
        .{ .src = "r = (2..5).first", .expected = .{ .num = 2 } },
        .{ .src = "r = (2...5).last", .expected = .{ .num = 5 } },
        .{ .src = "r = (0...3).exclusive?", .expected = .{ .boolean = true } },
        .{ .src = "r = (0..3).exclusive?", .expected = .{ .boolean = false } },
        .{ .src = "r = (0...3).to_s", .expected = .{ .str = "0...3" } },
        .{ .src = "r = (0..2.5).to_s", .expected = .{ .str = "0..2.5" } },
        .{ .src = "r = (0..3).is_a?(Range)", .expected = .{ .boolean = true } },
        .{ .src = "r = (1..2).step(0.5).exclusive?", .expected = .{ .boolean = false } },
        .{ .src = "r = case (1..2)\n  when Range\n    \"range\"\n  else\n    \"other\"\nend", .expected = .{ .str = "range" } },
    });
}

test "Stdlib: Number#times, #upto and #downto" {
    try expectScripts(&.{
        .{ .src = "r = []\n3.times { |i| r.push(i) }", .expected = .{ .nums = &.{ 0, 1, 2 } } },
        .{ .src = "r = []\n0.times { |i| r.push(i) }", .expected = .{ .nums = &.{} } },
        .{ .src = "r = []\n(-2).times { |i| r.push(i) }", .expected = .{ .nums = &.{} } },
        .{ .src = "r = 3.times { }", .expected = .{ .num = 3 } },
        .{ .src = "r = []\n5.upto(7) { |i| r.push(i) }", .expected = .{ .nums = &.{ 5, 6, 7 } } },
        .{ .src = "r = []\n5.upto(3) { |i| r.push(i) }", .expected = .{ .nums = &.{} } },
        .{ .src = "r = []\n3.downto(1) { |i| r.push(i) }", .expected = .{ .nums = &.{ 3, 2, 1 } } },
        .{ .src = "r = []\n1.downto(3) { |i| r.push(i) }", .expected = .{ .nums = &.{} } },
        .{ .src = "r = 2.upto(4) { }", .expected = .{ .num = 2 } },
    });
}

test "Stdlib: break, next, return and exceptions inside range and times blocks" {
    try expectScripts(&.{
        // `break value` becomes the method's return value; without break, each returns the receiver.
        .{ .src = "r = (0..5).each { |i| break i * 10 if i == 2 }", .expected = .{ .num = 20 } },
        .{ .src = "r = (0..5).map { |i| break 42 if i == 3\n i }", .expected = .{ .num = 42 } },
        .{ .src = "r = 10.times { |i| break i if i == 4 }", .expected = .{ .num = 4 } },
        .{ .src = "r = (0..2).each { |i| }.to_s", .expected = .{ .str = "0..2" } },
        .{ .src = "r = []\n(0..4).each { |i| next if i % 2 == 1\n r.push(i) }", .expected = .{ .nums = &.{ 0, 2, 4 } } },
        .{ .src = "r = (0..3).map { |i| next 0 if i == 1\n i }", .expected = .{ .nums = &.{ 0, 0, 2, 3 } } },
        .{ .src = "r = begin\n  (0..3).each { |i| raise \"boom\" if i == 2 }\nrescue => e\n  e.message\nend", .expected = .{ .str = "boom" } },
        .{ .src = "r = []\nbegin\n  (0..3).map { |i| r.push(i)\n raise \"stop\" if i == 1\n i }\nrescue => e\n  r.push(99)\nend", .expected = .{ .nums = &.{ 0, 1, 99 } } },
    });
    // `return` inside a block leaves only the block in KupCAD (same as Array#each);
    // this guards that it unwinds cleanly through the native loop.
    try expectRuns(.ok, &.{
        "def f(limit)\n  (0..limit).each { |i| return i if i > 2 }\n  -1\nend\nf(10)",
        "def g\n  3.times { |i| return i }\n  0\nend\ng()",
    });
}

test "Stdlib: range and times errors are rescuable with their class and real message" {
    const max_mat = std.fmt.comptimePrint("{d}", .{MAX_MATERIALIZE});
    const cases = [_]struct { src: []const u8, prefix: []const u8 }{
        .{ .src = "2.5.times { }", .prefix = "ValueError: times requires an integer" },
        .{ .src = "(Number::NAN).times { }", .prefix = "ValueError: times requires an integer" },
        .{ .src = "3.times", .prefix = "ArgumentError: times requires a block" },
        .{ .src = "(0..3).each", .prefix = "ArgumentError: Range#each requires a block" },
        .{ .src = "(0..3).map", .prefix = "ArgumentError: Range#map requires a block" },
        .{ .src = "(0..3).step(0)", .prefix = "ValueError: Range#step requires a finite, non-zero step" },
        .{ .src = "(0..3).step(Number::INFINITY)", .prefix = "ValueError: Range#step requires a finite, non-zero step" },
        .{ .src = "(0..Number::INFINITY).to_a", .prefix = "ValueError: Range#to_a requires finite bounds" },
        .{ .src = "(0..(Number::NAN)).size", .prefix = "ValueError: Range#size requires finite bounds" },
        .{ .src = "1.upto(2.5) { }", .prefix = "ValueError: upto requires an integer" },
        .{ .src = "1.5.downto(0) { }", .prefix = "ValueError: downto requires an integer" },
        // Building an array one past the cap is rejected before anything is allocated.
        .{ .src = "(0.." ++ max_mat ++ ").to_a", .prefix = "ValueError: Range#to_a would build an array" },
        .{ .src = "(0.." ++ max_mat ++ ").map { |i| i }", .prefix = "ValueError: Range#map would build an array" },
        .{ .src = "(0..1e12).to_a", .prefix = "ValueError: Range#to_a would build an array" },
        // Past 2^53 the values stop being distinct floats, so iteration would be wrong.
        .{ .src = "(0..1e17).each { |i| }", .prefix = "ValueError: Range#each would iterate" },
        .{ .src = "1e17.times { }", .prefix = "ValueError: times would iterate" },
    };
    inline for (cases) |case| {
        const src = comptime rescued(case.src);
        errdefer std.debug.print("script: {s}\n", .{src});
        var vm = try initVm();
        defer vm.deinit();
        try testing.expectEqual(InterpretResult.ok, try runOn(&vm, src));
        const r = vm.globals.get("r") orelse return error.MissingGlobal;
        try testing.expect(r.isString());
        try testing.expect(std.mem.startsWith(u8, r.asString().chars, case.prefix));
    }
    // Uncaught, the same errors fail the script.
    try expectAllRaise(&.{ .ArgumentError, .TypeError, .ValueError }, &.{ "2.5.times { }", "(0..3).each", "(0..3).step(0)" });
}

test "Stdlib: block iteration is not capped, only array building is" {
    try expectScripts(&.{
        // Far past the array cap: each/times/upto run until the block breaks out.
        .{ .src = "r = (0..1e12).each { |i| break i if i == 5 }", .expected = .{ .num = 5 } },
        .{ .src = "r = 1e12.times { |i| break i if i == 3 }", .expected = .{ .num = 3 } },
        .{ .src = "r = 0.upto(1e12) { |i| break i if i == 7 }", .expected = .{ .num = 7 } },
        .{ .src = "r = 1e12.downto(0) { |i| break i if i < 1e12 - 2 }", .expected = .{ .num = 1e12 - 3 } },
        // size is arithmetic, so it has no cap at all.
        .{ .src = "r = (0..1e12).size", .expected = .{ .num = 1e12 + 1 } },
        .{ .src = "r = (1.." ++ std.fmt.comptimePrint("{d}", .{MAX_MATERIALIZE}) ++ ").size", .expected = .{ .num = @floatFromInt(MAX_MATERIALIZE) } },
    });
}

test "Stdlib: the instruction budget stops an uncapped range loop" {
    // Without a count cap, the instruction budget (and cancellation, checked in the same
    // loop) is what bounds `(0..1e12).each`: every block call goes through the dispatch loop.
    const budget = 10_000;
    for ([_][]const u8{ "(0..1e12).each { |i| }", "1e12.times { }", "0.upto(1e12) { }" }) |src| {
        errdefer std.debug.print("script: {s}\n", .{src});
        var vm = try initVm();
        defer vm.deinit();
        vm.hooks.setLimit(budget);
        // Same outcome as a runaway `while` loop under the same budget.
        try testing.expectEqual(InterpretResult.execution_limit_exceeded, try runOn(&vm, src));
        try testing.expect(vm.instruction_count > budget);
    }
}

test "Stdlib: the docs (0...3).each example builds three pegs" {
    try expectScripts(&.{.{
        .src =
        \\pegs = []
        \\(0...3).each do |row|
        \\  pegs.push(cylinder(r: 2, h: 10).translate(x: row * 10))
        \\end
        \\r = pegs.length
        ,
        .expected = .{ .num = 3 },
    }});
}

test "Stdlib: named functions are called by name, callable values with .call" {
    const not_by_name = "TypeError: a lambda is called with .call(...), not like a function";
    try expectScripts(&.{
        // The README's Lambdas example.
        .{ .src = "double = ->(x) { x * 2 }\ndef apply(f, v)\n  f.call(v)\nend\nr = [double.call(4), apply(double, 5)]", .expected = .{ .nums = &.{ 8, 10 } } },
        .{ .src = "plate = ->(w, h = 10, thickness: 2) do\n  cube(x: w, y: h, z: thickness)\nend\nr = plate.call(30, thickness: 3).volume", .expected = .{ .num = 900 } },
        // Like any method call, `.call` needs no parentheses; a bare name is the lambda itself.
        .{ .src = "f = -> { 2 }\nr = f.call", .expected = .{ .num = 2 } },
        .{ .src = "f = -> { 2 }\ng = f\nr = g.call + 1", .expected = .{ .num = 3 } },
        .{ .src = "f = -> { 2 }\nr = \"#{f}\"", .expected = .{ .str = "#<Proc>" } },
        // Calling a lambda like a function used to work, so `f` and `f()` meant different things.
        .{ .src = comptime rescued("f = ->(x) { x }\n  f(3)"), .expected = .{ .str = not_by_name } },
        .{ .src = comptime rescued("f = ->(x) { x }\n  f 3"), .expected = .{ .str = not_by_name } },
        .{ .src = comptime rescued("f = -> { 1 }\n  f()"), .expected = .{ .str = not_by_name } },
        // A captured block is a lambda too; `yield` still calls it implicitly.
        .{ .src = "def m(&blk)\n  blk.call(2)\nend\nr = m { |x| x * 3 }", .expected = .{ .num = 6 } },
        .{ .src = comptime rescued("def m(&blk)\n    blk(2)\n  end\n  m { |x| x }"), .expected = .{ .str = not_by_name } },
        .{ .src = "def m\n  yield 2\nend\nr = m { |x| x * 3 }", .expected = .{ .num = 6 } },
        // So is a bound method.
        .{ .src = "class C\n  def g(n)\n    n + 1\n  end\nend\nm = C.new.method(:g)\nr = m.call(4)", .expected = .{ .num = 5 } },
        .{ .src = comptime rescued("class C\n    def g\n      1\n    end\n  end\n  m = C.new.method(:g)\n  m(1)"), .expected = .{ .str = "TypeError: a bound method is called with .call(...), not like a function" } },
        // Named functions (defs and built-ins) are called by name, with or without parentheses.
        .{ .src = "def foo\n  2\nend\nr = [foo, foo()]", .expected = .{ .nums = &.{ 2, 2 } } },
        .{ .src = "def twice(n)\n  n * 2\nend\nr = twice 4", .expected = .{ .num = 8 } },
        // A bare `cube` used to be the function value itself rather than a cube.
        .{ .src = "r = cube.volume", .expected = .{ .num = 1 } },
        .{ .src = "def f(cube)\n  cube\nend\nr = f(5)", .expected = .{ .num = 5 } },
        // Lambdas are the only callables.
        .{ .src = comptime rescued("proc { |x| x }"), .expected = .{ .str = "NameError: Undefined variable 'proc'" } },
        .{ .src = comptime rescued("Proc.new { |x| x }"), .expected = .{ .str = "NoMethodError: undefined method 'new' for Proc; KupCAD makes them with lambdas: ->(x) { ... }" } },
        .{ .src = comptime rescued("lambda { |x| x }"), .expected = .{ .str = "NameError: Undefined variable 'lambda'" } },
    });
}

test "Stdlib: a *rest parameter that gets no arguments is empty" {
    // Padding used to fill the splat's slot with nil, so `rest` was [nil].
    try expectScripts(&.{
        .{ .src = "def g(*rest)\n  rest\nend\nr = g().length", .expected = .{ .num = 0 } },
        .{ .src = "def g(a, *rest)\n  rest\nend\nr = g(1).length", .expected = .{ .num = 0 } },
        // A def's required parameter stays required (a block's would be nil).
        .{ .src = comptime rescued("def g(a, *rest)\n  [a.nil?, rest.length]\nend\ng()"), .expected = .{ .str = "ArgumentError: g takes at least 1 argument, got 0" } },
        .{ .src = "f = ->(a, *rest) { [a.nil?, rest.length] }\nr = \"#{f.call}\"", .expected = .{ .str = "[true, 0]" } },
        .{ .src = "def g(*rest, last)\n  [rest.length, last]\nend\nr = g(1)", .expected = .{ .nums = &.{ 0, 1 } } },
        .{ .src = "def g(*rest, o: 1)\n  [rest.length, o]\nend\nr = g(o: 5)", .expected = .{ .nums = &.{ 0, 5 } } },
        .{ .src = "f = ->(*xs) { xs.length }\nr = f.call", .expected = .{ .num = 0 } },
        .{ .src = "def g(*rest)\n  rest\nend\nr = g(1, 2)", .expected = .{ .nums = &.{ 1, 2 } } },
    });
}

test "Stdlib: *splat, **hash and &blk spread into any call" {
    const sum2 = "def g(a, b)\n  a + b\nend\n";
    try expectScripts(&.{
        // `*arr` used to arrive as one Array argument.
        .{ .src = sum2 ++ "r = g(*[1, 2])", .expected = .{ .num = 3 } },
        .{ .src = "def g(a, b, c, d)\n  [a, b, c, d]\nend\nr = g(1, *[2, 3], 4)", .expected = .{ .nums = &.{ 1, 2, 3, 4 } } },
        .{ .src = "def g(a, b, k: 0)\n  a + b + k\nend\nr = g(*[1, 2], k: 10)", .expected = .{ .num = 13 } },
        .{ .src = sum2 ++ "def h(*xs)\n  g(*xs) { 0 }\nend\nr = h(1, 2)", .expected = .{ .num = 3 } },
        .{ .src = "def g(first, *rest)\n  rest\nend\nr = g(*[1, 2, 3])", .expected = .{ .nums = &.{ 2, 3 } } },
        .{ .src = "def g(*rest)\n  rest.length\nend\nr = g(*[])", .expected = .{ .num = 0 } },
        .{ .src = "f = ->(a, b) { a * b }\nr = f.call(*[3, 4])", .expected = .{ .num = 12 } },
        .{ .src = "r = cube(*[2, 3, 4]).volume", .expected = .{ .num = 24 } },
        .{ .src = "r = [1].push(*[2, 3])", .expected = .{ .nums = &.{ 1, 2, 3 } } },
        .{ .src = "r = [1].push(2, 3)", .expected = .{ .nums = &.{ 1, 2, 3 } } },
        .{ .src = "class P\n  def initialize(a, b)\n    @s = a + b\n  end\n  def s\n    @s\n  end\nend\nr = P.new(*[1, 2]).s", .expected = .{ .num = 3 } },
        .{ .src = "class A\n  def m(a, b)\n    a + b\n  end\nend\nclass B < A\n  def m(*args)\n    super(*args)\n  end\nend\nr = B.new.m(1, 2)", .expected = .{ .num = 3 } },
        .{ .src = "def g\n  yield(*[1, 2])\nend\nr = g { |a, b| a + b }", .expected = .{ .num = 3 } },
        .{ .src = "def g\n  yield *[1, 2]\nend\nr = g { |a, b| a * b }", .expected = .{ .num = 2 } },
        .{ .src = comptime rescued(sum2 ++ "  g(*5)"), .expected = .{ .str = "TypeError: only an Array can be spread with *" } },
        // `**hash` used to arrive as a positional argument.
        .{ .src = "def g(a:, b: 2)\n  a * 10 + b\nend\nopts = { a: 1 }\nr = [g(**opts), g(**opts, b: 5)]", .expected = .{ .nums = &.{ 12, 15 } } },
        .{ .src = comptime rescued("def g(a: 1)\n    a\n  end\n  g(**[1])"), .expected = .{ .str = "TypeError: only a Map can be spread with **" } },
        // `&blk` used to be dropped, so the method saw no block.
        .{ .src = "def g\n  yield 2\nend\nf = ->(x) { x * 3 }\nr = g(&f)", .expected = .{ .num = 6 } },
        .{ .src = "f = ->(x) { x * 3 }\nr = [1, 2].map(&f)", .expected = .{ .nums = &.{ 3, 6 } } },
        .{ .src = "def g(&b)\n  b.nil?\nend\nr = g(&nil)", .expected = .{ .boolean = true } },
        .{ .src = comptime rescued("def g\n    yield\n  end\n  g(&5)"), .expected = .{ .str = "TypeError: a block argument (&blk) must be a lambda or a block" } },
        // A lambda as the last argument used to be taken for the block, leaving the parameter nil.
        .{ .src = "def apply(v, f)\n  f.call(v)\nend\nr = apply(5, ->(x) { x * 2 })", .expected = .{ .num = 10 } },
        .{ .src = "def keep(f)\n  f\nend\nr = keep(-> { 1 }).call", .expected = .{ .num = 1 } },
        .{ .src = "def both(f, &b)\n  f.call + b.call\nend\nr = both(-> { 1 }) { 10 }", .expected = .{ .num = 11 } },
    });
}

test "Stdlib: every value answers class and inspect" {
    try expectScripts(&.{
        // `x.class` was a syntax error (`class` lexed as the keyword) and `inspect` didn't exist.
        .{ .src = "r = 5.class == Number", .expected = .{ .boolean = true } },
        .{ .src = "r = \"#{[1].class} #{\"s\".class}\"", .expected = .{ .str = "Array String" } },
        .{ .src = "class Foo\nend\nr = Foo.new.class == Foo", .expected = .{ .boolean = true } },
        .{ .src = "r = \"a\".inspect", .expected = .{ .str = "\"a\"" } },
        .{ .src = "r = [1, \"a\", :b, nil, 2.5].inspect", .expected = .{ .str = "[1, \"a\", :b, nil, 2.5]" } },
        .{ .src = "r = { x: 1, \"y\" => [2] }.inspect", .expected = .{ .str = "{x: 1, \"y\" => [2]}" } },
        .{ .src = "class Foo\nend\nr = Foo.new.inspect", .expected = .{ .str = "#<Foo>" } },
        .{ .src = "class Foo\n  def inspect\n    \"custom\"\n  end\nend\nr = Foo.new.inspect", .expected = .{ .str = "custom" } },
        // Values without a class of their own still get Object's methods.
        .{ .src = "r = nil.inspect", .expected = .{ .str = "nil" } },
        .{ .src = "r = nil.class == NilClass", .expected = .{ .boolean = true } },
        .{ .src = "f = -> { 1 }\nr = f.inspect", .expected = .{ .str = "#<Proc>" } },
        // Any keyword names a method after a dot.
        .{ .src = "class R\n  def end\n    7\n  end\nend\nr = R.new.end", .expected = .{ .num = 7 } },
    });
}

test "Stdlib: a method name takes -1, *xs, &blk and [..] as its argument; a variable doesn't" {
    // `f -1` used to subtract 1 from f's result, and `f *xs` multiplied.
    const defs = "def f(a = 10) = a\ndef inc(a) = a + 1\ndef count(*a) = a.length\n";
    try expectScripts(&.{
        .{ .src = defs ++ "r = [(f -1), f - 1, f-1]", .expected = .{ .nums = &.{ -1, 9, 9 } } },
        .{ .src = defs ++ "xs = [1, 2, 3]\nr = count *xs", .expected = .{ .num = 3 } },
        .{ .src = defs ++ "sq = ->(v) { v * v }\nr = [2, 3].map &sq", .expected = .{ .nums = &.{ 4, 9 } } },
        .{ .src = defs ++ "r = count [4, 5]", .expected = .{ .num = 1 } },
        // `inc (1) * 3` is inc(3); it used to be inc(1) * 3. Like Ruby, a call without
        // parentheses takes every argument after it, so `[f -1, 2]` is `[f(-1, 2)]`.
        .{ .src = defs ++ "r = [(inc (1) * 3), inc(1) * 3]", .expected = .{ .nums = &.{ 4, 6 } } },
        // A variable before the same tokens is arithmetic or indexing, wherever it was bound.
        .{ .src = "x = 10\nn = 2\npts = [7, 8]\nr = [x -1, n *3, pts [1], n &3]", .expected = .{ .nums = &.{ 9, 6, 8, 2 } } },
        .{ .src = "def g(v) = v -1\nr = g(5)", .expected = .{ .num = 4 } },
        .{ .src = "def k(a, b = a -1) = b\nr = k(5)", .expected = .{ .num = 4 } },
        .{ .src = "h = ->(v) { v -1 }\nr = [5].map { |v| v -1 } + [h.call(5)]", .expected = .{ .nums = &.{ 4, 4 } } },
        .{ .src = "a, b = 5, 6\nr = b -1", .expected = .{ .num = 5 } },
        .{ .src = "if true\n  y = 10\nend\nr = y -1", .expected = .{ .num = 9 } },
        .{ .src = "w = 3\ndef width = w -1\nr = width", .expected = .{ .num = 2 } },
        .{ .src = "W = 5\nr = W -1", .expected = .{ .num = 4 } },
        .{ .src = "class C\n  def initialize\n    @v = 5\n  end\n  def get = @v -1\nend\nr = C.new.get", .expected = .{ .num = 4 } },
        // A block's parameter ends with the block: after it, `f` is the method again.
        .{ .src = defs ++ "[1].each { |f| f }\nr = f -1", .expected = .{ .num = -1 } },
    });
}

test "Stdlib: each primitive's Signature lists exactly the keywords it accepts" {
    // `kupcad check` reads the Signature; a keyword added to a primitive but not to it would
    // drift silently. The unknown-keyword error lists what the primitive really accepts.
    const manifest = @import("manifest.zig");
    var checked: usize = 0;
    inline for (manifest.global_functions) |f| {
        if (f.signature) |sig| {
            const call = if (comptime std.mem.eql(u8, f.name, "text")) "text(\"A\", zz_unknown: 1)" else f.name ++ "(zz_unknown: 1)";
            comptime var accepted: []const u8 = "";
            inline for (sig.keywords, 0..) |k, i| accepted = accepted ++ (if (i == 0) "" else ", ") ++ k;
            // A primitive with no keywords (line, polyline) says so
            const expected = if (sig.keywords.len == 0) "ArgumentError: " ++ f.name ++ " takes no keywords" else "ArgumentError: " ++ f.name ++ " does not take a keyword 'zz_unknown' (it accepts: " ++ accepted ++ ")";
            try expectScripts(&.{.{ .src = comptime rescued(call), .expected = .{ .str = expected } }});
            checked += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 18), checked);
}

test "Stdlib: each method's Signature lists exactly the keywords it accepts" {
    // The editor's hints and `kupcad check` read the Signature, so it must be what the
    // method parses. Sketch methods are called on a square, the rest on a cube.
    const manifest = @import("manifest.zig");
    const counted = [_][]const u8{ "repeat_linear", "repeat_polar" }; // a count comes first
    var checked: usize = 0;
    inline for (manifest.mesh_methods) |m| {
        if (m.signature.keywords.len > 0) {
            const receiver = comptime if (m.on == .sketches) "square(1)" else "cube(1)";
            const leading = comptime if (isOneOf(m.name, &counted)) "2, " else "";
            comptime var accepted: []const u8 = "";
            inline for (m.signature.keywords, 0..) |k, i| accepted = accepted ++ (if (i == 0) "" else ", ") ++ k;
            try expectScripts(&.{.{
                .src = comptime rescued(receiver ++ "." ++ m.name ++ "(" ++ leading ++ "zz_unknown: 1)"),
                .expected = .{ .str = "ArgumentError: " ++ m.name ++ " does not take a keyword 'zz_unknown' (it accepts: " ++ accepted ++ ")" },
            }});
            checked += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 19), checked); // export_obj counts since its mtl: became a keyword, round_edges since it was added
}

test "Stdlib: each Signature's sizes and single name parameters it takes" {
    // A size or a single that names no parameter is a check that never runs and a hint for a
    // keyword no call can give (cube's `single` named a keyword cube didn't take)
    const manifest = @import("manifest.zig");
    var checked: usize = 0;
    inline for (manifest.global_functions) |f| {
        if (f.signature) |sig| {
            try expectNamesParameters(f.name, sig.*);
            checked += 1;
        }
    }
    inline for (manifest.mesh_methods ++ manifest.path_methods ++ manifest.assembly_methods) |m| {
        try expectNamesParameters(m.name, m.signature.*);
        checked += 1;
    }
    try std.testing.expect(checked > 100);
}

fn expectNamesParameters(name: []const u8, sig: Signature) !void {
    for ([_][]const []const u8{ sig.sizes, sig.solid_sizes }) |sizes| for (sizes) |size| {
        if (!isListed(sig.positional, size) and !isListed(sig.keywords, size)) {
            std.debug.print("{s}: the size '{s}' is no parameter\n", .{ name, size });
            return error.TestUnexpectedResult;
        }
    };
    if (sig.single) |single| if (!isListed(sig.keywords, single)) {
        std.debug.print("{s}: the single '{s}' is no keyword\n", .{ name, single });
        return error.TestUnexpectedResult;
    };
}

fn isListed(list: []const []const u8, name: []const u8) bool {
    for (list) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

test "Stdlib: each size a Signature declares is refused at zero when the script runs" {
    // The lint flags a size of zero by the Signature (nonpositive-size); common.checkArguments
    // refuses it by the same list before the native runs, so a built-in whose wrapper skipped
    // the check would take what the lint says it won't. Each size is given as 0 alone: by
    // keyword, or at its place with 1 before it when it is positional only.
    const manifest = @import("manifest.zig");
    var checked: usize = 0;
    inline for (manifest.global_functions) |f| {
        if (f.signature) |sig| inline for (sig.sizes) |size| {
            try expectSizeRefused(f.name, comptime f.name ++ "(" ++ sizeArguments(sig.*, size) ++ ")", size);
            checked += 1;
        };
    }
    const tables = .{
        .{ manifest.mesh_methods, "cube(1)", "square(1)" },
        .{ manifest.path_methods, "line([0, 0], [1, 0])", "line([0, 0], [1, 0])" },
        .{ manifest.assembly_methods, "assemble(name: \"a\", parts: [cube(1)])", "assemble(name: \"a\", parts: [cube(1)])" },
    };
    inline for (tables) |table| {
        inline for (table[0]) |m| {
            const receiver = comptime if (m.on == .sketches) table[2] else table[1];
            inline for (m.signature.sizes) |size| {
                try expectSizeRefused(m.name, comptime receiver ++ "." ++ m.name ++ "(" ++ sizeArguments(m.signature.*, size) ++ ")", size);
                checked += 1;
            }
            // On a Solid: a sketch's own may be negative (offset)
            if (comptime m.on != .sketches) inline for (m.signature.solid_sizes) |size| {
                try expectSizeRefused(m.name, comptime table[1] ++ "." ++ m.name ++ "(" ++ sizeArguments(m.signature.*, size) ++ ")", size);
                checked += 1;
            };
        }
    }
    try std.testing.expect(checked > 30);
}

/// The arguments that give `size` as 0 and nothing else that is checked.
fn sizeArguments(comptime sig: Signature, comptime size: []const u8) []const u8 {
    if (isListed(sig.keywords, size)) return size ++ ": 0";
    var args: []const u8 = "";
    for (sig.positional) |p| {
        if (std.mem.eql(u8, p, size)) return args ++ "0";
        args = args ++ "1, ";
    }
    unreachable; // a size is a parameter (the test above)
}

fn expectSizeRefused(comptime name: []const u8, comptime call: []const u8, comptime size: []const u8) !void {
    expectScripts(&.{.{
        .src = comptime rescued(call),
        .expected = .{ .str = "ValueError: " ++ name ++ " expects " ++ size ++ " to be a finite number greater than zero, got 0" },
    }}) catch |err| {
        std.debug.print("{s} took {s} at 0: {s}\n", .{ name, size, call });
        return err;
    };
}

fn isOneOf(comptime name: []const u8, comptime names: []const []const u8) bool {
    for (names) |n| {
        if (std.mem.eql(u8, n, name)) return true;
    }
    return false;
}

test "Stdlib: for walks an Array, a Range or a Map, as Ruby's does" {
    // `for` was a syntax error.
    try expectScripts(&.{
        .{ .src = "r = []\nfor x in [3, 1, 2]\n  r.push(x * 10)\nend", .expected = .{ .nums = &.{ 30, 10, 20 } } },
        // Ranges yield what Range#each does: exclusive ends, steps, negative steps, floats.
        .{ .src = "r = []\nfor i in 0...3\n  r.push(i)\nend", .expected = .{ .nums = &.{ 0, 1, 2 } } },
        .{ .src = "r = []\nfor i in (0..1).step(0.25)\n  r.push(i)\nend", .expected = .{ .nums = &.{ 0, 0.25, 0.5, 0.75, 1 } } },
        .{ .src = "r = []\nfor i in (3..1).step(-1)\n  r.push(i)\nend", .expected = .{ .nums = &.{ 3, 2, 1 } } },
        // A Map yields [key, value] pairs; several variables spread each element.
        .{ .src = "r = []\nfor k, v in { a: 1, b: 2 }\n  r.push(\"#{k.to_s}#{v}\")\nend\nr = r.join(\",\")", .expected = .{ .str = "a1,b2" } },
        // As a block's walk of it: the keys there when the loop began, a deleted one passed
        // over (deleting the one given skipped the next), an added one not given
        .{ .src = "h = { 1 => :a, 2 => :b, 3 => :c, 4 => :d }\nr = []\nfor k, v in h\n  r.push(k)\n  h.delete(k)\n  h[k + 10] = v\nend", .expected = .{ .nums = &.{ 1, 2, 3, 4 } }, .gc_stress = true },
        .{ .src = "h = { 1 => 10, 2 => 20, 3 => 30 }\nr = []\nfor k, v in h\n  h.delete(3)\n  h[2] = 99\n  r.push(v)\nend", .expected = .{ .nums = &.{ 10, 99 } } },
        .{ .src = "r = 0\nfor x, y in [[1, 2], [3, 4]]\n  r += x * y\nend", .expected = .{ .num = 14 } },
        .{ .src = "r = []\nfor head, *tail in [[1, 2, 3]]\n  r = tail\nend", .expected = .{ .nums = &.{ 2, 3 } } },
        // One variable takes the element whole.
        .{ .src = "r = nil\nfor pair in [[1, 2]]\n  r = pair\nend", .expected = .{ .nums = &.{ 1, 2 } } },
        // Nested loops.
        .{ .src = "r = []\nfor i in 1..2\n  for j in 1..2\n    r.push(i * 10 + j)\n  end\nend", .expected = .{ .nums = &.{ 11, 12, 21, 22 } } },
        // An Array is read live, so elements pushed during the loop are visited too.
        .{ .src = "a = [1]\nr = []\nfor x in a\n  a.push(x + 1) if x < 3\n  r.push(x)\nend", .expected = .{ .nums = &.{ 1, 2, 3 } } },
    });
}

test "Stdlib: for's value, break, next and return behave as in Ruby" {
    try expectScripts(&.{
        // The loop's value is what it iterated, or what break passes.
        .{ .src = "r = for x in [1, 2]\nend", .expected = .{ .nums = &.{ 1, 2 } } },
        .{ .src = "r = for x in [1, 2, 3]\n  break x * 10 if x == 2\nend", .expected = .{ .num = 20 } },
        .{ .src = "r = []\nfor i in 0...6\n  next if i % 2 == 1\n  r.push(i)\nend", .expected = .{ .nums = &.{ 0, 2, 4 } } },
        // return leaves the method, not just the loop (a block's return is block-local).
        .{ .src = "def f\n  for i in 1..5\n    return i if i == 3\n  end\n  0\nend\nr = f", .expected = .{ .num = 3 } },
        // No scope: the variables stay, at the top level and in a method.
        .{ .src = "for i in [7, 8]\nend\nr = i", .expected = .{ .num = 8 } },
        .{ .src = "def g\n  for a, b in [[1, 2]]\n    c = a + b\n  end\n  [a, b, c]\nend\nr = g", .expected = .{ .nums = &.{ 1, 2, 3 } } },
        .{ .src = "f = ->(xs) {\n  t = 0\n  for x in xs\n    t += x\n  end\n  t\n}\nr = f.call([1, 2, 3])", .expected = .{ .num = 6 } },
        // An empty iterable runs nothing.
        .{ .src = "r = 5\nfor x in []\n  r = 0\nend", .expected = .{ .num = 5 } },
    });
}

test "Stdlib: for rejects what it can't iterate" {
    try expectScripts(&.{
        .{ .src = comptime rescued("for x in 5\n  end"), .expected = .{ .str = "TypeError: for expects an Array, a Range, a Map or a JsonObject, got Number" } },
        .{ .src = comptime rescued("for x in \"abc\"\n  end"), .expected = .{ .str = "TypeError: for expects an Array, a Range, a Map or a JsonObject, got String" } },
        .{ .src = comptime rescued("for x in 1..Number::INFINITY\n  end"), .expected = .{ .str = "ValueError: for requires finite bounds and step, got 1..Infinity step 1" } },
    });
}

test "Stdlib: a Symbol reads as its name, and inspects with its colon" {
    // Interpolation, join and puts kept the colon: "#{:m3}" was ":m3".
    try expectScripts(&.{
        .{ .src = "r = \"#{:m3} #{[:a, :b].join(\"-\")} #{:c.to_s}\"", .expected = .{ .str = "m3 a-b c" } },
        .{ .src = "r = \"#{:m3.inspect} #{[:a].inspect} #{{ k: :v }.inspect}\"", .expected = .{ .str = ":m3 [:a] {k: :v}" } },
        // Quoted, as written, when `:name` wouldn't read it back: `:"a b"` inspected as `:a b`
        .{ .src = "r = [:\"a b\", :\"a\\\"b\", :\"\", :if, :a?, :x=, :@a, :\"1a\"].inspect", .expected = .{ .str = "[:\"a b\", :\"a\\\"b\", :\"\", :if, :a?, :x=, :@a, :\"1a\"]" } },
        .{ .src = "r = %i[a-b c].inspect", .expected = .{ .str = "[:\"a-b\", :c]" } },
        .{ .src = "r = { :\"a b\" => 1, k: 2, :if => 3 }.inspect", .expected = .{ .str = "{:\"a b\" => 1, k: 2, :if => 3}" } },
    });
}

test "Stdlib: calling a value that isn't callable names what it is" {
    // As in Ruby, `a 2` is a call even when `a` is a variable; the error used to be just
    // "Can only call functions and classes."
    try expectScripts(&.{
        .{ .src = comptime rescued("a = 1\n  b = a 2"), .expected = .{ .str = "TypeError: a Number can't be called; only methods, built-ins and classes take arguments" } },
        .{ .src = comptime rescued("s = \"x\"\n  s(1)"), .expected = .{ .str = "TypeError: a String can't be called; only methods, built-ins and classes take arguments" } },
    });
}

test "Stdlib: Number answers parity, sign and range questions" {
    try expectScripts(&.{
        .{ .src = "r = [3.odd?, 4.odd?, 4.even?, -3.odd?, 0.even?].inspect", .expected = .{ .str = "[true, false, true, true, true]" } },
        .{ .src = "r = [0.zero?, 2.zero?, 2.positive?, -2.positive?, -2.negative?, 0.negative?].inspect", .expected = .{ .str = "[true, false, true, false, true, false]" } },
        .{ .src = "r = [5.integer?, 5.0.integer?, 2.5.integer?, Number::INFINITY.integer?].inspect", .expected = .{ .str = "[true, true, false, false]" } },
        .{ .src = "r = [1.finite?, Number::INFINITY.finite?, Number::NAN.nan?, 1.nan?, (-Number::INFINITY).infinite?].inspect", .expected = .{ .str = "[true, false, true, false, true]" } },
        .{ .src = "r = [7.clamp(0, 5), -1.clamp(0, 5), 3.clamp(0, 5), 3.between?(1, 5), 6.between?(1, 5), 5.between?(1, 5)].inspect", .expected = .{ .str = "[5, 0, 3, true, false, true]" } },
        .{ .src = comptime rescued("2.5.odd?"), .expected = .{ .str = "ValueError: odd? requires an integer, got 2.5" } },
        .{ .src = comptime rescued("1.clamp(5, 0)"), .expected = .{ .str = "ArgumentError: clamp needs its low bound first, got 5 and 0" } },
        .{ .src = "r = Number::EPSILON < 1e-15 && 1 + Number::EPSILON > 1", .expected = .{ .boolean = true } },
    });
}

test "Stdlib: Number#divmod gives the floored quotient and % 's remainder, truncate cuts toward zero" {
    // As Ruby: q * d + r is the number, and r takes the divisor's sign
    try expectScripts(&.{
        .{ .src = "r = [7.divmod(2), (-7).divmod(2), 7.divmod(-2), 7.5.divmod(2), 6.divmod(3)].inspect", .expected = .{ .str = "[[3, 1], [-4, 1], [-4, -1], [3, 1.5], [2, 0]]" } },
        .{ .src = "q, r = 100.divmod(7)\nr = q * 7 + r", .expected = .{ .num = 100 } },
        .{ .src = comptime rescued("5.divmod(0)"), .expected = .{ .str = "ZeroDivisionError: divmod by zero" } },
        .{ .src = comptime rescued("1e308.divmod(1e-308)"), .expected = .{ .str = "RangeError: divmod of 1e308 by 1e-308 has no finite result" } },
        .{ .src = comptime rescued("5.divmod(\"2\")"), .expected = .{ .str = "TypeError: Number#divmod expects a number for argument 1, got String" } },
        .{ .src = "r = [3.789.truncate, (-3.789).truncate, 3.789.truncate(2), (-3.789).truncate(1), 1234.truncate(-2), 5.truncate(400)].inspect", .expected = .{ .str = "[3, -3, 3.78, -3.7, 1200, 5]" } },
        .{ .src = comptime rescued("1.5.truncate(Number::INFINITY)"), .expected = .{ .str = "ValueError: truncate: the number of decimals must be finite, got Infinity" } },
    });
}

test "Stdlib: Math has degree trigonometry, exact at the angles CAD uses most" {
    // In radians, cos(90 degrees) is 6.1e-17, enough to leave a sliver between two parts.
    try expectScripts(&.{
        .{ .src = "r = [Math.sind(0), Math.sind(30), Math.sind(90), Math.sind(150), Math.sind(180), Math.sind(270), Math.sind(-90), Math.sind(450)].inspect", .expected = .{ .str = "[0, 0.5, 1, 0.5, 0, -1, -1, 1]" } },
        .{ .src = "r = [Math.cosd(0), Math.cosd(60), Math.cosd(90), Math.cosd(180), Math.cosd(-90)].inspect", .expected = .{ .str = "[1, 0.5, 0, -1, 0]" } },
        .{ .src = "r = [Math.tand(0), Math.tand(45), Math.tand(135), Math.tand(-45)].inspect", .expected = .{ .str = "[0, 1, -1, -1]" } },
        .{ .src = "r = [Math.asind(0.5), Math.asind(1), Math.acosd(0), Math.acosd(-1), Math.atand(1), Math.atand(-1)].inspect", .expected = .{ .str = "[30, 90, 90, 180, 45, -45]" } },
        .{ .src = "r = [Math.atan2d(1, 1), Math.atan2d(1, -1), Math.atan2d(0, -3), Math.atan2d(-2, 0), Math.atan2d(0, 0)].inspect", .expected = .{ .str = "[45, 135, 180, -90, 0]" } },
        // Away from those angles they agree with the radian functions.
        .{ .src = "r = Math.close?(Math.sind(20), Math.sin(Math.deg2rad(20)), 1e-15) && Math.close?(Math.atand(0.3), Math.rad2deg(Math.atan(0.3)), 1e-12)", .expected = .{ .boolean = true } },
        // An angle a quarter turn adds nothing to is its sine's and its cosine's alike
        .{ .src = "r = [1e17, -1e19, 1e300].all? { |a| Math.close?(Math.sind(a) ** 2 + Math.cosd(a) ** 2, 1, 1e-12) }", .expected = .{ .boolean = true } },
        .{ .src = "r = cube(10).rotate(1e17, 1e19, 1e30).volume", .expected = .{ .num = 1000 } },
        .{ .src = comptime rescued("Math.tand(90)"), .expected = .{ .str = "MathError: Math.tand(90) has no real result" } },
        .{ .src = comptime rescued("Math.asind(2)"), .expected = .{ .str = "MathError: Math.asind(2) has no real result" } },
    });
}

test "Stdlib: Math has the logarithms, roots and constants a CAD script needs" {
    try expectScripts(&.{
        .{ .src = "r = [Math.log(8, 2), Math.log10(1000), Math.log2(8), Math.exp(0), Math.cbrt(27), Math.cbrt(-8)].inspect", .expected = .{ .str = "[3, 3, 3, 1, 3, -2]" } },
        .{ .src = "r = Math.close?(Math.log(Math::E), 1) && Math.close?(Math.atan(1) * 4, Math::PI) && Math::TAU == 2 * Math::PI", .expected = .{ .boolean = true } },
        // hypot takes any number of components: a 3D distance.
        .{ .src = "r = [Math.hypot(3, 4), Math.hypot(1, 2, 2), Math.hypot(-5), Math.hypot].inspect", .expected = .{ .str = "[5, 3, 5, 0]" } },
        .{ .src = comptime rescued("Math.log(0)"), .expected = .{ .str = "RangeError: Math.log(0) is infinite" } },
        .{ .src = comptime rescued("Math.log(-1)"), .expected = .{ .str = "MathError: Math.log(-1) has no real result" } },
        .{ .src = comptime rescued("Math.log(8, 1)"), .expected = .{ .str = "RangeError: Math.log(8, 1) is infinite" } },
        .{ .src = comptime rescued("Math.exp(1000)"), .expected = .{ .str = "RangeError: Math.exp(1000) is infinite" } },
        .{ .src = comptime rescued("Math.hypot(3, \"4\")"), .expected = .{ .str = "TypeError: Math.hypot expects a number for argument 2, got String" } },
    });
}

test "Stdlib: Math has modelling helpers: snap, remap, smoothstep, close? and gcd/lcm" {
    try expectScripts(&.{
        .{ .src = "r = [Math.snap(12.3, 0.5), Math.snap(12.2, 0.5), Math.snap(-7, 5), Math.snap(7.5, 5)].inspect", .expected = .{ .str = "[12.5, 12, -5, 10]" } },
        .{ .src = "r = [Math.remap(5, 0, 10, 100, 200), Math.remap(15, 0, 10, 0, 1), Math.remap(2, 0, 4, 10, 0)].inspect", .expected = .{ .str = "[150, 1.5, 5]" } },
        .{ .src = "r = [Math.smoothstep(0, 10, -1), Math.smoothstep(0, 10, 5), Math.smoothstep(0, 10, 11), Math.smoothstep(0, 10, 2.5)].inspect", .expected = .{ .str = "[0, 0.5, 1, 0.15625]" } },
        .{ .src = "r = [Math.close?(0.1 + 0.2, 0.3), 0.1 + 0.2 == 0.3, Math.close?(1, 1.01), Math.close?(1, 1.01, 0.05)].inspect", .expected = .{ .str = "[true, false, false, true]" } },
        .{ .src = "r = [Math.gcd(48, 18), Math.gcd(-12, 8), Math.gcd(0, 5), Math.lcm(4, 6), Math.lcm(0, 6)].inspect", .expected = .{ .str = "[6, 4, 5, 12, 0]" } },
        .{ .src = comptime rescued("Math.snap(3, 0)"), .expected = .{ .str = "ValueError: Math.snap step must be a finite number greater than zero, got 0" } },
        .{ .src = comptime rescued("Math.remap(1, 2, 2, 0, 1)"), .expected = .{ .str = "ValueError: Math.remap needs a range of two different numbers, got 2 and 2" } },
        .{ .src = comptime rescued("Math.close?(1, 2, -1)"), .expected = .{ .str = "ValueError: Math.close? tolerance must be zero or more, got -1" } },
        .{ .src = comptime rescued("Math.gcd(2.5, 5)"), .expected = .{ .str = "ValueError: Math.gcd requires an integer, got 2.5" } },
    });
}

test "Stdlib: cube and square take their sizes as an Array, regular_polygon its size across flats" {
    try expectScripts(&.{
        .{ .src = "r = cube([1, 2, 3]).bbox.size", .expected = .{ .nums = &.{ 1, 2, 3 } } },
        .{ .src = "r = cube([1, 2, 3], true).bbox.min", .expected = .{ .nums = &.{ -0.5, -1, -1.5 } } },
        .{ .src = "r = cube(size: [4, 5, 6]).bbox.size", .expected = .{ .nums = &.{ 4, 5, 6 } } },
        .{ .src = "r = cube([2, 2, 2], round_r: 0.5).bbox.size", .expected = .{ .nums = &.{ 2, 2, 2 } } },
        .{ .src = "r = square([2, 3]).bbox.size", .expected = .{ .nums = &.{ 2, 3, 0 } } },
        .{ .src = "r = square(size: [2, 3], center: true).bbox.min", .expected = .{ .nums = &.{ -1, -1.5, 0 } } },
        .{ .src = comptime rescued("cube([1, 2])"), .expected = .{ .str = "ValueError: cube expects the size to have 3 numbers, got 2" } },
        .{ .src = comptime rescued("cube([1, -2, 3])"), .expected = .{ .str = "ValueError: cube expects y to be a finite number greater than zero, got -2" } },
        .{ .src = comptime rescued("cube(size: \"x\")"), .expected = .{ .str = "TypeError: cube expects a number or an Array of sizes for size, got String" } },
        .{ .src = comptime rescued("cube([1, 2, 3], true, 5)"), .expected = .{ .str = "ArgumentError: cube takes its sizes as an Array or as x, y, z: [w, d, h] and center, got 3 positional arguments" } },
        // A keyword overrides a positional size, as it does a positional number
        .{ .src = "r = square([1, 2], x: 3).bbox.size", .expected = .{ .nums = &.{ 3, 2, 0 } } },
        // A hex nut by its wrench size: flats 10 apart, corners 10 / cos 30° apart
        .{ .src = "s = regular_polygon(6, across_flats: 10).bbox.size\nr = [s[0].round(9), s[1].round(9)]", .expected = .{ .nums = &.{ 11.547005384, 10 } } },
        .{ .src = comptime rescued("regular_polygon(5, across_flats: 10)"), .expected = .{ .str = "ArgumentError: regular_polygon takes across_flats: with an even number of sides (a hex nut's 6), got 5" } },
        .{ .src = comptime rescued("regular_polygon(6, r: 5, across_flats: 10)"), .expected = .{ .str = "ArgumentError: regular_polygon takes r or across_flats, not both" } },
        .{ .src = comptime rescued("regular_polygon(6, across_flats: -1)"), .expected = .{ .str = "ValueError: regular_polygon expects across_flats to be a finite number greater than zero, got -1" } },
    });
}

test "Stdlib: a polyhedron's faces have three corners or more, a concave one cut along its inside" {
    const BOX = "pts = [[0,0,0],[1,0,0],[1,1,0],[0,1,0],[0,0,1],[1,0,1],[1,1,1],[0,1,1]]\nquads = [[0,3,2,1],[4,5,6,7],[0,1,5,4],[1,2,6,5],[2,3,7,6],[3,0,4,7]]\n";
    // An L-shaped prism: its caps are concave hexagons, its sides quads
    const L = "l = [[0,0],[2,0],[2,1],[1,1],[1,2],[0,2]]\npts = l.map { |(x, y)| [x, y, 0] } + l.map { |(x, y)| [x, y, 1] }\nsides = (0...6).map { |i| [i, (i + 1) % 6, (i + 1) % 6 + 6, i + 6] }\n";
    try expectScripts(&.{
        .{ .src = BOX ++ "r = polyhedron(pts, quads).volume", .expected = .{ .num = 1 } },
        .{ .src = L ++ "r = polyhedron(pts, [[5, 4, 3, 2, 1, 0], [6, 7, 8, 9, 10, 11]] + sides).volume", .expected = .{ .num = 3 } },
        .{ .src = comptime BOX ++ rescued("polyhedron(pts, [[0, 1]] + quads)"), .expected = .{ .str = "ValueError: polyhedron face 0 has 2 corners; a face has at least 3" } },
        .{ .src = comptime BOX ++ rescued("polyhedron(pts, [[0, 1, 1, 2]] + quads)"), .expected = .{ .str = "ValueError: polyhedron face 0 has point 1 twice" } },
        .{ .src = comptime rescued("polyhedron([[0,0,0],[1,0,0],[2,0,0],[3,0,0],[0,1,1]], [[0, 1, 2, 3], [0, 1, 4], [1, 2, 4], [2, 3, 4], [3, 0, 4]])"), .expected = .{ .str = "ValueError: polyhedron face 0 encloses no area: its corners are in a line" } },
        .{ .src = comptime BOX ++ rescued("polyhedron(pts, [[0, 1, 9, 4]] + quads)"), .expected = .{ .str = "ValueError: polyhedron face index 9 is out of range (0..8)" } },
        .{ .src = comptime BOX ++ rescued("polyhedron(pts, [[0, 1, :a, 4]] + quads)"), .expected = .{ .str = "TypeError: polyhedron expects a number for a point index (face 0, entry 2), got Symbol" } },
    });
}

test "Stdlib: rotate turns about a point or about any axis, and a copy turned so is the same part" {
    try expectScripts(&.{
        .{ .src = "r = cube(1).rotate(90).bbox.min", .expected = .{ .nums = &.{ -1, 0, 0 } } },
        .{ .src = "r = cube(1).rotate(90, about: [1, 0, 0]).bbox.min", .expected = .{ .nums = &.{ 0, -1, 0 } } },
        .{ .src = "r = cube(1).rotate(0, 0, 90, about: [1, 0]).bbox.min", .expected = .{ .nums = &.{ 0, -1, 0 } } },
        .{ .src = "r = cube(1).rotate(90, axis: [1, 0, 0]).bbox.min", .expected = .{ .nums = &.{ 0, -1, 0 } } },
        // A third of a turn about the diagonal takes x to y
        .{ .src = "r = cube([2, 1, 1]).rotate(120, axis: [1, 1, 1]).bbox.size", .expected = .{ .nums = &.{ 1, 2, 1 } } },
        .{ .src = "r = cube(1).rotate(angle: 45, axis: [0, 0, 1]).bbox.size.map { |v| v.round(9) }", .expected = .{ .nums = &.{ 1.414213562, 1.414213562, 1 } } },
        .{ .src = "r = cube(1).rotate(angle: 90).bbox.min", .expected = .{ .nums = &.{ -1, 0, 0 } } },
        .{ .src = "r = square(1).rotate(90, about: [1, 0]).bbox.min.map { |v| v.round(9) }", .expected = .{ .nums = &.{ 0, -1, 0 } } },
        .{ .src = "r = line([0, 0], [1, 0]).rotate(90, about: [1, 0]).start.map { |v| v.round(9) }", .expected = .{ .nums = &.{ 1, -1 } } },
        // Turned about an axis, a copy is still a rotate: one part, two copies
        .{ .src = "c = cube([3, 2, 1]).named(\"block\")\nr = assemble(name: \"k\", parts: [c, c.rotate(70, axis: [1, 1, 0]).translate(9, 0, 0)]).bom.map { |row| row[:count] }", .expected = .{ .nums = &.{2} } },
        .{ .src = comptime rescued("square(1).rotate(90, axis: [1, 0, 0])"), .expected = .{ .str = "ArgumentError: rotate: a Sketch turns about z only (it lies in the XY plane), so it takes no axis:" } },
        .{ .src = comptime rescued("cube(1).rotate(1, 2, axis: [0, 0, 1])"), .expected = .{ .str = "ArgumentError: rotate takes an angle with axis:, or angles x, y and z, not both" } },
        .{ .src = comptime rescued("cube(1).rotate(axis: [0, 0, 1])"), .expected = .{ .str = "ArgumentError: rotate with axis: needs the angle to turn by, in degrees" } },
        .{ .src = comptime rescued("cube(1).rotate(45, axis: [0, 0, 0])"), .expected = .{ .str = "ValueError: rotate expects a non-zero axis, got [0, 0, 0]" } },
        .{ .src = comptime rescued("square(1).rotate(90, about: [1, 0, 2])"), .expected = .{ .str = "ValueError: rotate: a Sketch turns about a point [x, y] (it lies in the XY plane), got z 2" } },
        .{ .src = comptime rescued("cube(1).rotate(angle: 45, z: 3)"), .expected = .{ .str = "ArgumentError: rotate takes angle: (about z, or axis:) or angles x, y and z, not both" } },
        .{ .src = comptime rescued("square(1).rotate(10, 0, 0)"), .expected = .{ .str = "ValueError: a Sketch can only rotate about z (it lies in the XY plane), got x 10 and y 0; extrude it to tilt it" } },
    });
}

test "Stdlib: a plane's normal as an Array or keywords, a helix by pitch or turns, revolve's angle:" {
    try expectScripts(&.{
        // Every form of the plane z = 5
        .{ .src = "r = cube(10).trim_by_plane(0, 0, 1, 5).bbox.min[2].round(9)", .expected = .{ .num = 5 } },
        .{ .src = "r = cube(10).trim_by_plane([0, 0, 1], 5).bbox.min[2].round(9)", .expected = .{ .num = 5 } },
        .{ .src = "r = cube(10).trim_by_plane(nz: 1, offset: 5).bbox.min[2].round(9)", .expected = .{ .num = 5 } },
        .{ .src = "r = cube(10).trim_by_plane(normal: [0, 0, -1], offset: -5).bbox.max[2]", .expected = .{ .num = 5 } },
        .{ .src = "r = cube(10).split_by_plane([0, 0, 1], 5).map { |p| p.volume.round(6) }", .expected = .{ .nums = &.{ 500, 500 } } },
        .{ .src = "r = cube(10).split_by_plane(normal: [0, 0, 1], offset: 2).map { |p| p.volume.round(6) }", .expected = .{ .nums = &.{ 800, 200 } } },
        .{ .src = comptime rescued("cube(10).trim_by_plane"), .expected = .{ .str = "ArgumentError: trim_by_plane needs the plane's normal: nx, ny, nz, or an Array [nx, ny, nz]" } },
        .{ .src = comptime rescued("cube(10).trim_by_plane([0, 0, 1], normal: [0, 1, 0])"), .expected = .{ .str = "ArgumentError: trim_by_plane takes the normal once, as an Array or normal:" } },
        .{ .src = comptime rescued("cube(10).split_by_plane(normal: [0, 0, 1], nz: 1)"), .expected = .{ .str = "ArgumentError: split_by_plane takes normal: or nx, ny, nz, not both" } },
        // pitch 5 over 10 is two turns, the same solid as twist: 720
        .{ .src = "p = square(2).translate(5, 0)\nr = p.helix(10, pitch: 5).volume.round(6) == p.helix(10, 720).volume.round(6) && p.helix(10, turns: 2).volume.round(6) == p.helix(10, 720).volume.round(6)", .expected = .{ .boolean = true } },
        // `slices:` is per turn, as `segments:` is: a helix of 16 turns with 8 a turn is as
        // smooth as one of 2 turns with 8 a turn; 8 slices in all was a mangled coil
        .{ .src = "p = square(2).translate(5, 0)\nr = (p.helix(32, pitch: 2, slices: 8).volume / 16 - p.helix(4, pitch: 2, slices: 8).volume / 2).abs < 0.01", .expected = .{ .boolean = true } },
        .{ .src = "r = square(2).translate(5, 0).extrude(10, twist: 720, slices: 4).genus", .expected = .{ .num = 0 } },
        .{ .src = comptime rescued("square(2).helix(10, twist: 90, pitch: 5)"), .expected = .{ .str = "ArgumentError: helix takes twist or pitch, not both" } },
        .{ .src = comptime rescued("square(2).helix(10, 90, turns: 1)"), .expected = .{ .str = "ArgumentError: helix takes its twist positionally or as pitch: or turns:, not both" } },
        .{ .src = comptime rescued("square(2).helix(10, pitch: 0)"), .expected = .{ .str = "ValueError: helix expects pitch to be a finite number greater than zero, got 0" } },
        .{ .src = "p = square(2).translate(5, 0)\nr = p.revolve(angle: 90).volume == p.revolve(deg: 90).volume", .expected = .{ .boolean = true } },
        .{ .src = comptime rescued("square(2).translate(5, 0).revolve(deg: 90, angle: 90)"), .expected = .{ .str = "ArgumentError: revolve takes deg or angle, not both" } },
    });
}

test "Stdlib: a solid's center of mass, its mass from its density, and whether two overlap" {
    try expectScripts(&.{
        .{ .src = "r = cube(2).center_of_mass", .expected = .{ .nums = &.{ 1, 1, 1 } } },
        .{ .src = "r = cube([4, 2, 2], true).translate(10, 0, 0).center_of_mass.map { |v| v.round(6) }", .expected = .{ .nums = &.{ 10, 0, 0 } } },
        // An L of two boxes balances nearer its corner, by volume
        .{ .src = "r = (cube([2, 1, 1]) + cube([1, 2, 1])).center_of_mass.map { |v| v.round(6) }", .expected = .{ .nums = &.{ 0.833333, 0.833333, 0.5 } } },
        .{ .src = "r = cylinder(r: 1, h: 4).center_of_mass.map { |v| v.round(6) }", .expected = .{ .nums = &.{ 0, 0, 2 } } },
        // Overlapping, touching face to face, apart
        .{ .src = "c = cube(2)\nr = [c.intersects?(c.translate(1, 0, 0)), c.intersects?(c.translate(2, 0, 0)), c.intersects?(c.translate(3, 0, 0))].inspect", .expected = .{ .str = "[true, false, false]" } },
        .{ .src = comptime rescued("cube(2).intersects?(5)"), .expected = .{ .str = "TypeError: intersects? expects a Solid to test against, got Number" } },
        // 1000 mm³ of aluminium
        .{ .src = "r = cube(10).material(density: 2.7).mass", .expected = .{ .num = 2.7 } },
        .{ .src = "p = cube(10).material(density: 2).named(\"plate\")\nr = assemble(name: \"k\", parts: [p, p.translate(20, 0, 0), cube(5).material(density: 8).named(\"weight\")]).mass", .expected = .{ .num = 5 } },
        .{ .src = comptime rescued("cube(10).mass"), .expected = .{ .str = "ValueError: mass: the Solid has no density; give it one with material(density:), in g/cm³" } },
        .{ .src = comptime rescued("assemble(name: \"k\", parts: [cube(10).named(\"plate\")]).mass"), .expected = .{ .str = "ValueError: mass: part 'plate' has no density; give it one with material(density:), in g/cm³" } },
        .{ .src = "CAD.config(engine: :brep)\nr = cube(1).center_of_mass.map { |v| v.round(6) }", .expected = .{ .nums = &.{ 0.5, 0.5, 0.5 } } },
    });
}

test "Stdlib: a B-Rep solid's center of mass is as exact as its volume (find qg: a mesh's, half a ring's at 3.8427)" {
    try expectScripts(&.{
        // Half a ring from r = 5 to 7: 4/(3π)·(7³ - 5³)/(7² - 5²)
        .{ .src = "CAD.config(engine: :brep)\nr = square(2, 1).translate(5, 0).revolve(180).center_of_mass.map { |v| v.round(9) }", .expected = .{ .nums = &.{ 0, 3.855086399, 0.5 } } },
        // Half a ball: 3/8 of its radius up
        .{ .src = "CAD.config(engine: :brep)\nr = (circle(r: 8) & square(8)).revolve.center_of_mass.map { |v| v.round(9) }", .expected = .{ .nums = &.{ 0, 0, 3 } } },
        // A room 2 wide off the middle of a cube of 10: (1000·5 - 8·2)/992, and 4 beside
        .{ .src = "CAD.config(engine: :brep)\nr = (cube(10) - cube(2).translate(1, 4, 4)).center_of_mass.map { |v| v.round(9) }", .expected = .{ .nums = &.{ 5.024193548, 5, 5 } } },
        // Two solids apart balance between them, by volume
        .{ .src = "CAD.config(engine: :brep)\nr = (cube(2) + cube(1).translate(9, 0, 0)).center_of_mass.map { |v| v.round(9) }", .expected = .{ .nums = &.{ 1.944444444, 0.944444444, 0.944444444 } } },
        // Far out, where a mesh's single precision holds 1/128
        .{ .src = "CAD.config(engine: :brep)\nr = cube(1).translate(100000.3, 0, 0).center_of_mass.map { |v| v.round(6) }", .expected = .{ .nums = &.{ 100000.8, 0.5, 0.5 } } },
        .{ .src = "CAD.config(engine: :brep)\n" ++ comptime rescued("cube(1).difference(cube(1)).center_of_mass"), .expected = .{ .str = "ValueError: center_of_mass: the Solid is empty, it has no volume to balance" } },
    });
}

test "Stdlib: an outline fills whichever way it runs, a figure eight in both its lobes" {
    // Clockwise, a polygon and a closed path were empty: the kernel's positive fill rule
    const SQUARE = "sq = [[0, 0], [10, 0], [10, 10], [0, 10]]\n";
    try expectScripts(&.{
        .{ .src = SQUARE ++ "r = polygon(sq.reverse).area", .expected = .{ .num = 100 } },
        .{ .src = SQUARE ++ "r = polyline(sq.reverse).close.area", .expected = .{ .num = 100 } },
        .{ .src = SQUARE ++ "r = polygon(sq.reverse).extrude(2).volume", .expected = .{ .num = 200 } },
        // By the even-odd rule, as polygon(paths:) fills its outlines: both triangles of a bow tie
        .{ .src = "r = polygon([[0, 0], [10, 10], [10, 0], [0, 10]]).area", .expected = .{ .num = 50 } },
    });
}

test "Stdlib: polygon rounds or cuts each of its corners, a concave one too" {
    const SQUARE = "sq = [[0, 0], [10, 0], [10, 10], [0, 10]]\n";
    const ELL = "ell = [[0, 0], [20, 0], [20, 5], [5, 5], [5, 20], [0, 20]]\n";
    try expectScripts(&.{
        // Each corner loses 4 - π to its quarter arc, drawn here in fine chords
        .{ .src = SQUARE ++ "r = (polygon(sq, round_r: 2, segments: 1024).area - (84 + 4 * Math::PI)).abs < 1e-3", .expected = .{ .boolean = true } },
        .{ .src = SQUARE ++ "r = polygon(sq, chamfer: 2).area", .expected = .{ .num = 92 } },
        // Either way round
        .{ .src = SQUARE ++ "r = polygon(sq.reverse, chamfer: 2).area", .expected = .{ .num = 92 } },
        // Five outer corners lose 4 - π each, the inner one gains it
        .{ .src = ELL ++ "r = (polygon(ell, round_r: 2, segments: 1024).area - (175 - 4 * (4 - Math::PI))).abs < 1e-3", .expected = .{ .boolean = true } },
        .{ .src = ELL ++ "r = polygon(ell, chamfer: 1).area", .expected = .{ .num = 175 - 2.5 + 0.5 } },
        // A square of 4 rounded by 2 is a circle: at 4 segments a turn, a diamond
        .{ .src = "r = polygon([[0, 0], [4, 0], [4, 4], [0, 4]], round_r: 2, segments: 4).area", .expected = .{ .num = 8 } },
        .{ .src = SQUARE ++ "r = polygon(sq, round_r: 2).bbox.size", .expected = .{ .nums = &.{ 10, 10, 0 } } },
        .{ .src = comptime rescued(SQUARE ++ "polygon(sq, round_r: 1, chamfer: 1)"), .expected = .{ .str = "ArgumentError: polygon takes round_r or chamfer, not both" } },
        .{ .src = comptime rescued(SQUARE ++ "polygon(sq, [[0, 1, 2, 3]], round_r: 1)"), .expected = .{ .str = "ArgumentError: polygon takes paths: or round_r:/chamfer:, not both yet" } },
        .{ .src = comptime rescued(SQUARE ++ "polygon(sq, chamfer: 0)"), .expected = .{ .str = "ValueError: polygon expects chamfer to be a finite number greater than zero, got 0" } },
        .{ .src = comptime rescued(SQUARE ++ "polygon(sq, round_r: 6)"), .expected = .{ .str = "ValueError: polygon: the side from point 0 is 10 long, too short for the corners at its ends, which take 12 of it (round_r = 6)" } },
        .{ .src = comptime rescued("polygon([[0, 0], [1, 0], [2, 0]], round_r: 0.1)"), .expected = .{ .str = "ValueError: polygon: the sides double back at point 0, [0, 0], where no corner can be rounded" } },
        .{ .src = comptime rescued("polygon([[0, 0], [0, 0], [1, 0], [0, 1]], chamfer: 0.1)"), .expected = .{ .str = "ValueError: polygon point 1 repeats the one before it, [0, 0]: round_r: and chamfer: need each side to have a length" } },
        .{ .src = comptime rescued("polygon([[0, 0], [1, 0], [0, 1], [0, 0]], chamfer: 0.1)"), .expected = .{ .str = "ValueError: polygon's last point repeats its first, [0, 0] (a polygon closes itself): round_r: and chamfer: need each side to have a length" } },
    });
}

test "Stdlib: a Sketch's hull is a Sketch, of the sketch alone or with others" {
    const ELL = "ell = [[0, 0], [20, 0], [20, 5], [5, 5], [5, 20], [0, 20]]\n";
    try expectScripts(&.{
        // The L's inner corner filled in: the 20 by 20 square less the triangle beyond the diagonal
        .{ .src = ELL ++ "r = polygon(ell).hull.area", .expected = .{ .num = 400 - 112.5 } },
        .{ .src = "r = square(1).hull(square(1).translate(3, 0)).area", .expected = .{ .num = 4 } },
        .{ .src = "r = square(1).hull([square(1).translate(3, 0), square(1).translate(0, 3)]).area", .expected = .{ .num = 16 - 4.5 } },
        .{ .src = "r = \"#{square(1).hull.class} #{cube(1).hull.class}\"", .expected = .{ .str = "Sketch Solid" } },
        .{ .src = comptime rescued("square(1).hull(cube(1))"), .expected = .{ .str = "TypeError: hull expects a Sketch or an Array of them for argument 1, got Solid" } },
        .{ .src = comptime rescued("cube(1).hull(square(1))"), .expected = .{ .str = "TypeError: hull expects a Solid or an Array of them for argument 1, got Sketch" } },
    });
}

test "Stdlib: a negative offset shrinks a Solid, and shell hollows a shape to walls of a thickness" {
    try expectScripts(&.{
        // Every side in by 1: a cube of 8, its edges sharp (the rounding is the concave edges')
        .{ .src = "r = cube(10).offset(-1).volume", .expected = .{ .num = 512 } },
        .{ .src = "r = cube(10).offset(delta: -1).bbox.min", .expected = .{ .nums = &.{ 1, 1, 1 } } },
        // An inner corner rounds by the sphere: a notched block shrunk keeps less than its sharp-cornered shrinking
        .{ .src = "n = cube(10) - cube(5).translate(5, 5, -1)\nr = n.offset(-1).volume < 8 * 8 * 8 - 3 * 3 * 8", .expected = .{ .boolean = true } },
        .{ .src = "r = cube(10).shell(1).volume", .expected = .{ .num = 1000 - 512 } },
        .{ .src = "r = cube(10).shell(thickness: 1, segments: 8).bbox.size", .expected = .{ .nums = &.{ 10, 10, 10 } } },
        // Walls thicker than half the part leave it whole
        .{ .src = "r = cube(10).shell(6).volume", .expected = .{ .num = 1000 } },
        .{ .src = "r = square(10).shell(1).area", .expected = .{ .num = 100 - 64 } },
        .{ .src = comptime rescued("cube(10).shell"), .expected = .{ .str = "ArgumentError: shell needs its walls' thickness: shell(thickness)" } },
    });
}

test "Stdlib: round_edges rounds a Solid's outer edges and keeps its size, its inner edges sharp" {
    // A rounded box: a cube of 8 grown by a ball of 1 (a^3 + 6a^2r + 3πar^2 + 4/3πr^3), less
    // what the sphere's facets cut off; offset(1) alone grew it to 12
    const exact = 512.0 + 6.0 * 64.0 + 3.0 * std.math.pi * 8.0 + 4.0 / 3.0 * std.math.pi;
    try expectScripts(&.{
        .{ .src = "r = cube(10).round_edges(1).bbox.size", .expected = .{ .nums = &.{ 10, 10, 10 } } },
        .{ .src = std.fmt.comptimePrint("v = cube(10).round_edges(r: 1, segments: 32).volume\nr = v < {d} && v > {d} * 0.98", .{ exact, exact }), .expected = .{ .boolean = true } },
        // A notch's inner edges stay sharp: the notch's floor is still at its depth, wall to wall
        .{ .src = "n = (cube(10) - cube([10, 4, 4]).translate(0, 3, 6)).round_edges(1)\nr = n.contains?([5, 3.05, 6.05])", .expected = .{ .boolean = false } },
        .{ .src = "n = (cube(10) - cube([10, 4, 4]).translate(0, 3, 6)).round_edges(1)\nr = n.contains?([5, 2.95, 6.05])", .expected = .{ .boolean = true } },
        .{ .src = comptime rescued("cube(10).round_edges"), .expected = .{ .str = "ArgumentError: round_edges needs the edges' radius: round_edges(r)" } },
        .{ .src = comptime rescued("cube(10).round_edges(-1)"), .expected = .{ .str = "ValueError: round_edges expects r to be a finite number greater than zero, got -1" } },
        .{ .src = comptime rescued("square(10).round_edges(1)"), .expected = .{ .str = "NoMethodError: undefined method 'round_edges' for Sketch" } },
        .{ .src = comptime rescued("cube(10).shell(0)"), .expected = .{ .str = "ValueError: shell expects thickness to be a finite number greater than zero, got 0" } },
        .{ .src = comptime rescued("cube(10).shell(1, join: :miter)"), .expected = .{ .str = "ArgumentError: shell does not take a keyword 'join' (it accepts: thickness, segments)" } },
        .{ .src = comptime rescued("line([0, 0], [1, 0]).shell(1)"), .expected = .{ .str = "NoMethodError: undefined method 'shell' for Path: a Path is open and encloses nothing: close it (.close) into a Sketch or give it a width (.stroke(w)) first" } },
    });
}

test "Stdlib: loft joins concave profiles, and runs through several sections at their heights" {
    const ELL = "ell = polygon([[0, 0], [20, 0], [20, 5], [5, 5], [5, 20], [0, 20]])\n";
    try expectScripts(&.{
        // An L to itself half the size: a frustum, h/3 (A + a + √(A a))
        .{ .src = ELL ++ "r = ell.loft(ell.scale(0.5), 10).volume", .expected = .{ .num = 10.0 / 3.0 * (175 + 43.75 + 87.5) } },
        .{ .src = ELL ++ "r = ell.loft(ell, -10).bbox.min", .expected = .{ .nums = &.{ 0, 0, -10 } } },
        // Through a section at 10 and one at 20: two prisms, stacked
        .{ .src = ELL ++ "r = square(4).loft([square(4), ell], [10, 20]).bbox.max", .expected = .{ .nums = &.{ 20, 20, 20 } } },
        .{ .src = "r = square(4).loft([square(4), square(4)], [10, 25]).volume", .expected = .{ .num = 16 * 25 } },
        .{ .src = comptime rescued("square(4).loft([square(4)], [10, 20])"), .expected = .{ .str = "ArgumentError: loft takes its sections as an Array and their heights as an Array of as many, got 1 section and 2 heights" } },
        .{ .src = comptime rescued("square(4).loft([square(4), square(2)], [10, 5])"), .expected = .{ .str = "ValueError: loft's heights rise from the base: height 1 is 5, not above 10" } },
        .{ .src = comptime rescued("square(4).loft([cube(1)], [10])"), .expected = .{ .str = "TypeError: loft expects a Sketch at index 0 of the sections, got Solid" } },
        .{ .src = comptime rescued("square(4).loft([square(4)], 10)"), .expected = .{ .str = "TypeError: loft expects an Array for heights, got Number" } },
    });
}

test "Stdlib: a Sketch sweeps along points in space, its frame turned only by the path's corners" {
    const PROFILE = "prof = square(2, center: true)\n";
    // A quarter of a circle of radius 1 in 16 chords (64 a turn), 2 wide: a corner's fill
    const wedge = 2 * 8 * @sin(2 * std.math.pi / 64.0);
    try expectScripts(&.{
        // Straight up, the profile's y along y: a 2 by 2 prism
        .{ .src = PROFILE ++ "b = prof.sweep([[0, 0, 0], [0, 0, 10]])\nr = [b.volume] + b.bbox.min + b.bbox.max", .expected = .{ .nums = &.{ 40, -1, -1, 0, 1, 1, 10 } } },
        // Along x, then up: the bend fills round below, as a turn in the plane does
        .{ .src = PROFILE ++ "r = prof.sweep([[0, 0, 0], [10, 0, 0], [10, 0, 10]], segments: 64).volume", .expected = .{ .num = 78 + wedge } },
        // Up, then along x: the profile turned with the corner stays 2 high
        .{ .src = PROFILE ++ "b = prof.sweep([[0, 0, 0], [0, 0, 10], [10, 0, 10]]).bbox\nr = b.min + b.max", .expected = .{ .nums = &.{ -1, -1, 0, 10, 1, 11 } } },
        // Points in the plane ([x, y]) sweep as the Path through them does
        .{ .src = PROFILE ++ "a = prof.sweep([[0, 0], [10, 0], [10, 10]], segments: 64).volume\nb = prof.sweep(polyline([[0, 0], [10, 0], [10, 10]]), segments: 64).volume\nr = a == b", .expected = .{ .boolean = true } },
        .{ .src = PROFILE ++ "r = prof.sweep([[0, 0, 0], [10, 0, 0], [10, 10, 0], [0, 10, 0], [0, 0, 0]], segments: 64).volume", .expected = .{ .num = 152 + 4 * wedge } },
        // A turn of a helix in 24 lines: the tube's area times their length
        .{ .src = "coil = (0..24).map { |i| a = i * 15.0; [10 * Math.cosd(a), 10 * Math.sind(a), a / 72] }\nc = circle(r: 1, segments: 32)\nv = c.sweep(coil, segments: 256).volume\nr = (v / (c.area * 24 * Math.sqrt((20 * Math.sind(7.5)) ** 2 + (5 / 24.0) ** 2)) - 1).abs < 1e-3", .expected = .{ .boolean = true } },
        // One solid, its pieces fused: a coil is a tube (genus 0), a closed loop off any
        // plane a ring (genus 1), the profile twisted along it to meet itself. Its pieces
        // only met, by faces each placed by its own transform, and came out as dozens
        .{ .src = "coil = (0..12).map { |i| a = i * 15.0; [10 * Math.cosd(a), 10 * Math.sind(a), a / 72] }\nt = circle(r: 1, segments: 16).sweep(coil)\nr = [t.genus, t.decompose.length]", .expected = .{ .nums = &.{ 0, 1 } } },
        .{ .src = PROFILE ++ "seam = (0..40).map { |i| t = i * 9.0; [10 * Math.cosd(t) + 3 * Math.cosd(3 * t), 10 * Math.sind(t) - 3 * Math.sind(3 * t), 4 * Math.sind(2 * t)] }\nring = prof.scale(0.5).sweep(seam)\nr = [ring.genus, ring.decompose.length]", .expected = .{ .nums = &.{ 1, 1 } } },
        .{ .src = comptime rescued(PROFILE ++ "prof.sweep([[0, 0, 0]])"), .expected = .{ .str = "ValueError: sweep needs at least 2 points to follow, got 1" } },
        .{ .src = comptime rescued(PROFILE ++ "prof.sweep([[0, 0, 0], [1, 0, 0], [1, 0, 0]])"), .expected = .{ .str = "ValueError: sweep point 2 repeats the one before it, [1, 0, 0]" } },
        .{ .src = comptime rescued(PROFILE ++ "prof.sweep([[0, 0, 0], [1, 0, 0, 1]])"), .expected = .{ .str = "ValueError: sweep expects point 1 to have 2 to 3 numbers, got 4" } },
        .{ .src = comptime rescued(PROFILE ++ "prof.sweep([[0, 0], 5])"), .expected = .{ .str = "TypeError: sweep expects an Array for point 1, got Number" } },
    });
}

test "Stdlib: a revolve through a small angle near its axis keeps its divisions" {
    // A share of a turn of 1 or 2 segments was read by Manifold as its own default, which
    // at a small radius is no division at all: an empty or broken solid
    try expectScripts(&.{
        .{ .src = "v = square(1).translate(x: 1).revolve(10, segments: 3).volume\nr = (v - 1.5 * 10 * Math::PI / 180).abs < 1e-3", .expected = .{ .boolean = true } },
        .{ .src = "r = square(0.5).translate(x: 0.1).revolve(15).volume > 0", .expected = .{ .boolean = true } },
    });
}

test "Stdlib: a Sketch sweeps along a Path, standing on it, its corners filled round outside" {
    // A 2 by 2 profile across the path and up from it
    const PROFILE = "prof = square(2, center: true).translate(y: 1)\n";
    // A quarter of a circle of radius 1 in 16 chords (64 a turn), 2 high: a corner's fill
    const wedge = 2 * 8 * @sin(2 * std.math.pi / 64.0);
    try expectScripts(&.{
        .{ .src = PROFILE ++ "r = prof.sweep(line([0, 0], [10, 0])).volume", .expected = .{ .num = 40 } },
        .{ .src = PROFILE ++ "b = prof.sweep(path: line([0, 0], [10, 0])).bbox\nr = b.min + b.max", .expected = .{ .nums = &.{ 0, -1, 0, 10, 1, 2 } } },
        // Two sides of 40 that overlap by 1 by 1 by 2 inside the turn, and the fill outside it
        .{ .src = PROFILE ++ "r = prof.sweep(polyline([[0, 0], [10, 0], [10, 10]]), segments: 64).volume", .expected = .{ .num = 78 + wedge } },
        // Turning right instead: the fill is on the left
        .{ .src = PROFILE ++ "r = prof.sweep(polyline([[0, 0], [10, 0], [10, -10]]), segments: 64).volume", .expected = .{ .num = 78 + wedge } },
        // Closed, a corner where it starts too: four sides, four overlaps, four fills
        .{ .src = PROFILE ++ "r = prof.sweep(polyline([[0, 0], [10, 0], [10, 10], [0, 10], [0, 0]]), segments: 64).volume", .expected = .{ .num = 152 + 4 * wedge } },
        // An arc revolves the profile about its centre, either way round
        .{ .src = PROFILE ++ "v = prof.sweep(arc(center: [0, 0], r: 10, start: 0, sweep: 360), segments: 256).volume\nr = (v - 2 * Math::PI * 10 * 4).abs < 0.05", .expected = .{ .boolean = true } },
        .{ .src = PROFILE ++ "a = prof.sweep(arc(r: 10, start: [0, 10], to: [10, 0], ccw: false))\nb = prof.sweep(arc(r: 10, start: [10, 0], to: [0, 10]))\nr = Math.close?(a.volume, b.volume, 1e-9) && a.bbox.max == b.bbox.max", .expected = .{ .boolean = true } },
        .{ .src = comptime rescued(PROFILE ++ "prof.sweep"), .expected = .{ .str = "ArgumentError: sweep needs the Path to sweep along: sweep(path)" } },
        .{ .src = comptime rescued(PROFILE ++ "prof.sweep(5)"), .expected = .{ .str = "TypeError: sweep expects a Path or an Array of points to sweep along, got Number" } },
        .{ .src = comptime rescued("square(4, center: true).sweep(arc(center: [0, 0], r: 1, start: 0, sweep: 90))"), .expected = .{ .str = "ValueError: sweep: the profile reaches 2 to the path's left, as far as the centre of segment 0's arc of radius 1 or past it, where it would cross itself" } },
        .{ .src = comptime rescued("(square(1) - square(2)).sweep(line([0, 0], [1, 0]))"), .expected = .{ .str = "ValueError: sweep: an empty sketch has no profile" } },
        .{ .src = comptime rescued("line([0, 0], [1, 0]).sweep(line([0, 0], [1, 0]))"), .expected = .{ .str = "NoMethodError: undefined method 'sweep' for Path: a Path is open and encloses nothing: close it (.close) into a Sketch or give it a width (.stroke(w)) first" } },
    });
}

test "Stdlib: a Sketch repeats as a Solid does, in x and y" {
    try expectScripts(&.{
        .{ .src = "r = square(1).repeat_linear(3, [2, 0]).area", .expected = .{ .num = 3 } },
        .{ .src = "r = square(1).repeat_linear(3, x: 2).bbox.size", .expected = .{ .nums = &.{ 5, 1, 0 } } },
        .{ .src = "p = square(1).translate(5, 0).repeat_polar(4)\nr = [p.area] + p.bbox.size", .expected = .{ .nums = &.{ 4, 12, 12, 0 } } },
        // Over 90 degrees, three copies 45 apart
        .{ .src = "r = square(1).translate(5, 0).repeat_polar(3, 90).bbox.max.map { |v| v.round(6) }", .expected = .{ .nums = &.{ 6, 6, 0 } } },
        .{ .src = "r = \"#{square(1).repeat_linear(1, [2, 0]).class} #{square(1).repeat_polar(1).class}\"", .expected = .{ .str = "Sketch Sketch" } },
        // Then swept like any sketch
        .{ .src = "r = circle(r: 1, segments: 4).translate(5, 0).repeat_polar(6).extrude(2).volume.round(9)", .expected = .{ .num = 24 } },
        .{ .src = comptime rescued("square(1).repeat_linear(2, [0, 0, 1])"), .expected = .{ .str = "ArgumentError: repeat_linear: a Sketch repeats in x and y, not z (got a z step of 1)" } },
    });
}

test "Stdlib: a sketch's area, its holes left out" {
    try expectScripts(&.{
        .{ .src = "r = square(10).area", .expected = .{ .num = 100 } },
        // A diamond of half-diagonal 2 (a circle drawn with 4 segments) cut out
        .{ .src = "r = (square(10) - circle(r: 2, segments: 4).translate(5, 5)).area", .expected = .{ .num = 92 } },
        .{ .src = comptime rescued("cube(1).area"), .expected = .{ .str = "NoMethodError: undefined method 'area' for Solid" } },
        .{ .src = "CAD.config(engine: :brep)\nr = square(2).area", .expected = .{ .num = 4 } },
    });
}

test "Stdlib: CAD.preview? is false unless the host runs the script for a preview" {
    try expectScripts(&.{.{ .src = "r = CAD.preview?", .expected = .{ .boolean = false } }});
    var vm = try initVm();
    defer vm.deinit();
    vm.previewing = true;
    try testing.expectEqual(InterpretResult.ok, try runOn(&vm, "r = CAD.preview?"));
    try testing.expect(vm.globals.get("r").?.asBool());
}

test "Stdlib: Math.polar places a point by radius and angle, and lengths convert to millimetres" {
    try expectScripts(&.{
        // Exact where cosd and sind are: no 6e-16 off the axes
        .{ .src = "r = [Math.polar(10, 90), Math.polar(2, 0), Math.polar(4, 30), Math.polar(-2, 180)].inspect", .expected = .{ .str = "[[0, 10], [2, 0], [3.464101615137755, 2], [2, 0]]" } },
        .{ .src = "r = (0...4).map { |i| Math.polar(5, i * 360 / 4) }.inspect", .expected = .{ .str = "[[5, 0], [0, 5], [-5, 0], [0, -5]]" }, .gc_stress = true },
        .{ .src = comptime rescued("Math.polar(1, :a)"), .expected = .{ .str = "TypeError: Math.polar expects a number for argument 2, got Symbol" } },
        .{ .src = "r = [5.mm, 2.cm, 1.inch, 0.5.m, -3.cm, 2.5.inch]", .expected = .{ .nums = &.{ 5, 20, 25.4, 500, -30, 63.5 } } },
        .{ .src = "r = cube(1.cm).bbox.size", .expected = .{ .nums = &.{ 10, 10, 10 } } },
        .{ .src = comptime rescued("1e308.m"), .expected = .{ .str = "RangeError: 1e308.m is past the Number range in millimetres" } },
    });
}

test "Stdlib: a rounded corner is never one chord, and an offset's rounding follows the resolution" {
    // A quarter arc got its circle's count divided by 4 and rounded down, so every radius
    // up to about 2.2 mm (5 to 7 segments a turn by default) was one chord: `round_r: 2`
    // and `chamfer: 2` gave the same solid. A sketch's offset took the kernel's own default
    // count, whatever the script's resolution or `segments:` said.
    try expectScripts(&.{
        .{ .src = "r = cube(10, round_r: 2).volume > cube(10, chamfer: 2).volume && cube(10, round_r: 2).volume < 1000", .expected = .{ .boolean = true } },
        .{ .src = "r = square(10, round_r: 2).extrude(1).volume > square(10, chamfer: 2).extrude(1).volume", .expected = .{ .boolean = true } },
        .{ .src = "r = cylinder(r: 5, h: 10, round_r: 1).volume > cylinder(r: 5, h: 10, chamfer: 1).volume", .expected = .{ .boolean = true } },
        // The corner follows segments: too; it ignored it
        .{ .src = "r = cylinder(r: 5, h: 10, round_r: 1, segments: 64).volume > cylinder(r: 5, h: 10, round_r: 1, segments: 8).volume", .expected = .{ .boolean = true } },
        // Round joins of a 10 mm square's offset by 2: 8 segments a turn make its corners
        // an octagon's quarters (area 100 + 80 + 11.31), 64 nearly a circle's (+ 12.57)
        .{ .src = "r = square(10).offset(2, segments: 8).extrude(1).volume", .expected = .{ .num = 100 + 80 + 8 * 0.5 * 4 * @sin(std.math.pi / 4.0) } },
        .{ .src = "v = square(10).offset(2, segments: 64).extrude(1).volume\nr = v > 192.5 && v < 100 + 80 + Math::PI * 4", .expected = .{ .boolean = true } },
        .{ .src = "s = nil\nCAD.with_config(resolution: { segments: 8 }) do\n  s = square(10).offset(2)\nend\nr = s.extrude(1).volume == square(10).offset(2, segments: 8).extrude(1).volume", .expected = .{ .boolean = true } },
        .{ .src = "r = cube(5).offset(1, segments: 64).volume > cube(5).offset(1, segments: 8).volume", .expected = .{ .boolean = true } },
    });
}

test "Stdlib: a shape responds to the methods of its kind only" {
    // Every shape method was bound to Solids and Sketches alike, so a sketch said it
    // responded to a Solid's methods and raised when called.
    try expectScripts(&.{
        .{ .src = "r = \"#{square(1).respond_to?(:genus)} #{cube(1).respond_to?(:genus)} #{square(1).respond_to?(:extrude)} #{cube(1).respond_to?(:extrude)} #{square(1).respond_to?(:offset)} #{square(1).respond_to?(:hull)}\"", .expected = .{ .str = "false true true false true true" } },
        // A Sketch takes a name and a material too, for a drawing
        .{ .src = "r = \"#{square(1).respond_to?(:named)} #{square(1).named(\"a\").material(color: \"#FF0000\").class}\"", .expected = .{ .str = "true Sketch" } },
    });
}

test "Stdlib: a sketch is empty? when it has no area, and an empty one has no bbox" {
    // `empty?` was false for every sketch and the bbox of an empty one was ±infinity.
    const empty = "e = circle(r: 1).intersection(circle(r: 1).translate(x: 5))\n";
    try expectScripts(&.{
        .{ .src = empty ++ "r = e.empty?", .expected = .{ .boolean = true } },
        .{ .src = "r = square(1).empty?", .expected = .{ .boolean = false } },
        .{ .src = empty ++ "r = e.bbox", .expected = .nil },
        .{ .src = "r = square(2).bbox.max", .expected = .{ .nums = &.{ 2, 2, 0 } } },
        // Moved, it stays as it is, as an empty Solid does: there is nothing to move
        .{ .src = empty ++ "r = e.center.empty?", .expected = .{ .boolean = true } },
        // A Solid's `empty?` is its mesh's, as its bbox: a B-Rep solid, whose volume can't be
        // measured yet, answers too
        .{ .src = "r = (cube(1) - cube(2)).empty?", .expected = .{ .boolean = true } },
        .{ .src = "r = cube(1).empty?", .expected = .{ .boolean = false } },
        .{ .src = "r = CAD.with_config(engine: :brep) { cube(1).empty? }", .expected = .{ .boolean = false } },
        .{ .src = comptime rescued(empty ++ "e.revolve(360)"), .expected = .{ .str = "ValueError: revolve: an empty sketch has no profile" } },
    });
}

test "Stdlib: respond_to? has Ruby's name" {
    // It was spelled `responds_to?`.
    try expectScripts(&.{
        .{ .src = "r = \"#{[1].respond_to?(:push)} #{1.respond_to?(\"push\")} #{Array.respond_to?(:new)}\"", .expected = .{ .str = "true false true" } },
        .{ .src = comptime rescued("1.responds_to?(:abs)"), .expected = .{ .str = "NoMethodError: undefined method 'responds_to?' for Number" } },
    });
}

test "Stdlib: an implicit super spreads the method's *rest back into arguments" {
    // `super` with no arguments used to pass `*xs` as one Array argument.
    const classes =
        \\class A
        \\  def m(*xs)
        \\    xs
        \\  end
        \\  def n(a, *xs, k: 0)
        \\    [a, xs.length, k]
        \\  end
        \\  def o(*xs)
        \\    yield(xs.length)
        \\  end
        \\end
        \\class B < A
        \\  def m(*xs)
        \\    super
        \\  end
        \\  def n(a, *xs, k: 0)
        \\    super
        \\  end
        \\  def o(*xs)
        \\    super
        \\  end
        \\end
        \\
    ;
    try expectScripts(&.{
        .{ .src = classes ++ "r = B.new.m(1, 2, 3)", .expected = .{ .nums = &.{ 1, 2, 3 } } },
        .{ .src = classes ++ "r = B.new.m.length", .expected = .{ .num = 0 } },
        .{ .src = classes ++ "r = B.new.n(1, 2, 3, k: 9)", .expected = .{ .nums = &.{ 1, 2, 9 } } },
        .{ .src = classes ++ "r = B.new.n(1)", .expected = .{ .nums = &.{ 1, 0, 0 } } },
        .{ .src = classes ++ "r = B.new.o(1, 2) { |c| c * 100 }", .expected = .{ .num = 200 } },
    });
}

test "Stdlib: sum, Range#count and to_h take a block, as in Ruby (it was ignored)" {
    try expectScripts(&.{
        .{ .src = "r = [1, 2, 3].sum { |x| x * 10 }", .expected = .{ .num = 60 } },
        .{ .src = "r = [1, 2, 3].sum", .expected = .{ .num = 6 } },
        .{ .src = "r = (1..5).count { |x| x > 2 }", .expected = .{ .num = 3 } },
        .{ .src = "r = (1...5).count", .expected = .{ .num = 4 } },
        .{ .src = "r = [[1, 2]].to_h { |pair| [pair[1], pair[0]] }.inspect", .expected = .{ .str = "{2 => 1}" } },
        .{ .src = "r = [1, 2].to_h { |x| [x, x * x] }.inspect", .expected = .{ .str = "{1 => 1, 2 => 4}" } },
        // A `break` gives its value, as in each
        .{ .src = "r = [1, 2, 3].sum { |x| break 99 }", .expected = .{ .num = 99 } },
        .{ .src = "r = (1..5).count { |x| break 7 if x == 2 }", .expected = .{ .num = 7 } },
    });
}

test "Stdlib: the natives and keywords no other test calls do what they say" {
    try expectScripts(&.{
        .{ .src = "r = [5.7.to_i, -5.7.to_i, 5.to_f, true.to_i, false.to_f, Math.abs(-3), Math.round(2.5), Math.round(-2.5)]", .expected = .{ .nums = &.{ 5, -5, 5, 1, 0, 3, 3, -3 } } },
        .{ .src = "a = [1, 2, 3]\nr = [a.pop, a.size, [].pop.inspect, \"  a b \\n\".strip].inspect", .expected = .{ .str = "[3, 2, \"nil\", \"a b\"]" } },
        // Each keyword means what its other spelling does
        .{ .src = "r = arc(center: [0, 0], radius: 5, start: 0, sweep: 90).length - arc(center: [0, 0], r: 5, start: 0, sweep: 90).length", .expected = .{ .num = 0 } },
        .{ .src = "r = regular_polygon(6, d: 10).area - regular_polygon(6, r: 5).area", .expected = .{ .num = 0 } },
        .{ .src = "r = [cube(10).trim_by_plane(nx: 0, ny: 1, nz: 0, offset: 3).volume, cube(10).trim_by_plane(0, 1, 0, 3).volume]", .expected = .{ .nums = &.{ 700, 700 } } },
        .{ .src = "p = line([0, 0], [10, 0])\nr = [p.arc_to([10, 10], radius: 10, large: true).length > p.arc_to([10, 10], r: 10).length, p.stroke(width: 2).area == p.stroke(2).area].inspect", .expected = .{ .str = "[true, true]" } },
        .{ .src = "r = CAD.with_config(manifold: { simplify_coplanar: true }, brep: { max_newton_trials: 7, max_marching_steps: 9 }) { c = CAD.current_config\n [c[:manifold][:simplify_coplanar], c[:brep][:max_newton_trials], c[:brep][:max_marching_steps]].inspect }", .expected = .{ .str = "[true, 7, 9]" } },
        .{ .src = "r = text(\"Hi\", size: 10, valign: :top).bbox.max[1]", .expected = .{ .num = 0 } },
    });
}

test "Stdlib: the errors no other test raises say what is wrong" {
    try expectScripts(&.{
        .{ .src = comptime rescued("cube(1).difference(cube(1)).center_of_mass"), .expected = .{ .str = "ValueError: center_of_mass: the Solid is empty, it has no volume to balance" } },
        .{ .src = comptime rescued("cube(1).rotate(30, axis: [0, 0, 1], angle: 30)"), .expected = .{ .str = "ArgumentError: rotate takes its angle once, as a number or angle:" } },
        .{ .src = comptime rescued("cube(1).trim_by_plane(1, 2)"), .expected = .{ .str = "ArgumentError: trim_by_plane expects (nx, ny, nz[, offset]) or ([nx, ny, nz], offset), got 2 positional arguments" } },
        .{ .src = comptime rescued("Math.gcd(2 ** 60, 4)"), .expected = .{ .str = "RangeError: Math.gcd works on whole numbers up to 2^53, got 1.152921504606847e18 and 4" } },
        .{ .src = comptime rescued("Math.lcm(4, 2 ** 60)"), .expected = .{ .str = "RangeError: Math.lcm works on whole numbers up to 2^53, got 4 and 1.152921504606847e18" } },
        .{ .src = comptime rescued("f = ->(*a) { a.size }\n  f.call(*(1..300).to_a)"), .expected = .{ .str = "ArgumentError: too many arguments after spreading: a call takes at most 255" } },
        .{ .src = comptime rescued("square(1).loft(square(1) - square(0.5).translate(0.25, 0.25), 5).volume"), .expected = .{ .str = "ValueError: loft joins each outline and hole of one profile to one of the other, and the base has 0 holes where the top has 1" } },
        .{ .src = comptime rescued("(square(1) - square(1)).loft(square(1) - square(1), 5).volume"), .expected = .{ .str = "ValueError: loft: an empty sketch has no outline to loft" } },
    });
}

test "Stdlib: a measure beyond the largest number is a RangeError, as arithmetic's is" {
    // They were returned: cube(1e150).volume and circle(1e300).area were NaN, a triangle of
    // 1e300 sides had an area of Infinity, and cube(1).offset(1e300) gave the cube back. A
    // size past the kernel's 1e100 mm is refused where it is made, so a measure overflows
    // only from what is moved, scaled or offset there.
    const overflows = " overflows: the result is beyond the largest number (1.8e308)";
    const past_the_kernel = ": a coordinate reaches past 1e100 mm from the origin, the most the geometry kernel computes with";
    try expectScripts(&.{
        .{ .src = comptime rescued("cube(1).scale(1e200).volume"), .expected = .{ .str = "RangeError: volume" ++ overflows } },
        .{ .src = comptime rescued("cube(1).scale(1e160).surface_area"), .expected = .{ .str = "RangeError: surface_area" ++ overflows } },
        .{ .src = comptime rescued("cube(1).scale(1e150).center_of_mass"), .expected = .{ .str = "RangeError: center_of_mass" ++ overflows } },
        .{ .src = comptime rescued("circle(1).scale(1e160).area"), .expected = .{ .str = "RangeError: area" ++ overflows } },
        .{ .src = comptime rescued("polygon([[0, 0], [1, 0], [0, 1]]).scale(1e160).area"), .expected = .{ .str = "RangeError: area" ++ overflows } },
        .{ .src = comptime rescued("cube(1).scale(1e200).material(density: 1).mass"), .expected = .{ .str = "RangeError: mass" ++ overflows } },
        .{ .src = comptime rescued("cube(1).scale(1e200).bom"), .expected = .{ .str = "RangeError: bom" ++ overflows } },
        .{ .src = comptime rescued("line([0, 0], [1e308, 0]).line_to([-1e308, 0]).length"), .expected = .{ .str = "RangeError: length" ++ overflows } },
        .{ .src = comptime rescued("cube(1).offset(1e300)"), .expected = .{ .str = "RangeError: offset" ++ overflows } },
        .{ .src = comptime rescued("cube(1e150).volume"), .expected = .{ .str = "GeometryError: cube" ++ past_the_kernel } },
        .{ .src = comptime rescued("circle(1e300).area"), .expected = .{ .str = "GeometryError: circle" ++ past_the_kernel } },
        // Measures a number holds are unchanged
        .{ .src = "r = [cube(2).volume, cube(1).offset(1e10).bbox.size[0]]", .expected = .{ .nums = &.{ 8, 2e10 + 1 } } },
    });
}

test "Stdlib: String#to_f and #to_i read a decimal number, and nothing else" {
    // std's parsers read more: "nan" and "inf" (non-finite numbers no script asked for),
    // hex ("0x10".to_f was 16) and underscores ("1_000".to_i was 1000); past the largest
    // number, Infinity.
    try expectScripts(&.{
        .{ .src = "r = [\"42.5\".to_f, \"-2.5e3\".to_f, \"+.5\".to_f, \"1.\".to_f, \"7\".to_f, \"42\".to_i, \"-3\".to_i, \"1e-400\".to_f]", .expected = .{ .nums = &.{ 42.5, -2500, 0.5, 1, 7, 42, -3, 0 } } },
        .{ .src = "r = [\"nan\", \"inf\", \"Infinity\", \"0x10\", \"2.5mm\", \" 3\", \"3 \", \"\", \"-\", \".\", \"e3\", \"1e\"].map { |s| s.to_f }.compact.size", .expected = .{ .num = 0 } },
        .{ .src = "r = [\"1_000\", \"0x10\", \"1.5\", \"1e3\", \" 3\", \"+\"].map { |s| s.to_i }.compact.size", .expected = .{ .num = 0 } },
        .{ .src = comptime rescued("\"1e400\".to_f"), .expected = .{ .str = "RangeError: String#to_f: the number is beyond the largest one (1.8e308)" } },
        .{ .src = comptime rescued("(\"9\" + \"0\".rjust(400, \"0\")).to_i"), .expected = .{ .str = "RangeError: String#to_i: the number is beyond the largest one (1.8e308)" } },
    });
}

test "Stdlib: an Array is assigned at an integer index, and said so for any other" {
    // A String or a Range index said "Array doesn't support index assignment ([]=)"
    try expectScripts(&.{
        .{ .src = comptime rescued("a = [1, 2, 3]\n  a[\"x\"] = 2"), .expected = .{ .str = "TypeError: Array index must be an integer, got String" } },
        .{ .src = comptime rescued("a = [1, 2, 3]\n  a[0..1] = [9]"), .expected = .{ .str = "TypeError: Array index must be an integer, got Range" } },
        .{ .src = comptime rescued("a = [1, 2, 3]\n  a[1.5] = 2"), .expected = .{ .str = "TypeError: Array index must be an integer, got 1.5" } },
        .{ .src = "a = [1, 2, 3]\na[-1] = 9\nr = a", .expected = .{ .nums = &.{ 1, 2, 9 } } },
    });
}

test "Stdlib: built-in methods check their argument count, types and block" {
    try expectScripts(&.{
        // Extra arguments used to be dropped silently and missing ones were a generic error.
        .{ .src = comptime rescued("Math.sqrt(4, 9)"), .expected = .{ .str = "ArgumentError: Math.sqrt expects 1 argument, got 2" } },
        .{ .src = comptime rescued("Math.sqrt()"), .expected = .{ .str = "ArgumentError: Math.sqrt expects 1 argument, got 0" } },
        .{ .src = comptime rescued("Math.clamp(1)"), .expected = .{ .str = "ArgumentError: Math.clamp expects 3 arguments, got 1" } },
        .{ .src = comptime rescued("[1].each(5) { |x| x }"), .expected = .{ .str = "ArgumentError: Array#each expects 0 arguments, got 1" } },
        .{ .src = comptime rescued("assert(true, \"a\", AssertionError, 4)"), .expected = .{ .str = "ArgumentError: assert expects 1 to 3 arguments, got 4" } },
        // Wrong types name the method and the argument.
        .{ .src = comptime rescued("Math.sqrt(\"x\")"), .expected = .{ .str = "TypeError: Math.sqrt expects a number for argument 1, got String" } },
        .{ .src = comptime rescued("Math.min(1, \"a\")"), .expected = .{ .str = "TypeError: Math.min expects a number for argument 2, got String" } },
        .{ .src = comptime rescued("5.is_a?(3)"), .expected = .{ .str = "TypeError: is_a? expects a Class for argument 1, got Number" } },
        .{ .src = comptime rescued("CAD.config(5)"), .expected = .{ .str = "TypeError: CAD.config expects a Map for argument 1, got Number" } },
        .{ .src = comptime rescued("assert(false, 5)"), .expected = .{ .str = "TypeError: assert expects a String for its message, got Number" } },
        .{ .src = comptime rescued("union([cube(1), 2])"), .expected = .{ .str = "TypeError: union expects only Solids, got Number at index 1" } },
        // A block a method needs is required; a lambda argument is never taken for it.
        .{ .src = comptime rescued("[1].each"), .expected = .{ .str = "ArgumentError: Array#each requires a block" } },
        .{ .src = comptime rescued("benchmark(\"x\")"), .expected = .{ .str = "ArgumentError: benchmark requires a block" } },
        .{ .src = comptime rescued("f = ->(x) { x }\n  [1].map(f)"), .expected = .{ .str = "ArgumentError: Array#map expects 0 arguments, got 1" } },
        .{ .src = comptime rescued("f = -> { 1 }\n  CAD.with_config({}, f)"), .expected = .{ .str = "ArgumentError: CAD.with_config expects 1 argument, got 2" } },
        .{ .src = "f = ->(x) { x * 2 }\nr = [1, 2].map(&f)", .expected = .{ .nums = &.{ 2, 4 } } },
        .{ .src = "r = [].push(-> { 1 }, -> { 2 }).length", .expected = .{ .num = 2 } },
        // Valid calls are unchanged.
        .{ .src = "r = \"#{[Math.sqrt(9), Math.clamp(5, 0, 3), Math.min(3, 1, 2), Math.max]}\"", .expected = .{ .str = "[3, 3, 1, nil]" } },
        .{ .src = comptime rescued("assert(false, \"boom\")"), .expected = .{ .str = "AssertionError: boom" } },
        .{ .src = comptime rescued("assert(false) { \"lazy\" }"), .expected = .{ .str = "AssertionError: lazy" } },
        // The class it raises is an error's: it raised an Array, a rescued `e` that answered
        // nothing an Array does
        .{ .src = comptime rescued("assert(false, \"m\", Array)"), .expected = .{ .str = "TypeError: Array is not an Exception class, so it can't be raised" } },
        .{ .src = "class Plain\nend\n" ++ comptime rescued("assert(false, \"m\", Plain)"), .expected = .{ .str = "TypeError: Plain is not an Exception class, so it can't be raised" } },
        .{ .src = "class Bad < ValueError\nend\nr = begin\n  assert(false, \"m\", Bad)\nrescue Bad => e\n  e.message\nend", .expected = .{ .str = "m" } },
        .{ .src = "r = benchmark(\"x\") { 5 }", .expected = .{ .num = 5 } },
    });
}

test "Stdlib: assert_equal and assert_near name what they compared" {
    try expectScripts(&.{
        .{ .src = "r = assert_equal([1, 2], [1, 2]).nil?", .expected = .{ .boolean = true } },
        .{ .src = comptime rescued("assert_equal(\"a\", :a)"), .expected = .{ .str = "AssertionError: expected :a, got \"a\"" } },
        .{ .src = comptime rescued("assert_equal(3, 4)"), .expected = .{ .str = "AssertionError: expected 4, got 3" } },
        .{ .src = comptime rescued("assert_equal([1, \"x\"], nil, \"the parts\")"), .expected = .{ .str = "AssertionError: the parts: expected nil, got [1, \"x\"]" } },
        // The message is read on a failure alone, as assert's is
        .{ .src = "r = assert_equal(1, 1, 2).nil?", .expected = .{ .boolean = true } },
        .{ .src = comptime rescued("assert_equal(1, 2, 2)"), .expected = .{ .str = "TypeError: assert_equal expects a String for its message, got Number" } },
        .{ .src = comptime rescued("assert_equal(1)"), .expected = .{ .str = "ArgumentError: assert_equal expects 2 to 3 arguments, got 1" } },
        // Within the active tolerance (1e-5) without one of its own
        .{ .src = "r = assert_near(10, 10.000001).nil?", .expected = .{ .boolean = true } },
        .{ .src = "r = assert_near(10, 10.4, tolerance: 0.5).nil?", .expected = .{ .boolean = true } },
        .{ .src = "r = CAD.with_config(tolerance: 0.5) { assert_near(10, 10.4) }.nil?", .expected = .{ .boolean = true } },
        .{ .src = comptime rescued("assert_near(10.5, 10)"), .expected = .{ .str = "AssertionError: expected 10 within 0.00001, got 10.5" } },
        .{ .src = comptime rescued("assert_near(10.5, 10, \"the height\", tolerance: 0.1)"), .expected = .{ .str = "AssertionError: the height: expected 10 within 0.1, got 10.5" } },
        .{ .src = comptime rescued("assert_near(\"10\", 10)"), .expected = .{ .str = "TypeError: assert_near expects a number for actual, got String" } },
        .{ .src = comptime rescued("assert_near(10, 10, tolerance: -1)"), .expected = .{ .str = "ValueError: assert_near tolerance must be zero or more, got -1" } },
        .{ .src = comptime rescued("assert_near(10, 10, tol: 1)"), .expected = .{ .str = "ArgumentError: assert_near does not take a keyword 'tol' (it accepts: tolerance)" } },
        .{ .src = comptime rescued("assert_near(10)"), .expected = .{ .str = "ArgumentError: assert_near expects 2 to 3 arguments, got 1" } },
    });
}

test "Stdlib: a Range filters as an Array does, and an Array of shapes sums to their union" {
    try expectScripts(&.{
        .{ .src = "r = (0...6).filter { |i| i.even? }", .expected = .{ .nums = &.{ 0, 2, 4 } } },
        // One name, as Array's: filter
        .{ .src = comptime rescued("(0...6).select { |i| i.odd? }"), .expected = .{ .str = "NoMethodError: undefined method 'select' for Range" } },
        .{ .src = "r = (0...6).reject { |i| i.odd? }", .expected = .{ .nums = &.{ 0, 2, 4 } } },
        .{ .src = comptime rescued("(0..3).filter"), .expected = .{ .str = "ArgumentError: Range#filter requires a block" } },
        .{ .src = "r = [cube(1), cube(1).translate(5, 0, 0)].sum.volume", .expected = .{ .num = 2 } },
        .{ .src = "r = [square(1), square(1).translate(5, 0)].sum.area", .expected = .{ .num = 2 } },
        .{ .src = comptime rescued("[cube(1), 2].sum"), .expected = .{ .str = "TypeError: union expects a Solid or an Array of them for argument 1, got Number" } },
    });
}

test "Stdlib: assert_near compares Arrays item by item, and assert_raises checks what a block raises" {
    try expectScripts(&.{
        .{ .src = "r = assert_near([1, 2, 3], [1, 2.001, 3], tolerance: 0.01).nil?", .expected = .{ .boolean = true } },
        .{ .src = "r = assert_near(cube(2).bbox.size, [2, 2, 2]).nil?", .expected = .{ .boolean = true } },
        .{ .src = comptime rescued("assert_near([1, 2], [1, 3], tolerance: 0.1)"), .expected = .{ .str = "AssertionError: expected [1, 3] within 0.1, got [1, 2]" } },
        .{ .src = comptime rescued("assert_near([1, 2], [1, 2, 3], \"the box\")"), .expected = .{ .str = "AssertionError: the box: expected [1, 2, 3] within 0.00001, got [1, 2]" } },
        .{ .src = comptime rescued("assert_near([1, \"a\"], [1, 2])"), .expected = .{ .str = "TypeError: assert_near compares Arrays of numbers, got String and Number in them" } },
        // The error raised is the value, so more can be checked on it
        .{ .src = "e = assert_raises(ArgumentError, \"bad\") { raise ArgumentError, \"bad\" }\nr = e.is_a?(ArgumentError) && e.message == \"bad\"", .expected = .{ .boolean = true } },
        .{ .src = "r = assert_raises { raise \"any\" }.message", .expected = .{ .str = "any" } },
        .{ .src = comptime rescued("assert_raises(ArgumentError) { 1 }"), .expected = .{ .str = "AssertionError: expected ArgumentError to be raised, nothing was" } },
        .{ .src = comptime rescued("assert_raises { 1 }"), .expected = .{ .str = "AssertionError: expected an error to be raised, nothing was" } },
        .{ .src = comptime rescued("assert_raises(TypeError) { raise ArgumentError, \"x\" }"), .expected = .{ .str = "AssertionError: expected TypeError to be raised, got ArgumentError: x" } },
        .{ .src = comptime rescued("assert_raises(ArgumentError, \"one\") { raise ArgumentError, \"two\" }"), .expected = .{ .str = "AssertionError: expected the message \"one\", got \"two\"" } },
        .{ .src = comptime rescued("assert_raises(Array) { 1 }"), .expected = .{ .str = "TypeError: assert_raises expects an error class, got Array" } },
        // Inside a method, a block and a loop alike: the compiler desugars it anywhere
        .{ .src = "def f\n  assert_raises(ValueError) { [1].each { raise ValueError, \"deep\" } }\nend\nr = f.message", .expected = .{ .str = "deep" } },
        .{ .src = "r = [1, 2].map { |i| assert_raises { raise \"e#{i}\" }.message }.join(\",\")", .expected = .{ .str = "e1,e2" } },
    });
}

test "Stdlib: an anchor is a point on the box, and place moves a part anchor to anchor" {
    try expectScripts(&.{
        .{ .src = "r = cube(x: 40, y: 20, z: 4).anchor(:top)", .expected = .{ .nums = &.{ 20, 10, 4 } } },
        .{ .src = "r = cube(x: 40, y: 20, z: 4).anchor(:top_front_left)", .expected = .{ .nums = &.{ 0, 0, 4 } } },
        .{ .src = "r = cube(x: 40, y: 20, z: 4).anchor(\"bottom_right\")", .expected = .{ .nums = &.{ 40, 10, 0 } } },
        .{ .src = "r = cube(x: 40, y: 20, z: 4).anchor([0, 1, -1])", .expected = .{ .nums = &.{ 20, 20, 0 } } },
        .{ .src = "r = square(10).anchor(:back)", .expected = .{ .nums = &.{ 5, 10, 0 } } },
        .{ .src = "r = assemble(name: \"a\", parts: [cube(2), cube(2).translate(4, 0, 0)]).anchor(:center)", .expected = .{ .nums = &.{ 3, 1, 1 } } },
        // A part placed on a top stands on its bottom; at: and offset: say otherwise
        .{ .src = "bolt = cylinder(d: 3, h: 10)\nplate = cube(x: 40, y: 20, z: 4)\nr = place(bolt, on: :top, of: plate).bbox.center.map { |v| v.round(6) }", .expected = .{ .nums = &.{ 20, 10, 9 } } },
        .{ .src = "r = place(cube(2), on: :top_right, of: cube(10), at: :bottom_left, offset: [1, 0, 0]).bbox.min", .expected = .{ .nums = &.{ 11, 4, 10 } } },
        .{ .src = "r = place(square(2), on: :back, of: square(10)).bbox.min", .expected = .{ .nums = &.{ 4, 10, 0 } } },
        .{ .src = "r = place(assemble(name: \"a\", parts: [cube(2)]), on: :top, of: cube(4)).bbox.min[2]", .expected = .{ .num = 4 } },
        .{ .src = comptime rescued("cube(1).anchor(:tap)"), .expected = .{ .str = "ArgumentError: anchor: unknown anchor 'tap'; an anchor is top, bottom, left, right, front, back or center, joined by _ (:top_front_left)" } },
        .{ .src = comptime rescued("cube(1).anchor(:top_bottom)"), .expected = .{ .str = "ArgumentError: anchor: the anchor 'top_bottom' names one axis twice" } },
        .{ .src = comptime rescued("cube(1).anchor([1, 2, 0])"), .expected = .{ .str = "ArgumentError: anchor: an anchor as an Array is three of -1, 0 and 1, got Number" } },
        .{ .src = comptime rescued("place(cube(1), of: cube(2))"), .expected = .{ .str = "ArgumentError: place needs on: the anchor of the shape to place the part at (:top, :front_left...)" } },
        .{ .src = comptime rescued("place(cube(1), on: :top)"), .expected = .{ .str = "ArgumentError: place needs of: the shape to place the part on" } },
        .{ .src = comptime rescued("place(5, on: :top, of: cube(2))"), .expected = .{ .str = "TypeError: place expects a Solid, a Sketch or an Assembly to place, got Number" } },
        .{ .src = comptime rescued("place(square(1), on: :top, of: cube(2))"), .expected = .{ .str = "ValueError: a Sketch can only place in x and y (it lies in the XY plane), got z 2; extrude it to lift it" } },
        .{ .src = comptime rescued("cube(1).offset(-1).anchor(:top)"), .expected = .{ .str = "ValueError: anchor: the shape is empty, with no box to anchor on" } },
    });
}

test "Stdlib: errors carry their real cause, never a generic message" {
    // Each used to be "CAD Kernel / Method Error" or "Native Execution Error" (or, for a
    // Sketch passed where a Solid was assumed, undefined behaviour).
    try expectScripts(&.{
        .{ .src = comptime rescued("nil.foo"), .expected = .{ .str = "NoMethodError: undefined method 'foo' for nil" } },
        .{ .src = comptime rescued("cube(1).extrude(1)"), .expected = .{ .str = "NoMethodError: undefined method 'extrude' for Solid" } },
        .{ .src = comptime rescued("square(1).volume"), .expected = .{ .str = "NoMethodError: undefined method 'volume' for Sketch" } },
        .{ .src = comptime rescued("square(1).genus"), .expected = .{ .str = "NoMethodError: undefined method 'genus' for Sketch" } },
        .{ .src = comptime rescued("square(1).decompose"), .expected = .{ .str = "NoMethodError: undefined method 'decompose' for Sketch" } },
        .{ .src = comptime rescued("square(1).export_stl(\"a.stl\")"), .expected = .{ .str = "NoMethodError: undefined method 'export_stl' for Sketch" } },
        .{ .src = comptime rescued("cube(1).align(5, \"x\", \"min\")"), .expected = .{ .str = "TypeError: align expects a Solid or Sketch to align to, got Number" } },
        .{ .src = comptime rescued("import_step(\"a.step\")"), .expected = .{ .str = "NotImplementedError: import_step is not supported yet" } },
        // Operators name themselves and both operands.
        .{ .src = comptime rescued("[1] + nil"), .expected = .{ .str = "TypeError: '+' can't combine Array and nil" } },
        .{ .src = comptime rescued("\"a\" * 2"), .expected = .{ .str = "TypeError: '*' can't combine String and Number" } },
        .{ .src = comptime rescued("cube(1) | cube(1)"), .expected = .{ .str = "TypeError: '|' can't combine Solid and Solid" } },
        .{ .src = comptime rescued("-\"a\""), .expected = .{ .str = "TypeError: unary '-' expects a number, got String" } },
        .{ .src = comptime rescued("(1..nil)"), .expected = .{ .str = "TypeError: a range needs numbers or single characters, got Number..nil" } },
        // param checks its keywords, and its failures are typed.
        .{ .src = comptime rescued("param(:w, defualt: 5)"), .expected = .{ .str = "ArgumentError: param does not take a keyword 'defualt' (it accepts: default, type, validate, step, unit, group, title, description)" } },
        .{ .src = comptime rescued("param(:w, default: 5, validate: { minimum: 1 })"), .expected = .{ .str = "ArgumentError: parameter :w's validate: takes no minimum: (it takes min:, max:, in:, items:, tuple:, fields:, min_items:, max_items:)" } },
        .{ .src = comptime rescued("param(:w, default: 5, validate: { max: 3 })"), .expected = .{ .str = "ArgumentError: parameter :w's default doesn't meet its rules: :w expects a number at most 3, got 5" } },
        .{ .src = comptime rescued("param(:missing)"), .expected = .{ .str = "NameError: parameter :missing is used before it is defined" } },
        .{ .src = comptime rescued("assemble(name: 5, parts: [])"), .expected = .{ .str = "TypeError: assemble expects a String for name, got Number" } },
        // center works on a Sketch: it used to evaluate the Sketch as a Solid.
        .{ .src = "r = square(2).center.extrude(1).bbox.min", .expected = .{ .nums = &.{ -1, -1, 0 } } },
        .{ .src = "r = square(2).align(square(4), \"xy\", \"max\").extrude(1).bbox.min", .expected = .{ .nums = &.{ 2, 2, 0 } } },
        // Symbols name them too, as center's axes; the target side and an offset apart
        .{ .src = "r = cube(2).align(cube(4), :z, :min, :max).bbox.min", .expected = .{ .nums = &.{ 0, 0, 4 } } },
        .{ .src = "r = cube(2).align(cube(4), :x, :center, :center, 1).bbox.min", .expected = .{ .nums = &.{ 2, 0, 0 } } },
    });
}

test "Stdlib: a deep backtrace lists its innermost and outermost frames only" {
    // A stack overflow used to print and allocate all ~100,000 frames.
    const deep = "def f(n)\n  raise \"deep\" if n == 0\n  f(n - 1)\nend\nr = begin\n  f(100)\nrescue => e\n  ";
    try expectScripts(&.{
        // 102 frames (the script and 101 calls of f): 16 + the omission line + 16.
        .{ .src = deep ++ "e.backtrace.length\nend", .expected = .{ .num = 33 } },
        .{ .src = deep ++ "e.backtrace[16]\nend", .expected = .{ .str = "    ... 70 frames omitted ..." } },
        .{ .src = deep ++ "e.backtrace[32].split(\":\").last\nend", .expected = .{ .str = "in 'script'" } },
        .{ .src = deep ++ "e.backtrace[0].split(\":\").last\nend", .expected = .{ .str = "in 'f'" } },
        // A shallow one is complete.
        .{ .src = "def g\n  raise \"x\"\nend\nr = begin\n  g\nrescue => e\n  e.backtrace.length\nend", .expected = .{ .num = 2 } },
    });
}

test "Stdlib: raising a value that isn't an exception keeps all of it as the message" {
    // A non-String value was stringified into a 1 KB stack buffer, cutting the message.
    try expectScripts(&.{
        .{ .src = "big = (1..500).to_a\nr = begin\n  raise big\nrescue => e\n  e.message == big.inspect\nend", .expected = .{ .boolean = true } },
        .{ .src = "r = begin\n  raise 42\nrescue RuntimeError => e\n  e.message\nend", .expected = .{ .str = "42" } },
    });
}

test "Stdlib: \\u escapes give the character, and a backslash before punctuation gives it" {
    try expectScripts(&.{
        .{ .src = "r = \"\\u00d8 5 mm\"", .expected = .{ .str = "Ø 5 mm" } },
        .{ .src = "r = \"\\u{1F600}\".length", .expected = .{ .num = 1 } },
        .{ .src = "r = \"\\u{2300}\" == \"⌀\"", .expected = .{ .boolean = true } },

        .{ .src = "x = 1\nr = \"\\#{x} is #{x}\"", .expected = .{ .str = "#{x} is 1" } },
    });
}

test "Stdlib: single quotes and %q keep every backslash but before a backslash or their delimiter" {
    // They decoded escapes as double quotes do, so '\\n' was a line break: two delimiters for
    // one kind of string. As in Ruby, only \\\\ and the delimiter are escapes in them.
    try expectScripts(&.{
        .{ .src = "r = 'C:\\data\\new'", .expected = .{ .str = "C:\\data\\new" } },
        .{ .src = "r = 'a\\nb'.length", .expected = .{ .num = 4 } },
        .{ .src = "r = 'it\\'s \\\\ok'", .expected = .{ .str = "it's \\ok" } },
        .{ .src = "r = '\\u00e9 \\q #{1}'", .expected = .{ .str = "\\u00e9 \\q #{1}" } },
        .{ .src = "r = %q(a \\) b \\d)", .expected = .{ .str = "a ) b \\d" } },
        .{ .src = "r = \"a\\nb\".length", .expected = .{ .num = 3 } },
    });
}

test "Stdlib: a quoted symbol's name keeps a leading colon" {
    // `:":"` was the empty symbol: the parser stripped a colon the lexer had already left out.
    try expectScripts(&.{
        .{ .src = "r = \"#{:\":\"}\"", .expected = .{ .str = ":" } },
        .{ .src = "r = \"#{:\"::x\"}\"", .expected = .{ .str = "::x" } },
        .{ .src = "r = :\":\" == :\"\"", .expected = .{ .boolean = false } },
        .{ .src = "r = { k: :\":\" }[:k] == :\":\"", .expected = .{ .boolean = true } },
    });
}

test "Stdlib: Strings index by character and Arrays and Strings by Range, as in Ruby" {
    try expectScripts(&.{
        // `"abc"[0]` used to be "TypeError: Cannot index target."
        .{ .src = "r = \"abc\"[0]", .expected = .{ .str = "a" } },
        .{ .src = "r = \"abc\"[-1]", .expected = .{ .str = "c" } },
        .{ .src = "r = \"h\u{e9}llo\"[1]", .expected = .{ .str = "\u{e9}" } }, // by character, not byte
        .{ .src = "r = \"h\u{e9}llo\"[1..3]", .expected = .{ .str = "\u{e9}ll" } },
        .{ .src = "r = \"hello\"[1...3]", .expected = .{ .str = "el" } },
        .{ .src = "r = \"hello\"[-3..-1]", .expected = .{ .str = "llo" } },
        .{ .src = "r = \"abc\"[1..10]", .expected = .{ .str = "bc" } }, // clamped at the end
        .{ .src = "r = \"abc\"[3..5]", .expected = .{ .str = "" } },
        .{ .src = "r = \"abc\"[4..5].nil?", .expected = .{ .boolean = true } }, // starts past the end
        .{ .src = "r = [1, 2, 3, 4][1..2]", .expected = .{ .nums = &.{ 2, 3 } } },
        .{ .src = "r = [1, 2, 3][1..-1]", .expected = .{ .nums = &.{ 2, 3 } } },
        .{ .src = "r = [1, 2, 3][0...0].length", .expected = .{ .num = 0 } },
        // Like Arrays, an index past the end is an IndexError (Crystal's choice; Ruby gives nil).
        .{ .src = comptime rescued("\"abc\"[5]"), .expected = .{ .str = "IndexError: String index 5 is out of bounds (size 3)" } },
        .{ .src = comptime rescued("\"abc\"[1.5]"), .expected = .{ .str = "TypeError: String index must be an integer, got 1.5" } },
        .{ .src = comptime rescued("\"abc\"[\"x\"]"), .expected = .{ .str = "TypeError: String index must be an integer or a Range, got String" } },
        .{ .src = comptime rescued("[1, 2][(0..1).step(2)]"), .expected = .{ .str = "ArgumentError: a stepped Range can't index an Array" } },
        .{ .src = comptime rescued("\"abc\"[0] = \"x\""), .expected = .{ .str = "TypeError: String doesn't support index assignment ([]=)" } },
    });
}

test "Stdlib: arithmetic that overflows is a RangeError, not Infinity" {
    // Numbers are 64-bit floats; `2 ** 1024` used to become Infinity silently.
    try expectScripts(&.{
        .{ .src = comptime rescued("2 ** 1024"), .expected = .{ .str = "RangeError: 2 ** 1024 overflows: the result is beyond the largest number (1.8e308)" } },
        .{ .src = comptime rescued("x = 2\n  x ** 1024"), .expected = .{ .str = "RangeError: 2 ** 1024 overflows: the result is beyond the largest number (1.8e308)" } },
        .{ .src = comptime rescued("x = 1e308\n  x + x"), .expected = .{ .str = "RangeError: 1e308 + 1e308 overflows: the result is beyond the largest number (1.8e308)" } },
        .{ .src = comptime rescued("x = 1e300\n  x * x"), .expected = .{ .str = "RangeError: 1e300 * 1e300 overflows: the result is beyond the largest number (1.8e308)" } },
        .{ .src = "r = 2 ** 1023 > 0", .expected = .{ .boolean = true } },
        // Math functions don't return NaN either.
        .{ .src = comptime rescued("Math.sqrt(-1)"), .expected = .{ .str = "MathError: Math.sqrt(-1) has no real result" } },
        .{ .src = comptime rescued("Math.asin(2)"), .expected = .{ .str = "MathError: Math.asin(2) has no real result" } },
        .{ .src = "r = Math.sqrt(16)", .expected = .{ .num = 4 } },
        // A script that needs a non-finite value says so, as with Ruby's Float::INFINITY.
        .{ .src = "r = \"#{Number::INFINITY} #{-Number::INFINITY} #{Number::NAN}\"", .expected = .{ .str = "Infinity -Infinity NaN" } },
        .{ .src = "r = Number::INFINITY > 1e308", .expected = .{ .boolean = true } },
    });
}

test "Stdlib: numbers print plainly only while their digits are exact" {
    try expectScripts(&.{
        // Huge and tiny numbers print in scientific notation (1e300 used to print 301 digits).
        .{ .src = "r = \"#{1e300} #{1e-7} #{123456.5}\"", .expected = .{ .str = "1e300 1e-7 123456.5" } },
        // Integers stay plain up to 2^53; from 1e16 the digits would claim a precision f64 lacks.
        .{ .src = "r = \"#{2 ** 53} #{9999999999999998} #{-(2 ** 53)}\"", .expected = .{ .str = "9007199254740992 9999999999999998 -9007199254740992" } },
        .{ .src = "r = \"#{1e16} #{2 ** 60} #{-1.5e20} #{123456789012345678901}\"", .expected = .{ .str = "1e16 1.152921504606847e18 -1.5e20 1.2345678901234568e20" } },
    });
}

test "Stdlib: a keyword wins over the same option given positionally" {
    // Primitives and sweeps used to let the positional value win, while translate, polygon,
    // fillet_edges (now a Solid's offset) and repeat_polar let the keyword win.
    try expectScripts(&.{
        .{ .src = "r = cube(1).offset(5, delta: 0.1).volume < 2", .expected = .{ .boolean = true } },
        .{ .src = "r = cube(5, z: 3).bbox.max", .expected = .{ .nums = &.{ 5, 5, 3 } } },
        .{ .src = "r = square(2, x: 4).extrude(1).bbox.max", .expected = .{ .nums = &.{ 4, 2, 1 } } },
        .{ .src = "r = cylinder(1, 5, h: 2).bbox.max[2]", .expected = .{ .num = 2 } },
        .{ .src = "r = sphere(1, r: 3).bbox.max[0] > 2", .expected = .{ .boolean = true } },
        .{ .src = "r = square(2).extrude(5, h: 2).bbox.max[2]", .expected = .{ .num = 2 } },
        .{ .src = "r = square(2).translate(x: 3).revolve(90, deg: 180).bbox.min[0] < 0", .expected = .{ .boolean = true } }, // half a turn reaches -x
        .{ .src = "r = square(2).offset(5, delta: 1).extrude(1).bbox.max[0]", .expected = .{ .num = 3 } },
        .{ .src = "r = regular_polygon(3, 1, sides: 4).extrude(1).volume", .expected = .{ .num = 2 } },
    });
}

test "Stdlib: two keywords for one option are an error, not one silently ignored" {
    // `d:` beat `r:` and `radius:` both, and `size:` an `x:`, whatever their order: found
    // by the engine parity test. A keyword still overrides a positional value.
    try expectScripts(&.{
        .{ .src = rescued("cylinder(r: 1, d: 6, h: 2)"), .expected = .{ .str = "ArgumentError: cylinder takes r or d, not both" } },
        .{ .src = rescued("cylinder(r1: 1, d1: 2, r2: 1)"), .expected = .{ .str = "ArgumentError: cylinder takes r1 or d1, not both" } },
        .{ .src = rescued("sphere(radius: 1, r: 2)"), .expected = .{ .str = "ArgumentError: sphere takes radius or r, not both" } },
        .{ .src = rescued("cube(size: 3, x: 1)"), .expected = .{ .str = "ArgumentError: cube takes size or x, not both" } },
        .{ .src = "r = cylinder(2, d: 6, h: 1, segments: 64).bbox.max[0]", .expected = .{ .num = 3 } },
    });
}

test "Stdlib: CAD.with_config blocks nest, each restoring the settings it found" {
    // An 8-sided cylinder of radius 1 has area 2·√2, a 64-sided one 32·sin(π/32).
    const vol = "vol = -> { cylinder(r: 1, h: 1).volume }\n";
    try expectScripts(&.{
        .{ .src = vol ++
            \\r = []
            \\got = CAD.with_config(resolution: { segments: 8 }) do
            \\  CAD.with_config(resolution: { segments: 64 }) do
            \\    r.push(vol.call)
            \\  end
            \\  r.push(vol.call)
            \\  :block_value
            \\end
            \\r.push(got == :block_value ? 1 : 0)
        , .expected = .{ .nums = &.{ 32 * @sin(std.math.pi / 32.0), 2 * std.math.sqrt2, 1 } } },
        // An error leaving both blocks restores what was there before the outer one.
        .{ .src = vol ++
            \\base = vol.call
            \\begin
            \\  CAD.with_config(resolution: { segments: 8 }) do
            \\    CAD.with_config(resolution: { segments: 64 }) do
            \\      raise "boom"
            \\    end
            \\  end
            \\rescue => e
            \\end
            \\r = vol.call == base
        , .expected = .{ .boolean = true } },
        // An inner block changes only what it names: the outer engine holds inside it.
        .{ .src =
        \\b = nil
        \\CAD.with_config(engine: :brep) do
        \\  CAD.with_config(resolution: { segments: 8 }) do
        \\    b = cube(1)
        \\  end
        \\end
        \\
        ++ comptime rescued("b.project.area"), .expected = .{ .str = brepLacks(.project) } },
    });
}

test "Stdlib: text draws accented and Cyrillic letters and symbols, and refuses a character no font has or a font it lacks" {
    try expectScripts(&.{
        .{ .src = "r = text(\"Привет é\", size: 10).extrude(1).volume > text(\"Привет\", size: 10).extrude(1).volume", .expected = .{ .boolean = true } },
        // serif had no Cyrillic until Roboto Serif 1.008
        .{ .src = "r = text(\"Привіт\", font: \"serif\").extrude(1).volume > 0", .expected = .{ .boolean = true } },
        .{ .src = rescued("text(\"a中b\")"), .expected = .{ .str = "ValueError: text: neither the font 'sans' nor the symbol font has a glyph for '中' (U+4E2D)" } },
        // No text font has the diameter sign: the symbol font draws it, in any font
        .{ .src = "r = text(\"⌀ 5\").extrude(1).volume > text(\" 5\").extrude(1).volume", .expected = .{ .boolean = true } },
        .{ .src = "r = text(\"⌀ 5\", font: :stencil).extrude(1).volume > text(\" 5\", font: :stencil).extrude(1).volume", .expected = .{ .boolean = true } },
        .{ .src = rescued("text(\"a\\nb\")"), .expected = .{ .str = "ValueError: text: the font 'sans' has no glyph for U+000A (text is one line, without control characters)" } },
        .{ .src = rescued("text(\"a\", font: \"bold\")"), .expected = .{ .str = "ArgumentError: text: there is no font 'bold'; the fonts are \"sans\", \"sans-bold\", \"mono\", \"serif\" and \"stencil\", or a Font imported from a font file" } },
        .{ .src = "r = text(\"a\", font: :monospace).extrude(1).volume == text(\"a\", font: \"mono\").extrude(1).volume", .expected = .{ .boolean = true } },
        .{ .src = "r = text(\"a\", font: :sans_bold).extrude(1).volume > text(\"a\", font: \"sans\").extrude(1).volume", .expected = .{ .boolean = true } },
    });
}

test "Stdlib: an extrusion's top is scaled by zero or more" {
    // A negative scale was taken as zero: a pyramid, with no error
    try expectScripts(&.{
        .{ .src = comptime rescued("square(2).extrude(5, scale: -1)"), .expected = .{ .str = "ValueError: extrude expects scale to be zero or more (zero tapers to a point), got -1" } },
        .{ .src = comptime rescued("square(2).extrude(5, scale_x: -0.5)"), .expected = .{ .str = "ValueError: extrude expects scale_x to be zero or more (zero tapers to a point), got -0.5" } },
        .{ .src = comptime rescued("square(2).extrude(5, scale_y: -2)"), .expected = .{ .str = "ValueError: extrude expects scale_y to be zero or more (zero tapers to a point), got -2" } },
        .{ .src = "r = square(2).extrude(5, scale: 0).volume.round(9)", .expected = .{ .num = 20.0 / 3.0 } },
    });
}

test "Stdlib: a size is refused where the lint reads it, before the native runs" {
    // Each native checked its own sizes, and some didn't: `extrude(0)` failed in the kernel,
    // `revolve(0)` gave an empty Solid, `simplify(-1)` was taken. The Signature's sizes, which
    // `nonpositive-size` reads, hold when the script runs too (common.checkArguments)
    try expectScripts(&.{
        .{ .src = comptime rescued("square(2).extrude(0)"), .expected = .{ .str = "ValueError: extrude expects h to be a finite number greater than zero, got 0" } },
        .{ .src = comptime rescued("square(2).extrude(h: -1)"), .expected = .{ .str = "ValueError: extrude expects h to be a finite number greater than zero, got -1" } },
        .{ .src = comptime rescued("square(2).translate(x: 3).revolve(0)"), .expected = .{ .str = "ValueError: revolve expects deg to be other than zero (a negative angle turns the other way), got 0" } },
        .{ .src = comptime rescued("square(2).translate(x: 3).revolve(angle: 0)"), .expected = .{ .str = "ValueError: revolve expects deg to be other than zero (a negative angle turns the other way), got 0" } },
        .{ .src = comptime rescued("cube(1).simplify(-1)"), .expected = .{ .str = "ValueError: simplify expects tolerance to be a finite number greater than zero, got -1" } },
        .{ .src = comptime rescued("line([0, 0], [1, 0]).stroke(0)"), .expected = .{ .str = "ValueError: stroke expects width to be a finite number greater than zero, got 0" } },
        .{ .src = comptime rescued("square(2).helix(0)"), .expected = .{ .str = "ValueError: helix expects h to be a finite number greater than zero, got 0" } },
        .{ .src = comptime rescued("arc(center: [0, 0], r: 0, start: 0, sweep: 90)"), .expected = .{ .str = "ValueError: arc expects r to be a finite number greater than zero, got 0" } },
        // Named as the lint names it, by the parameter: it was "radius 1"
        .{ .src = comptime rescued("cylinder(r1: 0, h: 1)"), .expected = .{ .str = "ValueError: cylinder expects r1 to be a finite number greater than zero, got 0" } },
        .{ .src = comptime rescued("cylinder(d: -2, h: 1)"), .expected = .{ .str = "ValueError: cylinder expects d to be a finite number greater than zero, got -2" } },
        .{ .src = comptime rescued("cube(0)"), .expected = .{ .str = "ValueError: cube expects x to be a finite number greater than zero, got 0" } },
        // What isn't a number is the native's to refuse, as before
        .{ .src = comptime rescued("cube(\"wide\")"), .expected = .{ .str = "TypeError: cube expects a number for x, got String" } },
        // A sketch's offset may shrink it; a Solid's by a negative delta too
        .{ .src = "r = square(4).offset(-1).area", .expected = .{ .num = 4 } },
    });
}

test "Stdlib: a Solid's volume and area are measured once, and each Solid has its own" {
    // Each call went over every triangle again (150 µs at 300k)
    var vm = try initVm();
    defer vm.deinit();
    try testing.expectEqual(.ok, try runOn(&vm, "c = cube(2)\nv = c.volume\nw = c.volume\na = c.surface_area\nd = c.translate(x: 1).scale(2)\nr = [v, w, a, d.volume, d.surface_area]"));
    const r = vm.globals.get("r").?.asArray().items.items;
    for ([_]f64{ 8, 8, 24, 64, 96 }, r) |want, got| try testing.expectApproxEqAbs(want, got.asNumber(), 1e-9);
    const c = vm.globals.get("c").?.asGeometry();
    try testing.expectEqual(@as(?f64, 8), c.cached_volume);
    try testing.expectEqual(@as(?f64, 24), c.cached_surface_area);
}

test "Stdlib: sort without a block orders Numbers and Strings directly, sort_by stays stable" {
    // Each comparison went through the block-capable comparator: 1M numbers took 117 ms
    try expectScripts(&.{
        .{ .src = "r = [3, -1, 2.5, 0, -7].sort", .expected = .{ .nums = &.{ -7, -1, 0, 2.5, 3 } } },
        .{ .src = "r = [\"b\", \"a\", \"ab\", \"\"].sort.join(\",\")", .expected = .{ .str = ",a,ab,b" } },
        .{ .src = "r = [].sort.length", .expected = .{ .num = 0 } },
        .{ .src = "r = [[2, 1], [1, 2], [2, 3], [1, 4]].sort_by { |p| p[0] }.map { |p| p[1] }", .expected = .{ .nums = &.{ 2, 4, 1, 3 } } },
        .{ .src = comptime rescued("[1, Number::NAN].sort"), .expected = .{ .str = "MathError: sort: the Array holds NaN at index 1" } },
    });
}

test "Stdlib: a long string joined by + is interned as any other, under collections too" {
    // Joined in place and hashed once now (it was joined, copied and hashed three times):
    // equal texts must still be one string, which == compares by
    const long = "a = Array.new(1500, \"x\").join\nb = Array.new(1499, \"x\").join\n";
    try expectScripts(&.{
        .{ .src = long ++ "r = (a + \"y\") == (b + \"xy\")", .expected = .{ .boolean = true }, .gc_stress = true },
        .{ .src = long ++ "s = \"\"\n3.times { s = s + a }\nr = s.length", .expected = .{ .num = 4500 }, .gc_stress = true },
        .{ .src = long ++ "r = { (a + \"!\") => 1 }[b + \"x!\"]", .expected = .{ .num = 1 } },
    });
}

test "Stdlib: a script may start with a byte order mark" {
    // The three bytes glued to the first name: `x = 1` defined a variable no `x` found
    try expectScripts(&.{
        .{ .src = "\xEF\xBB\xBFx = 1\nr = x + 1", .expected = .{ .num = 2 } },
    });
}

test "Stdlib: revolve takes segments and sizes them to the profile" {
    // revolve assumed a 10 mm profile radius for its segment count, and took no segments:.
    const seg8 = "v = nil\nCAD.with_config(resolution: { min_angle: 1, min_length: 1 }) do\n  v = ";
    try expectScripts(&.{
        .{ .src = "r = square(1).translate(x: 1).revolve(segments: 4).volume < square(1).translate(x: 1).revolve(segments: 64).volume", .expected = .{ .boolean = true } },
        // A larger profile gets more segments for the same minimum segment length.
        .{ .src = seg8 ++ "[square(1).translate(x: 1).revolve.volume, square(1).translate(x: 100).revolve.volume]\nend\nr = v[0] / (Math::PI * 2 * 1.5) < v[1] / (Math::PI * 2 * 100.5)", .expected = .{ .boolean = true } },
        .{ .src = comptime rescued("square(1).revolve(segments: 1e9)"), .expected = .{ .str = "ValueError: 'segments' must be between 0 and 2048, got 1000000000" } },
    });
}

test "Stdlib: a shape moved by nothing is the shape, and still one of its own" {
    try expectScripts(&.{
        // The same solid, measured the same, on either engine
        .{ .src = "a = cube(2).translate(x: 3)\nb = a.translate(x: 0).rotate(z: 0).scale(1)\nr = [b.volume, b.bbox.min[0], b.bbox.max[0]]", .expected = .{ .nums = &.{ 8, 3, 5 } } },
        .{ .src = "CAD.config(engine: :brep)\na = cube(2).translate(x: 3)\nb = a.translate(x: 0).rotate(z: 0).scale(1)\nr = [b.volume.round(9), b.bbox.min[0], b.bbox.max[0]]", .expected = .{ .nums = &.{ 8, 3, 5 } } },
        // A Sketch too
        .{ .src = "s = square(2).translate(x: 0, y: 0).rotate(0).scale(1)\nr = [s.area, s.bbox.max[0]]", .expected = .{ .nums = &.{ 4, 2 } } },
        // What is done to the copy is not done to the shape it came from
        .{ .src = "a = cube(2)\nb = a.translate(x: 0)\nc = b.translate(x: 1)\nr = [a.bbox.min[0], b.bbox.min[0], c.bbox.min[0]]", .expected = .{ .nums = &.{ 0, 0, 1 } } },
        // A pattern's first copy is the part itself: one result fewer than copies
        .{ .src = "part = cube(1)\nrow = (0...4).map { |i| part.translate(x: i * 2) }\nr = union(row).volume", .expected = .{ .num = 4 } },
    });
}

test "Stdlib: an Array gives and takes at its front as at its back" {
    // `shift` and `unshift` moved every item (a queue of 100,000 drained by `shift` took a
    // second); the Array now keeps room at its front, so what follows mixes both ends with
    // everything else that changes an Array
    try expectScripts(&.{
        // A queue: in at the back, out at the front, far past its first allocation
        .{ .src = "q = [0]\nn = 1\nsum = 0\nwhile q.length > 0\n  x = q.shift\n  sum += x\n  if n < 5000\n    q.push(n)\n    q.push(n + 1)\n    n += 2\n  end\nend\nr = [sum, q.length, n]", .expected = .{ .nums = &.{ 12502500, 0, 5001 } } },
        // Filled from the front, read from both ends
        .{ .src = "a = []\n3000.times { |i| a.unshift(i) }\nr = [a.length, a[0], a[-1], a.shift, a.pop, a.length]", .expected = .{ .nums = &.{ 3000, 2999, 0, 2999, 0, 2998 } } },
        // After the front gave items: index, assign, insert, delete, concatenate, sort
        .{ .src = "a = [5, 4, 3, 2, 1, 0]\na.shift\na.shift\na[0] = 30\na.push(9)\na.unshift(7)\nb = a.dup\na.shift\nr = [a, b, a + [8], a.sort, a.reverse, a.include?(7), a.index(9)].inspect", .expected = .{ .str = "[[30, 2, 1, 0, 9], [7, 30, 2, 1, 0, 9], [30, 2, 1, 0, 9, 8], [0, 1, 2, 9, 30], [9, 0, 1, 2, 30], false, 4]" } },
        // Emptied from the front and used again, at each end
        .{ .src = "a = [1, 2]\na.shift\na.shift\nx = a.shift\na.push(3)\na.unshift(2)\nr = [x.nil?, a].inspect", .expected = .{ .str = "[true, [2, 3]]" } },
        // The items are still the collector's to find, and the ones taken out are not kept
        .{ .src = "a = (0...40).map { |i| [i] }\n30.times { a.shift }\n5.times { |i| a.unshift([-i]) }\nr = a.map { |v| v[0] }.sum", .expected = .{ .num = 335 }, .gc_stress = true },
    });
}

test "Stdlib: the class methods no script had called answer as documented" {
    try expectScripts(&.{
        // Array: shift and unshift change the Array and answer the item or the Array
        .{ .src = "a = [1, 2, 3]\nx = a.shift\nr = [x] + a", .expected = .{ .nums = &.{ 1, 2, 3 } } },
        .{ .src = "r = [].shift", .expected = .nil },
        .{ .src = "b = [2]\nr = b.unshift(1)", .expected = .{ .nums = &.{ 1, 2 } } },
        // Map: merge keeps the later key; keys between Strings and Symbols
        .{ .src = "r = { a: 1, b: 2 }.merge({ b: 3, c: 4 }).inspect", .expected = .{ .str = "{a: 1, b: 3, c: 4}" } },
        .{ .src = "r = { \"a\" => 1 }.symbolize_keys.inspect + \" \" + { a: 1 }.stringify_keys.inspect", .expected = .{ .str = "{a: 1} {\"a\" => 1}" } },
        // String, Boolean, Number, Range, Object
        .{ .src = "r = [\"hello\".start_with?(\"he\"), \"hello\".start_with?(\"lo\"), \"hello\".end_with?(\"lo\"), \"hello\".end_with?(\"\")].inspect", .expected = .{ .str = "[true, false, true, true]" } },
        .{ .src = "r = true.invert == false && false.invert == true", .expected = .{ .boolean = true } },
        .{ .src = "r = Number::INFINITY.infinite? && !1.infinite?", .expected = .{ .boolean = true } },
        .{ .src = "r = (1..5).include?(3) && !(1...5).include?(5)", .expected = .{ .boolean = true } },
        .{ .src = "r = 5.into { |x| x * 2 }", .expected = .{ .num = 10 } },
        // Math
        .{ .src = "r = [Math.cos(0), Math.acos(1), Math.atan2(0, -1), Math.floor(1.7), Math.ceil(1.2), Math.log2(8), Math.log10(1000)]", .expected = .{ .nums = &.{ 1, 0, std.math.pi, 1, 2, 3, 3 } } },
        .{ .src = "r = [Math.atan2(1, 1), Math.lerp(0, 10, 0.25), Math.deg2rad(180), Math.rad2deg(Math::PI)]", .expected = .{ .nums = &.{ std.math.pi / 4.0, 2.5, std.math.pi, 180 } } },
        .{ .src = "r = (Math.tan(Math::PI / 4) - 1).abs < 1e-12", .expected = .{ .boolean = true } },
    });
}

test "Stdlib: a method's or primitive's argument error says what it needs" {
    // Each of these is how a script learns what it got wrong; none was asserted
    try expectScripts(&.{
        // Transforms
        .{ .src = comptime rescued("cube(1).align(cube(2), \"x\")"), .expected = .{ .str = "ArgumentError: align(target, axes, my_align, [target_align], [offset]) requires at least 3 args" } },
        .{ .src = comptime rescued("cube(1).align(cube(2), \"x\", \"min\", [1])"), .expected = .{ .str = "TypeError: align expects a String or Symbol target_align or a number offset as argument 4, got Array" } },
        // The names were checked only where an axis letter matched, so a typo there, or
        // axes with no letter, moved nothing without a word
        .{ .src = comptime rescued("cube(1).align(cube(2), \"q\", \"middle\")"), .expected = .{ .str = "ArgumentError: invalid alignment 'middle' (use 'min', 'max', or 'center')" } },
        .{ .src = comptime rescued("cube(1).align(cube(2), \"q\", \"min\")"), .expected = .{ .str = "ArgumentError: align needs axes to move along, letters of x, y and z, got 'q'" } },
        .{ .src = comptime rescued("cube(1).align(cube(2), 5, \"min\")"), .expected = .{ .str = "TypeError: align expects a String or Symbol for axes, got Number" } },
        .{ .src = comptime rescued("cube(1).align(cube(2), \"x\", \"middle\")"), .expected = .{ .str = "ArgumentError: invalid alignment 'middle' (use 'min', 'max', or 'center')" } },
        .{ .src = comptime rescued("cube(1).align(cube(2), \"x\", \"min\", \"middle\")"), .expected = .{ .str = "ArgumentError: invalid alignment 'middle' (use 'min', 'max', or 'center')" } },
        .{ .src = comptime rescued("cube(1).transform"), .expected = .{ .str = "ArgumentError: transform expects a Transform or a flat matrix Array" } },
        .{ .src = comptime rescued("cube(1).transform([1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0])"), .expected = .{ .str = "ValueError: transform matrix is singular (determinant 0), which flattens the shape" } },
        .{ .src = comptime rescued("cube(1).resize"), .expected = .{ .str = "ArgumentError: resize() requires an array of target dimensions [x, y, z]" } },
        .{ .src = comptime rescued("cube(1).resize(5)"), .expected = .{ .str = "TypeError: resize expects an Array for the target size, got Number" } },
        .{ .src = comptime rescued("cube(1).resize([-1, 1, 1])"), .expected = .{ .str = "ValueError: resize dimensions must be >= 0 (0 keeps that axis), got -1 at component 0" } },
        .{ .src = comptime rescued("cube(1).repeat_linear"), .expected = .{ .str = "ArgumentError: repeat_linear requires a 'count' number" } },
        .{ .src = comptime rescued("cube(1).repeat_polar"), .expected = .{ .str = "ArgumentError: repeat_polar requires a 'count' number" } },
        // Measurements
        .{ .src = comptime rescued("cube(1).min_gap(5)"), .expected = .{ .str = "TypeError: min_gap expects a Solid to measure against, got Number" } },
        .{ .src = comptime rescued("cube(1).contains?"), .expected = .{ .str = "ArgumentError: contains? expects a point [x, y, z]" } },
        .{ .src = comptime rescued("square(1).contains?"), .expected = .{ .str = "ArgumentError: contains? on a sketch expects a point [x, y]" } },
        .{ .src = comptime rescued("cube(1).ray_cast([0, 0, 0])"), .expected = .{ .str = "ArgumentError: ray_cast expects an origin [x, y, z] and an end point [x, y, z]" } },
        // Sweeps, offsets, materials and parameters
        .{ .src = comptime rescued("square(1).loft"), .expected = .{ .str = "ArgumentError: loft requires a target Sketch and a z-height" } },
        .{ .src = comptime rescued("square(1).loft(cube(1), 5)"), .expected = .{ .str = "TypeError: loft expects a Sketch for the target, got Solid" } },
        .{ .src = comptime rescued("cube(1).offset(0)"), .expected = .{ .str = "ValueError: a Solid's offset grows it by delta, or shrinks it by a negative one: delta must be a finite number other than zero, got 0" } },
        .{ .src = comptime rescued("cube(1).offset(1, join: :miter)"), .expected = .{ .str = "ValueError: a Solid's offset rounds its edges (a Minkowski sum with a sphere), so it takes no join: :miter" } },
        .{ .src = comptime rescued("cube(1).material"), .expected = .{ .str = "ArgumentError: material requires keyword arguments (e.g. color: \"#FF0000\")" } },
        .{ .src = comptime rescued("param(:x, default: 1, validate: 5)"), .expected = .{ .str = "ArgumentError: parameter :x's validate: is a Map of rules, as { min: 0 }, got 5" } },
        // Primitives
        .{ .src = comptime rescued("polygon(5)"), .expected = .{ .str = "TypeError: polygon expects an Array for points, got Number" } },
        .{ .src = comptime rescued("polygon()"), .expected = .{ .str = "ArgumentError: polygon expects an Array of [x, y] points" } },
        .{ .src = comptime rescued("polyhedron([[0, 0, 0]])"), .expected = .{ .str = "ArgumentError: polyhedron expects a points Array and a faces Array" } },
        .{ .src = comptime rescued("text(5)"), .expected = .{ .str = "ArgumentError: text() expects a String as its first argument" } },
        .{ .src = comptime rescued("text(\"A\", 10, tolerance: 1e-9)"), .expected = .{ .str = "ValueError: 'tolerance' must be at least size * 0.0001 (0.001), got 1e-9" } },
        // Collections and settings
        .{ .src = comptime rescued("[1, 2, 3].slice(Number::NAN, 1)"), .expected = .{ .str = "ValueError: Array#slice arguments must be numbers, got NaN." } },
        .{ .src = comptime rescued("[1, 2].reduce"), .expected = .{ .str = "ArgumentError: reduce requires a block" } },
        .{ .src = comptime rescued("[[]].to_h"), .expected = .{ .str = "ArgumentError: to_h needs [key, value] pairs; got an Array of 0 for index 0" } },
        .{ .src = comptime rescued("[1].to_h"), .expected = .{ .str = "ArgumentError: to_h needs [key, value] pairs; got Number for index 0" } },
        // A pair's third item was dropped, and one item was a key of nil
        .{ .src = comptime rescued("[[1, 2, 3]].to_h"), .expected = .{ .str = "ArgumentError: to_h needs [key, value] pairs; got an Array of 3 for index 0" } },
        .{ .src = comptime rescued("[1].to_h { |x| x }"), .expected = .{ .str = "ArgumentError: to_h needs [key, value] pairs; its block gave Number for index 0" } },
        .{ .src = comptime rescued("[\"a\"].sum { |x| x }"), .expected = .{ .str = "TypeError: sum's block must give Numbers, gave String for index 0" } },
        // A built-in never ignores what it is given: a block it takes none for is refused (it
        // was dropped, so `max` with a comparator was the plain max)
        .{ .src = comptime rescued("[1, 2].length { |x| x }"), .expected = .{ .str = "ArgumentError: Array#length doesn't take a block" } },
        .{ .src = comptime rescued("[1, 2, 3].max { |a, b| b <=> a }"), .expected = .{ .str = "ArgumentError: Array#max doesn't take a block" } },
        .{ .src = comptime rescued("\"abc\".upcase(1)"), .expected = .{ .str = "ArgumentError: String#upcase expects 0 arguments, got 1" } },
        .{ .src = comptime rescued("(1..5).step(0)"), .expected = .{ .str = "ValueError: Range#step requires a finite, non-zero step, got 0" } },
        .{ .src = comptime rescued("CAD.with_config(tolerance: 0.1)"), .expected = .{ .str = "ArgumentError: CAD.with_config requires a block" } },
        // Exports of an empty model
        .{ .src = comptime rescued("(cube(1) - cube(2)).export_3mf(\"x.3mf\")"), .expected = .{ .str = "GeometryError: export_3mf: the model is empty, there is nothing to write to 'x.3mf'" } },
        .{ .src = comptime rescued("(cube(1) - cube(2)).export_obj(\"x.obj\")"), .expected = .{ .str = "GeometryError: export_obj: the model is empty, there is nothing to write to 'x.obj'" } },
        .{ .src = comptime rescued("(cube(1) - cube(2)).export_gltf(\"x.gltf\")"), .expected = .{ .str = "GeometryError: export_gltf: the model is empty, there is nothing to write to 'x.gltf'" } },
        .{ .src = comptime rescued("square(1).export_stl(\"x.stl\")"), .expected = .{ .str = "NoMethodError: undefined method 'export_stl' for Sketch" } },
    });
}

test "Stdlib: a miter join reaches as far as its miter_limit lets it" {
    // The limit was fixed at the kernel's 2, its least: the 11° tip of this triangle
    // mitres out about 10 times the offset, so it is squared off under 2 or 5 and kept
    // under 20
    const tip = "t = polygon([[0, 0], [10, 0], [0, 2]])\n";
    const area = ".extrude(1).volume";
    try expectScripts(&.{
        .{ .src = tip ++ "r = t.offset(1, join: :miter)" ++ area ++ " == t.offset(1, join: :miter, miter_limit: 5)" ++ area, .expected = .{ .boolean = true } },
        .{ .src = tip ++ "r = t.offset(1, join: :miter, miter_limit: 20)" ++ area ++ " > t.offset(1, join: :miter)" ++ area ++ " + 5", .expected = .{ .boolean = true } },
        // A right angle mitres out √2 times: within the least limit
        .{ .src = "r = square(10, center: true).offset(1, join: :miter)" ++ area, .expected = .{ .num = 144 } },
        .{ .src = comptime rescued("square(1).offset(1, miter_limit: 3)"), .expected = .{ .str = "ArgumentError: offset's miter_limit applies to join: :miter only, not join: :round" } },
        .{ .src = comptime rescued("square(1).offset(1, join: :miter, miter_limit: 1.5)"), .expected = .{ .str = "ValueError: offset miter_limit must be a number of at least 2 (a multiple of delta), got 1.5" } },
        .{ .src = comptime rescued("cube(1).offset(1, miter_limit: 3)"), .expected = .{ .str = "ArgumentError: a Solid's offset rounds its edges (a Minkowski sum with a sphere), so it takes no miter_limit" } },
    });
}

test "Stdlib: min_gap finds a gap however wide, unless a search length caps it" {
    // Without a search length it looked 100 mm only: a 149 mm gap answered 100, and so
    // did an empty Solid
    try expectScripts(&.{
        .{ .src = "r = cube(1).min_gap(cube(1).translate(x: 150))", .expected = .{ .num = 149 } },
        .{ .src = "r = cube(1).min_gap(cube(1).translate(x: 150), 50)", .expected = .{ .num = 50 } },
        .{ .src = "r = cube(1).min_gap(cube(1).translate(x: 0.5))", .expected = .{ .num = 0 } },
        // A pin inside a hollow box: their boxes overlap, the gap is the 3 mm to the wall
        .{ .src = "shell = cube(10, center: true) - cube(8, center: true)\nr = shell.min_gap(cube(2, center: true))", .expected = .{ .num = 3 } },
        .{ .src = "r = (cube(1) - cube(1)).min_gap(cube(1)) == Number::INFINITY", .expected = .{ .boolean = true } },
    });
}

test "Stdlib: ray_cast gives each hit's distance, position, normal and crossing, nearest first" {
    const through = "hits = cube(10, center: true).ray_cast([0, 0, 10], [0, 0, -10])\n";
    try expectScripts(&.{
        // In at the top, out at the bottom
        .{ .src = through ++ "r = hits.map { |h| h[\"distance\"] }", .expected = .{ .nums = &.{ 5, 15 } } },
        .{ .src = through ++ "r = hits.map { |h| h[\"position\"] }.flatten", .expected = .{ .nums = &.{ 0, 0, 5, 0, 0, -5 } }, .gc_stress = true },
        .{ .src = through ++ "r = hits.map { |h| h[\"normal\"] }.flatten", .expected = .{ .nums = &.{ 0, 0, 1, 0, 0, -1 } }, .gc_stress = true },
        .{ .src = through ++ "r = hits.map { |h| h[\"crossing\"] }", .expected = .{ .nums = &.{ 1, -1 } } },
        // From inside, only the way out
        .{ .src = "r = cube(10, center: true).ray_cast([0, 0, 0], [0, 0, 10]).map { |h| h[\"crossing\"] }", .expected = .{ .nums = &.{-1} } },
        // Across a tube: into and out of each wall
        .{ .src = "tube = cylinder(r: 10, h: 5) - cylinder(r: 8, h: 7).translate(z: -1)\nr = tube.ray_cast([-20, 0.3, 2.5], [20, 0.3, 2.5]).map { |h| h[\"crossing\"] }", .expected = .{ .nums = &.{ 1, -1, 1, -1 } } },
        // The material along a ray from outside: each way out's distance less the way in's,
        // 10 through each of two cubes
        .{ .src = "hits = (cube(10) + cube(10).translate(z: 20)).ray_cast([5, 5, 40], [5, 5, -10])\nr = hits.map { |h| -h[\"crossing\"] * h[\"distance\"] }.sum", .expected = .{ .num = 20 } },
        // Touching a corner from outside: two hits that cancel, through no material
        .{ .src = "hits = cube(10).ray_cast([-5, -5, 5], [5, 5, 15])\nr = [hits.length, hits.map { |h| h[\"crossing\"] }.sum, hits.map { |h| -h[\"crossing\"] * h[\"distance\"] }.sum]", .expected = .{ .nums = &.{ 2, 0, 0 } } },
    });
}

test "Stdlib: a shape is measured under the tolerance it was made under, not the one in force, closed within it" {
    // contains? read the tolerance in force where it was called, so a later CAD.config
    // changed how an earlier shape measured, and one made inside with_config measured
    // under the outer settings
    const made_coarse = "s = nil\nCAD.with_config(tolerance: 0.5) do\n  s = square(10)\nend\n";
    try expectScripts(&.{
        .{ .src = made_coarse ++ "r = s.contains?([10.3, 5])", .expected = .{ .boolean = true } },
        .{ .src = made_coarse ++ "r = s.contains?([5, 5, 0.3])", .expected = .{ .boolean = true } },
        .{ .src = made_coarse ++ "r = square(10).contains?([10.3, 5])", .expected = .{ .boolean = false } },
        .{ .src = "s = square(10)\nCAD.config(tolerance: 0.5)\nr = s.contains?([10.3, 5])", .expected = .{ .boolean = false } },
        // A Solid is closed too: a point on its surface is in it, one within its tolerance
        // outside it as well (Manifold's winding number alone could go either way there)
        .{ .src = "r = cube(10).contains?([10, 5, 5])", .expected = .{ .boolean = true } },
        .{ .src = "r = cube(10).contains?([10.1, 5, 5])", .expected = .{ .boolean = false } },
        .{ .src = "s = nil\nCAD.with_config(tolerance: 0.5) do\n  s = cube(10)\nend\nr = s.contains?([10.3, 5, 5])", .expected = .{ .boolean = true } },
    });
}

test "Stdlib: a revolve, a twist and a helix take their share of a full turn's segments" {
    // A partial revolve got a full turn's segments, a helix 64 slices whatever its turns,
    // and a twist without slices: one step
    const fixed = "CAD.config(resolution: { segments: 24 })\n";
    const by_size = "CAD.config(resolution: { min_angle: 1, min_length: 1 })\n";
    const cases = [_]struct { src: []const u8, expected: i32 }{
        .{ .src = fixed ++ "r = square(2).translate(x: 3).revolve", .expected = 24 },
        .{ .src = fixed ++ "r = square(2).translate(x: 3).revolve(90)", .expected = 6 },
        .{ .src = fixed ++ "r = square(2).translate(x: 3).revolve(-90)", .expected = 6 },
        .{ .src = fixed ++ "r = square(2).translate(x: 3).revolve(720)", .expected = 24 }, // a full turn at most
        .{ .src = fixed ++ "r = square(2).translate(x: 3).revolve(90, segments: 32)", .expected = 8 }, // per full turn
        .{ .src = fixed ++ "r = circle(r: 1).translate(x: 3).helix(h: 20, twist: 3600)", .expected = 240 },
        .{ .src = fixed ++ "r = square(1).helix(5, 90, 8)", .expected = 2 }, // slices: per full turn: a quarter of 8
        .{ .src = fixed ++ "r = square(1).extrude(5, twist: 90)", .expected = 6 },
        .{ .src = fixed ++ "r = square(1).extrude(5, twist: 90, slices: 12)", .expected = 3 }, // a quarter of 12 a turn
        .{ .src = fixed ++ "r = square(1).extrude(5, scale: 0.5)", .expected = 0 }, // a taper needs no slices
        // At the profile's farthest point: from the z axis for a twist (the corner [3, 3],
        // 2π·4.24 / 1 → 27), its farthest x for a revolve about y (8: 2π·8 → 51, a
        // quarter 13)
        .{ .src = by_size ++ "r = square(6, center: true).extrude(5, twist: 360)", .expected = 36 }, // the chord rule asks 33 at r 4.24, to a multiple of 4
        .{ .src = by_size ++ "r = square(6, center: true).translate(x: 5).revolve", .expected = 52 },
        .{ .src = by_size ++ "r = square(6, center: true).translate(x: 5).revolve(90)", .expected = 13 },
    };
    for (cases) |case| {
        errdefer std.debug.print("script: {s}\n", .{case.src});
        var vm = try initVm();
        defer vm.deinit();
        try testing.expectEqual(InterpretResult.ok, try runOn(&vm, case.src));
        const node = vm.dag_builder.nodes.items[vm.globals.get("r").?.asGeometry().dag_idx];
        const count = switch (node.tag) {
            .revolve => vm.dag_builder.getRevolvePayload(node).segments,
            .extrude => vm.dag_builder.getExtrudePayload(node).slices,
            else => return error.NotASweep,
        };
        try testing.expectEqual(case.expected, count);
    }
}

test "Stdlib: material checks its color and factors" {
    try expectScripts(&.{
        // An invalid color used to export as white, and factors out of 0..1 were kept.
        .{ .src = comptime rescued("cube(1).material(color: \"red\")"), .expected = .{ .str = "ValueError: material color must be \"#RRGGBB\" or \"#RGB\", got \"red\"" } },
        .{ .src = comptime rescued("cube(1).material(color: \"#12345\")"), .expected = .{ .str = "ValueError: material color must be \"#RRGGBB\" or \"#RGB\", got \"#12345\"" } },
        .{ .src = comptime rescued("cube(1).material(roughness: 5)"), .expected = .{ .str = "ValueError: material roughness must be between 0 and 1, got 5" } },
        .{ .src = comptime rescued("cube(1).material(alpha: -0.1)"), .expected = .{ .str = "ValueError: material alpha must be between 0 and 1, got -0.1" } },
        .{ .src = comptime rescued("cube(1).material(color: \"#f80\", alpha: 0.5, metallic: 1, transmission: 0)"), .expected = .{ .str = "no error" } },
    });
}

test "Stdlib: every value has a class, and value classes aren't built with .new" {
    // nil, lambdas, bound methods, classes and modules had no class (`.class` was nil).
    try expectScripts(&.{
        .{ .src = "r = \"#{nil.class} #{true.class} #{1.class} #{:s.class}\"", .expected = .{ .str = "NilClass Boolean Number Symbol" } },
        .{ .src = "f = -> { 1 }\nr = \"#{f.class} #{f.is_a?(Proc)}\"", .expected = .{ .str = "Proc true" } },
        .{ .src = "class C\n  def g\n  end\nend\nr = \"#{C.new.method(:g).class} #{C.class} #{Math.class}\"", .expected = .{ .str = "Method Class Math" } },
        .{ .src = "module M\nend\nr = M.class == Module", .expected = .{ .boolean = true } },
        .{ .src = "r = nil.is_a?(NilClass) && nil.is_a?(Object)", .expected = .{ .boolean = true } },
        // `Array.new` used to make an empty object that was no Array at all.
        .{ .src = "r = Array.new(3, 0)", .expected = .{ .nums = &.{ 0, 0, 0 } } },
        .{ .src = "r = \"#{Array.new.inspect} #{String.new.inspect} #{Map.new.inspect} #{String.new(\"s\")}\"", .expected = .{ .str = "[] \"\" {} s" } },
        .{ .src = comptime rescued("Array.new(-1)"), .expected = .{ .str = "ValueError: Array.new size must be a whole number from 0 to 10000000, got -1" } },
        .{ .src = comptime rescued("Number.new"), .expected = .{ .str = "NoMethodError: undefined method 'new' for Number" } },
        .{ .src = comptime rescued("NilClass.new"), .expected = .{ .str = "NoMethodError: undefined method 'new' for NilClass" } },
        .{ .src = comptime rescued("Solid.new"), .expected = .{ .str = "NoMethodError: undefined method 'new' for Solid" } },
        // Exception classes and user classes still are.
        .{ .src = "r = ValueError.new(\"x\").message", .expected = .{ .str = "x" } },
        .{ .src = "class P\nend\nr = P.new.class == P", .expected = .{ .boolean = true } },
    });
}

test "Stdlib: constants of a class or module are read with ::" {
    // `Foo::BAR` was "NameError: Undefined class member 'BAR'" (only nested classes worked).
    const src = "module M\n  K = 3\n  class Inner\n    Z = 4\n    def self.z\n      Z\n    end\n  end\nend\nclass Foo\n  BAR = 7\n  BAR2 = BAR + 1\nend\n";
    try expectScripts(&.{
        .{ .src = src ++ "r = [M::K, M::Inner::Z, M::Inner.z, Foo::BAR, Foo::BAR2]", .expected = .{ .nums = &.{ 3, 4, 4, 7, 8 } } },
        .{ .src = "r = Math::PI > 3", .expected = .{ .boolean = true } },
    });
}

test "Stdlib: block_given? works with or without parentheses" {
    // The bare form used to be looked up as a variable: NameError.
    const m = "def m(&b)\n  [block_given?, block_given?()]\nend\n";
    try expectScripts(&.{
        .{ .src = m ++ "r = \"#{m}\"", .expected = .{ .str = "[false, false]" } },
        .{ .src = m ++ "r = \"#{m { 1 }}\"", .expected = .{ .str = "[true, true]" } },
        .{ .src = m ++ "f = -> { 1 }\nr = \"#{m(&f)}\"", .expected = .{ .str = "[true, true]" } },
        .{ .src = m ++ "r = \"#{m(&nil)}\"", .expected = .{ .str = "[false, false]" } },
    });
}

test "Stdlib: yield works anywhere an expression does" {
    try expectScripts(&.{
        .{ .src = "def a\n  x = yield\n  x + 1\nend\nr = a { 1 }", .expected = .{ .num = 2 } },
        .{ .src = "def b\n  yield(2).round\nend\nr = b { |v| v * 1.4 }", .expected = .{ .num = 3 } },
        .{ .src = "def c\n  block_given? ? yield : 0\nend\nr = [c, c { 5 }]", .expected = .{ .nums = &.{ 0, 5 } } },
        .{ .src = "def d\n  [yield(1), yield 2]\nend\nr = d { |v| v * 10 }", .expected = .{ .nums = &.{ 10, 20 } } },
        .{ .src = "def e\n  return yield(3) if block_given?\n  0\nend\nr = [e { |v| v + 1 }, e]", .expected = .{ .nums = &.{ 4, 0 } } },
        // Ruby's spacing rule: `yield -1` passes -1, `yield - 1` subtracts 1 from the result.
        .{ .src = "def f\n  [(yield -1), (yield - 1)]\nend\nr = f { |v = 10| v }", .expected = .{ .nums = &.{ -1, 9 } } },
        .{ .src = "def g\n  yield *[1, 2]\nend\nr = g { |p, q| p + q }", .expected = .{ .num = 3 } },
    });
}

test "Stdlib: Proc and Method are classes with call and to_s, sealed as the built-ins are" {
    // `call` was the VM's alone and in no class: `f.respond_to?(:call)` was false, `f.to_s`
    // a NoMethodError, and both printed as <Function> and <Bound Method>, no class's name.
    const defs = "f = ->(a, k: 1, &b) { [a, k, b ? b.call(a) : nil] }\nclass P\n  def area(k: 1) = 6 * k\nend\nm = [3, 1].method(:size)\npm = P.new.method(:area)\n";
    try expectScripts(&.{
        // Each answers for its `call` and `to_s`, and for nothing a Proc doesn't have
        .{ .src = defs ++ "r = [f, m, pm].map { |c| c.respond_to?(:call) && c.respond_to?(:to_s) }.inspect", .expected = .{ .str = "[true, true, true]" } },
        .{ .src = defs ++ "r = [f.respond_to?(:arity), f.respond_to?(:curry), 5.respond_to?(:call), nil.respond_to?(:call)].inspect", .expected = .{ .str = "[false, false, false, false]" } },
        .{ .src = defs ++ "r = [f.class == Proc, f.is_a?(Proc), m.class == Method, m.is_a?(Method), f.is_a?(Method)].inspect", .expected = .{ .str = "[true, true, true, true, false]" } },
        // The call is the VM's, as it was: keywords, a block, a break through it
        .{ .src = defs ++ "r = [f.call(1), f.call(1, k: 2), f.call(3, k: 4) { |v| v * 2 }].inspect", .expected = .{ .str = "[[1, 1, nil], [1, 2, nil], [3, 4, 6]]" } },
        .{ .src = defs ++ "r = [m.call, pm.call, pm.call(k: 2)].inspect", .expected = .{ .str = "[2, 6, 12]" } },
        .{ .src = defs ++ "g = ->(x) { x }\nr = [1, 2, 3].each { |v| break v * 10 if g.call(v) == 2 }", .expected = .{ .num = 20 } },
        .{ .src = defs ++ "n = nil\nr = [f&.call(4)[0], n&.call(4)].inspect", .expected = .{ .str = "[4, nil]" } },
        // A callable's own `call` is the callable
        .{ .src = defs ++ "g = f.method(:call)\nr = [g == f, g.call(1, k: 5)[1], m.method(:call) == m, m.method(:call).call].inspect", .expected = .{ .str = "[true, 5, true, 2]" } },
        // Shown by class, a Method with what it is bound to, wherever it is printed
        .{ .src = defs ++ "r = [f.to_s, f.inspect, \"#{f}\", [f].inspect, { k: f }.inspect].inspect", .expected = .{ .str = "[\"#<Proc>\", \"#<Proc>\", \"#<Proc>\", \"[#<Proc>]\", \"{k: #<Proc>}\"]" } },
        .{ .src = defs ++ "r = [m.to_s, m.inspect, \"#{pm}\", [m, pm].inspect].inspect", .expected = .{ .str = "[\"#<Method Array#size>\", \"#<Method Array#size>\", \"#<Method P#area>\", \"[#<Method Array#size>, #<Method P#area>]\"]" } },
        .{ .src = "def keep(&blk) = blk\nr = keep { 1 }.to_s", .expected = .{ .str = "#<Proc>" } },
        .{ .src = defs ++ "r = f.method(:to_s).call", .expected = .{ .str = "#<Proc>" } },
        // What neither has is still a NoMethodError, naming the class
        .{ .src = comptime rescued(defs ++ "f.arity"), .expected = .{ .str = "NoMethodError: undefined method 'arity' for Proc" } },
        .{ .src = comptime rescued(defs ++ "m.owner"), .expected = .{ .str = "NoMethodError: undefined method 'owner' for Method" } },
    });
}

test "Stdlib: lambdas behave like blocks" {
    try expectScripts(&.{
        // `return` and `next` leave just the lambda or block, never the enclosing def.
        .{ .src = "f = ->(x) do\n  return 10 if x > 0\n  20\nend\nr = [f.call(1), f.call(-1)]", .expected = .{ .nums = &.{ 10, 20 } } },
        .{ .src = "f = -> do\n  next 7\n  8\nend\nr = f.call", .expected = .{ .num = 7 } },
        .{ .src = "def m\n  f = -> { return 5 }\n  f.call\n  1\nend\nr = m", .expected = .{ .num = 1 } },
        .{ .src = "def m\n  [1, 2, 3].each { |v| return v if v == 2 }\n  1\nend\nr = m", .expected = .{ .num = 1 } },
        // Both are lenient about arguments, unlike a Ruby lambda.
        .{ .src = "f = ->(x, y) { [x, y] }\nr = \"#{f.call(1)}\"", .expected = .{ .str = "[1, nil]" } },
        .{ .src = "f = ->(x) { x }\nr = f.call(1, 2)", .expected = .{ .num = 1 } },
        // Closures capture and update their enclosing variables.
        .{ .src = "n = 1\nbump = -> { n += 1 }\nbump.call\nbump.call\nr = n", .expected = .{ .num = 3 } },
        // Block parameters don't unpack arrays; `|(a, b)|` does, and a Map passes key and value.
        .{ .src = "r = \"#{[[1, 2]].map { |a, b| [a, b] }}\"", .expected = .{ .str = "[[[1, 2], nil]]" } },
        .{ .src = "r = [[1, 2]].map { |(a, b)| a + b }", .expected = .{ .nums = &.{3} } },
        .{ .src = "r = \"#{{ x: 1 }.map { |k, v| [k, v] }}\"", .expected = .{ .str = "[[:x, 1]]" } },
    });
}

test "Stdlib: Range#map keeps its result array and block results alive across GC" {
    var vm = try initVm();
    defer vm.deinit();
    // Collect on every allocation: an unrooted result array or element would be swept here.
    vm.gc.stress = true;
    defer vm.gc.stress = false;
    try testing.expectEqual(InterpretResult.ok, try runOn(&vm, "r = (0..200).map { |i| \"s\" + i.to_s }"));
    const r = vm.globals.get("r") orelse return error.MissingGlobal;
    const items = r.asArray().items.items;
    try testing.expectEqual(@as(usize, 201), items.len);
    var buf: [16]u8 = undefined;
    for (items, 0..) |item, i| {
        try testing.expect(item.isString());
        try testing.expectEqualStrings(try std.mem.print(&buf, "s{d}", .{i}), item.asString().chars);
    }
}

// --- Coordinate and geometry-argument validation ---
// Non-number coordinates used to read as 0 (polygon([[0,0],[10,"x"],[10,10]]) was a
// 50 mm^3 prism) and NaN/inf went straight to the kernels.

test "Stdlib: sides: is a faceted shape, segments: only how smooth a round one is" {
    const hex_prism = 1.5 * @sqrt(3.0) * 25.0 * 10.0; // a hexagon of radius 5, 10 high
    const cases = [_]struct { src: []const u8, expected: f64 }{
        .{ .src = "r = cylinder(r: 5, h: 10, sides: 6).volume", .expected = hex_prism },
        // On the mesh engine, 6 segments draw the same prism; on B-Rep they wouldn't.
        .{ .src = "r = cylinder(r: 5, h: 10, segments: 6).volume", .expected = hex_prism },
        .{ .src = "r = circle(r: 5, sides: 6).extrude(10).volume", .expected = hex_prism },
        .{ .src = "r = regular_polygon(6, r: 5).extrude(10).volume", .expected = hex_prism },
        // A frustum when r2 differs: squares of area 50 and 8, 10 apart.
        .{ .src = "r = cylinder(r1: 5, r2: 2, h: 10, sides: 4).volume", .expected = 10.0 / 3.0 * (50.0 + 8.0 + 20.0) },
        .{ .src = "r = cylinder(r: 5, h: 10, sides: 6, center: true).bbox.min[2]", .expected = -5 },
        .{ .src = "r = cylinder(d: 10, h: 10, sides: 6).bbox.max[0]", .expected = 5 }, // first corner on +x
    };
    for (cases) |case| {
        errdefer std.debug.print("script: {s}\n", .{case.src});
        var vm = try initVm();
        defer vm.deinit();
        try testing.expectEqual(InterpretResult.ok, try runOn(&vm, case.src));
        try testing.expectApproxEqAbs(case.expected, vm.globals.get("r").?.asNumber(), 1e-9);
    }

    try expectScripts(&.{
        .{ .src = comptime rescued("cylinder(r: 5, h: 10, sides: 2)"), .expected = .{ .str = "ValueError: 'sides' must be between 3 and 2048, got 2" } },
        .{ .src = comptime rescued("circle(r: 5, sides: 6, segments: 32)"), .expected = .{ .str = "ArgumentError: circle takes sides: (a faceted shape) or segments: (how smooth a round one is), not both" } },
        .{ .src = comptime rescued("cylinder(r: 5, h: 10, sides: 6, round_r: 1)"), .expected = .{ .str = "ArgumentError: cylinder takes sides: or round_r:/chamfer:, not both yet" } },
        // A corner is rounded or cut: `round_r` silently won over `chamfer`
        .{ .src = comptime rescued("square(10, round_r: 1, chamfer: 1)"), .expected = .{ .str = "ArgumentError: square takes round_r or chamfer, not both" } },
        .{ .src = comptime rescued("cube(10, chamfer: 1, round_r: 1)"), .expected = .{ .str = "ArgumentError: cube takes chamfer or round_r, not both" } },
        .{ .src = comptime rescued("cylinder(r: 5, h: 10, round_r: 1, chamfer: 1)"), .expected = .{ .str = "ArgumentError: cylinder takes round_r or chamfer, not both" } },
        // A sphere has no flat sides to count.
        .{ .src = comptime rescued("sphere(r: 5, sides: 6)"), .expected = .{ .str = "ArgumentError: sphere does not take a keyword 'sides' (it accepts: r, d, radius, segments)" } },
    });
}

test "Stdlib: the hull of one shape is its hull, not the shape" {
    // A 10 mm cube with a 5 mm corner cut out (875) hulls to the cube less the corner
    // tetrahedron its three cut edges span (125 / 6); with the corner given back, the cube.
    const cases = [_]struct { src: []const u8, expected: f64 }{
        .{ .src = "r = (cube(10) - cube(5)).volume", .expected = 875 },
        .{ .src = "r = (cube(10) - cube(5)).hull.volume", .expected = 1000 - 125.0 / 6.0 },
        .{ .src = "r = batch_hull([cube(10) - cube(5)]).volume", .expected = 1000 - 125.0 / 6.0 },
        .{ .src = "r = (cube(10) - cube(5)).hull(cube(1)).volume", .expected = 1000 },
    };
    for (cases) |case| {
        errdefer std.debug.print("script: {s}\n", .{case.src});
        var vm = try initVm();
        defer vm.deinit();
        try testing.expectEqual(InterpretResult.ok, try runOn(&vm, case.src));
        try testing.expectApproxEqAbs(case.expected, vm.globals.get("r").?.asNumber(), 1e-6);
    }
}

/// The error a B-Rep script gets for a feature the engine lacks.
fn brepLacks(comptime feature: kernel.Feature) []const u8 {
    return comptime "NotImplementedError: the brep engine can't " ++ feature.describe() ++ " yet; build this part with engine: :manifold";
}

test "Stdlib: what the B-Rep engine can't do yet is an error naming it, never a stand-in result" {
    // Locus is unfinished: each of these used to answer 0, a fixed 10 mm cube, an untouched
    // or surface-less copy, or a generic failure.
    const cases = [_]struct { src: []const u8, expected: []const u8 }{
        .{ .src = comptime rescued("square(10).translate(5, 0).extrude(1).simplify"), .expected = "no error" }, // exact since M1
        .{ .src = comptime rescued("(cube(10) - cube(5)).simplify"), .expected = "no error" }, // kept both solids; exact since M4
        .{ .src = comptime rescued("union([cube(10), cube(5), cube(2)]).simplify"), .expected = "no error" },
        .{ .src = comptime rescued("(cube(10) - cylinder(r: 2, h: 20)).simplify"), .expected = brepLacks(.curved_boolean) }, // M5
        .{ .src = comptime rescued("union([cube(10), sphere(r: 2)]).simplify"), .expected = brepLacks(.curved_boolean) },
        .{ .src = comptime rescued("(square(10) - square(5)).extrude(1).simplify"), .expected = "no error" }, // was a 3D cube; exact since M2
        .{ .src = comptime rescued("square(10).extrude(5).simplify"), .expected = "no error" }, // was a 10 mm cube; exact since M1
        .{ .src = comptime rescued("square(10).extrude(5, twist: 90).simplify"), .expected = brepLacks(.extrude_twist) },
        .{ .src = comptime rescued("cube(10, round_r: 1).simplify"), .expected = "no error" }, // a rounded square is a polygon of chords on both engines, extruded
        .{ .src = comptime rescued("square(4).revolve(segments: 16).simplify"), .expected = "no error" }, // was a 10 mm cube; exact since M1
        .{ .src = comptime rescued("square(4).revolve.simplify"), .expected = "no error" }, // its segments come from the profile's outline, exact since M2
        .{ .src = comptime rescued("square(4).helix(5, 90).simplify"), .expected = brepLacks(.extrude_twist) },
        .{ .src = comptime rescued("square(10).loft(circle(4), 10).simplify"), .expected = brepLacks(.loft) }, // was a 10 mm cube
        .{ .src = comptime rescued("cylinder(h: 10, r1: 5, r2: 2).simplify"), .expected = "no error" }, // was a plain cylinder; exact since M1
        .{ .src = comptime rescued("cylinder(r: 5, h: 10, sides: 6).simplify"), .expected = "no error" }, // a prism is an extrusion, exact since M1
        .{ .src = comptime rescued("sphere(r: 5).simplify"), .expected = "no error" }, // was 16-sided whatever the resolution; exact since M1
        .{ .src = comptime rescued("cylinder(r: 5, h: 10).hull.simplify"), .expected = brepLacks(.curved_solid_hull) }, // hulled only its few vertices
        .{ .src = comptime rescued("batch_hull([cube(10), cylinder(r: 5, h: 20)]).simplify"), .expected = brepLacks(.curved_solid_hull) },
        .{ .src = comptime rescued("square(10).offset(1).extrude(1).simplify"), .expected = "no error" }, // exact since M2
        .{ .src = comptime rescued("square(10).hull.extrude(1).simplify"), .expected = "no error" }, // exact since M2
        .{ .src = comptime rescued("square(10).hull(circle(r: 3).translate(15, 5)).extrude(1).simplify"), .expected = "no error" }, // was refused (it hulled the arcs' extreme points); exact, its arcs kept, since 2026-12-11
        .{ .src = comptime rescued("cube(10).offset(-1).simplify"), .expected = brepLacks(.minkowski) },
        .{ .src = comptime rescued("cube(10).shell(1).simplify"), .expected = brepLacks(.minkowski) },
        .{ .src = comptime rescued("cube(10).round_edges(1).simplify"), .expected = brepLacks(.minkowski) },
        .{ .src = comptime rescued("square(10).shell(1).extrude(1).simplify"), .expected = "no error" }, // an offset and a difference, exact since M2
        .{ .src = comptime rescued("square(2).sweep(line([0, 0], [10, 0]))"), .expected = "no error" }, // a sweep reads the profile's outline to place it; exact since M2
        .{ .src = comptime rescued("cube(1).minkowski(cube(1)).simplify"), .expected = brepLacks(.minkowski) },
        .{ .src = comptime rescued("cube(10).offset(1).simplify"), .expected = brepLacks(.minkowski) }, // a Minkowski sum with its rounding sphere
        .{ .src = comptime rescued("cube(10).trim_by_plane(0, 0, 1).simplify"), .expected = "no error" }, // exact since M4
        .{ .src = comptime rescued("sphere(r: 5).trim_by_plane(0, 0, 1).simplify"), .expected = brepLacks(.curved_boolean) },
        .{ .src = comptime rescued("cube(10).slice(5).extrude(1).simplify"), .expected = "no error" }, // exact since M3
        .{ .src = comptime rescued("cube(10).project.extrude(1).simplify"), .expected = brepLacks(.project) },
        .{ .src = comptime rescued("cube(10).decompose"), .expected = "no error" }, // was the whole solid as one part; exact since M4
        .{ .src = comptime rescued("cube(10).volume"), .expected = "no error" }, // was 0; exact since M1
        .{ .src = comptime rescued("square(10).empty?"), .expected = "no error" }, // was false
        .{ .src = comptime rescued("cube(10).surface_area"), .expected = "no error" },
        .{ .src = comptime rescued("cube(10).genus"), .expected = "no error" },
        .{ .src = comptime rescued("cube(10).bbox"), .expected = "no error" }, // was all zeros
        .{ .src = comptime rescued("cube(10).center"), .expected = "no error" },
        .{ .src = comptime rescued("square(10).bbox"), .expected = "no error" },
        .{ .src = comptime rescued("cube(10).contains?([1, 1, 1])"), .expected = "no error" }, // exact since M3
        .{ .src = comptime rescued("square(10).contains?([5, 5])"), .expected = "no error" }, // exact since M2
        .{ .src = comptime rescued("cube(10).ray_cast([5, 5, -5], [5, 5, 15])"), .expected = "no error" }, // exact since M3
        .{ .src = comptime rescued("cube(1).min_gap(cube(2))"), .expected = "no error" }, // exact since M3
        .{ .src = comptime rescued("cube(10).export_stl(\"part.stl\")"), .expected = "no error" }, // meshed since M3
        .{ .src = comptime rescued("cube(10).export_gltf(\"part.glb\")"), .expected = "no error" },
        .{ .src = comptime rescued("cube(10).export_obj(\"part.obj\")"), .expected = "no error" },
        .{ .src = comptime rescued("cube(10).export_3mf(\"part.3mf\")"), .expected = "no error" },
        .{ .src = comptime rescued("sphere(r: 4).export_stl(\"ball.stl\")"), .expected = "no error" },
        .{ .src = comptime rescued("cylinder(r: 3, h: 2).export_3mf(\"disc.3mf\")"), .expected = "no error" },
        .{ .src = comptime rescued("square(10).export_svg(\"s.svg\")"), .expected = "no error" }, // its outline read exactly since M2
        .{ .src = comptime rescued("cube(10).export_dxf(\"c.dxf\")"), .expected = brepLacks(.project) },
        // What it has keeps working.
        .{ .src = comptime rescued("cylinder(r: 5, h: 10).simplify"), .expected = "no error" },
        .{ .src = comptime rescued("cube(10).translate(5, 0, 0).simplify"), .expected = "no error" },
        .{ .src = comptime rescued("cube(10).rotate(0, 0, 45).simplify"), .expected = "no error" },
        .{ .src = comptime rescued("cylinder(r: 5, h: 10).scale(2).simplify"), .expected = "no error" },
        .{ .src = comptime rescued("cylinder(r: 5, h: 10).mirror(1, 0, 0).simplify"), .expected = "no error" },
        .{ .src = comptime rescued("batch_hull([cube(10), cube(4, 4, 30)]).simplify"), .expected = "no error" },
        .{ .src = comptime rescued("cube(10).hull.simplify"), .expected = "no error" },
    };
    var mem_vfs = MemoryVfs.init(testing.allocator); // what an export writes lands in memory
    defer mem_vfs.deinit();
    for (cases) |case| {
        errdefer std.debug.print("script: {s}\n", .{case.src});
        var vm = try initVm();
        defer vm.deinit();
        vm.vfs = mem_vfs.vfs();
        try testing.expectEqual(InterpretResult.ok, try runOn(&vm, "CAD.config(engine: :brep)"));
        try testing.expectEqual(InterpretResult.ok, try runOn(&vm, case.src));
        try testing.expectEqualStrings(case.expected, vm.globals.get("r").?.asString().chars);
    }
}

test "Stdlib: the sketch measures and operations answer alike on both engines" {
    // Exact on the B-Rep engine, chords on the mesh engine: alike where no arc is cut
    const cases = [_]struct { src: []const u8, expected: f64 }{
        .{ .src = "r = square(10).area", .expected = 100 },
        .{ .src = "r = polygon([[0, 0], [10, 10], [10, 0], [0, 10]]).area", .expected = 50 },
        .{ .src = "r = (square(10) - square(4).translate(3, 3)).area", .expected = 84 },
        .{ .src = "r = (square(10) & square(10).translate(5, 5)).area", .expected = 25 },
        .{ .src = "r = (square(10) + square(10).translate(5, 5)).area", .expected = 175 },
        .{ .src = "r = square(4).offset(-1).area", .expected = 4 },
        .{ .src = "r = square(4).offset(1, join: :miter).area", .expected = 36 },
        .{ .src = "r = square(10).shell(1).area", .expected = 36 },
        .{ .src = "r = square(1).hull(square(1).translate(3, 0)).area", .expected = 4 },
        .{ .src = "r = square(1).hull([square(1).translate(3, 0), square(1).translate(0, 3)]).area", .expected = 16 - 4.5 },
        .{ .src = "r = square(10).bbox.size[0] + square(10).translate(2, 3).bbox.min[1]", .expected = 13 },
        .{ .src = "r = (square(10) - square(4).translate(3, 3)).contains?([5, 5]) ? 1 : 0", .expected = 0 },
        .{ .src = "r = (square(10) - square(4).translate(3, 3)).contains?([1, 1]) ? 1 : 0", .expected = 1 },
        .{ .src = "r = square(10).translate(5, 0).extrude(2).volume", .expected = 200 },
        .{ .src = "r = (square(10) - square(4).translate(3, 3)).extrude(2).volume", .expected = 168 },
        .{ .src = "r = square(4).offset(1, join: :miter).extrude(1).volume", .expected = 36 },
        .{ .src = "r = text(\"Hi\", size: 10).extrude(2).volume", .expected = 43.563731014728546 },
    };
    for ([_][]const u8{ "manifold", "brep" }) |engine| {
        for (cases) |case| {
            errdefer std.debug.print("engine: {s}\nscript: {s}\n", .{ engine, case.src });
            var vm = try initVm();
            defer vm.deinit();
            const config = try std.fmt.allocPrint(testing.allocator, "CAD.config(engine: :{s})", .{engine});
            defer testing.allocator.free(config);
            try testing.expectEqual(InterpretResult.ok, try runOn(&vm, config));
            try testing.expectEqual(InterpretResult.ok, try runOn(&vm, case.src));
            try testing.expectApproxEqAbs(case.expected, vm.globals.get("r").?.asNumber(), 1e-9);
        }
    }
}

test "Stdlib: a sketch's hull with arcs is the convex hull on both engines, exact on B-Rep and within the chords on the mesh engine" {
    // Every circle has 64 segments, the mesh engine's polygon reaching its extremes on both
    // axes; here its hull falls short of the exact one by no more than what the 64-gon of a
    // circle of r = 3 misses of its disc, r² (π − 32 sin(2π/64)), as a slice's does. A point
    // is a triangle's apex, its other corners inside the disc. The corners and arcs aren't
    // compared: the B-Rep hull keeps its arcs and the mesh engine's has a corner for each
    // segment, as in every curved operation.
    const chords = 9 * (std.math.pi - 32 * @sin(2 * std.math.pi / 64.0));
    // The tangent from (10, 0) to the disc of r = 3 touches it at acos(3 / 10) from the
    // axis: the kite of the two tangents (3 √91) and the rest of the disc
    const cone = 3 * @sqrt(91.0) + 9 * (std.math.pi - std.math.acos(@as(f64, 0.3)));
    const cases = [_]struct { src: []const u8, exact: f64 }{
        .{ .src = "circle(r: 3, segments: 64).hull", .exact = 9 * std.math.pi },
        .{ .src = "circle(r: 3, segments: 64).hull(polygon([[0, -1], [10, 0], [0, 1]]))", .exact = cone },
        // A stadium: the two half discs and the 6 by 10 between them
        .{ .src = "circle(r: 3, segments: 64).hull(circle(r: 3, segments: 64).translate(10, 0))", .exact = 9 * std.math.pi + 60 },
        // Convex already: the hull is the rounded square, 100 less the four corners' 4 − π
        .{ .src = "square(10, round_r: 2, segments: 64).hull", .exact = 100 - 4 * (4 - std.math.pi) },
    };
    for (cases) |case| {
        var areas: [2]f64 = undefined;
        for ([_][]const u8{ "manifold", "brep" }, &areas) |engine, *area| {
            errdefer std.debug.print("engine: {s}\nscript: {s}\n", .{ engine, case.src });
            var vm = try initVm();
            defer vm.deinit();
            const script = try std.fmt.allocPrint(testing.allocator, "CAD.config(engine: :{s})\nh = {s}\nr = h.area", .{ engine, case.src });
            defer testing.allocator.free(script);
            try testing.expectEqual(InterpretResult.ok, try runOn(&vm, script));
            area.* = vm.globals.get("r").?.asNumber();
            try testing.expectEqual(true, kernel.crossSectionIsConvex(try vm.ensureConcreteCrossSection(vm.globals.get("h").?)));
        }
        errdefer std.debug.print("script: {s}\nmesh: {d}, brep: {d}, exact: {d}\n", .{ case.src, areas[0], areas[1], case.exact });
        try testing.expectApproxEqAbs(case.exact, areas[1], 1e-9);
        // The mesh engine's hull lies inside the exact one, its chords short of the arcs
        try testing.expect(areas[0] <= areas[1] + 1e-9);
        try testing.expectApproxEqAbs(areas[1], areas[0], chords + 1e-9);
    }
}

test "Stdlib: a material on a B-Rep part is kept, in its mesh as on the mesh engine, with no warning" {
    // It was dropped with a warning until the engine's faces carried it (M3)
    var vm = try initVm();
    defer vm.deinit();
    try testing.expectEqual(InterpretResult.ok, try runOn(&vm,
        \\CAD.config(engine: :brep)
        \\a = cube(10).material(color: "#FF0000").translate(x: 5)
        \\b = cylinder(r: 2, h: 3).material(color: "#00FF00")
    ));
    try testing.expectEqual(@as(usize, 0), vm.report.warnings.items.len);
    for ([_][]const u8{ "a", "b" }, [_]u32{ 0, 1 }) |name, id| {
        const handle = try vm.ensureConcrete(vm.globals.get(name) orelse return error.MissingGlobal);
        try testing.expectEqual(.brep_native, handle.engine);
        const mesh = kernel.getMesh(testing.allocator, handle) orelse return error.MissingMesh;
        defer testing.allocator.free(mesh.vert_props);
        defer testing.allocator.free(mesh.tri_verts);
        try testing.expectEqual(@as(usize, 4), mesh.num_prop);
        for (mesh.tri_verts) |v| try testing.expectEqual(kernel.materialSlot(id), @as(u32, @intFromFloat(mesh.vert_props[v * 4 + 3])));
    }
}

test "Stdlib: geometry arguments reject non-number coordinates" {
    try expectAllRaise(&.{ .TypeError, .ArgumentError, .ValueError }, &.{
        // The reported case, and every way a polygon point can be malformed.
        "polygon([[0,0],[10,\"x\"],[10,10]]).extrude(1).volume",
        "polygon([[0,0],[10,nil],[10,10]])",
        "polygon([[0,0],[10,:y],[10,10]])",
        "polygon([[0,0],[10,[1]],[10,10]])",
        "polygon([[0,0],[10],[10,10]])",
        "polygon([[0,0],[10,0,5],[10,10]])",
        "polygon([[0,0],10,[10,10]])",
        "polygon(\"pts\")",
        "polygon([[0,0],[10,0]])",
        "polygon([[0,0],[1,0],[0,1]], paths: 3)",
        "polygon([[0,0],[1,0],[0,1]], [[0,1,\"2\"]])",
        "polygon([[0,0],[1,0],[0,1]], paths: [[0,1]])",
        "polygon([[0,0],[1,0],[0,1]], paths: [5])",
        // An unreferenced point is still validated.
        "polygon([[0,0],[1,0],[0,1],[\"x\",0]], paths: [[0,1,2]])",
        // polyhedron points and faces.
        "polyhedron([[0,0,0],[1,0,0],[0,1,0],[0,0,\"z\"]], " ++ TETRA_FACES ++ ")",
        "polyhedron([[0,0,0],[1,0,0],[0,1,0],[0,0]], " ++ TETRA_FACES ++ ")",
        "polyhedron([[0,0,0],[1,0,0],[0,1,0]], [[0,1,2],[0,1,2],[0,1,2],[0,1,2]])",
        "polyhedron(" ++ TETRA_PTS ++ ", [[0,1,2],[0,3,1],[0,2,3]])",
        "polyhedron(" ++ TETRA_PTS ++ ", [[0,1,2],[0,3,1],[0,2,3],[1,3,\"2\"]])",
        "polyhedron(" ++ TETRA_PTS ++ ", [[0,1,2],[0,3,1],[0,2,3],[1,3]])",
        // A quad face used to be truncated to its first triangle.
        "polyhedron(" ++ TETRA_PTS ++ ", [[0,1,2,3],[0,3,1],[0,2,3],[1,3,2]])",
        "polyhedron(" ++ TETRA_PTS ++ ", [[0,1,2],[0,3,1],[0,2,3],7])",
        // Vector transforms, positional and kwarg forms.
        "cube(1).translate(\"10\", 0, 0)",
        "cube(1).translate(z: \"up\")",
        "cube(1).translate(x: nil)",
        "cube(1).translate([1, \"2\", 3])", // a vector is fine; a non-number in it is not
        "cube(1).translate(1, 2, 3, 4)",
        "square(1).translate(y: :a)",
        "cube(1).rotate(z: \"45\")",
        "square(1).rotate(\"45\")",
        "cube(1).scale(x: \"2\")",
        "cube(1).mirror(\"x\")",
        "cube(1).mirror(z: [1])",
        // Matrices: flat 12 (3D) or 6 (2D) numbers, exactly.
        "cube(1).transform([1,0,0, 0,1,0, 0,0,\"1\", 0,0,0])",
        "cube(1).transform([1,0,0, 0,1,0, 0,0,1, 0,0])",
        "cube(1).transform([1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1])",
        "cube(1).transform([[1,0,0],[0,1,0],[0,0,1],[0,0,0]])",
        "cube(1).transform(5)",
        "square(1).transform([1,0, 0,1, 0,\"5\"])",
        "square(1).transform([1,0, 0,1, 0])",
        "square(1).transform([1,0, 0,1, 0,0, 0])",
        // resize / align / patterns.
        "cube(1).resize([\"2\", 0, 0])",
        "cube(1).resize([2, 0, 0, 0])",
        "cube(1).resize([])",
        "cube(1).resize(2)",
        "cube(1).resize([-2, 0, 0])",
        "cube(1).resize([2, 0, 0], auto: \"yes\")",
        "cube(1).align(cube(2), \"z\", \"min\", \"max\", \"1\")",
        "cube(1).align(cube(2), \"z\", \"min\", [1])",
        "cube(1).repeat_linear(3, [2, \"0\", 0])",
        "cube(1).repeat_linear(3, [2, 0, 0, 0])",
        "cube(1).repeat_linear(3, \"2\")",
        "cube(1).repeat_linear(3, 2, :y)",
        "cube(1).repeat_linear(3, x: \"2\")",
        "cube(1).repeat_polar(3, \"90\")",
        "cube(1).repeat_polar(3, angle: \"90\")",
        // 2D offset, planes, faces and queries.
        "square(1).offset(\"1\")",
        "square(1).offset(delta: \"1\")",
        "square(1).offset(1, join: 2)",
        "square(1).offset(1, join: :spiky)",
        "cube(1).trim_by_plane(0, \"0\", 1)",
        "cube(1).trim_by_plane(0, 0, 1, \"5\")",
        "cube(1).slice(\"0.5\")",
        "cube(1).split_by_plane(0, 0, \"1\", 0)",
        "cube(1).split_by_plane(nz: \"1\")",
        "cube(1).split_by_plane(0, 0)",
        "cube(1).offset(\"1\")",
        "cube(1).offset(delta: \"1\")",
        "cube(1).simplify(\"0.1\")",
        "cube(1).contains?([0, \"0\", 0])",
        "cube(1).contains?([0, 0])",
        "cube(1).ray_cast([0, 0, 5], [0, :y, -5])",
        "cube(1).ray_cast([0, 0, 5], [0, -5])",
        "cube(1).min_gap(cube(1), \"100\")",
        "cube(1).min_gap(5)",
        // Sweeps.
        "square(1).extrude(\"5\")",
        "square(1).extrude(5, twist: \"30\")",
        "square(1).extrude(5, center: \"yes\")",
        "square(1).translate(x: 5).revolve(\"90\")",
        "square(1).translate(x: 5).revolve(deg: \"90\")",
        "square(1).helix(\"10\")",
        "square(1).helix(10, \"360\")",
        "square(1).loft(circle(r: 1), \"5\")",
        "square(1).loft(cube(1), 5)",
        // Primitives: positional and kwargs.
        "cube(\"10\")",
        "cube(10, \"20\", 30)",
        "cube(10, 20, 30, \"yes\")",
        "cube(x: \"10\")",
        // size: takes a number or an Array of sizes (cube(size: [1, 2, 3]) is a box)
        "cube(size: [1, \"2\", 3])",
        "cube(size: :big)",
        "square(10, 10, 1)",
        "cylinder(d: \"4\", h: 2)",
        "cylinder(r: 1, h: 2, center: 1)",
        "sphere(true)",
        "circle(radius: \"2\")",
        "regular_polygon(\"6\", 5)",
        "regular_polygon(sides: \"6\")",
        "torus(\"10\", 2)",
        "torus(major_r: 10, minor_r: \"2\")",
        "text(\"A\", \"12\")",
        "text(\"A\", size: \"12\")",
        "text(\"A\", font: 5)",
        "text(\"A\", halign: 1)",
        "text(\"A\", halign: \"middle\")",
        "text(\"A\", valign: :centre)",
    });
}

test "Stdlib: geometry coordinates reject NaN and inf" {
    try expectAllRaise(&.{.ValueError}, &.{
        "polygon([[0,0],[10,Number::NAN],[10,10]])",
        "polygon([[0,0],[Number::INFINITY,0],[10,10]])",
        "polyhedron([[0,0,0],[1,0,0],[0,1,0],[0,0,-Number::INFINITY]], " ++ TETRA_FACES ++ ")",
        "cube(1).translate(Number::INFINITY, 0, 0)",
        "cube(1).translate(z: Number::NAN)",
        "cube(1).rotate(x: Number::INFINITY)",
        "square(1).rotate(Number::NAN)",
        "cube(1).scale(Number::INFINITY, 1, 1)",
        "cube(1).mirror(Number::NAN, 0, 0)",
        "cube(1).transform([1,0,0, 0,1,0, 0,0,1, 0,0,Number::INFINITY])",
        "square(1).transform([1,0, 0,1, Number::NAN,0])",
        "cube(1).resize([Number::INFINITY, 0, 0])",
        "cube(1).align(cube(2), \"z\", \"min\", \"max\", Number::INFINITY)",
        "cube(1).align(cube(2), \"z\", \"min\", Number::NAN)",
        "cube(1).repeat_linear(3, [Number::INFINITY, 0, 0])",
        "cube(1).repeat_linear(3, 0, 0, Number::NAN)",
        "cube(1).repeat_polar(3, Number::NAN)",
        "square(1).offset(Number::INFINITY)",
        "cube(1).trim_by_plane(0, 0, 1, Number::INFINITY)",
        "cube(1).slice(Number::NAN)",
        "cube(1).split_by_plane(0, 0, 1, Number::NAN)",
        "cube(1).offset(Number::INFINITY)",
        "cube(1).simplify(Number::NAN)",
        "cube(1).contains?([0, Number::INFINITY, 0])",
        "cube(1).ray_cast([0, 0, Number::NAN], [0, 0, -5])",
        "cube(1).min_gap(cube(1), Number::INFINITY)",
        "cube(size: Number::NAN)",
        "torus(major_r: Number::INFINITY)",
        "text(\"A\", size: Number::NAN)",
    });
}

test "Stdlib: degenerate vectors and matrices are rejected" {
    try expectAllRaise(&.{.ValueError}, &.{
        // A zero mirror normal or scale factor can never produce a valid solid.
        "cube(1).mirror(0, 0, 0)",
        "cube(1).mirror()",
        "cube(1).mirror(x: 0)",
        "cube(1).scale(0)",
        "cube(1).scale(1, 0, 1)",
        "cube(1).scale(z: 0)",
        "square(1).scale(0, 1)",
        // Singular matrices flatten the shape the same way.
        "cube(1).transform([1,0,0, 0,1,0, 0,0,0, 0,0,0])",
        "cube(1).transform([1,2,3, 2,4,6, 0,0,1, 0,0,0])",
        "square(1).transform([1,2, 2,4, 0,0])",
        "cube(1).trim_by_plane(0, 0, 0)",
        "cube(1).split_by_plane(0, 0, 0, 1)",
        "cube(1).split_by_plane(nx: 0)",
        "cube(1).ray_cast([1, 2, 3], [1, 2, 3])",
        "cube(1).min_gap(cube(1), 0)",
        // A Solid's offset is never by nothing, and only with round edges.
        "cube(1).offset(0)",
        "cube(1).offset(1, join: :miter)",
        "cube(1).offset(1, join: :square)",
        "cube(1).offset(1, join: :bevel)",
    });
}

test "Stdlib: near-zero normals and subnormal factors are rejected, not silently emptied" {
    // Not exactly zero, but normalizing them underflows: these used to build an
    // empty or zero-volume solid with no error.
    try expectAllRaise(&.{.ValueError}, &.{
        "cube(1).mirror(1e-320, 0, 0)",
        "cube(1).mirror(1e-170, 1e-170, 0)",
        "cube(10).translate(x: -5).trim_by_plane(1e-200, 0, 0)",
        "cube(10).translate(x: -5).split_by_plane(1e-200, 0, 0, 0)",
        "cube(1).scale(1e-320)",
        "square(1).scale(1, 1e-320)",
        // det = inf - inf = NaN used to pass the `det == 0` check.
        "cube(1).transform([1e200,0,0, 0,1e200,1e200, 0,1e200,1e200, 0,0,0])",
        // A subnormal determinant flattens the shape as surely as 0.
        "cube(1).transform([1e-110,0,0, 0,1e-110,0, 0,0,1e-110, 0,0,0])",
    });
    try expectScripts(&.{
        .{ .src = rescued("cube(1).mirror(1e-320, 0, 0)"), .expected = .{ .str = "ValueError: mirror expects a non-zero plane normal, got [1e-320, 0, 0]" } },
        .{ .src = rescued("cube(1).trim_by_plane(0, 1e-200, 0)"), .expected = .{ .str = "ValueError: trim_by_plane expects a non-zero plane normal, got [0, 1e-200, 0]" } },
    });
}

test "Stdlib: tiny-but-normal and huge vectors, Sketch z scale and nil step still build" {
    try expectScripts(&.{
        // The smallest normals that still normalize keep working, as do huge ones.
        .{ .src = "r = cube(1).mirror(1e-150, 0, 0).volume.round(6)", .expected = .{ .num = 1 } },
        .{ .src = "r = cube(1).mirror(1e200, 0, 0).volume.round(6)", .expected = .{ .num = 1 } },
        .{ .src = "r = cube(10).translate(x: -5).trim_by_plane(1e-150, 0, 0).volume.round(6)", .expected = .{ .num = 500 } },
        // A Sketch ignores the z factor, so a 0 there is harmless.
        .{ .src = "r = square(1).scale(2, 2, 0).extrude(1).volume.round(6)", .expected = .{ .num = 4 } },
        // A nil step (a forwarded optional parameter) means no offset.
        .{ .src = "r = cube(1).repeat_linear(3, nil).volume.round(6)", .expected = .{ .num = 1 } },
    });
}

test "Stdlib: lazily formatted element errors keep their exact wording" {
    try expectScripts(&.{
        .{ .src = rescued("polyhedron(" ++ TETRA_PTS ++ ", [[0,1,2],[0,3,\"a\"],[0,2,3],[1,3,2]])"), .expected = .{ .str = "TypeError: polyhedron expects a number for a point index (face 1, entry 2), got String" } },
        .{ .src = rescued("polyhedron(" ++ TETRA_PTS ++ ", [[0,1,2],5,[0,2,3],[1,3,2]])"), .expected = .{ .str = "TypeError: polyhedron expects an Array for face 1, got Number" } },
        .{ .src = rescued("polygon([[0,0],[1,0],5])"), .expected = .{ .str = "TypeError: polygon expects an Array for point 2, got Number" } },
        .{ .src = rescued("polygon([[0,0],[1,0],[0,Number::INFINITY]])"), .expected = .{ .str = "ValueError: polygon expects a finite number for a coordinate (point 2, component 1), got Infinity" } },
        .{ .src = rescued("polygon([[0,0],[1,0],[0,1]], paths: [[0,1,2], 7])"), .expected = .{ .str = "TypeError: polygon expects an Array for path 1, got Number" } },
        .{ .src = rescued("polygon([[0,0],[1,0],[0,1]], paths: [[0,1]])"), .expected = .{ .str = "ValueError: polygon needs at least 3 point indices in path 0, got 2" } },
        .{ .src = rescued("polygon([[0,0],[1,0],[0,1]], paths: [[0,1,Number::INFINITY]])"), .expected = .{ .str = "ValueError: polygon expects a finite number for a point index (path 0, entry 2), got Infinity" } },
        .{ .src = rescued("cube(1).transform([1,0,0, 0,1,0, 0,0,Number::INFINITY, 0,0,0])"), .expected = .{ .str = "ValueError: transform expects a finite number for a matrix entry (index 8), got Infinity" } },
    });
}

test "Stdlib: rescued argument errors name the method, the position and the bad type" {
    try expectScripts(&.{
        .{ .src = rescued("polygon([[0,0],[10,\"x\"],[10,10]]).extrude(1).volume"), .expected = .{ .str = "TypeError: polygon expects a number for a coordinate (point 1, component 1), got String" } },
        .{ .src = rescued("polygon([[0,0],[10,0],[Number::NAN,10]])"), .expected = .{ .str = "ValueError: polygon expects a finite number for a coordinate (point 2, component 0), got NaN" } },
        .{ .src = rescued("polygon([[0,0],[10],[10,10]])"), .expected = .{ .str = "ValueError: polygon expects point 1 to have 2 numbers, got 1" } },
        .{ .src = rescued("polygon([[0,0],[1,0],[0,1]], paths: [[0,1,[2]]])"), .expected = .{ .str = "TypeError: polygon expects a number for a point index (path 0, entry 2), got Array" } },
        .{ .src = rescued("polyhedron([[0,0,0],[1,0,0],[0,1,0],[0,nil,1]], " ++ TETRA_FACES ++ ")"), .expected = .{ .str = "TypeError: polyhedron expects a number for a coordinate (point 3, component 1), got nil" } },
        .{ .src = rescued("polyhedron(" ++ TETRA_PTS ++ ", [[0,1,2],[0,3,1,2],[0,2,3],[1,3,2]])"), .expected = .{ .str = "ValueError: polyhedron face 1 can't be cut into triangles: seen on its plane, its outline crosses itself (a face's corners lie in one plane, in order around it)" } },
        .{ .src = rescued("cube(1).translate(z: \"up\")"), .expected = .{ .str = "TypeError: translate expects a number for z, got String" } },
        .{ .src = rescued("cube(1).rotate(0, :y)"), .expected = .{ .str = "TypeError: rotate expects a number for y, got Symbol" } },
        .{ .src = rescued("cube(1).transform([1,0,0, 0,1,0, 0,0,:s, 0,0,0])"), .expected = .{ .str = "TypeError: transform expects a number for a matrix entry (index 8), got Symbol" } },
        .{ .src = rescued("cube(1).transform([1,0,0, 0,1,0, 0,0,1, 0,0])"), .expected = .{ .str = "ValueError: transform expects the matrix to have 12 numbers, got 11" } },
        .{ .src = rescued("cube(1).trim_by_plane(0, \"a\", 1)"), .expected = .{ .str = "TypeError: trim_by_plane expects a number for ny, got String" } },
        .{ .src = rescued("cube(1).contains?([0, 0, [1]])"), .expected = .{ .str = "TypeError: contains? expects a number for a coordinate (component 2), got Array" } },
        .{ .src = rescued("cube(x: true)"), .expected = .{ .str = "TypeError: cube expects a number for x, got Boolean" } },
        .{ .src = rescued("text(\"A\", halign: 5)"), .expected = .{ .str = "TypeError: text expects a String or Symbol for halign, got Number" } },
        .{ .src = rescued("cube(1).translate(Number::INFINITY)"), .expected = .{ .str = "ValueError: translate expects a finite number for x, got Infinity" } },
        .{ .src = rescued("cube(1).mirror(0, 0, 0)"), .expected = .{ .str = "ValueError: mirror expects a non-zero plane normal, got [0, 0, 0]" } },
        .{ .src = rescued("cube(1).scale(1, 0, 1)"), .expected = .{ .str = "ValueError: scale factors must be non-zero, got [1, 0, 1]" } },
        // Errors that used to surface as the generic "Native Execution Error" when rescued.
        .{ .src = rescued("polyhedron(" ++ TETRA_PTS ++ ", [[0,1,2],[0,3,1],[0,2,3],[4,2,3]])"), .expected = .{ .str = "ValueError: polyhedron face index 4 is out of range (0..4)" } },
        .{ .src = rescued("cube(Number::NAN)"), .expected = .{ .str = "ValueError: cube expects x to be a finite number greater than zero, got NaN" } },
        .{ .src = rescued("cube(-1)"), .expected = .{ .str = "ValueError: cube expects x to be a finite number greater than zero, got -1" } },
    });
}

test "Stdlib: valid coordinates and vector arguments still build" {
    try expectRuns(.ok, &.{
        "polygon([[0,0],[10,0],[10,10]])",
        "polygon([[0.5,-1.5],[10,0],[-3,10.25]]).extrude(2)",
        "polygon([[0,0],[10,0],[10,10],[0,10],[2,2],[8,2],[8,8],[2,8]], paths: [[0,1,2,3],[4,5,6,7]])",
        "polygon([[0,0],[10,0],[10,10],[0,10]], [[0,1,2,3]])",
        "polygon([[0,0],[10,0],[10,10]], paths: nil)",
        "polyhedron(" ++ TETRA_PTS ++ ", " ++ TETRA_FACES ++ ")",
        "polyhedron([[0,0,0],[1.5,0,0],[0,-1.5,0],[0,0,2.25]], " ++ TETRA_FACES ++ ")",
        "cube(1).translate(1, -2, 3.5)",
        "cube(1).translate(x: -1)",
        "cube(1).translate(1, z: 2)",
        "cube(1).translate()",
        "square(1).translate(2, -3)",
        "cube(1).rotate(10, 20, 30)",
        "cube(1).rotate(z: -45.5)",
        "square(1).rotate(45)",
        "cube(1).scale(2)",
        "cube(1).scale(-1, 1, 1)",
        "cube(1).scale(x: 0.5, z: 3)",
        "square(1).scale(2, 0.5)",
        "cube(1).mirror(1, 0, 0)",
        "cube(1).mirror(z: -1)",
        "cube(1).mirror(0.5, 0.5, 0)",
        "cube(1).transform([1,0,0, 0,1,0, 0,0,1, 5,10,15])",
        "cube(1).transform([2.5,0,0, 0,-1,0, 0,0,1, 0,0,0])",
        "square(1).transform([1,0, 0,1, 2,4])",
        "square(1).transform([1.1,0.5, 0,1, -2,0])",
        "cube(10).resize([20])",
        "cube(10).resize([20, 0, 0], auto: true)",
        "cube(10).resize([0, 0, 5.5])",
        "cube(1).align(cube(2), \"z\", \"min\", \"max\")",
        "cube(1).align(cube(2), \"z\", \"min\", \"max\", 1.5)",
        "cube(1).align(cube(2), \"z\", \"min\", -2)",
        "cube(1).align(cube(2), \"z\", \"min\", nil, 1)",
        "cube(1).repeat_linear(3, [2, 0, 0])",
        "cube(1).repeat_linear(3, [2])",
        "cube(1).repeat_linear(3, 2, -1, 0.5)",
        "cube(1).repeat_linear(3, x: 2, z: 1)",
        "cube(1).repeat_linear(3)",
        "cube(1).repeat_polar(4)",
        "cube(1).repeat_polar(3, 90)",
        "cube(1).repeat_polar(3, angle: 180.5)",
        "square(1).offset(-0.25)",
        "square(1).offset(delta: 1, join: :miter)",
        "square(1).offset(1, join: \"bevel\")",
        "square(1).offset(1, join: :square)",
        "square(1).offset(1, join: :round)",
        "cube(1).trim_by_plane(0, 0, 1)",
        "cube(1).trim_by_plane(0, 0, -1, -0.5)",
        "cube(1).slice()",
        "cube(1).slice(0.5)",
        "cube(1).split_by_plane()",
        "cube(1).split_by_plane(0, 0, 1, 0.5)",
        "cube(1).split_by_plane(0, 0, 1)",
        "cube(1).split_by_plane(nz: 1, offset: 0.5)",
        "cube(1).split_by_plane(offset: 0.5)",
        "cube(1).offset(0.5)",
        "cube(1).offset(delta: 1, join: :round)",
        "cube(1).simplify(0.01)",
        "cube(1).simplify()",
        "cube(1).contains?([0.5, 0.5, 0.5])",
        "cube(1).contains?([-1, 2.5, 0])",
        "cube(1).ray_cast([0.5, 0.5, 5], [0.5, 0.5, -5])",
        "cube(1).min_gap(cube(1).translate(x: 5))",
        "cube(1).min_gap(cube(1).translate(x: 5), 50.5)",
        "square(1).extrude(5)",
        "square(1).extrude(h: 2.5, twist: -30, scale: 0.5, slices: 4, center: true)",
        "square(1).extrude(5, scale_x: 0.5, scale_y: 2)",
        "square(1).translate(x: 5).revolve(90)",
        "square(1).translate(x: 5).revolve(deg: 180)",
        "square(1).helix(10, 180)",
        "square(1).helix(h: 5, twist: -90, slices: 8)",
        "square(1).loft(circle(r: 2), 5)",
        "cube(1, 2, 3, true)",
        "cube(size: 2)",
        "cube(x: 1.5, y: 2, z: 3, round_r: 0.2)",
        "square(2, 3, true)",
        "square(4, chamfer: 0.5, center: false)",
        "cylinder(d: 4, h: 2)",
        "cylinder(2, 5, true)",
        "cylinder(r1: 1, r2: 2, h: 3, round_r: nil)",
        "sphere(r: 1.5)",
        "circle(d: 3)",
        "circle(radius: 2, segments: 12)",
        "regular_polygon(5, 2)",
        "regular_polygon(sides: 8, r: 1)",
        "torus(5, 1)",
        "torus(major_r: 5.5, minor_r: 1)",
        "text(\"A\", 12, halign: :center, valign: \"top\", font: \"sans\")",
        "text(\"A\", halign: \"left\", valign: :baseline)",
        "text(\"A\", size: 5, halign: :right, valign: :bottom, tolerance: 0.05)",
    });
}

test "Stdlib: validated geometry methods keep their results for valid input" {
    try expectScripts(&.{
        .{ .src = "r = polygon([[0,0],[10,0],[10,10]]).extrude(1).volume.round(6)", .expected = .{ .num = 50 } },
        .{ .src = "r = polygon([[0,0],[10,0],[10,10],[0,10],[2,2],[8,2],[8,8],[2,8]], paths: [[0,1,2,3],[4,5,6,7]]).extrude(1).volume.round(6)", .expected = .{ .num = 64 } },
        .{ .src = "r = polyhedron([[0,0,0],[6,0,0],[0,6,0],[0,0,6]], [[0,2,1],[0,1,3],[0,3,2],[1,2,3]]).volume.round(6)", .expected = .{ .num = 36 } },
        .{ .src = "r = cube(2).scale(-1, 1, 1).volume.round(6)", .expected = .{ .num = 8 } },
        .{ .src = "r = cube(2).scale(1.5, z: 2).volume.round(6)", .expected = .{ .num = 24 } },
        .{ .src = "r = cube(2).mirror(1, 0, 0).bbox.x_min", .expected = .{ .num = -2 } },
        .{ .src = "r = cube(1).transform([2,0,0, 0,1,0, 0,0,1, 0,0,10]).bbox.z_min", .expected = .{ .num = 10 } },
        .{ .src = "r = cube(10).resize([20]).volume.round(6)", .expected = .{ .num = 2000 } },
        .{ .src = "r = cube(10).resize([20, 0, 0], auto: true).volume.round(6)", .expected = .{ .num = 8000 } },
        .{ .src = "r = cube(1).repeat_linear(3, 2, 0, 0).bbox.x_max", .expected = .{ .num = 5 } },
        .{ .src = "r = cube(1).repeat_linear(3, [0, 2]).bbox.y_max", .expected = .{ .num = 5 } },
        .{ .src = "r = cube(1).align(cube(2), \"z\", \"min\", \"max\", 1.5).bbox.z_min", .expected = .{ .num = 3.5 } },
        .{ .src = "r = cube(10).trim_by_plane(0, 0, 1, 4).volume.round(6)", .expected = .{ .num = 600 } },
        // The default plane is still x = 0 when no normal component is given.
        .{ .src = "parts = cube(10, 20, 30).split_by_plane(offset: 4)\nr = [parts[0].volume.round(6), parts[1].volume.round(6)]", .expected = .{ .nums = &.{ 3600, 2400 } } },
        .{ .src = "parts = cube(10, 20, 30).split_by_plane(0, 0, 1, 10)\nr = [parts[0].volume.round(6), parts[1].volume.round(6)]", .expected = .{ .nums = &.{ 4000, 2000 } } },
    });
}

test "Stdlib: split_by_plane normal kwargs default the other components to 0" {
    // nz: 1 alone used to keep the default nx = 1, splitting along a diagonal plane.
    try expectScripts(&.{
        .{ .src = "parts = cube(10, 20, 30).split_by_plane(nz: 1, offset: 10)\nr = [parts[0].volume.round(6), parts[1].volume.round(6)]", .expected = .{ .nums = &.{ 4000, 2000 } } },
        .{ .src = "parts = cube(10, 20, 30).split_by_plane(ny: -1, offset: -5)\nr = [parts[0].volume.round(6), parts[1].volume.round(6)]", .expected = .{ .nums = &.{ 1500, 4500 } } },
    });
}

test "Stdlib: split_by_plane keeps both halves alive across GC" {
    var vm = try initVm();
    defer vm.deinit();
    // Collect on every allocation: an unrooted half would be swept before it reaches the array.
    vm.gc.stress = true;
    defer vm.gc.stress = false;
    try testing.expectEqual(InterpretResult.ok, try runOn(&vm, "parts = cube(10).split_by_plane(0, 0, 1, 4)\nr = [parts[0].volume.round(6), parts[1].volume.round(6)]"));
    const r = vm.globals.get("r") orelse return error.MissingGlobal;
    const items = r.asArray().items.items;
    try testing.expectEqual(@as(usize, 2), items.len);
    try testing.expectEqual(@as(f64, 600), items[0].asNumber());
    try testing.expectEqual(@as(f64, 400), items[1].asNumber());
}

test "Stdlib: non-finite numbers print the same on every platform" {
    // `inf - inf` is a NaN with the sign bit set on x86 (printed "-nan" by {d}) but not on
    // ARM ("nan"), so output and error messages used to differ between machines.
    try expectScripts(&.{
        .{ .src = "r = (Number::NAN).to_s", .expected = .{ .str = "NaN" } },
        .{ .src = "r = Number::INFINITY.to_s", .expected = .{ .str = "Infinity" } },
        .{ .src = "r = (-Number::INFINITY).to_s", .expected = .{ .str = "-Infinity" } },
        .{ .src = "r = \"#{Number::NAN} #{-Number::INFINITY}\"", .expected = .{ .str = "NaN -Infinity" } },
        .{ .src = "r = (0..Number::INFINITY).to_s", .expected = .{ .str = "0..Infinity" } },
        .{ .src = "r = 2.5.to_s", .expected = .{ .str = "2.5" } },
    });
}

test "Stdlib: Sketch#contains? tests the closed 2D region" {
    // contains? on a sketch used to fail with "Native Execution Error": the method only
    // accepted solids.
    const square = "s = square(10)\n";
    const ring = "s = square(10, center: true) - circle(r: 3)\n";
    try expectScripts(&.{
        .{ .src = square ++ "r = s.contains?([5, 5])", .expected = .{ .boolean = true } },
        .{ .src = square ++ "r = s.contains?([15, 5])", .expected = .{ .boolean = false } },
        .{ .src = square ++ "r = s.contains?([-0.5, 5])", .expected = .{ .boolean = false } },
        // Closed region: the outline and corners count as inside.
        .{ .src = square ++ "r = s.contains?([10, 5])", .expected = .{ .boolean = true } },
        .{ .src = square ++ "r = s.contains?([0, 0])", .expected = .{ .boolean = true } },
        // A sketch lies in the z = 0 plane.
        .{ .src = square ++ "r = s.contains?([5, 5, 0])", .expected = .{ .boolean = true } },
        .{ .src = square ++ "r = s.contains?([5, 5, 3])", .expected = .{ .boolean = false } },
        // Holes are not material; their outline is.
        .{ .src = ring ++ "r = s.contains?([0, 0])", .expected = .{ .boolean = false } },
        .{ .src = ring ++ "r = s.contains?([4, 0])", .expected = .{ .boolean = true } },
        .{ .src = ring ++ "r = s.contains?([4.9, 4.9])", .expected = .{ .boolean = true } },
        // Transforms and arbitrary polygons.
        .{ .src = "s = square(2).translate(x: 20)\nr = s.contains?([21, 1])", .expected = .{ .boolean = true } },
        .{ .src = "s = square(2).translate(x: 20)\nr = s.contains?([1, 1])", .expected = .{ .boolean = false } },
        .{ .src = "s = polygon([[0, 0], [10, 0], [0, 10]])\nr = s.contains?([2, 2])", .expected = .{ .boolean = true } },
        .{ .src = "s = polygon([[0, 0], [10, 0], [0, 10]])\nr = s.contains?([8, 8])", .expected = .{ .boolean = false } },
        // Solids are unchanged.
        .{ .src = "r = cube(10).contains?([5, 5, 5])", .expected = .{ .boolean = true } },
    });
    try expectScripts(&.{
        .{ .src = rescued("square(10).contains?([5])"), .expected = .{ .str = "ValueError: contains? expects the point to have 2 to 3 numbers, got 1" } },
        .{ .src = rescued("cube(10).contains?([5, 5])"), .expected = .{ .str = "ValueError: contains? expects the point to have 3 numbers, got 2" } },
        // The B-Rep engine answers for a sketch and (since M3) for a solid, exactly
        .{ .src = "CAD.config(engine: :brep)\nr = square(10).contains?([5, 5])", .expected = .{ .boolean = true } },
        .{ .src = "CAD.config(engine: :brep)\nr = (square(10) - square(4).translate(3, 3)).contains?([5, 5])", .expected = .{ .boolean = false } },
        .{ .src = "CAD.config(engine: :brep)\nr = cube(10).contains?([5, 5, 5])", .expected = .{ .boolean = true } },
        .{ .src = "CAD.config(engine: :brep)\nr = cylinder(r: 5, h: 10).contains?([3.6, 3.6, 5])", .expected = .{ .boolean = false } },
    });
}

test "Stdlib: kernel failures and invalid meshes raise GeometryError instead of wrong geometry" {
    const tetra = "pts = [[0,0,0],[1,0,0],[0,1,0],[0,0,1]]\n";
    try expectScripts(&.{
        // Non-manifold input (inconsistent winding, a duplicated face) used to export nothing.
        .{ .src = tetra ++ comptime rescued("polyhedron(pts, [[0,1,2],[0,3,1],[0,2,3],[1,2,3]]).volume"), .expected = .{ .str = "GeometryError: polyhedron produced invalid geometry: the mesh is not a closed manifold (every edge must join exactly two faces, with consistent winding)" } },
        .{ .src = tetra ++ comptime rescued("polyhedron(pts, [[0,1,2],[0,3,1],[0,2,3],[0,1,2]]).volume"), .expected = .{ .str = "GeometryError: polyhedron produced invalid geometry: the mesh is not a closed manifold (every edge must join exactly two faces, with consistent winding)" } },
        // The B-Rep offset used to return the unchanged sketch (refused until M2, exact since).
        .{ .src = "CAD.config(engine: :brep)\nr = square(10).offset(1, join: :miter).extrude(1).volume", .expected = .{ .num = 144 } },
        // An empty result is valid geometry, not a failure.
        .{ .src = "r = (cube(1) - cube(5, center: true)).volume", .expected = .{ .num = 0 } },
        .{ .src = "r = (cube(1) & cube(1).translate(x: 5)).volume", .expected = .{ .num = 0 } },
    });
}

test "Stdlib: a VM its host gave no file system reads no file and writes none" {
    // VM.init gave every VM the disk at the working directory, so a host that didn't give
    // its own (the LSP's hover run sets a sandbox after init) let a script use the disk.
    // The file is there: run from elsewhere, FileNotFound proved nothing. Its path is in a
    // single-quoted string, which takes a Windows path's backslashes as they are.
    try std.Io.Dir.cwd().access(testing.io, @import("test_paths").core_dir ++ "/build.zig", .{});
    try test_support.expectScripts(&.{
        .{ .src = comptime rescued("import_stl('" ++ @import("test_paths").core_dir ++ "/build.zig')"), .expected = .{ .str = "ImportError: could not read STL file '" ++ @import("test_paths").core_dir ++ "/build.zig': FileNotFound" } },
        .{ .src = comptime rescued("cube(1).export_stl(\"vm_no_files.stl\")"), .expected = .{ .str = "RuntimeError: export_stl: could not write 'vm_no_files.stl': AccessDenied" } },
        // `mtl:` by keyword alone: `export_obj(path, true)` didn't say what it turned on
        .{ .src = comptime rescued("cube(1).export_obj(\"x.obj\", true)"), .expected = .{ .str = "ArgumentError: export_obj takes at most 1 positional argument (path), got 2" } },
        .{ .src = comptime rescued("cube(1).export_obj(\"vm_no_files.obj\", mtl: true)"), .expected = .{ .str = "RuntimeError: export_obj: could not write 'vm_no_files.obj': AccessDenied" } },
    });
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(testing.io, "vm_no_files.stl", .{}));
}

test "Stdlib: an export writes a file named for its format alone, never the project's own" {
    // `cube(1).export_stl("main.kup")` wrote a mesh over the script, and a dependency could
    // rewrite .kupcad.json (its memory limit) or kupcad.pkg.json
    try test_support.expectScripts(&.{
        .{ .src = comptime rescued("cube(1).export_stl(\"main.kup\")"), .expected = .{ .str = "ArgumentError: export_stl writes a .stl file, not 'main.kup'" } },
        .{ .src = comptime rescued("cube(1).export_step(\".kupcad.json\")"), .expected = .{ .str = "ArgumentError: export_step writes a .step or .stp file, not '.kupcad.json'" } },
        .{ .src = comptime rescued("cube(1).export_3mf(\"kupcad.pkg.lock\")"), .expected = .{ .str = "ArgumentError: export_3mf writes a .3mf file, not 'kupcad.pkg.lock'" } },
        .{ .src = comptime rescued("square(1).export_svg(\"parts/plate.dxf\")"), .expected = .{ .str = "ArgumentError: export_svg writes a .svg file, not 'parts/plate.dxf'" } },
        // Named for it, in any case, it is written (here refused only for want of a disk)
        .{ .src = comptime rescued("cube(1).export_stl(\"part.STL\")"), .expected = .{ .str = "RuntimeError: export_stl: could not write 'part.STL': AccessDenied" } },
        .{ .src = comptime rescued("cube(1).export_gltf(\"part.json\")"), .expected = .{ .str = "ArgumentError: export_gltf writes a .gltf or .glb file, not 'part.json'" } },
    });
}

test "Stdlib: import_stl errors are rescuable ImportErrors, a mesh that encloses nothing too" {
    var mem_vfs = MemoryVfs.init(testing.allocator);
    defer mem_vfs.deinit();
    // A single triangle: valid STL, but not a closed solid.
    try mem_vfs.vfs().writeFile("tri.stl", "solid t\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nvertex 0 1 0\nendloop\nendfacet\nendsolid t\n");
    try mem_vfs.vfs().writeFile("junk.stl", "not an stl at all");
    const cases = [_]ScriptCase{
        .{ .src = rescued("import_stl(\"missing.stl\")"), .expected = .{ .str = "ImportError: could not read STL file 'missing.stl': FileNotFound" } },
        .{ .src = rescued("import_stl(\"tri.stl\").volume"), .expected = .{ .str = "ImportError: could not read STL file 'tri.stl': its mesh encloses no volume (triangles of a sheet, open all round, back to back with the patches that would close it)" } },
        .{ .src = rescued("import_stl(\"tri.stl\", repair: false)"), .expected = .{ .str = "ImportError: could not read STL file 'tri.stl': its mesh isn't closed: 3 edges are on one triangle only; the first from [0, 0, 0] to [0, 1, 0]; import_stl(path) mends what it can" } },
    };
    for (cases) |case| {
        errdefer std.debug.print("script: {s}\n", .{case.src});
        var vm = try initVm();
        defer vm.deinit();
        vm.vfs = mem_vfs.vfs();
        try testing.expectEqual(InterpretResult.ok, try runOn(&vm, case.src));
        const r = vm.globals.get("r") orelse return error.MissingGlobal;
        try testing.expectEqualStrings(case.expected.str, r.asString().chars);
    }
    {
        var vm = try initVm();
        defer vm.deinit();
        vm.vfs = mem_vfs.vfs();
        try testing.expectEqual(InterpretResult.ok, try runOn(&vm, comptime rescued("import_stl(\"junk.stl\")")));
        const r = vm.globals.get("r") orelse return error.MissingGlobal;
        try testing.expectEqualStrings("ImportError: could not read STL file 'junk.stl': it isn't STL: too short for a binary STL (84 bytes at least) and not ASCII STL (which starts with \"solid\")", r.asString().chars);
    }
}

test "Stdlib: degenerate solids are rejected or repaired instead of exported wrong" {
    const tetra = "pts = [[0,0,0],[1,0,0],[0,1,0],[0,0,1]]\n";
    const outward = "[[0,2,1],[0,1,3],[0,3,2],[1,2,3]]";
    const inward = "[[0,1,2],[0,3,1],[0,2,3],[1,3,2]]";
    try expectScripts(&.{
        // A tube reaching the axis makes the torus intersect itself.
        .{ .src = comptime rescued("torus(major_r: 5, minor_r: 5)"), .expected = .{ .str = "ValueError: torus needs minor_r smaller than major_r, got minor_r 5 and major_r 5" } },
        .{ .src = comptime rescued("torus(major_r: 2, minor_r: 3)"), .expected = .{ .str = "ValueError: torus needs minor_r smaller than major_r, got minor_r 3 and major_r 2" } },
        .{ .src = "r = torus(major_r: 10, minor_r: 2).volume > 0", .expected = .{ .boolean = true } },
        // An inward-wound polyhedron used to be an inside-out solid with negative volume.
        .{ .src = tetra ++ "r = polyhedron(pts, " ++ inward ++ ").volume", .expected = .{ .num = 1.0 / 6.0 } },
        .{ .src = tetra ++ "r = polyhedron(pts, " ++ outward ++ ").volume", .expected = .{ .num = 1.0 / 6.0 } },
        // ... and booleans with it were wrong.
        .{ .src = tetra ++ "r = (cube(1) - polyhedron(pts, " ++ inward ++ ")).volume", .expected = .{ .num = 1.0 - 1.0 / 6.0 } },
        // A hull would fill a concave profile in: its loft is the ruled surface, a notch
        // and all (a prism of the notched square)
        .{ .src = "r = polygon([[0,0],[10,0],[10,10],[5,3],[0,10]]).loft(polygon([[0,0],[10,0],[10,10],[5,3],[0,10]]), 5).volume", .expected = .{ .num = (100 - 35) * 5 } },
        // With holes: each hole lofted to the one at its place in the other's box, run
        // through; a 16-gon of radius r has 8 r² sin(π/8) (the kernel's mesh keeps floats)
        .{ .src = "p = square(10, center: true) - circle(r: 2, segments: 16)\nr = (p.loft(p, 5).volume - (100 - 32 * Math.sin(Math::PI / 8)) * 5).abs < 1e-4", .expected = .{ .boolean = true } },
        // Two holes given the other way round: each frustum's volume is h/3 (A + a + √(Aa)),
        // the square's 700 and the holes' 56 and 14 times sin(π/8)
        .{ .src = "b = square(20, center: true) - circle(r: 2, segments: 16).translate(x: -5) - circle(r: 1, segments: 16).translate(x: 5)\n" ++
            "t = square(10, center: true) - circle(r: 0.5, segments: 16).translate(x: 2.5) - circle(r: 1, segments: 16).translate(x: -2.5)\nr = (b.loft(t, 3).volume - (700 - 70 * Math.sin(Math::PI / 8))).abs < 1e-4", .expected = .{ .boolean = true } },
        // Two outlines side by side, each lofted to its own
        .{ .src = "p = square(2) + square(2).translate(x: 5)\nr = p.loft(p, 4).volume", .expected = .{ .num = 32 } },
        .{ .src = comptime rescued("polygon([[0,0],[10,0],[10,10],[5,3],[0,10]]).loft(square(10, center: true) - circle(r: 2), 5).volume"), .expected = .{ .str = "ValueError: loft joins each outline and hole of one profile to one of the other, and the base has 0 holes where the top has 1" } },
        // A convex loft spans exactly [0, height]: square to equal square is a prism.
        .{ .src = "r = square(4).loft(square(4), 10).volume", .expected = .{ .num = 160 } },
        .{ .src = "r = square(4).loft(square(4), 10).bbox.max[2]", .expected = .{ .num = 10 } },
    });
}

test "Stdlib: sphere resolution follows segments and the active config" {
    const with_8_segments = "v = nil\nCAD.with_config(resolution: { segments: 8 }) do\n  v = ";
    try expectScripts(&.{
        // Both used to be Manifold's built-in default, whatever was asked for.
        .{ .src = "r = sphere(r: 1, segments: 8).volume < sphere(r: 1, segments: 64).volume", .expected = .{ .boolean = true } },
        .{ .src = with_8_segments ++ "sphere(r: 1).volume\nend\nr = v == sphere(r: 1, segments: 8).volume && v < sphere(r: 1, segments: 64).volume", .expected = .{ .boolean = true } },
        // A Solid's offset rounds with a sphere, so its corners follow the config too.
        .{ .src = with_8_segments ++ "cube(1).offset(0.5).volume\nend\nr = v == cube(1).minkowski(sphere(r: 0.5, segments: 8)).volume && v < cube(1).minkowski(sphere(r: 0.5, segments: 64)).volume", .expected = .{ .boolean = true } },
    });
}

test "Stdlib: unknown keywords are ArgumentErrors that list the accepted ones" {
    // Each of these used to be ignored silently, building the default shape instead.
    const cases = [_]struct { src: []const u8, method: []const u8, accepted: []const u8 }{
        .{ .src = "cube(1, bogus: 1)", .method = "cube", .accepted = "x, y, z, size, center, round_r, chamfer, segments" },
        .{ .src = "square(1, bogus: 1)", .method = "square", .accepted = "x, y, size, center, round_r, chamfer, segments" },
        .{ .src = "cylinder(r: 1, bogus: 1)", .method = "cylinder", .accepted = "r, r1, r2, d, d1, d2, radius, h, center, round_r, chamfer, segments, sides" },
        .{ .src = "sphere(r: 1, bogus: 1)", .method = "sphere", .accepted = "r, d, radius, segments" },
        .{ .src = "circle(r: 1, bogus: 1)", .method = "circle", .accepted = "r, d, radius, segments, sides" },
        .{ .src = "regular_polygon(bogus: 1)", .method = "regular_polygon", .accepted = "sides, r, d, radius, across_flats" },
        .{ .src = "torus(bogus: 1)", .method = "torus", .accepted = "major_r, minor_r, segments" },
        .{ .src = "polygon([[0,0],[1,0],[0,1]], bogus: 1)", .method = "polygon", .accepted = "paths, round_r, chamfer, segments" },
        .{ .src = "polyhedron(" ++ TETRA_PTS ++ ", " ++ TETRA_FACES ++ ", bogus: 1)", .method = "polyhedron", .accepted = "points, faces" },
        .{ .src = "text(\"A\", bogus: 1)", .method = "text", .accepted = "size, tolerance, font, halign, valign" },
        .{ .src = "cube(1).translate(bogus: 1)", .method = "translate", .accepted = "x, y, z" },
        .{ .src = "cube(1).rotate(bogus: 1)", .method = "rotate", .accepted = "x, y, z, angle, axis, about" },
        .{ .src = "cube(1).scale(bogus: 1)", .method = "scale", .accepted = "x, y, z" },
        .{ .src = "cube(1).mirror(bogus: 1)", .method = "mirror", .accepted = "x, y, z" },
        .{ .src = "cube(1).resize([2], bogus: 1)", .method = "resize", .accepted = "auto" },
        .{ .src = "cube(1).repeat_linear(2, bogus: 1)", .method = "repeat_linear", .accepted = "x, y, z" },
        .{ .src = "cube(1).repeat_polar(2, bogus: 1)", .method = "repeat_polar", .accepted = "angle" },
        .{ .src = "square(1).extrude(bogus: 1)", .method = "extrude", .accepted = "h, slices, twist, scale_x, scale_y, scale, center" },
        .{ .src = "square(1).revolve(bogus: 1)", .method = "revolve", .accepted = "deg, angle, segments" },
        .{ .src = "square(1).helix(bogus: 1)", .method = "helix", .accepted = "h, twist, pitch, turns, slices" },
        .{ .src = "square(1).offset(bogus: 1)", .method = "offset", .accepted = "delta, join, miter_limit, segments" },
        .{ .src = "cube(1).split_by_plane(bogus: 1)", .method = "split_by_plane", .accepted = "nx, ny, nz, offset, normal" },
        .{ .src = "cube(1).offset(bogus: 1)", .method = "offset", .accepted = "delta, join, miter_limit, segments" },
        .{ .src = "cube(1).project(bogus: 1)", .method = "project", .accepted = "cut" },
        .{ .src = "cube(1).material(bogus: 1)", .method = "material", .accepted = "color, alpha, roughness, metallic, transmission, density" },
    };
    const iter_cases = comptime blk: {
        var list: [cases.len]ScriptCase = undefined;
        for (cases, &list) |case, *iter_case| iter_case.* = .{
            .src = rescued(case.src),
            .expected = .{ .str = "ArgumentError: " ++ case.method ++ " does not take a keyword 'bogus' (it accepts: " ++ case.accepted ++ ")" },
        };
        break :blk list;
    };
    try expectScripts(&iter_cases);

    try expectScripts(&.{
        // The typos that motivated the check (revolve(angle:) was one, and is deg: now).
        .{ .src = comptime rescued("square(1).revolve(degree: 90)"), .expected = .{ .str = "ArgumentError: revolve does not take a keyword 'degree' (it accepts: deg, angle, segments)" } },
        .{ .src = comptime rescued("cube(1).translate(X: 5)"), .expected = .{ .str = "ArgumentError: translate does not take a keyword 'X' (it accepts: x, y, z)" } },
        // Keywords valid for one primitive are not quietly accepted by another.
        .{ .src = comptime rescued("sphere(r: 5, h: 3)"), .expected = .{ .str = "ArgumentError: sphere does not take a keyword 'h' (it accepts: r, d, radius, segments)" } },
        .{ .src = comptime rescued("cube(1, {1 => 2})"), .expected = .{ .str = "ArgumentError: cube keywords must be names, got a Number key" } },
        // Values of the wrong type used to be dropped too.
        .{ .src = comptime rescued("cube(1).material(alpha: \"half\")"), .expected = .{ .str = "TypeError: material expects a number for alpha, got String" } },
        .{ .src = comptime rescued("cube(1).project(cut: 1)"), .expected = .{ .str = "TypeError: project expects true or false for cut, got Number" } },
        .{ .src = comptime rescued("square(1).offset(1, join: :spiky)"), .expected = .{ .str = "ValueError: offset join must be square, round, miter or bevel, got 'spiky'" } },
        .{ .src = comptime rescued("cube(1).material(color: \"#FF0000\")"), .expected = .{ .str = "no error" } },
    });
}

test "Stdlib: accepted keywords and aliases still build" {
    try expectScripts(&.{
        .{ .src = "r = cube(size: 2).volume", .expected = .{ .num = 8 } },
        .{ .src = "r = cylinder(d: 2, h: 1, segments: 4).volume", .expected = .{ .num = 2 } },
        .{ .src = "r = cylinder(radius: 1, h: 1, segments: 4).volume", .expected = .{ .num = 2 } },
        .{ .src = "r = sphere(d: 2, segments: 8).volume == sphere(r: 1, segments: 8).volume", .expected = .{ .boolean = true } },
        .{ .src = "r = circle(d: 2, segments: 4).extrude(1).volume", .expected = .{ .num = 2 } },
        .{ .src = "r = regular_polygon(sides: 4, radius: 1).extrude(h: 1).volume", .expected = .{ .num = 2 } },
        .{ .src = "r = square(2).revolve(deg: 90).volume > 0", .expected = .{ .boolean = true } },
        .{ .src = "r = cube(1).repeat_polar(4, angle: 90).volume > 1", .expected = .{ .boolean = true } },
        .{ .src = "r = cube(2).project(cut: true).extrude(1).volume", .expected = .{ .num = 4 } },
        .{ .src = "r = cube(1).offset(delta: 0.1).volume > 1", .expected = .{ .boolean = true } },
        .{ .src = "r = polyhedron(points: " ++ TETRA_PTS ++ ", faces: " ++ TETRA_FACES ++ ").volume", .expected = .{ .num = 1.0 / 6.0 } },
    });
}

test "Stdlib: Sketch transforms stay in the XY plane" {
    const diagonal = 2.0 * std.math.sqrt2; // A 2x2 square turned 45 degrees spans its diagonal.
    try expectScripts(&.{
        // rotate(z:) and rotate(0, 0, a) used to read x, so they did not rotate at all.
        .{ .src = "r = square(2).rotate(z: 45).extrude(1).bbox.max[1]", .expected = .{ .num = diagonal } },
        .{ .src = "r = square(2).rotate(0, 0, 45).extrude(1).bbox.max[1]", .expected = .{ .num = diagonal } },
        .{ .src = "r = square(2).rotate(45).extrude(1).bbox.max[1]", .expected = .{ .num = diagonal } },
        // ... and rotate(x:) turned the sketch in its plane instead of tilting it.
        .{ .src = comptime rescued("square(2).rotate(x: 45)"), .expected = .{ .str = "ValueError: a Sketch can only rotate about z (it lies in the XY plane), got x 45 and y 0; extrude it to tilt it" } },
        .{ .src = comptime rescued("square(2).rotate(45, 0, 0)"), .expected = .{ .str = "ValueError: a Sketch can only rotate about z (it lies in the XY plane), got x 45 and y 0; extrude it to tilt it" } },
        // translate(z:) was dropped.
        .{ .src = comptime rescued("square(2).translate(z: 5)"), .expected = .{ .str = "ValueError: a Sketch can only translate in x and y (it lies in the XY plane), got z 5; extrude it to lift it" } },
        .{ .src = "r = square(2).translate(1, 2, 0).extrude(1).bbox.min[1]", .expected = .{ .num = 2 } },
        // mirror used to fail with a generic error on a Sketch.
        .{ .src = "r = square(2).mirror(1, 0).extrude(1).bbox.min[0]", .expected = .{ .num = -2 } },
        .{ .src = "r = square(2).mirror(x: 1, y: 1).extrude(1).bbox.min", .expected = .{ .nums = &.{ -2, -2, 0 } } },
        .{ .src = "r = square(2).mirror(1, 0).extrude(1).volume", .expected = .{ .num = 4 } },
        .{ .src = comptime rescued("square(2).mirror(0, 0, 1)"), .expected = .{ .str = "ValueError: a Sketch can only mirror across a line in the XY plane, got a normal with z 1" } },
    });
}

/// A VM and how often its debugger opened, kept beside it: the handler is given the VM alone,
/// and finds the count by it (@fieldParentPtr), so none outlives its test.
const Debugged = struct {
    vm: VM,
    opened: usize = 0,
};

fn countDebuggerOpen(vm: *VM) void {
    const debugged: *Debugged = @fieldParentPtr("vm", vm);
    debugged.opened += 1;
}

test "Stdlib: debugger() opens the host's debugger, and does nothing without one" {
    // Without a handler (the LSP, the viewport) it must not touch stdin or stdout.
    try expectRuns(.ok, &.{"debugger()\nr = 1"});

    var debugged: Debugged = .{ .vm = try initVm() };
    defer debugged.vm.deinit();
    debugged.vm.debugger_handler = countDebuggerOpen;
    try testing.expectEqual(.ok, try runOn(&debugged.vm, "debugger()\nKernel.debugger\nr = 1"));
    try testing.expectEqual(@as(usize, 2), debugged.opened);
}

test "Stdlib: Array#compact drops the nils, Array#reject the items its block accepts" {
    try expectScripts(&.{
        // false is a value, not a missing one, as in Ruby.
        .{ .src = "r = [1, nil, false, 2, nil].compact.inspect", .expected = .{ .str = "[1, false, 2]" } },
        .{ .src = "a = [nil, 3]\nb = a.compact\nr = [a.size, b.size]", .expected = .{ .nums = &.{ 2, 1 } } },
        .{ .src = "r = [].compact.size", .expected = .{ .num = 0 } },
        .{ .src = "r = [1, 2, 3, 4].reject { |x| x.even? }", .expected = .{ .nums = &.{ 1, 3 } } },
        // The complement of filter: false and nil from the block keep the item.
        .{ .src = "r = [1, 2, 3].reject { |x| x == 2 ? true : (x == 1 ? nil : false) }", .expected = .{ .nums = &.{ 1, 3 } } },
        .{ .src = comptime rescued("[1].reject"), .expected = .{ .str = "ArgumentError: Array#reject requires a block" } },
        .{ .src = comptime rescued("[1].compact(2)"), .expected = .{ .str = "ArgumentError: Array#compact expects 0 arguments, got 1" } },
    });
}

test "Stdlib: a built-in call with more arguments than its Signature names is an error" {
    // Natives that read their arguments by hand dropped the rest: `extrude(10, 5)` was
    // `extrude(10)`, `cube(1).union(x: 1)` was `cube(1)`.
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "square(4).extrude(10, 5)", "ArgumentError: extrude takes at most 1 positional argument (h), got 2" },
        .{ "cube(1, 2, 3, true, 9)", "ArgumentError: cube takes at most 4 positional arguments (x, y, z, center), got 5" },
        .{ "Solid.cube(1, 2, 3, true, 9)", "ArgumentError: cube takes at most 4 positional arguments (x, y, z, center), got 5" },
        .{ "polygon([[0, 0], [1, 0], [0, 1]], nil, 5)", "ArgumentError: polygon takes at most 2 positional arguments (points, paths), got 3" },
        .{ "square(2).helix(10, 90, 8, 1)", "ArgumentError: helix takes at most 3 positional arguments (h, twist, slices), got 4" },
        .{ "cube(1).min_gap(cube(1), 1, 2)", "ArgumentError: min_gap takes at most 2 positional arguments (other, search_length), got 3" },
        .{ "cube(1).project(1)", "ArgumentError: project takes no positional arguments, got 1" },
        .{ "cube(1).material(\"red\")", "ArgumentError: material takes no positional arguments, got 1" },
        .{ "cube(1).highlight(1)", "ArgumentError: highlight takes no positional arguments, got 1" },
        .{ "cube(1).ghost(color: \"red\")", "ArgumentError: ghost takes no keywords" },
        .{ "cube(1).union(x: 1)", "ArgumentError: union takes no keywords" },
        .{ "cube(1).volume(precise: true)", "ArgumentError: volume takes no keywords" },
        .{ "cube(1).repeat_linear(3, [10, 0, 0], z: 5)", "ArgumentError: repeat_linear takes the step as an Array or as x, y, z, not both" },
    };
    inline for (cases) |case| {
        try expectScripts(&.{.{ .src = comptime rescued(case[0]), .expected = .{ .str = case[1] } }});
    }
    // What they do take still works: helix's third positional is its slices.
    try expectScripts(&.{
        .{ .src = comptime rescued("square(2).helix(10, 90, 8)\ncube(1).highlight\ncube(1).project"), .expected = .{ .str = "no error" } },
    });
}

test "Stdlib: booleans and hull take only shapes of the receiver's kind, nil included" {
    // Anything else was skipped, so a nil optional part or a Sketch in a Solid's union
    // silently gave the receiver back.
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "cube(1).union(nil)", "TypeError: union expects a Solid or an Array of them for argument 1, got nil" },
        .{ "cube(1).union([cube(2), nil])", "TypeError: union expects a Solid at index 1 of argument 1, got nil; leave out the nils with .compact" },
        .{ "cube(1).difference(cube(2), square(1))", "TypeError: difference expects a Solid or an Array of them for argument 2, got Sketch" },
        .{ "square(2).intersection(5)", "TypeError: intersection expects a Sketch or an Array of them for argument 1, got Number" },
        .{ "cube(1).hull([cube(2), [cube(3)]])", "TypeError: hull expects a Solid at index 1 of argument 1, got Array" },
        .{ "union([cube(1), nil])", "TypeError: union expects only Solids, got nil at index 1; leave out the nils with .compact" },
    };
    inline for (cases) |case| {
        try expectScripts(&.{.{ .src = comptime rescued(case[0]), .expected = .{ .str = case[1] } }});
    }
    try expectScripts(&.{
        // The way to pass optional parts; an empty list is set theory's: a union with or a
        // difference by nothing is the receiver, an intersection with nothing is empty.
        .{ .src = "boss = nil\nr = cube(2).union([boss, cube(1).translate(5, 0, 0)].compact).volume", .expected = .{ .num = 9 } },
        .{ .src = "r = cube(2).union([]).volume", .expected = .{ .num = 8 } },
        .{ .src = "r = cube(2).difference([]).volume", .expected = .{ .num = 8 } },
        .{ .src = "r = cube(2).intersection([]).volume", .expected = .{ .num = 0 } },
        .{ .src = "r = square(2).intersection([]).extrude(1).volume", .expected = .{ .num = 0 } },
        .{ .src = "r = square(2).union(square(1).translate(5, 0)).extrude(1).volume", .expected = .{ .num = 5 } },
    });
}

test "Stdlib: center takes axes of x, y and z, and a Sketch only x and y" {
    const cases = [_]struct { []const u8, []const u8 }{
        // Other letters were skipped: `center("xq")` centered x alone.
        .{ "cube(2).center(\"xq\")", "ValueError: center axes are some of x, y and z, got \"xq\"" },
        .{ "cube(2).center(\"\")", "ValueError: center axes are some of x, y and z, got \"\"" },
        .{ "cube(2).center(5)", "TypeError: center expects a String or Symbol for axes, got Number" },
        .{ "square(2).center(:xz)", "ValueError: a Sketch lies in the XY plane: center it on x and y, got \"xz\"" },
    };
    inline for (cases) |case| {
        try expectScripts(&.{.{ .src = comptime rescued(case[0]), .expected = .{ .str = case[1] } }});
    }
    try expectScripts(&.{
        .{ .src = "r = cube(2).center(:xy).volume + square(2).center.extrude(1).volume", .expected = .{ .num = 12 } },
        // nil leaves an optional parameter unset, as it does for every built-in.
        .{ .src = "r = cube(2).center(nil).volume", .expected = .{ .num = 8 } },
    });
}

test "Stdlib: highlight { } and ghost { } need their block to give a Solid" {
    // Anything else was passed through (highlight) or dropped (ghost) without being shown.
    try expectScripts(&.{
        .{ .src = comptime rescued("highlight { 5 }"), .expected = .{ .str = "TypeError: highlight's block must give a Solid, got Number" } },
        .{ .src = comptime rescued("ghost { nil }"), .expected = .{ .str = "TypeError: ghost's block must give a Solid, got nil" } },
        .{ .src = "r = highlight { cube(2) }.volume", .expected = .{ .num = 8 } },
    });
}

test "Stdlib: each method gives back what the manifest says it does" {
    // The editor's type hints and the lint's shape tracking read `result`; it must be what
    // the method really returns. `c` is a Solid, `s` a Sketch.
    const manifest = @import("manifest.zig");
    const calls = [_]struct { []const u8, []const u8 }{
        .{ "union", "c.union(cube(1))" },                                      .{ "difference", "c.difference(cube(1))" },
        .{ "intersection", "c.intersection(cube(1))" },                        .{ "translate", "c.translate(1, 0, 0)" },
        .{ "rotate", "c.rotate(0, 0, 90)" },                                   .{ "scale", "c.scale(2)" },
        .{ "resize", "c.resize([4, 4, 4])" },                                  .{ "project", "c.project" },
        .{ "slice", "c.slice(1)" },                                            .{ "center", "c.center" },
        .{ "align", "c.align(cube(1), \"x\", \"min\")" },                      .{ "mirror", "c.mirror(1, 0, 0)" },
        .{ "anchor", "c.anchor(:top)" },                                       .{ "split_by_plane", "c.split_by_plane(0, 0, 1, 1)" },
        .{ "decompose", "c.decompose" },                                       .{ "genus", "c.genus" },
        .{ "simplify", "c.simplify" },                                         .{ "bbox", "c.bbox" },
        .{ "volume", "c.volume" },                                             .{ "surface_area", "c.surface_area" },
        .{ "extrude", "s.extrude(1)" },                                        .{ "revolve", "s.translate(5, 0).revolve(90)" },
        .{ "hull", "c.hull(cube(1).translate(3, 0, 0))" },                     .{ "helix", "s.helix(5, 90)" },
        .{ "loft", "s.loft(square(1), 5)" },                                   .{ "trim_by_plane", "c.trim_by_plane(0, 0, 1)" },
        .{ "minkowski", "c.minkowski(sphere(0.5))" },                          .{ "offset", "s.offset(1)" },
        .{ "transform", "c.transform([1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0])" }, .{ "min_gap", "c.min_gap(cube(1).translate(5, 0, 0))" },
        .{ "contains?", "c.contains?([1, 1, 1])" },                            .{ "ray_cast", "c.ray_cast([-5, 1, 1], [5, 1, 1])" },
        .{ "repeat_linear", "c.repeat_linear(2, 5, 0, 0)" },                   .{ "repeat_polar", "c.repeat_polar(3)" },
        .{ "material", "c.material(color: \"#ff0000\")" },                     .{ "highlight", "c.highlight" },
        .{ "ghost", "c.ghost" },                                               .{ "named", "c.named(\"block\")" },
        .{ "bom", "c.bom" },                                                   .{ "area", "s.area" },
        .{ "center_of_mass", "c.center_of_mass" },                             .{ "intersects?", "c.intersects?(cube(1))" },
        .{ "mass", "c.material(density: 1).mass" },                            .{ "shell", "c.shell(0.1)" },
        .{ "sweep", "s.sweep(line([0, 0], [1, 0]))" },                         .{ "round_edges", "c.round_edges(0.2)" },
    };
    // They write files; each returns its receiver.
    const writes_files = [_][]const u8{ "export_stl", "export_step", "export_gltf", "export_3mf", "export_obj", "export_svg", "export_dxf" };
    @setEvalBranchQuota(20_000); // matching each method to its sample call at comptime
    var checked: usize = 0;
    inline for (manifest.mesh_methods) |m| {
        const call: ?[]const u8 = comptime for (calls) |c| {
            if (std.mem.eql(u8, c[0], m.name)) break c[1];
        } else null;
        if (call) |src| {
            const sketch_receiver = comptime std.mem.startsWith(u8, src, "s.");
            const expected = comptime if (m.result == .receiver) (if (sketch_receiver) "Sketch" else "Solid") else m.result.className().?;
            try expectScripts(&.{.{ .src = "c = cube(2)\ns = square(2)\nr = \"#{(" ++ src ++ ").class}\"", .expected = .{ .str = expected } }});
            checked += 1;
        } else {
            comptime if (!isOneOf(m.name, &writes_files)) @compileError("no sample call for " ++ m.name);
            try testing.expectEqual(manifest.Result.receiver, m.result);
        }
    }
    try testing.expectEqual(calls.len, checked);
}

test "Stdlib: export_step refuses a mesh part by name, and writes an exact one" {
    // A mesh part was left out of the file without a word (or failed as NoGeometry).
    var mem_vfs = MemoryVfs.init(testing.allocator);
    defer mem_vfs.deinit();
    const cases = [_]ScriptCase{
        .{ .src = rescued("cube(1).export_step(\"m.step\")"), .expected = .{ .str = "NotImplementedError: STEP export needs exact geometry, and the model was built by the manifold engine (a mesh); build it with engine: :brep" } },
        .{ .src = "CAD.config(engine: :brep)\nr = \"#{cube(1).export_step(\"b.step\").class}\"", .expected = .{ .str = "Solid" } },
    };
    for (cases) |case| {
        errdefer std.debug.print("script: {s}\n", .{case.src});
        var vm = try initVm();
        defer vm.deinit();
        vm.vfs = mem_vfs.vfs();
        try testing.expectEqual(InterpretResult.ok, try runOn(&vm, case.src));
        try testing.expectEqualStrings(case.expected.str, (vm.globals.get("r") orelse return error.MissingGlobal).asString().chars);
    }
    try testing.expectError(error.FileNotFound, mem_vfs.vfs().readFile(testing.allocator, "m.step"));
    const written = try mem_vfs.vfs().readFile(testing.allocator, "b.step");
    defer testing.allocator.free(written);
    try testing.expect(std.mem.startsWith(u8, written, "ISO-10303-21;"));
}

test "Stdlib: an Assembly answers its name and parts, and keeps its own list" {
    // It had no methods: every call on it was a NoMethodError.
    try expectScripts(&.{
        .{ .src = "a = assemble(name: \"kit\", parts: [cube(1), cube(2)])\nr = \"#{a.name} #{a.class} #{a.parts.length}\"", .expected = .{ .str = "kit Assembly 2" } },
        // Changing the Array it was made from, or the one `parts` gives, changes nothing.
        .{ .src = "p = [cube(1)]\na = assemble(name: \"k\", parts: p)\np.push(cube(2))\na.parts.push(cube(3))\nr = a.parts.length", .expected = .{ .num = 1 } },
        .{ .src = "a = assemble(name: \"k\", parts: [cube(1), cube(1).translate(5, 0, 0)])\nr = a.parts[1].bbox.min", .expected = .{ .nums = &.{ 5, 0, 0 } } },
    });
}

test "Stdlib: an Assembly is placed as a whole: bbox, center, translate" {
    // It could only be exported: placing a subassembly meant moving its parts one by one.
    const kit = "a = assemble(name: \"kit\", parts: [cube(2), cube(2).translate(10, 0, 0)])\n";
    try expectScripts(&.{
        .{ .src = kit ++ "r = a.bbox.max", .expected = .{ .nums = &.{ 12, 2, 2 } } },
        .{ .src = kit ++ "r = a.translate(0, 5, 0).bbox.min", .expected = .{ .nums = &.{ 0, 5, 0 } } },
        .{ .src = kit ++ "r = a.center.bbox.min", .expected = .{ .nums = &.{ -6, -1, -1 } } },
        .{ .src = kit ++ "r = a.center(:x).bbox.min", .expected = .{ .nums = &.{ -6, 0, 0 } } },
        // A new assembly of the same name; the original stays where it was.
        .{ .src = kit ++ "b = a.translate(1, 0, 0)\nr = \"#{b.name} #{b.parts.length} #{a.bbox.min[0]}\"", .expected = .{ .str = "kit 2 0" } },
        // No parts, no box: nil, as an empty Solid's (it was a ValueError), and centred, as it is
        .{ .src = "r = assemble(name: \"e\", parts: []).bbox", .expected = .nil },
        .{ .src = "r = assemble(name: \"e\", parts: []).center.parts.length", .expected = .{ .num = 0 } },
    });
}

test "Stdlib: assemble takes Solids and assemblies, naming the first that is neither" {
    // Anything else was accepted and then left out of every export without a word.
    try expectScripts(&.{
        .{ .src = comptime rescued("assemble(name: \"k\", parts: [cube(1), 5])"), .expected = .{ .str = "TypeError: assemble expects Solids and assemblies in parts, got Number at index 1" } },
        .{ .src = comptime rescued("assemble(name: \"k\", parts: [square(1)])"), .expected = .{ .str = "TypeError: assemble expects Solids and assemblies in parts, got Sketch at index 0" } },
        .{ .src = comptime rescued("assemble(name: \"k\", parts: [nil])"), .expected = .{ .str = "TypeError: assemble expects Solids and assemblies in parts, got nil at index 0; leave out the nils with .compact" } },
        // As deep as a model's Arrays may nest, and no deeper
        .{ .src = comptime rescued("a = assemble(name: \"0\", parts: [cube(1)])\n64.times { |i| a = assemble(name: i.to_s, parts: [a]) }"), .expected = .{ .str = "ValueError: assemble: assemblies nest at most 64 deep" } },
    });
}

test "Stdlib: an assembly of assemblies keeps them, and is measured, listed, moved and written as its Solids" {
    const ROBOT =
        \\bolt = cylinder(r: 1, h: 6).named("bolt").material(density: 8)
        \\arm = assemble(name: "arm", parts: [cube([10, 2, 2]).named("bar").material(density: 1), bolt.translate(9, 1, 0)])
        \\robot = assemble(name: "robot", parts: [arm, arm.translate(0, 10, 0), cube(3).named("base").material(density: 1)])
        \\
    ;
    var mem_vfs = MemoryVfs.init(testing.allocator);
    defer mem_vfs.deinit();
    try expectScripts(&.{
        .{ .src = ROBOT ++ "r = robot.parts.map { |p| \"#{p.class}\" }.join(\" \")", .expected = .{ .str = "Assembly Assembly Solid" } },
        .{ .src = ROBOT ++ "r = robot.bbox.size", .expected = .{ .nums = &.{ 10, 12, 6 } } },
        .{ .src = ROBOT ++ "r = robot.bom.map { |row| \"#{row[:name]} x#{row[:count]}\" }.join(\", \")", .expected = .{ .str = "bar x2, bolt x2, base x1" } },
        .{ .src = ROBOT ++ "r = robot.translate(5, 0, 0).bbox.min", .expected = .{ .nums = &.{ 5, 0, 0 } } },
        // Two bars (40 mm³ each) and the base (27 mm³) at 1 g/cm³, and two bolts
        .{ .src = ROBOT ++ "r = (robot.mass - 2 * bolt.mass).round(9)", .expected = .{ .num = 0.107 } },
    });
    // Written as its five Solids
    var vm = try initVm();
    defer vm.deinit();
    vm.vfs = mem_vfs.vfs();
    try testing.expectEqual(InterpretResult.ok, try runOn(&vm, ROBOT ++ "robot.export_3mf(\"robot.3mf\")\nr = robot"));
    const model = try @import("../exporters/model.zig").collectModel(testing.allocator, &vm);
    var collected = model;
    defer collected.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 5), collected.solids.items.len);
    try testing.expectEqualStrings("robot", collected.title.?);
}

test "Stdlib: an Assembly exports its parts to STL, glTF, STEP, 3MF and OBJ, and a drawing of them to SVG and DXF" {
    var mem_vfs = MemoryVfs.init(testing.allocator);
    defer mem_vfs.deinit();
    const kit = "a = assemble(name: \"kit\", parts: [cube(1), cube(1).translate(3, 0, 0)])\n";
    const cases = [_]ScriptCase{
        .{ .src = kit ++ "r = \"#{a.export_stl(\"kit.stl\").class}\"", .expected = .{ .str = "Assembly" } },
        .{ .src = kit ++ "r = \"#{a.export_gltf(\"kit.glb\").class}\"", .expected = .{ .str = "Assembly" } },
        .{ .src = kit ++ "r = \"#{a.export_3mf(\"kit.3mf\").class}\"", .expected = .{ .str = "Assembly" } },
        .{ .src = kit ++ "r = \"#{a.export_obj(\"kit.obj\", mtl: true).class}\"", .expected = .{ .str = "Assembly" } },
        .{ .src = "r = \"#{cube(1).export_obj(\"cube.obj\").class}\"", .expected = .{ .str = "Solid" } },
        .{ .src = kit ++ "r = \"#{a.export_svg(\"kit.svg\").class} #{a.export_dxf(\"kit.dxf\").class}\"", .expected = .{ .str = "Assembly Assembly" } },
        .{ .src = "r = \"#{square(2).named(\"g\").export_svg(\"g.svg\").class} #{cube(1).export_dxf(\"c.dxf\").class}\"", .expected = .{ .str = "Sketch Solid" } },
        .{ .src = kit ++ comptime rescued("a.export_step(\"kit.step\")"), .expected = .{ .str = "NotImplementedError: STEP export needs exact geometry, and part 1 of 2 was built by the manifold engine (a mesh); build it with engine: :brep" } },
        .{ .src = "CAD.config(engine: :brep)\na = assemble(name: \"b\", parts: [cube(1), cylinder(r: 1, h: 2)])\nr = \"#{a.export_step(\"b.step\").class}\"", .expected = .{ .str = "Assembly" } },
    };
    for (cases) |case| {
        errdefer std.debug.print("script: {s}\n", .{case.src});
        var vm = try initVm();
        defer vm.deinit();
        vm.vfs = mem_vfs.vfs();
        try testing.expectEqual(InterpretResult.ok, try runOn(&vm, case.src));
        try testing.expectEqualStrings(case.expected.str, (vm.globals.get("r") orelse return error.MissingGlobal).asString().chars);
    }
    // The STL is the parts' union: two unit cubes, apart, are 24 triangles.
    const stl = try mem_vfs.vfs().readFile(testing.allocator, "kit.stl");
    defer testing.allocator.free(stl);
    try testing.expectEqual(@as(u32, 24), std.mem.readInt(u32, stl[80..84], .little));
    const glb = try mem_vfs.vfs().readFile(testing.allocator, "kit.glb");
    defer testing.allocator.free(glb);
    try testing.expectEqualStrings("glTF", glb[0..4]);
    const step_file = try mem_vfs.vfs().readFile(testing.allocator, "b.step");
    defer testing.allocator.free(step_file);
    try testing.expect(std.mem.startsWith(u8, step_file, "ISO-10303-21;"));
    try testing.expectError(error.FileNotFound, mem_vfs.vfs().readFile(testing.allocator, "kit.step"));
    // A 3MF is a zip; the OBJ names the library asked for, which went beside it
    const threemf = try mem_vfs.vfs().readFile(testing.allocator, "kit.3mf");
    defer testing.allocator.free(threemf);
    try testing.expectEqualStrings("PK", threemf[0..2]);
    const obj = try mem_vfs.vfs().readFile(testing.allocator, "kit.obj");
    defer testing.allocator.free(obj);
    try testing.expect(std.mem.startsWith(u8, obj, "# KupCAD Export\n"));
    try testing.expect(std.mem.find(u8, obj, "\nmtllib kit.mtl\n") != null);
    try testing.expect(std.mem.find(u8, obj, "\nusemtl default\n") != null);
    const mtl = try mem_vfs.vfs().readFile(testing.allocator, "kit.mtl");
    defer testing.allocator.free(mtl);
    try testing.expect(std.mem.startsWith(u8, mtl, "# KupCAD Export\nnewmtl default\n"));
    // Without `mtl`, no library and no material
    const plain = try mem_vfs.vfs().readFile(testing.allocator, "cube.obj");
    defer testing.allocator.free(plain);
    try testing.expect(std.mem.find(u8, plain, "mtllib") == null);
    try testing.expectError(error.FileNotFound, mem_vfs.vfs().readFile(testing.allocator, "cube.mtl"));
    // The drawings: the assembly's two cubes projected, the sketch as itself, named
    const svg = try mem_vfs.vfs().readFile(testing.allocator, "kit.svg");
    defer testing.allocator.free(svg);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, svg, "<path "));
    const dxf = try mem_vfs.vfs().readFile(testing.allocator, "kit.dxf");
    defer testing.allocator.free(dxf);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, dxf, "LWPOLYLINE"));
    const gasket = try mem_vfs.vfs().readFile(testing.allocator, "g.svg");
    defer testing.allocator.free(gasket);
    try testing.expect(std.mem.find(u8, gasket, "<path id=\"g\" ") != null);
}

test "Stdlib: ghost shows a copy and gives the shape back to use" {
    // It returned nil, so `env = part.ghost` lost the part.
    try expectScripts(&.{
        .{ .src = "env = cube(2).ghost\nr = env.volume", .expected = .{ .num = 8 } },
        .{ .src = "r = cube(2).ghost.translate(5, 0, 0).bbox.min", .expected = .{ .nums = &.{ 5, 0, 0 } } },
    });
    var vm = try initVm();
    defer vm.deinit();
    try testing.expectEqual(InterpretResult.ok, try runOn(&vm, "a = cube(2).ghost\nb = a.ghost\n"));
    try testing.expectEqual(@as(usize, 2), vm.display_list.items.len); // each call shows one copy
}

test "Stdlib: every export refuses a Sketch the same way" {
    // Each export collected its parts its own way, and glTF answered a Sketch with a
    // TypeError of its own wording.
    try expectScripts(&.{
        .{ .src = comptime rescued("square(1).export_stl(\"s.stl\")"), .expected = .{ .str = "NoMethodError: undefined method 'export_stl' for Sketch" } },
        .{ .src = comptime rescued("square(1).export_gltf(\"s.glb\")"), .expected = .{ .str = "NoMethodError: undefined method 'export_gltf' for Sketch" } },
        .{ .src = comptime rescued("square(1).export_3mf(\"s.3mf\")"), .expected = .{ .str = "NoMethodError: undefined method 'export_3mf' for Sketch" } },
        .{ .src = comptime rescued("square(1).export_obj(\"s.obj\")"), .expected = .{ .str = "NoMethodError: undefined method 'export_obj' for Sketch" } },
        .{ .src = comptime rescued("square(1).export_step(\"s.step\")"), .expected = .{ .str = "NoMethodError: undefined method 'export_step' for Sketch" } },
    });
}

test "Stdlib: each Assembly method gives back what the manifest says it does" {
    const manifest = @import("manifest.zig");
    const writes_files = [_][]const u8{ "export_stl", "export_step", "export_gltf", "export_3mf", "export_obj", "export_svg", "export_dxf" };
    inline for (manifest.assembly_methods) |m| {
        if (comptime isOneOf(m.name, &writes_files)) {
            try testing.expectEqual(manifest.Result.receiver, m.result);
        } else {
            const expected = comptime if (m.result == .receiver) "Assembly" else m.result.className().?;
            // A density, for mass; an anchor's name, for anchor
            const call = comptime if (std.mem.eql(u8, m.name, "anchor")) "anchor(:top)" else m.name;
            try expectScripts(&.{.{ .src = "a = assemble(name: \"k\", parts: [cube(1).material(density: 1)])\nr = \"#{a." ++ call ++ ".class}\"", .expected = .{ .str = expected } }});
        }
    }
}

test "Stdlib: scale(s) is uniform, rotate(a) turns about z, and a transform takes a vector" {
    // One number used to stretch x alone (every CAD tool reads it as uniform) and to turn
    // a Solid about x but a Sketch about z.
    try expectScripts(&.{
        .{ .src = "r = cube(2).scale(3).bbox.max", .expected = .{ .nums = &.{ 6, 6, 6 } } },
        .{ .src = "r = cube(2).scale([2, 1, 1]).bbox.max", .expected = .{ .nums = &.{ 4, 2, 2 } } },
        .{ .src = "r = cube(2).scale(2, 1, 1).bbox.max", .expected = .{ .nums = &.{ 4, 2, 2 } } },
        .{ .src = "r = cube(2).scale(x: 2).bbox.max", .expected = .{ .nums = &.{ 4, 2, 2 } } },
        .{ .src = "r = cube(2).rotate(90).bbox.min.map { |v| v.round(6) }", .expected = .{ .nums = &.{ -2, 0, 0 } } },
        .{ .src = "r = square(2).rotate(90).extrude(1).bbox.min.map { |v| v.round(6) }", .expected = .{ .nums = &.{ -2, 0, 0 } } },
        .{ .src = "r = cube(2).rotate(90, 0, 0).bbox.min.map { |v| v.round(6) }", .expected = .{ .nums = &.{ 0, -2, 0 } } },
        .{ .src = "r = cube(2).translate([1, 2, 3]).bbox.min", .expected = .{ .nums = &.{ 1, 2, 3 } } },
        .{ .src = "r = square(2).translate([1, 2]).extrude(1).bbox.min", .expected = .{ .nums = &.{ 1, 2, 0 } } },
        .{ .src = comptime rescued("cube(1).translate([1, 2, 3, 4])"), .expected = .{ .str = "ArgumentError: translate expects at most 3 numbers (x, y, z), got 4" } },
    });
}

test "Stdlib: union([]) is the empty Solid, a valid part that renders nothing" {
    // It raised an ArgumentError, though a list of optional parts all left out is an
    // ordinary outcome of procedural generation. The B-Rep engine has one since M4.
    try expectScripts(&.{
        .{ .src = "r = union([]).volume", .expected = .{ .num = 0 } },
        .{ .src = "r = (cube(1) + union([])).volume", .expected = .{ .num = 1 } },
        .{ .src = "r = (cube(1) - union([])).volume", .expected = .{ .num = 1 } },
        .{ .src = "parts = [nil, nil].compact\nr = union(parts).empty?", .expected = .{ .boolean = true } },
        .{ .src = comptime rescued("batch_hull([])"), .expected = .{ .str = "ArgumentError: batch_hull needs at least one Solid, got an empty Array" } },
        .{ .src = "r = CAD.with_config(engine: :brep) do\n  [union([]).volume, union([]).empty?, (cube(1) + union([])).volume]\nend.inspect", .expected = .{ .str = "[0, true, 1]" } },
    });
}

test "Stdlib: an empty Solid has no bbox, and what moves by one leaves it as it is" {
    // Its bbox was ±infinity: printed so, `center` and `align` stopped the VM on a NaN
    // translate, and a parts list wrote `-inf`, which isn't JSON.
    try expectScripts(&.{
        .{ .src = "r = union([]).bbox", .expected = .nil },
        .{ .src = "r = (cube(1) - cube(2)).bbox", .expected = .nil },
        .{ .src = "r = [union([]).center.empty?, union([]).align(cube(1), \"x\", \"min\").empty?, union([]).resize([2, 2, 2]).empty?].inspect", .expected = .{ .str = "[true, true, true]" } },
        .{ .src = comptime rescued("cube(1).align(union([]), \"x\", \"min\")"), .expected = .{ .str = "ValueError: align: the target is empty, with no side to align to" } },
        // An assembly's box is around the parts that have one: nil when none has
        .{ .src = "r = assemble(name: \"a\", parts: [union([])]).bbox", .expected = .nil },
        .{ .src = "r = assemble(name: \"a\", parts: [union([]), cube(2)]).bbox.size", .expected = .{ .nums = &.{ 2, 2, 2 } } },
        .{ .src = "r = cube(1).min_gap(union([])).infinite?", .expected = .{ .boolean = true } },
        .{ .src = "r = assemble(name: \"a\", parts: [cube(1), union([]).named(\"void\")]).bom[1][:size]", .expected = .{ .nums = &.{ 0, 0, 0 } } },
    });
}
