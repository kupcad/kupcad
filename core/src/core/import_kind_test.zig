//! What an import reads (import_kind.zig): by its `with { type: }`, else by its path's
//! extension; and what the parser says of a `with { }` or a file import it can't take.

const std = @import("std");
const testing = std.testing;
const import_kind = @import("import_kind.zig");
const Kind = import_kind.Kind;
const Document = @import("../frontend/document.zig").Document;
const support = @import("../test_support.zig");

/// A tetrahedron of corners (0, 0, 0), (10, 0, 0), (0, 10, 0), (0, 0, 10), its faces out.
const ASCII_STL = "solid part\n" ++ facet("0 0 0", "0 10 0", "10 0 0") ++ facet("0 0 0", "10 0 0", "0 0 10") ++
    facet("0 0 0", "0 0 10", "0 10 0") ++ facet("10 0 0", "0 10 0", "0 0 10") ++ "endsolid part\n";

fn facet(comptime a: []const u8, comptime b: []const u8, comptime c: []const u8) []const u8 {
    return "facet normal 0 0 0\nouter loop\nvertex " ++ a ++ "\nvertex " ++ b ++ "\nvertex " ++ c ++ "\nendloop\nendfacet\n";
}

test "import kind: a path's extension, in any case, makes it a file's; any other is a module" {
    const cases = [_]struct { []const u8, Kind }{
        .{ "./logo.stl", .stl },
        .{ "./LOGO.STL", .stl },
        .{ "assets/bearing.Step", .step },
        .{ "assets/bearing.stp", .step },
        .{ "./machine.json", .json },
        .{ "./fonts/Inter-Bold.ttf", .font },
        .{ "Brand.OTF", .font },
        .{ "./plate.dxf", .dxf },
        .{ "cuts/PLATE.DXF", .dxf },
        .{ "./logo.svg", .svg },
        .{ "./hardware.kup", .module },
        .{ "hardware", .module },
        .{ "./data.json.kup", .module },
    };
    for (cases) |case| {
        errdefer std.debug.print("path: {s}\n", .{case[0]});
        try testing.expectEqual(case[1], import_kind.ofPath(case[0]));
    }
}

test "import kind: each type name is its kind's, and the error lists them all" {
    for (std.enums.values(Kind)) |kind| try testing.expectEqual(kind, Kind.fromTypeName(kind.typeName()).?);
    try testing.expect(Kind.fromTypeName("yaml") == null);
    try testing.expect(Kind.fromTypeName("JSON") == null);
    try testing.expectEqualStrings("\"kup\", \"stl\", \"obj\", \"3mf\", \"step\", \"json\", \"font\", \"dxf\" or \"svg\"", import_kind.TYPE_NAMES);
}

/// The kind the first import of `source` reads, which must parse without errors.
fn kindOf(source: []const u8) !Kind {
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    try testing.expectEqual(@as(usize, 0), doc.diagnostics.len);
    for (doc.tree.nodes.items) |*node| {
        if (node.tag == .import_stmt) return import_kind.ofImport(&doc.tree, doc.tree.importStmt(node));
    }
    return error.NoImport;
}

test "import kind: `with { type: }` names what an import reads, over its extension" {
    const cases = [_]struct { []const u8, Kind }{
        .{ "import m from \"./machine.dat\" with { type: \"json\" }", .json },
        .{ "import m from \"./machine.dat\" with { type: :json }", .json },
        .{ "import m from \"./machine.dat\" with { \"type\" => \"json\" }", .json },
        .{ "import part from \"./scan.bin\" with { type: \"stl\" }", .stl },
        .{ "import { x } from \"./lib.json\" with { type: \"kup\" }", .module },
        // An empty `with { }` says nothing: the extension decides
        .{ "import part from \"./logo.stl\" with {}", .stl },
        .{ "import m from \"./machine.json\"\n  with { type: \"json\" }", .json },
    };
    for (cases) |case| {
        errdefer std.debug.print("source: {s}\n", .{case[0]});
        try testing.expectEqual(case[1], try kindOf(case[0]));
    }
}

