//! Every public limit in limits.zig, met by the input a hostile or careless script could
//! give it: the run must stop with a clean error that says what was exceeded (or, for a
//! limit with a fallback, still give the right answer). A limit added to limits.zig
//! without a case in CASES fails to compile, so none goes untested.

const std = @import("std");
const testing = std.testing;
const limits = @import("limits.zig");
const Document = @import("../frontend/document.zig").Document;
const Compiler = @import("../compiler/compiler.zig").Compiler;
const chunk = @import("../vm/chunk.zig");
const VM = @import("../vm/vm.zig").VM;
const registry = @import("../stdlib/registry.zig");
const NativeVfs = @import("../vfs/native.zig").NativeVfs;
const InterpretResult = @import("../vm/vm.zig").InterpretResult;
const support = @import("../test_support.zig");
const zip = @import("../exporters/zip.zig");
const model_mod = @import("../exporters/model.zig");

/// The budget the runaway-loop and runaway-heap cases run under: the interactive limits
/// themselves would take seconds of a Debug test run to reach, and the mechanism is the same.
const SMALL_INSTRUCTION_BUDGET: usize = 10_000;
const SMALL_MEMORY_BUDGET: usize = 256 * 1024;

const TOO_MANY_VARIABLES = std.fmt.comptimePrint("too many variables in one function (at most {d}, and {d} captured from outside)", .{ limits.MAX_LOCALS, limits.MAX_UPVALUES });

/// One check per limit, by the limit's name.
const CASES = .{
    .MAX_CONSTANTS = constants,
    .MAX_SHORT_CONSTANTS = shortConstants,
    .MAX_LOCALS = locals,
    .MAX_UPVALUES = upvalues,
    .MAX_ARGS = args,
    .MAX_HASH_ENTRIES = hashEntries,
    .MAX_AST_DEPTH = astDepth,
    .INTERACTIVE_INSTRUCTION_LIMIT = instructionBudget,
    .INTERACTIVE_MEMORY_LIMIT = memoryBudget,
    .DEFAULT_INSTRUCTION_LIMIT = defaultInstructionLimit,
    .MAX_DIAGNOSTICS = diagnostics,
    .MAX_SEGMENTS = segments,
    .MAX_PATTERN_COUNT = patternCount,
    .MAX_SWEEP_POINTS = sweepPoints,
    .MAX_RANGE_MATERIALIZE = rangeMaterialize,
    .MAX_STRING_PAD = stringPad,
    .PEAK_BYTES_PER_VERTEX = peakBytesPerVertex,
    .MAX_TEXT_CHARS = textChars,
    .MAX_FACE_CORNERS = faceCorners,
    .MAX_NEWTON_TRIALS = newtonTrials,
    .MAX_MARCHING_STEPS = marchingSteps,
    .MAX_SOURCE_BYTES = sourceBytes,
    .MAX_JSON_BYTES = jsonBytes,
    .MAX_DRAWING_BYTES = drawingBytes,
    .MAX_DRAWING_PIECES = drawingPieces,
    .MAX_DRAWING_POINTS = drawingPoints,
    .MAX_PACKAGE_PART_BYTES = packagePartBytes,
    .MAX_PLACED_TRIANGLES = placedTriangles,
    .MAX_PLACED_VERTICES = placedVertices,
    .MAX_PLACED_MESHES = placedMeshes,
    .MAX_ASSEMBLY_SOLIDS = assemblySolids,
    .MAX_MODEL_SHAPES = modelShapes,
    .MAX_MODEL_NESTING = modelNesting,
    .MAX_MESH_BYTES = meshBytes,
    .MAX_READ_BYTES = readBytes,
    .MAX_FILES_READ = filesRead,
    .MAX_FONT_BYTES = fontBytes,
    .MAX_JSON_DEPTH = jsonDepth,
    .MAX_TOKENS = tokens,
    .MAX_INLINE_CACHES = inlineCaches,
    .MAX_JUMP_TABLE_CASES = jumpTableCases,
};

comptime {
    for (std.meta.declarations(limits)) |name| {
        if (!@hasField(@TypeOf(CASES), name)) {
            @compileError("limits." ++ name ++ " has no hostile-input case in limits_test.zig");
        }
    }
}

test "limits: every limit stops a hostile script with a clean error" {
    inline for (@typeInfo(@TypeOf(CASES)).@"struct".field_names) |name| {
        errdefer std.debug.print("limit: {s}\n", .{name});
        try @field(CASES, name)();
    }
}

// --- The cases ---

fn constants() !void {
    // Distinct literals, each one a constant of the script's function.
    try expectCompileMessage(&.{rep("x = {d}.5\n", limits.MAX_CONSTANTS + 1)}, "this function has too many constants (literals and names); split it up");
}

