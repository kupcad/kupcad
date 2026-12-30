const std = @import("std");
const testing = std.testing;
const build_cmd = @import("build_cmd.zig");
const memory_flag = @import("memory_flag.zig");
const time_flag = @import("time_flag.zig");
const test_support = @import("../test_support.zig");

const Args = @import("args.zig").Args;

const STL_HEADER_LEN = 80;
const STL_COUNT_LEN = 4;
const STL_TRIANGLE_LEN = 50;
const GLB_MAGIC = "glTF";
const STEP_MAGIC = "ISO-10303-21";

const UNKNOWN_EXTENSION_HINT = "Use an extension (.stl, .glb, .gltf, .step, .stp, .3mf, .obj, .svg, .dxf) or pass --format.\n";

const Result = struct {
    outcome: build_cmd.Outcome,
    output: std.Io.Writer.Allocating,

    fn deinit(self: *Result) void {
        self.output.deinit();
    }

    fn text(self: *Result) []const u8 {
        return self.output.written();
    }
};

fn runBuild(args: []const []const u8) !Result {
    var environ: std.process.Environ.Map = .init(testing.allocator);
    defer environ.deinit();
    return runBuildIn(args, &environ);
}

/// `runBuild` with `environ` for the process's environment.
fn runBuildIn(args: []const []const u8, environ: *const std.process.Environ.Map) !Result {
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer output.deinit();
    var it: Args = .{ .items = args };
    const outcome = try build_cmd.run(testing.allocator, &it, environ, .{ .io = testing.io, .capture = &output.writer });
    return .{ .outcome = outcome, .output = output };
}

/// Temp dir holding `model.kup` with `source`; paths are absolute so cwd does not matter.
const Fixture = struct {
    tmp: testing.TmpDir,
    dir: [:0]u8,
    input: []u8,
    output: []u8,

    fn init(source: []const u8) !Fixture {
        var tmp = testing.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "model.kup", .data = source });
        const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        errdefer testing.allocator.free(dir);
        const input = try std.fs.path.join(testing.allocator, &.{ dir, "model.kup" });
        errdefer testing.allocator.free(input);
        const output = try std.fs.path.join(testing.allocator, &.{ dir, "model.stl" });
        return .{ .tmp = tmp, .dir = dir, .input = input, .output = output };
    }

    fn deinit(self: *Fixture) void {
        testing.allocator.free(self.dir);
        testing.allocator.free(self.input);
        testing.allocator.free(self.output);
        self.tmp.cleanup();
    }

    /// Absolute path of `name` inside the fixture dir; caller frees.
    fn path(self: *Fixture, name: []const u8) ![]u8 {
        return std.fs.path.join(testing.allocator, &.{ self.dir, name });
    }

    fn entryCount(self: *Fixture) !usize {
        var it = self.tmp.dir.iterate();
        var entries: usize = 0;
        while (try it.next(testing.io)) |_| entries += 1;
        return entries;
    }

    fn build(self: *Fixture) !Result {
        return runBuild(&.{ self.input, "-f", "stl", "-o", self.output });
    }

    fn outputExists(self: *Fixture) bool {
        self.tmp.dir.access(testing.io, "model.stl", .{}) catch return false;
        return true;
    }
};

test "build_cmd: invalid arguments fail before touching the filesystem" {
    const cases = [_]struct { args: []const []const u8, message: []const u8 }{
        .{ .args = &.{}, .message = "Error: Missing input file path.\n\n" ++ build_cmd.USAGE },
        .{ .args = &.{"-o"}, .message = "Error: Missing output path after -o\n" },
        .{ .args = &.{ "model.kup", "--param" }, .message = "Error: Missing key=value after --param\n" },
        .{ .args = &.{ "model.kup", "-p", "width" }, .message = "Error: Invalid param format. Use --param key=value.\n" },
        // `=5` used to be skipped silently. (A value that isn't the parameter's type is
        // refused by param(), which knows the type: see the -p test below.)
        .{ .args = &.{ "model.kup", "-p", "=5" }, .message = "Error: Param '=5' has no name. Use --param key=value.\n" },
        .{ .args = &.{ "model.kup", "-P" }, .message = "Error: Missing parameter file after -P\n" },
        .{ .args = &.{ "model.kup", "--bom" }, .message = "Error: Missing parts list path after --bom\n" },
        .{ .args = &.{ "model.kup", "--split" }, .message = "Error: Missing directory after --split\n" },
        .{ .args = &.{ "model.kup", "--split", "parts", "-o", "x.stl" }, .message = "Error: --split writes a file per part into its directory; leave out -o\n" },
        .{ .args = &.{ "model.kup", "-f" }, .message = "Error: Missing format after -f\n" },
        .{ .args = &.{ "model.kup", "--format", "wrl" }, .message = "Error: Unsupported format 'wrl'. Allowed: stl, glb, gltf, step, 3mf, obj, svg, dxf\n" },
    };
    for (cases) |case| {
        var res = try runBuild(case.args);
        defer res.deinit();
        try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);
        try testing.expectEqualStrings(case.message, res.text());
    }
}

test "build_cmd: nonexistent input file fails" {
    var res = try runBuild(&.{"/nonexistent/kupcad/build_cmd_test/model.kup"});
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);
    // Named, with why: it said only "Failed to initialize session: error.FileNotFound"
    try testing.expectEqualStrings("Error: Could not read '/nonexistent/kupcad/build_cmd_test/model.kup': FileNotFound\n", res.text());
}

test "build_cmd: script failures and empty exports return failure without writing output" {
    const cases = [_]struct { source: []const u8, message: []const u8 }{
        .{ .source = "x = undefined_var + 10\n", .message = "Build failed: " },
        // The reason is the VM's report (a TypeError naming the value, see api_test)
        .{ .source = "x = 1\n", .message = "Export failed: error.RuntimeError\n" },
        // An empty Solid says so, with the file it would have written (it was
        // "Export failed: error.NoGeometry")
        .{ .source = "cube(1) - cube(2)\n", .message = "Error: the model is empty, there is nothing to write to '" },
    };
    for (cases) |case| {
        var fx = try Fixture.init(case.source);
        defer fx.deinit();
        var res = try fx.build();
        defer res.deinit();
        try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);
        try testing.expect(std.mem.startsWith(u8, res.text(), case.message));
        try testing.expect(!fx.outputExists());
    }
}

test "build_cmd: valid script succeeds and writes the export" {
    var fx = try Fixture.init("cube(10)\n");
    defer fx.deinit();
    var res = try fx.build();
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, res.outcome);
    try testing.expect(std.mem.startsWith(u8, res.text(), "Successfully built "));
    try testing.expect(fx.outputExists());
}

