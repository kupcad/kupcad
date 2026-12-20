const std = @import("std");
const testing = std.testing;
const linter_mod = @import("../linter.zig");
const PreferImportRule = @import("prefer_import.zig").PreferImportRule;
const lint_testing = @import("../testing.zig");

fn runRule(allocator: std.mem.Allocator, source: []const u8) !linter_mod.Linter {
    return lint_testing.lint(allocator, source, lint_testing.only(PreferImportRule.id));
}

test "Linter Rule: PreferImportRule flags a file with a fixed name read at the top of the script" {
    const cases = [_]struct { src: []const u8, message: []const u8 }{
        .{ .src = "scan = import_stl(\"scan.stl\")", .message = "import_stl(\"scan.stl\") reads a file named in the script: an import declares it, as `import scan from \"./scan.stl\"`, so the tools know of it before the script runs (an import's path is from this file, the call's from the project's folder)" },
        .{ .src = "import_step(\"parts/Bearing 608.step\").translate(z: 4)", .message = "import_step(\"parts/Bearing 608.step\") reads a file named in the script: an import declares it, as `import bearing_608 from \"./parts/Bearing 608.step\"`, so the tools know of it before the script runs (an import's path is from this file, the call's from the project's folder)" },
        .{ .src = "m = import_json(\"machine.json\")", .message = "import_json(\"machine.json\") reads a file named in the script: an import declares it, as `import machine from \"./machine.json\"`, so the tools know of it before the script runs (an import's path is from this file, the call's from the project's folder)" },
        // The keywords `with { }` takes, written out
        .{ .src = "p = import_dxf(\"plate.dxf\", layers: \"cut\")", .message = "import_dxf(\"plate.dxf\") reads a file named in the script: an import declares it, as `import plate from \"./plate.dxf\" with { ... }`, so the tools know of it before the script runs (an import's path is from this file, the call's from the project's folder)" },
        .{ .src = "b = import_3mf(\"3d/box.3mf\", repair: false)", .message = "import_3mf(\"3d/box.3mf\") reads a file named in the script: an import declares it, as `import box from \"./3d/box.3mf\" with { ... }`, so the tools know of it before the script runs (an import's path is from this file, the call's from the project's folder)" },
    };
    for (cases) |case| {
        errdefer std.debug.print("source: {s}\n", .{case.src});
        var engine = try runRule(testing.allocator, case.src);
        defer engine.deinit();
        try testing.expectEqual(@as(usize, 1), engine.diagnostics.items.len);
        try testing.expectEqualStrings(case.message, engine.diagnostics.items[0].message);
    }
}

test "Linter Rule: PreferImportRule leaves a read decided as the script runs alone" {
    const sources = [_][]const u8{
        // A path computed, or from a variable
        "n = 3\nimport_stl(\"part_#{n}.stl\")",
        "name = \"scan.stl\"\nimport_stl(name)",
        // Inside a method, a block, a branch or a loop
        "def load = import_stl(\"scan.stl\")",
        "[1, 2].map { |i| import_stl(\"scan.stl\") }",
        "if true\n  import_stl(\"scan.stl\")\nend",
        "f = -> { import_obj(\"a.obj\") }",
        // Keywords an import can't give: from the run's settings, or changing what it binds
        "import_dxf(\"plate.dxf\", tolerance: 0.1)",
        "import_svg(\"logo.svg\", paths: true)",
        "import_stl(\"scan.stl\", repair: fix)",
        "import_dxf(\"plate.dxf\", layers: [\"cut\", name])",
        // A keyword for another kind of file, keys, a splat: the call says more than an import can
        "import_dxf(\"plate.dxf\", repair: false)",
        "import_json(\"machine.json\", [:teeth])",
        "args = [\"scan.stl\"]\nimport_stl(*args)",
        // Not the built-ins
        "loader.import_stl(\"scan.stl\")",
        "import_stl(\"\")",
        "import scan from \"./scan.stl\"",
    };
    for (sources) |src| {
        errdefer std.debug.print("source: {s}\n", .{src});
        var engine = try runRule(testing.allocator, src);
        defer engine.deinit();
        try testing.expectEqual(@as(usize, 0), engine.diagnostics.items.len);
    }
}