fn shortConstants() !void {
    // Past the one-byte operand, constants switch to the wide form and still load.
    const count = limits.MAX_SHORT_CONSTANTS + 10;
    try expectRunsTo(&.{rep("r = {d}\n", count)}, count - 1);
}

fn locals() !void {
    try expectCompileMessage(&.{ text("def f\n"), rep("  a{d} = 1\n", limits.MAX_LOCALS + 1), text("end\n") }, TOO_MANY_VARIABLES);
}

fn upvalues() !void {
    // A lambda reading one more of its def's variables than it can capture.
    const count = limits.MAX_UPVALUES + 1;
    try expectCompileMessage(&.{ text("def f\n"), rep("  a{d} = 1\n", count), text("  g = ->() do\n"), rep("    a{d}\n", count), text("  end\nend\n") }, TOO_MANY_VARIABLES);
}

fn args() !void {
    try expectCompileMessage(&.{ text("puts(0"), rep(", {d}", limits.MAX_ARGS), text(")\n") }, std.fmt.comptimePrint("a call takes at most {d} arguments", .{limits.MAX_ARGS}));
}

fn hashEntries() !void {
    // The same key and value throughout, so constants run out only if the check is missing.
    try expectCompileMessage(&.{ text("m = {"), rep("1 => 1, ", limits.MAX_HASH_ENTRIES + 1), text("}\n") }, std.fmt.comptimePrint("a map literal holds at most {d} entries; add the rest with []=", .{limits.MAX_HASH_ENTRIES}));
    // The keywords of a call are made into a Map: one more passed the compiler, and the VM's
    // count of what it takes off the stack overflowed
    try expectCompileMessage(&.{ text("def f(**k) = 1\nf("), rep("k{d}: 1, ", limits.MAX_HASH_ENTRIES + 1), text(")\n") }, std.fmt.comptimePrint("a call takes at most {d} keyword arguments; pass the rest in a Map with **", .{limits.MAX_HASH_ENTRIES}));
}

fn astDepth() !void {
    const depth = limits.MAX_AST_DEPTH + 1;
    try expectCompileMessage(&.{ text("x = "), rep("(", depth), text("1"), rep(")", depth) }, "Maximum AST depth exceeded");
}

fn instructionBudget() !void {
    var vm = try support.initVm();
    defer vm.deinit();
    vm.hooks.setLimit(SMALL_INSTRUCTION_BUDGET);
    try testing.expectEqual(InterpretResult.execution_limit_exceeded, try support.runOn(&vm, "while true\nend"));
    try testing.expect(std.mem.find(u8, vm.last_error orelse "", "Execution limit") != null);
}

fn memoryBudget() !void {
    var vm = try support.initVm();
    defer vm.deinit();
    vm.setMemoryLimit(vm.gc.bytes_allocated + SMALL_MEMORY_BUDGET);
    const result = try support.runOn(&vm, "a = []\nwhile true\n  a.push(\"item #{a.length}\")\nend");
    try testing.expectEqual(InterpretResult.runtime_error, result);
    // The cap is met by whichever allocation crosses it: an object's (a Sandbox Error) or
    // the array's growth (an OutOfMemoryError naming what couldn't grow).
    const message = vm.last_error orelse return error.MissingError;
    try testing.expect(std.mem.find(u8, message, "memory") != null);
}