test "build_cmd: --bom writes the model's parts list beside the export" {
    var fx = try Fixture.init(
        \\bolt = cylinder(r: 1, h: 10).named("bolt").material(density: 8)
        \\assemble(name: "pair", parts: [bolt, bolt.translate(5, 0, 0), cube(2)])
        \\
    );
    defer fx.deinit();
    const bom_path = try std.fs.path.join(testing.allocator, &.{ fx.dir, "bom.json" });
    defer testing.allocator.free(bom_path);
    var res = try runBuild(&.{ fx.input, "-o", fx.output, "--bom", bom_path });
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, res.outcome);
    try testing.expect(fx.outputExists());

    const text = try fx.tmp.dir.readFileAlloc(testing.io, "bom.json", testing.allocator, .limited(1 << 16));
    defer testing.allocator.free(text);
    const Row = struct { name: ?[]const u8, count: u32, volume: f64, size: [3]f64, density: ?f64, mass: ?f64 };
    const parsed = try std.json.parseFromSlice(struct { parts: []const Row }, testing.allocator, text, .{});
    defer parsed.deinit();
    const parts = parsed.value.parts;
    try testing.expectEqual(@as(usize, 2), parts.len);
    try testing.expectEqualStrings("bolt", parts[0].name.?);
    try testing.expectEqual(@as(u32, 2), parts[0].count);
    try testing.expectApproxEqAbs(parts[0].volume * 8 / 1000, parts[0].mass.?, 1e-12);
    try testing.expect(parts[1].name == null and parts[1].mass == null);
    try testing.expectEqual([3]f64{ 2, 2, 2 }, parts[1].size);
}

test "build_cmd: -o model.3mf writes a 3MF package" {
    var fx = try Fixture.init("bolt = cylinder(r: 1, h: 5)\nassemble(name: \"pair\", parts: [bolt, bolt.translate(3, 0, 0)])\n");
    defer fx.deinit();
    const path = try std.fs.path.join(testing.allocator, &.{ fx.dir, "model.3mf" });
    defer testing.allocator.free(path);
    var res = try runBuild(&.{ fx.input, "-o", path });
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, res.outcome);
    const bytes = try fx.tmp.dir.readFileAlloc(testing.io, "model.3mf", testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(bytes);
    try testing.expectEqualSlices(u8, "PK\x03\x04", bytes[0..4]);
}

test "build_cmd: --split writes each part once, as made, named after it" {
    var fx = try Fixture.init(
        \\bolt = cylinder(r: 1, h: 5).named("M3/bolt")
        \\spacer = cube(2)
        \\assemble(name: "kit", parts: [bolt, bolt.translate(3, 0, 0), spacer, cube(3).named("m3/bolt")])
        \\
    );
    defer fx.deinit();
    const dir = try std.fs.path.join(testing.allocator, &.{ fx.dir, "parts" });
    defer testing.allocator.free(dir);
    var res = try runBuild(&.{ fx.input, "--split", dir });
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, res.outcome);
    try testing.expect(std.mem.find(u8, res.text(), "M3_bolt.stl (2 copies)") != null);
    // STL unless -f says: a separator replaced, an unnamed part numbered among the unnamed
    // (part_1, whatever its place), a name taken (case aside) given a number
    for ([_][]const u8{ "parts/M3_bolt.stl", "parts/part_1.stl", "parts/m3_bolt_2.stl" }) |name| {
        errdefer std.debug.print("missing: {s}\nreported: {s}\n", .{ name, res.text() });
        const bytes = try fx.tmp.dir.readFileAlloc(testing.io, name, testing.allocator, .limited(1 << 20));
        testing.allocator.free(bytes);
    }

    var glb = try runBuild(&.{ fx.input, "--split", dir, "-f", "glb" });
    defer glb.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, glb.outcome);
    const bytes = try fx.tmp.dir.readFileAlloc(testing.io, "parts/part_1.glb", testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings("glTF", bytes[0..4]);
}

test "build_cmd: --mtl writes an obj's materials beside it, and only an obj's" {
    var fx = try Fixture.init("red = cube(1).material(color: \"#FF0000\")\nassemble(name: \"kit\", parts: [red, cube(2).translate(x: 5)])\n");
    defer fx.deinit();
    const output = try fx.path("part.obj");
    defer testing.allocator.free(output);
    var res = try runBuild(&.{ fx.input, "-o", output, "--mtl" });
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, res.outcome);
    try testing.expect(std.mem.find(u8, res.text(), "part.mtl (") != null);
    try testing.expectEqual(@as(usize, 3), try fx.entryCount()); // model.kup, part.obj, part.mtl
    const obj = try fx.tmp.dir.readFileAlloc(testing.io, "part.obj", testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(obj);
    try testing.expect(std.mem.find(u8, obj, "\nmtllib part.mtl\n") != null);
    try testing.expect(std.mem.find(u8, obj, "\nusemtl material_ff0000ff\n") != null);
    const mtl = try fx.tmp.dir.readFileAlloc(testing.io, "part.mtl", testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(mtl);
    try testing.expect(std.mem.find(u8, mtl, "newmtl material_ff0000ff\nKd 1 0 0\n") != null);

    // Another format has no library; refused rather than silently none
    var stl = try runBuild(&.{ fx.input, "-f", "stl", "--mtl" });
    defer stl.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, stl.outcome);
    try testing.expectEqualStrings("Error: --mtl only applies to obj output, not stl\n", stl.text());

    // The parts of a split share one library
    const dir = try fx.path("parts");
    defer testing.allocator.free(dir);
    var split = try runBuild(&.{ fx.input, "--split", dir, "-f", "obj", "--mtl" });
    defer split.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, split.outcome);
    const part = try fx.tmp.dir.readFileAlloc(testing.io, "parts/part_1.obj", testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(part);
    try testing.expect(std.mem.find(u8, part, "\nmtllib materials.mtl\n") != null);
    const shared = try fx.tmp.dir.readFileAlloc(testing.io, "parts/materials.mtl", testing.allocator, .limited(1 << 20));
    testing.allocator.free(shared);
}

test "build_cmd: --split in a 2D format draws each part and each sketch in a file of its own" {
    // A 2D format crashed the split (an unreachable branch), and a sketch had no file.
    var fx = try Fixture.init("lid = cube(4).named(\"lid\")\n[lid, lid.translate(x: 10), square(3).named(\"gasket\"), circle(r: 1)]\n");
    defer fx.deinit();
    const dir = try fx.path("parts");
    defer testing.allocator.free(dir);
    var res = try runBuild(&.{ fx.input, "--split", dir, "-f", "dxf" });
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, res.outcome);
    try testing.expect(std.mem.find(u8, res.text(), "lid.dxf (2 copies)") != null);
    for ([_][]const u8{ "parts/lid.dxf", "parts/gasket.dxf", "parts/part_1.dxf" }) |name| {
        errdefer std.debug.print("missing: {s}\nreported: {s}\n", .{ name, res.text() });
        const bytes = try fx.tmp.dir.readFileAlloc(testing.io, name, testing.allocator, .limited(1 << 20));
        defer testing.allocator.free(bytes);
        try testing.expectEqual(@as(?FileKind, .dxf), detectFileKind(bytes));
    }
    try testing.expectEqual(@as(usize, 2), try fx.entryCount()); // model.kup and parts/
}