test "import kind: a `with { }` it can't take, or a file import naming several variables, is a syntax error" {
    const cases = [_]struct { source: []const u8, message: []const u8 }{
        .{ .source = "import m from \"./m.json\" with { version: 2 }", .message = "An import's `with { }` takes `type`, `repair` or `layers`, not `version`" },
        .{ .source = "import m from \"./m.json\" with { **opts }", .message = "An import's `with { }` takes `type`, `repair` or `layers`" },
        .{ .source = "import m from \"./m.dat\" with { type: \"json\", type: :stl }", .message = "An import's `type` is given twice" },
        .{ .source = "import m from \"./m.dat\" with { type: kind }", .message = "An import's `type` is a string or a symbol, as in `type: \"json\"`" },
        .{ .source = "import m from \"./m.yml\" with { type: \"yaml\" }", .message = "An import's `type` is \"kup\", \"stl\", \"obj\", \"3mf\", \"step\", \"json\", \"font\", \"dxf\" or \"svg\", not \"yaml\"" },
        .{ .source = "export { a } from \"./a.kup\" with { version: 2 }", .message = "An import's `with { }` takes `type`, `repair` or `layers`, not `version`" },
        // An option is for the files whose built-in takes it, and is written out
        .{ .source = "import p from \"./plate.dxf\" with { repair: false }", .message = "An import's `repair` is for meshes (stl, obj, 3mf), not a file of type \"dxf\"" },
        .{ .source = "import p from \"./scan.stl\" with { layers: \"cut\" }", .message = "An import's `layers` is for DXF drawings, not a file of type \"stl\"" },
        .{ .source = "import p from \"./logo.svg\" with { layers: \"cut\" }", .message = "An import's `layers` is for DXF drawings, not a file of type \"svg\"" },
        .{ .source = "import p from \"./scan.bin\" with { type: \"json\", repair: false }", .message = "An import's `repair` is for meshes (stl, obj, 3mf), not a file of type \"json\"" },
        .{ .source = "import p from \"./scan.stl\" with { repair: \"no\" }", .message = "An import's `repair` takes a literal, as in `repair: false`: the file is read before the script runs" },
        .{ .source = "import p from \"./scan.stl\" with { repair: fix }", .message = "An import's `repair` takes a literal, as in `repair: false`: the file is read before the script runs" },
        .{ .source = "import p from \"./plate.dxf\" with { layers: [] }", .message = "An import's `layers` takes a literal, as in `layers: \"cut\"` or `layers: [\"cut\", \"engrave\"]`: the file is read before the script runs" },
        .{ .source = "import p from \"./plate.dxf\" with { layers: [\"cut\", name] }", .message = "An import's `layers` takes a literal, as in `layers: \"cut\"` or `layers: [\"cut\", \"engrave\"]`: the file is read before the script runs" },
        .{ .source = "import p from \"./plate.dxf\" with { layers: \"#{name}\" }", .message = "An import's `layers` takes a literal, as in `layers: \"cut\"` or `layers: [\"cut\", \"engrave\"]`: the file is read before the script runs" },
        .{ .source = "import p from \"./scan.stl\" with { repair: false, repair: true }", .message = "An import's `repair` is given twice" },
        // A mesh has no names in it for braces to take
        .{ .source = "import { teeth } from \"./gear.stl\"", .message = "A file of type \"stl\" gives one value, with no names in it: name it without braces, as in `import part from \"./part.stl\"`" },
        .{ .source = "export { bearing } from \"./608.step\"", .message = "A file of type \"step\" gives one value, with no names in it: name it without braces, as in `import part from \"./part.step\"`" },
        .{ .source = "import { a } from \"./scan.bin\" with { type: \"stl\" }", .message = "A file of type \"stl\" gives one value, with no names in it: name it without braces, as in `import part from \"./part.stl\"`" },
        // Nor a font; its example is a font's file, though its type is "font"
        .{ .source = "import { bold } from \"./Inter.otf\"", .message = "A file of type \"font\" gives one value, with no names in it: name it without braces, as in `import part from \"./part.ttf\"`" },
        .{ .source = "import a, b from \"./m.dat\" with { type: \"stl\" }", .message = "A file (type \"stl\") gives one value; name one variable for it" },
        .{ .source = "export a, b from \"./m.json\"", .message = "A file (type \"json\") gives one value; name one variable for it" },
    };
    for (cases) |case| {
        errdefer std.debug.print("source: {s}\n", .{case.source});
        var doc = try Document.parse(testing.allocator, case.source);
        defer doc.deinit();
        try testing.expectEqual(@as(usize, 1), doc.diagnostics.len);
        try testing.expectEqualStrings(case.message, doc.diagnostics[0].message);
    }
}