fn peakBytesPerVertex() !void {
    // Room for 4,000 vertices: a circle of 2,048 is made, and 4 of them aren't united. Its
    // max_vertices of 5 million let through what took gigabytes under a 512 MB limit, since
    // the kernel's memory is counted only when the operation is done.
    const budget = 4000 * limits.PEAK_BYTES_PER_VERTEX;
    var vm = try support.initVm();
    defer vm.deinit();
    vm.setMemoryLimit(budget);
    try testing.expectEqual(InterpretResult.ok, try support.runOn(&vm, comptime support.rescued("circle(1, segments: 2048).area\nsquare(2).area")));
    try testing.expectEqualStrings("no error", vm.globals.get("r").?.asString().chars);
    try testing.expectEqual(InterpretResult.ok, try support.runOn(&vm, comptime support.rescued("circle(1, segments: 2048).repeat_linear(4, 3, 0).area")));
    try testing.expectEqualStrings(std.fmt.comptimePrint("GeometryError: union would produce about 8192 vertices, above the 4000 the memory limit of {d} bytes has room for; lower the resolution (segments:) or simplify the model", .{budget}), vm.globals.get("r").?.asString().chars);
    try testing.expectEqual(InterpretResult.ok, try support.runOn(&vm, comptime support.rescued("cube(3).offset(-0.5, segments: 64).volume")));
    try testing.expectEqualStrings(std.fmt.comptimePrint("GeometryError: offset would produce about 49248 vertices, above the 4000 the memory limit of {d} bytes has room for; lower the resolution (segments:) or simplify the model", .{budget}), vm.globals.get("r").?.asString().chars);

    // A round primitive is refused before it is built, from its segments: a sphere of
    // 2,048 took 0.9 GB to be counted afterwards. The exact engine's has no vertices.
    inline for (.{
        .{ "sphere(1, segments: 128).volume", "sphere", 4098 },
        .{ "cylinder(r: 1, h: 2, segments: 2048).volume", "cylinder", 4096 },
        .{ "cylinder(r1: 1, r2: 0.5, h: 2, segments: 2001).volume", "cylinder", 4002 },
    }) |case| {
        try testing.expectEqual(InterpretResult.ok, try support.runOn(&vm, comptime support.rescued(case[0])));
        try testing.expectEqualStrings(std.fmt.comptimePrint("GeometryError: {s} would produce about {d} vertices, above the 4000 the memory limit of {d} bytes has room for; lower the resolution (segments:) or simplify the model", .{ case[1], case[2], budget }), vm.globals.get("r").?.asString().chars);
    }
    inline for (.{ "sphere(1, segments: 124).volume", "cylinder(r: 1, h: 2, segments: 2000).volume", "circle(1, segments: 2048).area", "CAD.with_config(engine: :brep) { sphere(1, segments: 128).volume }" }) |made| {
        try testing.expectEqual(InterpretResult.ok, try support.runOn(&vm, comptime support.rescued(made)));
        try testing.expectEqualStrings("no error", vm.globals.get("r").?.asString().chars);
    }

    // The script's own max_vertices where it is the fewer, and alone without a memory limit
    try testing.expectEqual(InterpretResult.ok, try support.runOn(&vm, comptime support.rescued("CAD.config(max_vertices: 100)\ncircle(1, segments: 200).area")));
    try testing.expectEqualStrings("GeometryError: circle would produce about 200 vertices, above the 100-vertex limit; lower the resolution (segments:) or simplify the model", vm.globals.get("r").?.asString().chars);
    var free = try support.initVm();
    defer free.deinit();
    try testing.expectEqual(InterpretResult.ok, try support.runOn(&free, comptime support.rescued("circle(1, segments: 2048).repeat_linear(4, 3, 0).area")));
    try testing.expectEqualStrings("no error", free.globals.get("r").?.asString().chars);
}

fn defaultInstructionLimit() !void {
    var vm = try VM.init(testing.allocator, testing.io);
    defer vm.deinit();
    try testing.expectEqual(limits.DEFAULT_INSTRUCTION_LIMIT, vm.hooks.limit);
}

fn diagnostics() !void {
    const api = @import("../api.zig");
    const line = "x = 1 +* 2 )\n";
    // One problem short of the limit's worth of lines with two each, then past it
    inline for (.{ limits.MAX_DIAGNOSTICS / 2, limits.MAX_DIAGNOSTICS }) |lines| {
        const found = try api.checkCode(testing.allocator, testing.io, comptime support.repeat(line, lines), .{});
        defer api.freeDiagnostics(testing.allocator, found);
        const expected = @min(2 * lines, limits.MAX_DIAGNOSTICS + 1);
        try testing.expectEqual(@as(usize, expected), found.len);
        const last = found[found.len - 1];
        if (2 * lines > limits.MAX_DIAGNOSTICS) {
            try testing.expectEqualStrings("too-many-problems", last.code());
            try testing.expectEqual(.@"error", last.severity);
            try testing.expectEqualStrings(std.fmt.comptimePrint("{d} more problems aren't listed, {d} of them errors: fix the ones above and check again", .{ 2 * lines - limits.MAX_DIAGNOSTICS, 2 * lines - limits.MAX_DIAGNOSTICS }), last.message);
            // The first left out is where the note stands
            try testing.expect(last.loc.offset > found[found.len - 2].loc.offset);
        } else try testing.expect(!std.mem.eql(u8, "too-many-problems", last.code()));
    }
    // Findings alone, none of them an error: the note is a warning, and the check passes
    const unused = comptime support.repeat("def f(a, b)\n  a\nend\n", limits.MAX_DIAGNOSTICS + 5);
    const warned = try api.checkCode(testing.allocator, testing.io, unused, .{});
    defer api.freeDiagnostics(testing.allocator, warned);
    try testing.expectEqual(limits.MAX_DIAGNOSTICS + 1, warned.len);
    try testing.expectEqual(.warning, warned[warned.len - 1].severity);
    try testing.expect(std.mem.endsWith(u8, warned[warned.len - 1].message, " more problems aren't listed: fix the ones above and check again"));
}