test "build_cmd: --split names a part's file safely, and each once" {
    var names: @import("export_flags.zig").PartFileNames = .{};
    defer names.deinit(testing.allocator);
    const cases = [_]struct { name: ?[]const u8, number: usize, file: []const u8 }{
        .{ .name = "bracket", .number = 1, .file = "bracket.stl" },
        .{ .name = "Bracket", .number = 2, .file = "Bracket_2.stl" },
        .{ .name = null, .number = 3, .file = "part_3.stl" },
        .{ .name = " . ", .number = 4, .file = "part_4.stl" },
        .{ .name = "a:b*c?\"d\x01", .number = 5, .file = "a_b_c__d_.stl" },
        .{ .name = "größe", .number = 6, .file = "größe.stl" },
        // Nowhere but the folder: separators and `..` are no way out of it
        .{ .name = "../up", .number = 7, .file = "_up.stl" },
        .{ .name = "a\\b/c", .number = 8, .file = "a_b_c.stl" },
        .{ .name = "..", .number = 9, .file = "part_9.stl" },
        // Windows' devices, in any case and with an extension of their own
        .{ .name = "CON", .number = 10, .file = "CON_.stl" },
        .{ .name = "lpt1.top", .number = 11, .file = "lpt1_.top.stl" },
        .{ .name = "console", .number = 12, .file = "console.stl" },
    };
    for (cases) |case| {
        const file = try names.next(testing.allocator, case.name, .part, case.number, "stl");
        defer testing.allocator.free(file);
        try testing.expectEqualStrings(case.file, file);
    }
}

test "build_cmd: --split cuts a long part name to what a file system takes, between characters" {
    // A name past 255 bytes failed to write, after the files before it were written
    var names: @import("export_flags.zig").PartFileNames = .{};
    defer names.deinit(testing.allocator);
    const long = comptime blk: {
        var name: []const u8 = "";
        for (0..150) |_| name = name ++ "é"; // 300 bytes
        break :blk name;
    };
    const file = try names.next(testing.allocator, long, .part, 1, "stl");
    defer testing.allocator.free(file);
    try testing.expect(file.len <= 255);
    try testing.expect(std.unicode.utf8ValidateSlice(file));
    try testing.expect(std.mem.endsWith(u8, file, "é.stl"));
    // The same cut twice gets a number
    const again = try names.next(testing.allocator, long ++ "x", .part, 2, "stl");
    defer testing.allocator.free(again);
    try testing.expect(std.mem.endsWith(u8, again, "é_2.stl"));
}

test "build_cmd: --param sets the script's param" {
    // The script fails unless `w` arrives as 20, so success shows the value reached it.
    var fx = try Fixture.init("w = param(:w, default: 1)\nraise \"w is #{w}\" unless w == 20\ncube(w)\n");
    defer fx.deinit();
    var res = try runBuild(&.{ fx.input, "-p", "w=20", "-o", fx.output });
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, res.outcome);

    var default = try fx.build();
    defer default.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, default.outcome);
}

test "build_cmd: -p text is read as the parameter's type, and refused when it isn't one" {
    // -p took numbers only, so a String, boolean or Symbol parameter couldn't be set.
    var fx = try Fixture.init(
        \\w = param(:w, default: 1)
        \\label = param(:label, default: "x")
        \\hollow = param(:hollow, default: false)
        \\size = param(:size, default: :m3, validate: { in: [:m3, :m4] })
        \\raise "#{w} #{label} #{hollow} #{size}" unless w == 2.5 && label == "Gear A" && hollow && size == :m4
        \\cube(w)
        \\
    );
    defer fx.deinit();
    var res = try runBuild(&.{ fx.input, "-p", "w=2.5", "-p", "label=Gear A", "-p", "hollow=true", "-p", "size=m4", "-o", fx.output });
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, res.outcome);

    // `w=1=2` is the text "1=2" for w, which no number is: the run stops at param()
    // (its TypeError, naming the text, is params_test.zig's).
    for ([_][]const u8{ "w=wide", "w=1=2", "w=", "w=inf" }) |pair| {
        errdefer std.debug.print("-p {s}\n", .{pair});
        var bad = try runBuild(&.{ fx.input, "-p", pair, "-o", fx.output });
        defer bad.deinit();
        try testing.expectEqual(build_cmd.Outcome.failure, bad.outcome);
        try testing.expect(std.mem.startsWith(u8, bad.text(), "Build failed: "));
    }
}

test "build_cmd: -P reads a JSON object of values, and of two for one parameter the later wins" {
    // The script fails unless `w` is `expected`, which each case sets on the command line.
    var fx = try Fixture.init("w = param(:w, default: 1)\nexpected = param(:expected, default: 0)\nlabel = param(:label, default: \"x\")\nraise \"#{w} #{label}\" unless w == expected && label == \"from file\"\ncube(w)\n");
    defer fx.deinit();
    try fx.tmp.dir.writeFile(testing.io, .{ .sub_path = "params.json", .data = "{\"w\": 3, \"label\": \"from file\"}" });
    const file = try fx.path("params.json");
    defer testing.allocator.free(file);
    const cases = [_][]const []const u8{
        &.{ "-p", "expected=3", "-P", file },
        &.{ "-p", "expected=5", "-P", file, "-p", "w=5" },
        &.{ "-p", "expected=3", "-p", "w=5", "--params", file },
    };
    for (cases) |case| {
        var args: std.ArrayList([]const u8) = .empty;
        defer args.deinit(testing.allocator);
        try args.appendSlice(testing.allocator, &.{ fx.input, "-o", fx.output });
        try args.appendSlice(testing.allocator, case);
        var res = try runBuild(args.items);
        defer res.deinit();
        try testing.expectEqual(build_cmd.Outcome.success, res.outcome);
    }
}

test "build_cmd: -P refuses a file it can't read, and one that isn't parameter values" {
    var fx = try Fixture.init("cube(1)\n");
    defer fx.deinit();
    try fx.tmp.dir.writeFile(testing.io, .{ .sub_path = "object.json", .data = "{\"gears\": {\"teeth\": [[20]]}}" });
    const object = try fx.path("object.json");
    defer testing.allocator.free(object);
    const missing = try fx.path("missing.json");
    defer testing.allocator.free(missing);
    try fx.tmp.dir.writeFile(testing.io, .{ .sub_path = "number.json", .data = "5" });
    const number = try fx.path("number.json");
    defer testing.allocator.free(number);
    const cases = [_]struct { file: []const u8, message: []const u8 }{
        .{ .file = object, .message = ": parameter 'gears' holds values nested too deep; a parameter takes numbers, strings, true or false, and arrays and objects of them, two deep at most\n" },
        .{ .file = missing, .message = "': FileNotFound\n" },
        .{ .file = number, .message = ": a parameter file holds one JSON object of names and values, as {\"width\": 40}\n" },
    };
    for (cases) |case| {
        var res = try runBuild(&.{ fx.input, "-P", case.file, "-o", fx.output });
        defer res.deinit();
        try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);
        try testing.expect(std.mem.startsWith(u8, res.text(), "Error: "));
        try testing.expect(std.mem.endsWith(u8, res.text(), case.message));
        try testing.expect(std.mem.find(u8, res.text(), case.file) != null);
        try testing.expect(!fx.outputExists());
    }
}