test "import kind: a run reads the file as its type says, whatever the file is called" {
    const files = [_]support.ScriptFile{
        .{ .path = "machine.dat", .data = "{\"teeth\": 12}" },
        .{ .path = "MACHINE.JSON", .data = "{\"teeth\": 20}" },
        .{ .path = "scan.bin", .data = ASCII_STL },
        .{ .path = "lib.json", .data = "x = 5\nexport x\n" },
    };
    try support.expectScripts(&.{
        .{ .src = "import m from \"./machine.dat\" with { type: \"json\" }\nr = m[:teeth]", .expected = .{ .num = 12 }, .files = &files },
        .{ .src = "import m from \"./MACHINE.JSON\"\nr = m[:teeth]", .expected = .{ .num = 20 }, .files = &files },
        .{ .src = "import part from \"./scan.bin\" with { type: :stl }\nr = part.class == Solid", .expected = .{ .boolean = true }, .files = &files },
        .{ .src = "import { x } from \"./lib.json\" with { type: \"kup\" }\nr = x", .expected = .{ .num = 5 }, .files = &files },
    });
}

/// A square 10 on a side on the layer "cut" and a 5 by 5 one on "engrave", as LWPOLYLINEs.
const TWO_LAYER_DXF = "0\nSECTION\n2\nENTITIES\n" ++
    "0\nLWPOLYLINE\n8\ncut\n90\n4\n70\n1\n10\n0\n20\n0\n10\n10\n20\n0\n10\n10\n20\n10\n10\n0\n20\n10\n" ++
    "0\nLWPOLYLINE\n8\nengrave\n90\n4\n70\n1\n10\n20\n20\n0\n10\n25\n20\n0\n10\n25\n20\n5\n10\n20\n20\n5\n" ++
    "0\nENDSEC\n0\nEOF\n";

test "import kind: `with { repair: }` and `with { layers: }` pass to the built-in as its keywords" {
    const files = [_]support.ScriptFile{
        .{ .path = "plate.dxf", .data = TWO_LAYER_DXF },
        .{ .path = "plate.cut", .data = TWO_LAYER_DXF },
        .{ .path = "tetra.stl", .data = ASCII_STL },
    };
    try support.expectScripts(&.{
        // Every layer without `layers`; one, or several, with it
        .{ .src = "import p from \"./plate.dxf\"\nr = p.area", .expected = .{ .num = 125 }, .files = &files },
        .{ .src = "import p from \"./plate.dxf\" with { layers: \"cut\" }\nr = p.area", .expected = .{ .num = 100 }, .files = &files },
        .{ .src = "import p from \"./plate.dxf\" with { layers: [\"engrave\"] }\nr = p.area", .expected = .{ .num = 25 }, .files = &files },
        .{ .src = "import p from \"./plate.cut\" with { type: :dxf, layers: [\"cut\", \"engrave\"] }\nr = p.area", .expected = .{ .num = 125 }, .files = &files },
        // The same as the call it stands for
        .{ .src = "import p from \"./plate.dxf\" with { layers: \"cut\" }\nr = p.area == import_dxf(\"plate.dxf\", layers: \"cut\").area", .expected = .{ .boolean = true }, .files = &files },
        // A closed mesh reads either way (an open one: mesh_import_test.zig)
        .{ .src = "import t from \"./tetra.stl\" with { repair: false }\nr = t.class == Solid", .expected = .{ .boolean = true }, .files = &files },
    });
}