fn segments() !void {
    try expectRescued("cylinder(r: 1, h: 1, segments: 2049)", "ValueError: 'segments' must be between 0 and 2048, got 2049");
}

fn patternCount() !void {
    try expectRescued("cube(1).repeat_linear(10001, [2, 0, 0])", "ValueError: repeat_linear 'count' must be a finite number <= 10000, got 10001");
}

fn sweepPoints() !void {
    try expectRescued("square(1).sweep((0..10_000).map { |i| [i, 0, 0] })", "ValueError: sweep follows at most 10000 points, got 10001");
}

fn rangeMaterialize() !void {
    try expectRescued("(1..10_000_001).to_a", "ValueError: Range#to_a would build an array of 10000001 values (limit 10000000); iterate with each instead");
}

fn stringPad() !void {
    try expectRescued("\"a\".rjust(1_000_002)", "RangeError: rjust: a width of 1000002 would add more than 1000000 characters");
}

fn textChars() !void {
    try expectRescued(std.fmt.comptimePrint("text((0...{d}).map {{ \"a\" }}.join(\"\"))", .{limits.MAX_TEXT_CHARS + 1}), std.fmt.comptimePrint("ValueError: text: the String is {d} characters; one text() draws at most {d} (draw it in pieces)", .{ limits.MAX_TEXT_CHARS + 1, limits.MAX_TEXT_CHARS }));
    // Characters, not bytes: more than half as many no-break spaces (two bytes each, and
    // nothing to draw) are within it
    try support.expectScripts(&.{.{ .src = std.fmt.comptimePrint("r = text((0...{d}).map {{ \"\u{00A0}\" }}.join(\"\") + \"a\").is_a?(Sketch)", .{limits.MAX_TEXT_CHARS / 2 + 1}), .expected = .{ .boolean = true } }});
}

fn faceCorners() !void {
    try expectRescued("polyhedron([[0, 0, 0], [1, 0, 0], [0, 1, 0], [0, 0, 1]], [(0...4097).map { |i| i % 3 }, [0, 1, 3], [1, 2, 3], [2, 0, 3]])", "ValueError: polyhedron face 0 has 4097 corners; a face has at most 4096");
}

fn newtonTrials() !void {
    try expectRescued("CAD.config(brep: { max_newton_trials: 1001 })", "ValueError: CAD.config: brep max_newton_trials must be 1 to 1000");
}

fn marchingSteps() !void {
    try expectRescued("CAD.config(brep: { max_marching_steps: 100001 })", "ValueError: CAD.config: brep max_marching_steps must be 1 to 100000");
}

fn sourceBytes() !void {
    const source = try testing.allocator.alloc(u8, limits.MAX_SOURCE_BYTES + 1);
    defer testing.allocator.free(source);
    @memset(source, ' ');
    try testing.expectError(error.SourceTooLarge, Document.parse(testing.allocator, source));
}

fn jsonBytes() !void {
    const data = try testing.allocator.alloc(u8, limits.MAX_JSON_BYTES + 1);
    defer testing.allocator.free(data);
    @memset(data, ' ');
    const expected = std.fmt.comptimePrint("ImportError: JSON file 'big.json' is {d} bytes; a script reads at most {d}", .{ limits.MAX_JSON_BYTES + 1, limits.MAX_JSON_BYTES });
    try support.expectScripts(&.{.{ .src = support.rescued("import_json(\"big.json\")"), .expected = .{ .str = expected }, .files = &.{.{ .path = "big.json", .data = data }} }});
}

fn drawingBytes() !void {
    // Refused by its size before it is read, so what it holds doesn't matter
    const data = try testing.allocator.alloc(u8, limits.MAX_DRAWING_BYTES + 1);
    defer testing.allocator.free(data);
    @memset(data, ' ');
    const expected = std.fmt.comptimePrint("ImportError: DXF file 'big.dxf' is {d} bytes; a script reads at most {d}", .{ limits.MAX_DRAWING_BYTES + 1, limits.MAX_DRAWING_BYTES });
    try support.expectScripts(&.{.{ .src = support.rescued("import plate from \"./big.dxf\""), .expected = .{ .str = expected }, .files = &.{.{ .path = "big.dxf", .data = data }} }});
}