/// What an exporter actually wrote, judged by content rather than by file name.
const FileKind = enum { stl, glb, gltf, step, obj, svg, dxf };

fn detectFileKind(bytes: []const u8) ?FileKind {
    if (std.mem.startsWith(u8, bytes, GLB_MAGIC)) return .glb;
    if (std.mem.startsWith(u8, bytes, "<?xml") and std.mem.find(u8, bytes, "<svg ") != null) return .svg;
    if (std.mem.startsWith(u8, bytes, "0\nSECTION\n2\nHEADER\n")) return .dxf;
    if (std.mem.startsWith(u8, bytes, "# KupCAD Export\n# millimetres")) return .obj;
    if (std.mem.startsWith(u8, bytes, "{\"asset\":")) return .gltf;
    if (std.mem.startsWith(u8, bytes, STEP_MAGIC)) return .step;
    // Binary STL: 80-byte header, u32 triangle count, then fixed-size triangle records.
    if (bytes.len >= STL_HEADER_LEN + STL_COUNT_LEN) {
        const count = std.mem.readInt(u32, bytes[STL_HEADER_LEN..][0..STL_COUNT_LEN], .little);
        if (bytes.len == STL_HEADER_LEN + STL_COUNT_LEN + @as(usize, count) * STL_TRIANGLE_LEN) return .stl;
    }
    return null;
}

test "build_cmd: several -o write the one run to each, each in its own extension's format" {
    var fx = try Fixture.init("red = cube(1).material(color: \"#FF0000\")\nassemble(name: \"kit\", parts: [red, cube(2).translate(x: 5)])\n");
    defer fx.deinit();
    const names = [_][]const u8{ "kit.stl", "kit.glb", "kit.obj", "kit.svg" };
    var paths: [names.len][]u8 = undefined;
    for (names, &paths) |name, *p| p.* = try fx.path(name);
    defer for (paths) |p| testing.allocator.free(p);
    // --draco is glb's and --mtl obj's: each applies to the outputs it fits
    var res = try runBuild(&.{ fx.input, "-o", paths[0], "-o", paths[1], "-o", paths[2], "-o", paths[3], "--draco", "--mtl" });
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, res.outcome);
    try testing.expectEqual(@as(usize, 4), std.mem.count(u8, res.text(), "Successfully built "));
    try testing.expectEqual(@as(usize, 6), try fx.entryCount()); // model.kup, the four, kit.mtl
    const kinds = [_]?FileKind{ .stl, .glb, null, null };
    for (names, kinds) |name, kind| {
        const bytes = try fx.tmp.dir.readFileAlloc(testing.io, name, testing.allocator, .limited(1 << 22));
        defer testing.allocator.free(bytes);
        if (kind) |k| try testing.expectEqual(@as(?FileKind, k), detectFileKind(bytes));
        if (std.mem.eql(u8, name, "kit.glb")) try testing.expect(std.mem.find(u8, bytes, "KHR_draco_mesh_compression") != null);
        if (std.mem.eql(u8, name, "kit.obj")) try testing.expect(std.mem.find(u8, bytes, "\nmtllib kit.mtl\n") != null);
        if (std.mem.eql(u8, name, "kit.svg")) try testing.expect(std.mem.startsWith(u8, bytes, "<?xml") or std.mem.startsWith(u8, bytes, "<svg"));
    }
}

test "build_cmd: several -o refuse a --format, a .step beside a mesh, and an option none of them takes" {
    var fx = try Fixture.init("cube(1)\n");
    defer fx.deinit();
    const cases = [_]struct { args: []const []const u8, message: []const u8 }{
        .{ .args = &.{ "a.stl", "a.glb", "-f", "stl" }, .message = "Error: --format picks the format of one -o; with several, each one's extension picks its own\n" },
        .{ .args = &.{ "a.stl", "a.step" }, .message = "Error: 'a.step' is built on the exact B-Rep engine, which can't write the other outputs yet: build it on its own\n" },
        .{ .args = &.{ "a.step", "a.obj" }, .message = "Error: 'a.step' is built on the exact B-Rep engine, which can't write the other outputs yet: build it on its own\n" },
        .{ .args = &.{ "a.stl", "a.obj", "--draco" }, .message = "Error: --draco only applies to glb and gltf output, not stl or obj\n" },
        .{ .args = &.{ "a.stl", "a.stl", "--stroke-width", "0.2" }, .message = "Error: --stroke-width only applies to svg output, not stl\n" },
    };
    for (cases) |case| {
        var args: std.ArrayList([]const u8) = .empty;
        defer args.deinit(testing.allocator);
        try args.append(testing.allocator, fx.input);
        for (case.args) |arg| {
            const is_path = std.mem.findScalar(u8, arg, '.') != null and arg[0] != '-' and !std.mem.eql(u8, arg, "0.2");
            if (is_path) try args.append(testing.allocator, "-o");
            try args.append(testing.allocator, arg);
        }
        var res = try runBuild(args.items);
        defer res.deinit();
        try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);
        try testing.expectEqualStrings(case.message, res.text());
    }
    try testing.expectEqual(@as(usize, 1), try fx.entryCount()); // nothing was written
}

test "build_cmd: detectFileKind recognises each export by content" {
    var stl_bytes: [STL_HEADER_LEN + STL_COUNT_LEN + STL_TRIANGLE_LEN]u8 = @splat(0);
    std.mem.writeInt(u32, stl_bytes[STL_HEADER_LEN..][0..STL_COUNT_LEN], 1, .little);
    try testing.expectEqual(@as(?FileKind, .stl), detectFileKind(&stl_bytes));
    try testing.expectEqual(@as(?FileKind, .glb), detectFileKind(GLB_MAGIC ++ "\x02\x00\x00\x00"));
    try testing.expectEqual(@as(?FileKind, .step), detectFileKind(STEP_MAGIC ++ ";\nHEADER;"));
    try testing.expectEqual(@as(?FileKind, .gltf), detectFileKind("{\"asset\":{\"version\":\"2.0\"}}"));
    try testing.expectEqual(@as(?FileKind, null), detectFileKind(stl_bytes[0 .. stl_bytes.len - 1]));
}

const FormatCase = struct {
    /// `-o` file name inside the fixture dir; null omits `-o`.
    output: ?[]const u8,
    /// `-f` value; null omits `-f`.
    format: ?[]const u8 = null,
    draco: bool = false,
    /// Further flags, as given.
    extra: []const []const u8 = &.{},
    expect: union(enum) {
        /// File name expected in the fixture dir and the format of its bytes.
        written: struct { name: []const u8, kind: FileKind },
        /// Trailing part of the error message (absolute paths precede it).
        rejected: []const u8,
    },
};

test "build_cmd: output format follows the -o extension and must agree with --format" {
    const cases = [_]FormatCase{
        // Extension alone decides, case-insensitively.
        .{ .output = "part.stl", .expect = .{ .written = .{ .name = "part.stl", .kind = .stl } } },
        .{ .output = "PART.STL", .expect = .{ .written = .{ .name = "PART.STL", .kind = .stl } } },
        .{ .output = "part.glb", .expect = .{ .written = .{ .name = "part.glb", .kind = .glb } } },
        .{ .output = "part.gltf", .expect = .{ .written = .{ .name = "part.gltf", .kind = .gltf } } },
        .{ .output = "part.step", .expect = .{ .written = .{ .name = "part.step", .kind = .step } } },
        .{ .output = "part.stp", .expect = .{ .written = .{ .name = "part.stp", .kind = .step } } },
        .{ .output = "part.obj", .expect = .{ .written = .{ .name = "part.obj", .kind = .obj } } },
        // A 2D format draws a Solid's projection
        .{ .output = "part.svg", .expect = .{ .written = .{ .name = "part.svg", .kind = .svg } } },
        .{ .output = "part.dxf", .expect = .{ .written = .{ .name = "part.dxf", .kind = .dxf } } },
        // An agreeing --format is accepted.
        .{ .output = "part.stl", .format = "stl", .expect = .{ .written = .{ .name = "part.stl", .kind = .stl } } },
        .{ .output = "part.Stp", .format = "step", .expect = .{ .written = .{ .name = "part.Stp", .kind = .step } } },
        // A disagreeing --format is refused rather than writing a mislabeled file.
        .{ .output = "part.glb", .format = "stl", .expect = .{ .rejected = "Error: --format stl conflicts with output extension .glb\n" } },
        .{ .output = "part.STL", .format = "glb", .expect = .{ .rejected = "Error: --format glb conflicts with output extension .STL\n" } },
        .{ .output = "part.stp", .format = "gltf", .expect = .{ .rejected = "Error: --format gltf conflicts with output extension .stp\n" } },
        // Unrecognized or missing extensions need an explicit --format.
        .{ .output = "part.wrl", .expect = .{ .rejected = UNKNOWN_EXTENSION_HINT } },
        .{ .output = "part", .expect = .{ .rejected = UNKNOWN_EXTENSION_HINT } },
        .{ .output = "part.bin", .format = "stl", .expect = .{ .written = .{ .name = "part.bin", .kind = .stl } } },
        // Without -o the name is derived from the input stem and the format.
        .{ .output = null, .expect = .{ .written = .{ .name = "model.glb", .kind = .glb } } },
        .{ .output = null, .format = "stl", .expect = .{ .written = .{ .name = "model.stl", .kind = .stl } } },
        .{ .output = null, .format = "step", .expect = .{ .written = .{ .name = "model.step", .kind = .step } } },
        // Draco compression exists only for glTF output.
        .{ .output = "part.glb", .draco = true, .expect = .{ .written = .{ .name = "part.glb", .kind = .glb } } },
        .{ .output = "part.stl", .draco = true, .expect = .{ .rejected = "Error: --draco only applies to glb and gltf output, not stl\n" } },
        .{ .output = null, .format = "step", .draco = true, .expect = .{ .rejected = "Error: --draco only applies to glb and gltf output, not step\n" } },
        // Draco's precision, with Draco only, from 1 to 30 bits
        .{ .output = "part.glb", .draco = true, .extra = &.{ "--draco-bits", "20" }, .expect = .{ .written = .{ .name = "part.glb", .kind = .glb } } },
        .{ .output = "part.glb", .extra = &.{ "--draco-bits", "20" }, .expect = .{ .rejected = "Error: --draco-bits sets Draco's precision; add --draco to compress\n" } },
        .{ .output = "part.glb", .draco = true, .extra = &.{ "--draco-bits", "31" }, .expect = .{ .rejected = "Error: --draco-bits must be a whole number from 1 to 30, got '31'\n" } },
        .{ .output = "part.glb", .draco = true, .extra = &.{ "--draco-bits", "0" }, .expect = .{ .rejected = "Error: --draco-bits must be a whole number from 1 to 30, got '0'\n" } },
        .{ .output = "part.glb", .draco = true, .extra = &.{ "--draco-bits", "fine" }, .expect = .{ .rejected = "Error: --draco-bits must be a whole number from 1 to 30, got 'fine'\n" } },
        // An svg's outline width, a positive number, for svg only
        .{ .output = "part.svg", .extra = &.{ "--stroke-width", "0.01" }, .expect = .{ .written = .{ .name = "part.svg", .kind = .svg } } },
        .{ .output = "part.dxf", .extra = &.{ "--stroke-width", "0.01" }, .expect = .{ .rejected = "Error: --stroke-width only applies to svg output, not dxf\n" } },
        .{ .output = "part.svg", .extra = &.{ "--stroke-width", "-1" }, .expect = .{ .rejected = "Error: --stroke-width must be a positive number of millimetres, got '-1'\n" } },
        .{ .output = "part.svg", .extra = &.{ "--stroke-width", "inf" }, .expect = .{ .rejected = "Error: --stroke-width must be a positive number of millimetres, got 'inf'\n" } },
    };

    for (cases) |case| {
        errdefer std.debug.print("case: -o {?s} -f {?s} draco={}\n", .{ case.output, case.format, case.draco });

        var fx = try Fixture.init("cube(10)\n");
        defer fx.deinit();

        const output_path = if (case.output) |name| try fx.path(name) else null;
        defer if (output_path) |p| testing.allocator.free(p);

        var args: std.ArrayList([]const u8) = .empty;
        defer args.deinit(testing.allocator);
        try args.append(testing.allocator, fx.input);
        if (output_path) |p| try args.appendSlice(testing.allocator, &.{ "-o", p });
        if (case.format) |f| try args.appendSlice(testing.allocator, &.{ "-f", f });
        if (case.draco) try args.append(testing.allocator, "--draco");
        try args.appendSlice(testing.allocator, case.extra);

        var res = try runBuild(args.items);
        defer res.deinit();

        switch (case.expect) {
            .written => |want| {
                try testing.expectEqual(build_cmd.Outcome.success, res.outcome);
                const bytes = try fx.tmp.dir.readFileAlloc(testing.io, want.name, testing.allocator, .unlimited);
                defer testing.allocator.free(bytes);
                try testing.expectEqual(@as(?FileKind, want.kind), detectFileKind(bytes));
                try testing.expectEqual(@as(usize, 2), try fx.entryCount()); // model.kup + the export
            },
            .rejected => |message| {
                try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);
                try testing.expectStringEndsWith(res.text(), message);
                try testing.expectEqual(@as(usize, 1), try fx.entryCount()); // only model.kup
            },
        }
    }
}

test "build_cmd: syntax errors are reported with file, line, column and a caret" {
    // `kupcad build` used to print only "Build failed: error.ParseError".
    var fx = try Fixture.init("w = 10\ncube(w\nsphere(2)\nx = )\n");
    defer fx.deinit();
    var res = try fx.build();
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);
    try testing.expect(!fx.outputExists());

    const text = res.text();
    const first = try testing.allocator.print("{s}:3:1:", .{fx.input});
    defer testing.allocator.free(first);
    const second = try testing.allocator.print("{s}:4:5:", .{fx.input});
    defer testing.allocator.free(second);
    for ([_][]const u8{ first, "Expected ')', but found 'sphere' [unexpected-token]\nsphere(2)\n", second, "Invalid expression starting with ')' [invalid-expression]\nx = )\n    ", "^" }) |needle| {
        errdefer std.debug.print("missing {s} in:\n{s}\n", .{ needle, text });
        try testing.expect(std.mem.find(u8, text, needle) != null);
    }
    const summary = try testing.allocator.print("Build failed: 2 errors in {s}\n", .{fx.input});
    defer testing.allocator.free(summary);
    try testing.expect(std.mem.endsWith(u8, text, summary));
}