fn drawingPieces() !void {
    // Ten squares in a group, a hundred uses of it in another, a hundred of those in a
    // third, and eleven uses of that: refused as their elements pass the cap
    const a = comptime "<g id=\"a\">" ++ support.repeat("<rect width=\"1\" height=\"1\"/>", 10) ++ "</g>";
    const b = comptime "<g id=\"b\">" ++ support.repeat("<use href=\"#a\"/>", 100) ++ "</g>";
    const c = comptime "<g id=\"c\">" ++ support.repeat("<use href=\"#b\"/>", 100) ++ "</g>";
    const svg = comptime "<svg width=\"10mm\" height=\"10mm\" viewBox=\"0 0 10 10\"><defs>" ++ a ++ b ++ c ++ "</defs>" ++ support.repeat("<use href=\"#c\"/>", 11) ++ "</svg>";
    const expected = std.fmt.comptimePrint("ImportError: could not read SVG file 'big.svg': its <use>s would draw more than {d} elements; a script reads at most that", .{limits.MAX_DRAWING_PIECES});
    try support.expectScripts(&.{.{ .src = support.rescued("import plate from \"./big.svg\""), .expected = .{ .str = expected }, .files = &.{.{ .path = "big.svg", .data = svg }} }});
}

fn drawingPoints() !void {
    // A block of a line (two points), a block of a thousand of those, and 4001 of that:
    // counted before any is placed
    const blocks = "0\nBLOCK\n2\na\n0\nLINE\n10\n0\n20\n0\n11\n1\n21\n0\n0\nENDBLK\n0\nBLOCK\n2\nb\n0\nINSERT\n2\na\n10\n0\n20\n0\n70\n1000\n44\n2\n0\nENDBLK\n";
    const dxf = "0\nSECTION\n2\nBLOCKS\n" ++ blocks ++ "0\nENDSEC\n0\nSECTION\n2\nENTITIES\n0\nINSERT\n2\nb\n10\n0\n20\n0\n70\n4001\n44\n3000\n0\nENDSEC\n0\nEOF\n";
    const expected = std.fmt.comptimePrint("ImportError: could not read DXF file 'big.dxf': its blocks would place 8002000 points; a script reads at most {d}", .{limits.MAX_DRAWING_POINTS});
    try support.expectScripts(&.{.{ .src = support.rescued("import plate from \"./big.dxf\""), .expected = .{ .str = expected }, .files = &.{.{ .path = "big.dxf", .data = dxf }} }});
}

fn packagePartBytes() !void {
    // A model that says it unpacks to a byte past the limit: refused before it is unpacked
    const package = try zip.write(testing.allocator, &.{.{ .name = "3D/3dmodel.model", .data = "<model/>" }});
    defer testing.allocator.free(package);
    const central = std.mem.find(u8, package, "PK\x01\x02").?;
    std.mem.writeInt(u32, package[central + 24 ..][0..4], limits.MAX_PACKAGE_PART_BYTES + 1, .little);
    const expected = std.fmt.comptimePrint("ImportError: could not read 3MF file 'big.3mf': 3D/3dmodel.model unpacks to more than {d} bytes; a script reads at most that", .{limits.MAX_PACKAGE_PART_BYTES});
    try support.expectScripts(&.{.{ .src = support.rescued("import part from \"./big.3mf\""), .expected = .{ .str = expected }, .files = &.{.{ .path = "big.3mf", .data = package }} }});
}

fn placedTriangles() !void {
    // A mesh of a thousand triangles, an object of 5000 of it, and 5 of that: 25 million in
    // 25 000 meshes, counted before any is placed
    var model: std.Io.Writer.Allocating = .init(testing.allocator);
    defer model.deinit();
    const w = &model.writer;
    try w.writeAll("<model><resources><object id=\"1\"><mesh><vertices><vertex x=\"0\" y=\"0\" z=\"0\"/><vertex x=\"1\" y=\"0\" z=\"0\"/><vertex x=\"0\" y=\"1\" z=\"0\"/></vertices><triangles>");
    for (0..1000) |_| try w.writeAll("<triangle v1=\"0\" v2=\"1\" v3=\"2\"/>");
    try w.writeAll("</triangles></mesh></object>");
    for ([_]u8{ 2, 3 }, [_]usize{ 5000, 5 }) |id, count| {
        try w.print("<object id=\"{d}\"><components>", .{id});
        for (0..count) |_| try w.print("<component objectid=\"{d}\"/>", .{id - 1});
        try w.writeAll("</components></object>");
    }
    try w.writeAll("</resources><build><item objectid=\"3\"/></build></model>");
    const package = try zip.write(testing.allocator, &.{.{ .name = "3D/3dmodel.model", .data = model.written() }});
    defer testing.allocator.free(package);
    const expected = std.fmt.comptimePrint("ImportError: could not read 3MF file 'big.3mf': its build would place more than {d} triangles; a script reads at most that", .{limits.MAX_PLACED_TRIANGLES});
    try support.expectScripts(&.{.{ .src = support.rescued("import part from \"./big.3mf\""), .expected = .{ .str = expected }, .files = &.{.{ .path = "big.3mf", .data = package }} }});
}