test "build_cmd: a part whose mesh is refused fails at the export, with its reason, and writes no file" {
    // The build's own copy of the model was fingerprinted by its mesh first, and the command
    // printed only "Build failed: error.MeshExtractionFailed".
    var fx = try Fixture.init(@import("../exporters/mesh_flaws_test.zig").TOO_THIN);
    defer fx.deinit();
    var res = try fx.build();
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);
    try testing.expect(!fx.outputExists());
    errdefer std.debug.print("{s}\n", .{res.text()});
    // The reason is the VM's to report (mesh_flaws_test.zig reads it); the command tells what failed
    try testing.expectEqualStrings("Export failed: error.RuntimeError\n", res.text());
}

test "build_cmd: resolver errors are reported like syntax errors" {
    // A `break` in a lambda used to fail with "Build failed: 0 syntax errors" and no message.
    var fx = try Fixture.init("f = ->(x) { break x }\ncube(1)\n");
    defer fx.deinit();
    var res = try fx.build();
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);

    const text = res.text();
    const location = try testing.allocator.print("{s}:1:13:", .{fx.input});
    defer testing.allocator.free(location);
    const summary = try testing.allocator.print("Build failed: 1 error in {s}\n", .{fx.input});
    defer testing.allocator.free(summary);
    for ([_][]const u8{ location, "Cannot use 'break' outside of a loop [outside-loop]\nf = ->(x) { break x }\n", summary }) |needle| {
        errdefer std.debug.print("missing {s} in:\n{s}\n", .{ needle, text });
        try testing.expect(std.mem.find(u8, text, needle) != null);
    }
}

test "build_cmd: compile errors are reported like syntax errors" {
    // `cube = 5` used to print only "Build failed: error.ProtectedSymbol".
    var fx = try Fixture.init("w = 10\ncube = 5\n");
    defer fx.deinit();
    var res = try fx.build();
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);

    const text = res.text();
    const location = try testing.allocator.print("{s}:2:1:", .{fx.input});
    defer testing.allocator.free(location);
    for ([_][]const u8{ location, "'cube' is a built-in and can't be assigned [builtin-redefined]\ncube = 5\n", "Build failed: 1 error in" }) |needle| {
        errdefer std.debug.print("missing {s} in:\n{s}\n", .{ needle, text });
        try testing.expect(std.mem.find(u8, text, needle) != null);
    }
}

test "build_cmd: unknown options, a missing -o value and extra inputs are rejected" {
    // Each used to be ignored silently: a typo like `--fromat stl` built with defaults.
    const cases = [_]struct { args: []const []const u8, message: []const u8 }{
        .{ .args = &.{ "model.kup", "--fromat", "stl" }, .message = "Error: Unknown option '--fromat'\n\n" ++ build_cmd.USAGE },
        .{ .args = &.{ "model.kup", "-o" }, .message = "Error: Missing output path after -o\n" },
        .{ .args = &.{ "a.kup", "b.kup" }, .message = "Error: Expected one input file, got 'a.kup' and 'b.kup'\n" },
    };
    for (cases) |case| {
        var res = try runBuild(case.args);
        defer res.deinit();
        try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);
        try testing.expectEqualStrings(case.message, res.text());
    }
}

test "build_cmd: the project's vm_memory_limit caps the script's heap" {
    // `.kupcad.json` had the setting, but no command applied it.
    var fx = try Fixture.init("a = []\n2000.times { |i| a.push(\"item number #{i}\") }\ncube(1)\n");
    defer fx.deinit();
    try fx.tmp.dir.writeFile(testing.io, .{ .sub_path = ".kupcad.json", .data = "{ \"vm_memory_limit\": 65536 }" });
    var result = try runBuild(&.{ fx.input, "-o", fx.output });
    defer result.deinit();
    try testing.expectEqual(.failure, result.outcome);
    try testing.expect(std.mem.find(u8, result.text(), "Build failed") != null); // the VM reports the OutOfMemoryError itself
}

test "build_cmd: --memory-limit caps the script's heap, in place of the project's own" {
    // A host (the desktop app, the VS Code extension) passes its setting: without it a build
    // has no limit, and an untrusted script grew past 60 GB. Like `-p`, it wins over the file
    const script = "a = []\n2000.times { |i| a.push(\"item number #{i}\") }\ncube(1)\n";
    const cases = [_]struct { project: ?[]const u8, flag: []const u8, outcome: build_cmd.Outcome }{
        // The flag alone
        .{ .project = null, .flag = "64KB", .outcome = .failure },
        .{ .project = null, .flag = "1GB", .outcome = .success },
        // A project asking for more is held to the flag's: a cloned project can't lift it
        .{ .project = "{ \"vm_memory_limit\": 1073741824 }", .flag = "64KB", .outcome = .failure },
        // A project asking for less gets the flag's too: a setting raised takes
        .{ .project = "{ \"vm_memory_limit\": 65536 }", .flag = "1GB", .outcome = .success },
    };
    for (cases) |case| {
        errdefer std.debug.print("project {?s}, flag {s}\n", .{ case.project, case.flag });
        var fx = try Fixture.init(script);
        defer fx.deinit();
        if (case.project) |json| try fx.tmp.dir.writeFile(testing.io, .{ .sub_path = ".kupcad.json", .data = json });
        var result = try runBuild(&.{ fx.input, "-o", fx.output, "--memory-limit", case.flag });
        defer result.deinit();
        try testing.expectEqual(case.outcome, result.outcome);
    }
}

test "build_cmd: KUPCAD_MEMORY_LIMIT stands in for --memory-limit, which wins over it" {
    const script = "a = []\n2000.times { |i| a.push(\"item number #{i}\") }\ncube(1)\n";
    var environ: std.process.Environ.Map = .init(testing.allocator);
    defer environ.deinit();
    try environ.put(memory_flag.ENV, "64KB");
    var fx = try Fixture.init(script);
    defer fx.deinit();
    // The variable's: over the project's too
    try fx.tmp.dir.writeFile(testing.io, .{ .sub_path = ".kupcad.json", .data = "{ \"vm_memory_limit\": 1073741824 }" });
    var held = try runBuildIn(&.{ fx.input, "-o", fx.output }, &environ);
    defer held.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, held.outcome);
    // The flag's over the variable's
    var lifted = try runBuildIn(&.{ fx.input, "-o", fx.output, "--memory-limit", "1GB" }, &environ);
    defer lifted.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, lifted.outcome);
    // Empty counts as unset; a value that isn't a size is refused as the flag's is
    try environ.put(memory_flag.ENV, "");
    var unset = try runBuildIn(&.{ fx.input, "-o", fx.output }, &environ);
    defer unset.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, unset.outcome);
    try environ.put(memory_flag.ENV, "lots");
    var refused = try runBuildIn(&.{ fx.input, "-o", fx.output }, &environ);
    defer refused.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, refused.outcome);
    try testing.expectEqualStrings("Error: KUPCAD_MEMORY_LIMIT takes a size greater than zero, as 512MB or 8GB, got 'lots'\n", refused.text());
}

test "build_cmd: --timeout ends a script that runs past it, saying so" {
    // A CI job, or a host running scripts it didn't write, was held until its own limit
    var fx = try Fixture.init(test_support.PAST_ANY_TIME_LIMIT);
    defer fx.deinit();
    var stopped = try runBuild(&.{ fx.input, "-o", fx.output, "--timeout", "100ms", "--errors", "json" });
    defer stopped.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, stopped.outcome);
    try testing.expect(std.mem.find(u8, stopped.text(), "Time limit: the run took longer than 100 ms") != null);
    try testing.expectEqual(@as(usize, 1), try fx.entryCount()); // no model.stl

    // A build within it is left alone
    var quick = try Fixture.init("cube(1)\n");
    defer quick.deinit();
    var built = try runBuild(&.{ quick.input, "-o", quick.output, "--timeout", "1m" });
    defer built.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, built.outcome);
}

test "build_cmd: --timeout holds the export too, a failure past it saying so" {
    // The kernel computes this chain of booleans as it meshes the model: the build ran a
    // hundred times its limit and succeeded, then failed as "Canceled"
    var fx = try Fixture.init("m = cube(1)\n(1..10).each { |i| m = m + sphere(r: 1, segments: 32).translate(x: i * 0.5) }\nm\n");
    defer fx.deinit();
    var stopped = try runBuild(&.{ fx.input, "-o", fx.output, "--timeout", "5ms", "--errors", "json" });
    defer stopped.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, stopped.outcome);
    try testing.expect(std.mem.find(u8, stopped.text(), "\"message\":\"Time limit: the run took longer than 5 ms") != null);
    try testing.expect(!fx.outputExists());
}

test "build_cmd: KUPCAD_TIMEOUT stands in for --timeout, which wins over it" {
    var environ: std.process.Environ.Map = .init(testing.allocator);
    defer environ.deinit();
    try environ.put(time_flag.ENV, "100ms");
    var fx = try Fixture.init(test_support.PAST_ANY_TIME_LIMIT);
    defer fx.deinit();
    var held = try runBuildIn(&.{ fx.input, "-o", fx.output, "--errors", "json" }, &environ);
    defer held.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, held.outcome);
    try testing.expect(std.mem.find(u8, held.text(), "Time limit: the run took longer than 100 ms") != null);
    // The flag's over the variable's
    var flagged = try runBuildIn(&.{ fx.input, "-o", fx.output, "--errors", "json", "--timeout", "200ms" }, &environ);
    defer flagged.deinit();
    try testing.expect(std.mem.find(u8, flagged.text(), "Time limit: the run took longer than 200 ms") != null);
    // Empty counts as unset; a value that isn't a time is refused as the flag's is
    var quick = try Fixture.init("cube(1)\n");
    defer quick.deinit();
    try environ.put(time_flag.ENV, "");
    var unset = try runBuildIn(&.{ quick.input, "-o", quick.output }, &environ);
    defer unset.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, unset.outcome);
    try environ.put(time_flag.ENV, "soon");
    var refused = try runBuildIn(&.{ quick.input, "-o", quick.output }, &environ);
    defer refused.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, refused.outcome);
    try testing.expectEqualStrings("Error: KUPCAD_TIMEOUT takes a time greater than zero, as 500ms, 30s or 2m, got 'soon'\n", refused.text());
}

test "build_cmd: a project's settings that don't read are named, with where" {
    // It said `.kupcad.json near <script>:0:0: invalid JSON`: the script, with the file's place
    var fx = try Fixture.init("cube(1)\n");
    defer fx.deinit();
    try fx.tmp.dir.writeFile(testing.io, .{ .sub_path = ".kupcad.json", .data = "{ \"lint\": }" });
    var res = try runBuild(&.{ fx.input, "-o", fx.output });
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);
    const expected = try std.fmt.allocPrint(testing.allocator, "Error: {s}{c}.kupcad.json:1:11: invalid JSON\n", .{ fx.dir, std.fs.path.sep });
    defer testing.allocator.free(expected);
    try testing.expectEqualStrings(expected, res.text());
}

test "build_cmd: -o, --mtl and --bom make the folders they need" {
    // `-o out/model.stl` failed, FileNotFound, where `--split out` made its folder
    var fx = try Fixture.init("cube(1).material(color: \"#FF0000\")\n");
    defer fx.deinit();
    const output = try fx.path("out/deeper/model.obj");
    defer testing.allocator.free(output);
    const bom = try fx.path("lists/bom.json");
    defer testing.allocator.free(bom);
    var res = try runBuild(&.{ fx.input, "-o", output, "--mtl", "--bom", bom });
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, res.outcome);
    for ([_][]const u8{ "out/deeper/model.obj", "out/deeper/model.mtl", "lists/bom.json" }) |name| {
        try fx.tmp.dir.access(testing.io, name, .{});
    }
}

test "build_cmd: a file that can't be written is named, with why" {
    // The error alone reached the top: `Error: FileNotFound`, naming nothing
    var fx = try Fixture.init("cube(1)\n");
    defer fx.deinit();
    // A file where its folder would be
    try fx.tmp.dir.writeFile(testing.io, .{ .sub_path = "taken", .data = "" });
    const output = try fx.path("taken/model.stl");
    defer testing.allocator.free(output);
    const bom = try fx.path("taken/bom.json");
    defer testing.allocator.free(bom);
    const cases = [_]struct { args: []const []const u8, path: []const u8 }{
        .{ .args = &.{ fx.input, "-o", output }, .path = output },
        .{ .args = &.{ fx.input, "-o", fx.output, "--bom", bom }, .path = bom },
    };
    for (cases) |case| {
        var res = try runBuild(case.args);
        defer res.deinit();
        try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);
        const expected = try std.fmt.allocPrint(testing.allocator, "Error: Could not write '{s}': NotDir\n", .{case.path});
        defer testing.allocator.free(expected);
        try testing.expect(std.mem.endsWith(u8, res.text(), expected));
    }
}

test "build_cmd: --split makes the folders it needs, and names a place it can't write" {
    var fx = try Fixture.init("assemble(name: \"kit\", parts: [cube(1).named(\"a\"), cube(2).named(\"b\")])\n");
    defer fx.deinit();
    const nested = try fx.path("out/deeper/parts");
    defer testing.allocator.free(nested);
    var made = try runBuild(&.{ fx.input, "--split", nested });
    defer made.deinit();
    try testing.expectEqual(build_cmd.Outcome.success, made.outcome);
    for ([_][]const u8{ "out/deeper/parts/a.stl", "out/deeper/parts/b.stl" }) |name| {
        try fx.tmp.dir.access(testing.io, name, .{});
    }

    // A file where its folder would be
    try fx.tmp.dir.writeFile(testing.io, .{ .sub_path = "taken", .data = "" });
    const taken = try fx.path("taken");
    defer testing.allocator.free(taken);
    var res = try runBuild(&.{ fx.input, "--split", taken });
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);
    const expected = try std.fmt.allocPrint(testing.allocator, "Error: Could not write '{s}': NotDir\n", .{taken});
    defer testing.allocator.free(expected);
    try testing.expect(std.mem.endsWith(u8, res.text(), expected));
}