fn placedVertices() !void {
    // One triangle among a thousand vertices, an object of 16 of it, and 16 of that, four
    // deep: 65 536 placements, each welding its thousand vertices
    var model: std.Io.Writer.Allocating = .init(testing.allocator);
    defer model.deinit();
    const w = &model.writer;
    try w.writeAll("<model><resources><object id=\"1\"><mesh><vertices>");
    for (0..1000) |i| try w.print("<vertex x=\"{d}\" y=\"0\" z=\"0\"/>", .{i});
    try w.writeAll("</vertices><triangles><triangle v1=\"0\" v2=\"1\" v3=\"2\"/></triangles></mesh></object>");
    for ([_]u8{ 2, 3, 4, 5 }) |id| {
        try w.print("<object id=\"{d}\"><components>", .{id});
        for (0..16) |_| try w.print("<component objectid=\"{d}\"/>", .{id - 1});
        try w.writeAll("</components></object>");
    }
    try w.writeAll("</resources><build><item objectid=\"5\"/></build></model>");
    const package = try zip.write(testing.allocator, &.{.{ .name = "3D/3dmodel.model", .data = model.written() }});
    defer testing.allocator.free(package);
    const expected = std.fmt.comptimePrint("ImportError: could not read 3MF file 'big.3mf': its build would place more than {d} vertices; a script reads at most that", .{limits.MAX_PLACED_VERTICES});
    try support.expectScripts(&.{.{ .src = support.rescued("import part from \"./big.3mf\""), .expected = .{ .str = expected }, .files = &.{.{ .path = "big.3mf", .data = package }} }});
}

fn placedMeshes() !void {
    // A tetrahedron, an object of 16 of it, and 16 of that, five deep: a million meshes of
    // four million triangles, under their cap
    var model: std.Io.Writer.Allocating = .init(testing.allocator);
    defer model.deinit();
    const w = &model.writer;
    try w.writeAll("<model><resources><object id=\"1\"><mesh><vertices><vertex x=\"0\" y=\"0\" z=\"0\"/><vertex x=\"1\" y=\"0\" z=\"0\"/><vertex x=\"0\" y=\"1\" z=\"0\"/><vertex x=\"0\" y=\"0\" z=\"1\"/></vertices>");
    try w.writeAll("<triangles><triangle v1=\"0\" v2=\"2\" v3=\"1\"/><triangle v1=\"0\" v2=\"1\" v3=\"3\"/><triangle v1=\"0\" v2=\"3\" v3=\"2\"/><triangle v1=\"1\" v2=\"2\" v3=\"3\"/></triangles></mesh></object>");
    for ([_]u8{ 2, 3, 4, 5, 6 }) |id| {
        try w.print("<object id=\"{d}\"><components>", .{id});
        for (0..16) |_| try w.print("<component objectid=\"{d}\"/>", .{id - 1});
        try w.writeAll("</components></object>");
    }
    try w.writeAll("</resources><build><item objectid=\"6\"/></build></model>");
    const package = try zip.write(testing.allocator, &.{.{ .name = "3D/3dmodel.model", .data = model.written() }});
    defer testing.allocator.free(package);
    const expected = std.fmt.comptimePrint("ImportError: could not read 3MF file 'big.3mf': its build would place more than {d} meshes; a script reads at most that", .{limits.MAX_PLACED_MESHES});
    try support.expectScripts(&.{.{ .src = support.rescued("import part from \"./big.3mf\""), .expected = .{ .str = expected }, .files = &.{.{ .path = "big.3mf", .data = package }} }});
}

fn assemblySolids() !void {
    // An assembly of a cube, and one of two of that, seventeen deep: 131 072 cubes, refused
    // as it is made (walking them took minutes, and memory no limit counted)
    const src = "a = assemble(name: \"p\", parts: [cube(1)])\n17.times { a = assemble(name: \"n\", parts: [a, a]) }";
    const expected = std.fmt.comptimePrint("ValueError: assemble: its parts place 131072 Solids (an assembly among them counts each time it is placed); a script places at most {d}", .{limits.MAX_ASSEMBLY_SOLIDS});
    try support.expectScripts(&.{.{ .src = support.rescued(src), .expected = .{ .str = expected } }});
}