test "build_cmd: --errors json tells a host why, one JSON line last, for each kind of failure" {
    // The hosts read the words (`error(vm): RuntimeError: ...`), and a wording changed under them
    // `output_in_script`: `-o <script>/model.stl`, a folder that's a file
    const Case = struct { source: []const u8, args: []const []const u8 = &.{}, output_in_script: bool = false, project: ?[]const u8 = null, kind: []const u8, message: []const u8, line: ?i64 = null };
    const cases = [_]Case{
        .{ .source = "x = undefined_var + 10\n", .kind = "runtime", .message = "NameError: Undefined variable 'undefined_var'", .line = 1 },
        .{ .source = "cube(\n", .kind = "syntax", .message = "Invalid expression starting with ''", .line = 2 },
        .{ .source = "cube = 5\n", .kind = "compile", .message = "'cube' is a built-in and can't be assigned", .line = 1 },
        .{ .source = "cube(1) - cube(2)\n", .kind = "export", .message = "the model is empty, there is nothing to write to '" },
        .{ .source = "cube(1)\n", .output_in_script = true, .kind = "write", .message = "NotDir" },
        .{ .source = "cube(1)\n", .project = "{ \"lint\": }", .kind = "settings", .message = "invalid JSON", .line = 1 },
    };
    for (cases) |case| {
        errdefer std.debug.print("source: {s}\n", .{case.source});
        var fx = try Fixture.init(case.source);
        defer fx.deinit();
        if (case.project) |json| try fx.tmp.dir.writeFile(testing.io, .{ .sub_path = ".kupcad.json", .data = json });
        var args: std.ArrayList([]const u8) = .empty;
        defer args.deinit(testing.allocator);
        try args.appendSlice(testing.allocator, &.{ fx.input, "--errors", "json" });
        const in_script = try std.fmt.allocPrint(testing.allocator, "{s}/model.stl", .{fx.input});
        defer testing.allocator.free(in_script);
        try args.appendSlice(testing.allocator, if (case.output_in_script) &.{ "-o", in_script } else if (case.args.len > 0) case.args else &.{ "-o", fx.output });
        var res = try runBuild(args.items);
        defer res.deinit();
        try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);
        // The words first, as ever; the JSON the last line
        const text = std.mem.trimEnd(u8, res.text(), "\n");
        const last = text[(std.mem.lastIndexOfScalar(u8, text, '\n') orelse return error.TestExpectedWords) + 1 ..];
        try testing.expect(std.mem.startsWith(u8, text, "Error") or std.mem.startsWith(u8, text, "Build failed") or std.mem.indexOf(u8, text, ": E: ") != null);
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, last, .{});
        defer parsed.deinit();
        const failure = parsed.value.object.get("error").?.object;
        try testing.expectEqualStrings(case.kind, failure.get("kind").?.string);
        try testing.expect(std.mem.indexOf(u8, failure.get("message").?.string, case.message) != null);
        try testing.expect(failure.get("file").?.string.len > 0);
        if (case.line) |line| try testing.expectEqual(line, failure.get("line").?.integer);
    }
    // Without it, the words alone
    var fx = try Fixture.init("x = undefined_var\n");
    defer fx.deinit();
    var res = try fx.build();
    defer res.deinit();
    try testing.expect(std.mem.indexOf(u8, res.text(), "{\"error\"") == null);
    var refused = try runBuild(&.{ fx.input, "--errors", "yaml" });
    defer refused.deinit();
    try testing.expectEqualStrings("Error: --errors takes text or json, got 'yaml'\n", refused.text());
}

test "build_cmd: --errors json tells a host of a script in a folder that can't be opened" {
    // `build missing.kup` told it, `build ../missing/x.kup` didn't
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const cwd = try std.process.currentPathAlloc(testing.io, testing.allocator);
    defer testing.allocator.free(cwd);
    // Outside the current directory, in a folder that isn't there
    const missing = try std.fs.path.join(testing.allocator, &.{ std.fs.path.dirname(cwd).?, &tmp.sub_path, "x.kup" });
    defer testing.allocator.free(missing);
    var res = try runBuild(&.{ missing, "-o", "x.stl", "--errors", "json" });
    defer res.deinit();
    try testing.expectEqual(build_cmd.Outcome.failure, res.outcome);
    const text = std.mem.trimEnd(u8, res.text(), "\n");
    const last = text[(std.mem.lastIndexOfScalar(u8, text, '\n') orelse return error.TestExpectedWords) + 1 ..];
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, last, .{});
    defer parsed.deinit();
    const failure = parsed.value.object.get("error").?.object;
    try testing.expectEqualStrings("read", failure.get("kind").?.string);
    try testing.expectEqualStrings(missing, failure.get("file").?.string);
}

test "build_cmd: --memory-limit takes a size greater than zero" {
    for ([_][]const u8{ "0", "8G", "-1GB", "lots" }) |size| {
        errdefer std.debug.print("size '{s}'\n", .{size});
        var result = try runBuild(&.{ "model.kup", "--memory-limit", size });
        defer result.deinit();
        try testing.expectEqual(build_cmd.Outcome.failure, result.outcome);
        const message = try testing.allocator.print("Error: --memory-limit takes a size greater than zero, as 512MB or 8GB, got '{s}'\n", .{size});
        defer testing.allocator.free(message);
        try testing.expectEqualStrings(message, result.text());
    }
}

test "build_cmd: --timeout takes a time greater than zero" {
    for ([_][]const u8{ "0", "1.5s", "-1s", "1d", "soon" }) |time| {
        errdefer std.debug.print("time '{s}'\n", .{time});
        var result = try runBuild(&.{ "model.kup", "--timeout", time });
        defer result.deinit();
        try testing.expectEqual(build_cmd.Outcome.failure, result.outcome);
        const message = try testing.allocator.print("Error: --timeout takes a time greater than zero, as 500ms, 30s or 2m, got '{s}'\n", .{time});
        defer testing.allocator.free(message);
        try testing.expectEqualStrings(message, result.text());
    }
}

test "build_cmd: every option's description starts in the same column of the help" {
    // The format's line ran its option and its description together: "<name>stl, glb"
    const description_column = "  -o, --output <file>       ".len;
    var lines = std.mem.splitScalar(u8, build_cmd.USAGE, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, std.mem.trimStart(u8, line, " "), "-")) continue;
        errdefer std.debug.print("line: {s}\n", .{line});
        try testing.expect(line.len > description_column);
        try testing.expectEqual(' ', line[description_column - 1]);
        try testing.expect(line[description_column] != ' ');
    }
}