fn modelShapes() !void {
    // Seventeen times `p = [p, p]`: 18 Arrays, and 131 072 cubes for an export to list (forty
    // times took gigabytes no limit counted, before a shape was built)
    var vm = try support.initVm();
    defer vm.deinit();
    try testing.expectEqual(InterpretResult.ok, try support.runOn(&vm, "p = [cube(1), square(1)]\n16.times { p = [p, p] }\np"));
    try testing.expectError(error.RuntimeError, model_mod.collectModel(testing.allocator, &vm));
    try testing.expectEqualStrings(std.fmt.comptimePrint("ValueError: the model holds more than {d} shapes (one held in several Arrays counts each time)", .{limits.MAX_MODEL_SHAPES}), vm.last_error.?);

    // As many as the limit are a model
    var fits = try support.initVm();
    defer fits.deinit();
    try testing.expectEqual(InterpretResult.ok, try support.runOn(&fits, std.fmt.comptimePrint("c = cube(1)\n(0...{d}).map {{ c }}", .{limits.MAX_MODEL_SHAPES})));
    var model = try model_mod.collectModel(testing.allocator, &fits);
    defer model.deinit(testing.allocator);
    try testing.expectEqual(limits.MAX_MODEL_SHAPES, model.shapeCount());
}

fn modelNesting() !void {
    // Assemblies inside assemblies one level deeper than a model's Arrays may nest, which the
    // exporters walk (and an Array can hold itself)
    const src = std.fmt.comptimePrint("a = assemble(name: \"0\", parts: [cube(1)])\n{d}.times {{ |i| a = assemble(name: i.to_s, parts: [a]) }}", .{limits.MAX_MODEL_NESTING});
    const expected = std.fmt.comptimePrint("ValueError: assemble: assemblies nest at most {d} deep", .{limits.MAX_MODEL_NESTING});
    try support.expectScripts(&.{.{ .src = support.rescued(src), .expected = .{ .str = expected } }});
}

fn meshBytes() !void {
    // Refused by its size before it is parsed, so what it holds doesn't matter
    const data = try testing.allocator.alloc(u8, limits.MAX_MESH_BYTES + 1);
    defer testing.allocator.free(data);
    @memset(data, 0);
    const expected = std.fmt.comptimePrint("ImportError: STL file 'big.stl' is {d} bytes; a script reads at most {d}", .{ limits.MAX_MESH_BYTES + 1, limits.MAX_MESH_BYTES });
    try support.expectScripts(&.{.{ .src = support.rescued("import_stl(\"big.stl\")"), .expected = .{ .str = expected }, .files = &.{.{ .path = "big.stl", .data = data }} }});
}

fn readBytes() !void {
    // A file on disk past what a read takes, which the file system refuses before it reads
    // (or allocates) any of it: the file is sparse, as big as it says and no bytes written
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    {
        var file = try tmp.dir.createFile(testing.io, "huge.stl", .{});
        defer file.close(testing.io);
        try file.setLength(testing.io, limits.MAX_READ_BYTES + 1);
    }
    var nvfs = NativeVfs.init(testing.io, tmp.dir);
    try testing.expectError(error.FileTooBig, nvfs.vfs().readFile(testing.allocator, "huge.stl"));
}

fn filesRead() !void {
    // Without a file system every read fails, which the script rescues: a host watching
    // what the run read would watch each path, up to the limit
    var vm = try VM.init(testing.allocator, testing.io);
    defer vm.deinit();
    try registry.registerStandardLibrary(&vm);
    vm.mute_errors = true;
    const source =
        \\n = 0
        \\(1..300).each do |i|
        \\  begin
        \\    import_json("missing-#{i}.json")
        \\  rescue ImportError
        \\    n += 1
        \\  end
        \\end
        \\n
    ;
    try testing.expectEqual(.ok, try support.runOn(&vm, source));
    try testing.expectEqual(@as(f64, 300), vm.finalValue().asNumber());
    try testing.expectEqual(limits.MAX_FILES_READ, vm.files_read.count());
}

fn fontBytes() !void {
    // Refused by its size before it is parsed, so what it holds doesn't matter
    const data = try testing.allocator.alloc(u8, limits.MAX_FONT_BYTES + 1);
    defer testing.allocator.free(data);
    @memset(data, 0);
    const expected = std.fmt.comptimePrint("ImportError: font file 'big.ttf' is {d} bytes; a script reads at most {d}", .{ limits.MAX_FONT_BYTES + 1, limits.MAX_FONT_BYTES });
    try support.expectScripts(&.{.{ .src = support.rescued("import f from \"./big.ttf\""), .expected = .{ .str = expected }, .files = &.{.{ .path = "big.ttf", .data = data }} }});
}

fn jsonDepth() !void {
    // Arrays each the only element of the one around them: as deep as allowed reads, and
    // one level more is refused, naming the place in the file
    var deeper: std.ArrayList(u8) = .empty;
    defer deeper.deinit(testing.allocator);
    try deeper.appendNTimes(testing.allocator, '[', limits.MAX_JSON_DEPTH + 1);
    try deeper.appendNTimes(testing.allocator, ']', limits.MAX_JSON_DEPTH + 1);
    var where: std.ArrayList(u8) = .empty;
    defer where.deinit(testing.allocator);
    for (0..limits.MAX_JSON_DEPTH) |_| try where.appendSlice(testing.allocator, "[0]");
    const expected = try testing.allocator.print("ImportError: deeper.json: {s} nests deeper than {d} levels", .{ where.items, limits.MAX_JSON_DEPTH });
    defer testing.allocator.free(expected);
    const files = [_]support.ScriptFile{
        .{ .path = "deep.json", .data = deeper.items[1 .. deeper.items.len - 1] },
        .{ .path = "deeper.json", .data = deeper.items },
    };
    try support.expectScripts(&.{
        .{ .src = "r = import_json(\"deep.json\").size", .expected = .{ .num = 1 }, .files = &files },
        .{ .src = support.rescued("import_json(\"deeper.json\")"), .expected = .{ .str = expected }, .files = &files },
    });
}

fn tokens() !void {
    // A token takes at least a byte, plus the end-of-file token, so a source the size
    // limit lets through can't run out of token indices.
    try testing.expect(limits.MAX_SOURCE_BYTES + 1 <= limits.MAX_TOKENS);
}

fn inlineCaches() !void {
    // The limit is the highest cache index, so one more call than it allows is two past it.
    // A local's calls inside a def, so only the method caches grow.
    const allowed = limits.MAX_INLINE_CACHES + 1;
    try expectCompileMessage(&.{ text("def f\n  a = [1]\n"), rep("  a.length\n", allowed + 1), text("end\n") }, std.fmt.comptimePrint("too many method calls in one script (at most {d})", .{allowed}));
    // The same index for each read or assignment of a top-level variable (GlobalCache).
    try expectCompileMessage(&.{ text("a = 1\n"), rep("a\n", allowed) }, std.fmt.comptimePrint("too many uses of top-level variables in one script (at most {d})", .{allowed}));
}

fn jumpTableCases() !void {
    // One literal repeated, so the case fits in the constants; past the jump table's
    // size it compiles to comparisons, which must still find the branch.
    try expectRunsTo(&.{ text("x = 2\nr = case x\nwhen 1"), rep(", 1", limits.MAX_JUMP_TABLE_CASES), text(" then 10\nwhen 2 then 20\nend\n") }, 20);
}

// --- Helpers ---

/// A piece of a generated script.
const Part = union(enum) {
    text: []const u8,
    /// `item` written `count` times, its `{d}` (if any) replaced by the index.
    repeat: struct { item: []const u8, count: usize },
};

fn text(s: []const u8) Part {
    return .{ .text = s };
}

fn rep(item: []const u8, count: usize) Part {
    return .{ .repeat = .{ .item = item, .count = count } };
}

fn build(parts: []const Part) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer out.deinit();
    const w = &out.writer;
    for (parts) |part| switch (part) {
        .text => |s| try w.writeAll(s),
        .repeat => |r| {
            const at = std.mem.find(u8, r.item, "{d}");
            for (0..r.count) |i| {
                if (at) |a| try w.print("{s}{d}{s}", .{ r.item[0..a], i, r.item[a + 3 ..] }) else try w.writeAll(r.item);
            }
        },
    };
    return out.toOwnedSlice();
}

/// Parses and compiles the script, expecting it to be refused with `message`, whether by
/// the parser or the compiler: what the author is shown either way.
fn expectCompileMessage(parts: []const Part, message: []const u8) !void {
    const source = try build(parts);
    defer testing.allocator.free(source);
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    if (doc.diagnostics.len > 0) return testing.expectEqualStrings(message, doc.diagnostics[0].message);

    var vm = try support.initVm();
    defer vm.deinit();
    var out_chunk = chunk.Chunk.init();
    defer out_chunk.free(testing.allocator);
    var comp = Compiler.forDocument(testing.allocator, &doc, &out_chunk, &vm);
    defer comp.deinit();
    if (comp.compile(doc.tree.root)) |_| return error.TestExpectedError else |_| {}
    const diagnostic = comp.errorDiagnostic() orelse return error.MissingDiagnostic;
    try testing.expectEqualStrings(message, diagnostic.message);
}

/// Runs the script, expecting it to leave the number `expected` in `r`.
fn expectRunsTo(parts: []const Part, expected: f64) !void {
    const source = try build(parts);
    defer testing.allocator.free(source);
    var vm = try support.initVm();
    defer vm.deinit();
    try testing.expectEqual(InterpretResult.ok, try support.runOn(&vm, source));
    try support.expectValue(.{ .num = expected }, vm.globals.get("r") orelse return error.MissingGlobal);
}

/// Runs `src`, expecting it to raise "<Kind>: <message>" as `expected`.
fn expectRescued(comptime src: []const u8, expected: []const u8) !void {
    try support.expectScripts(&.{.{ .src = support.rescued(src), .expected = .{ .str = expected } }});
}
