const std = @import("std");
const testing = std.testing;
const Document = @import("../../frontend/document.zig").Document;
const extractor = @import("extractor.zig");

test "Extractor: Parses Presentation Data and Param Config into Schema" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const source =
        \\# @title Heavy Duty Bracket
        \\# @description A parametric L-bracket optimized for 3D printing.
        \\# @author Leo
        \\
        \\param(:width, default: -150.5, validate: { min: -200, max: 200 })
        \\param(:verbose, default: true)
    ;

    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();

    const schema = try extractor.extractSchema(arena.allocator(), &doc);

    // Verify Presentation Meta
    try testing.expectEqualStrings("Heavy Duty Bracket", schema.meta.title.?);
    try testing.expectEqualStrings("A parametric L-bracket optimized for 3D printing.", schema.meta.description.?);
    try testing.expectEqualStrings("Leo", schema.meta.author.?);

    // Verify Parameters array
    try testing.expectEqual(@as(usize, 2), schema.parameters.len);

    const p1 = schema.parameters[0];
    try testing.expectEqualStrings("width", p1.name);
    try testing.expectEqual(.number, p1.rule.kind);
    try testing.expectEqual(@as(f64, -150.5), p1.default_value.number);
    try testing.expectEqual(@as(f64, -200.0), p1.rule.min.?);
    try testing.expectEqual(@as(f64, 200.0), p1.rule.max.?);

    const p2 = schema.parameters[1];
    try testing.expectEqualStrings("verbose", p2.name);
    try testing.expectEqual(.boolean, p2.rule.kind);
    try testing.expectEqual(true, p2.default_value.boolean);
}

test "Extractor: the header is the tagged comments above the first statement, continued, by exact tag" {
    // The source was read again line by line: a continuation was dropped, a `# @title`
    // anywhere counted (the last one), and `# @titles` was a title.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source =
        \\# @title Mounting plate
        \\#   for M3 bolts
        \\# @description Four holes,
        \\#   one in each corner.
        \\# @titles Not a title
        \\def helper
        \\  # @author Not the script's author
        \\  1
        \\end
        \\notes = "
        \\# @author Not an author either
        \\"
        \\# @title A second title
        \\cube(1)
    ;
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    try testing.expectEqual(@as(usize, 0), doc.diagnostics.len);
    const schema = try extractor.extractSchema(arena.allocator(), &doc);
    // Joined by newlines, as YARD keeps them: the panel shows a space
    try testing.expectEqualStrings("Mounting plate\nfor M3 bolts", schema.meta.title.?);
    try testing.expectEqualStrings("Four holes,\none in each corner.", schema.meta.description.?);
    try testing.expectEqual(@as(?[]const u8, null), schema.meta.author);
}

test "Extractor: a tag below the first statement is a comment, not the header's" {
    // `# @...` lines were statements, read wherever they were at the top level; now they are
    // comments, and the header is what the file starts with.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source =
        \\#@title Plate
        \\# second line
        \\width = 10
        \\# @author Not the header
    ;
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    const schema = try extractor.extractSchema(arena.allocator(), &doc);
    try testing.expectEqualStrings("Plate", schema.meta.title.?);
    try testing.expectEqual(@as(?[]const u8, null), schema.meta.author);
}

test "Extractor: Parses Param within Assignments" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const source =
        \\standoff_dist = param(:standoff_dist, default: 20.0, validate: { min: 15.0, max: 35.0 })
        \\standoff_dia  = param(:standoff_dia, default: 5.0)
    ;

    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();

    const schema = try extractor.extractSchema(arena.allocator(), &doc);

    try testing.expectEqual(@as(usize, 2), schema.parameters.len);
    try testing.expectEqualStrings("standoff_dist", schema.parameters[0].name);
    try testing.expectEqual(@as(f64, 20.0), schema.parameters[0].default_value.number);
    try testing.expectEqualStrings("standoff_dia", schema.parameters[1].name);
}

test "Extractor: the schema is what param accepts, choices included, as JSON" {
    // `validate: { in: }` was dropped, and the schema had `ui` and `validate.step`, which
    // param refuses as unknown keywords: the JSON described scripts that can't run.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source =
        \\width = param(:width, default: 20.0, validate: { min: 10.0, max: 100.0 })
        \\material = param(:material, default: "PLA", validate: { in: ["PLA", "PETG", "ABS"] })
        \\mount = param(:mount, default: :screw, validate: { in: [:screw, :clip] })
        \\holes = param(:holes, default: 4, validate: { in: [2, 4, -6] })
        \\size = param(:size, default: 1, validate: { in: [1, width] })
    ;
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    const schema = try extractor.extractSchema(arena.allocator(), &doc);

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try out.writer.print("{f}", .{std.json.fmt(schema, .{})});
    // A choice list with something computed in it can't be known before the script runs,
    // so it is left out rather than shown short.
    try testing.expectEqualStrings(
        \\{"meta":{"title":null,"description":null,"author":null},"parameters":[
    ++
        \\{"name":"width","type":"number","min":10,"max":100,"in":null,"items":null,"tuple":null,"fields":null,"min_items":null,"max_items":null,"title":null,"unit":null,"step":null,"default_value":20,"group":null,"description":null},
    ++
        \\{"name":"material","type":"string","min":null,"max":null,"in":["PLA","PETG","ABS"],"items":null,"tuple":null,"fields":null,"min_items":null,"max_items":null,"title":null,"unit":null,"step":null,"default_value":"PLA","group":null,"description":null},
    ++
        \\{"name":"mount","type":"string","min":null,"max":null,"in":["screw","clip"],"items":null,"tuple":null,"fields":null,"min_items":null,"max_items":null,"title":null,"unit":null,"step":null,"default_value":"screw","group":null,"description":null},
    ++
        \\{"name":"holes","type":"number","min":null,"max":null,"in":[2,4,-6],"items":null,"tuple":null,"fields":null,"min_items":null,"max_items":null,"title":null,"unit":null,"step":null,"default_value":4,"group":null,"description":null},
    ++
        \\{"name":"size","type":"number","min":null,"max":null,"in":null,"items":null,"tuple":null,"fields":null,"min_items":null,"max_items":null,"title":null,"unit":null,"step":null,"default_value":1,"group":null,"description":null}],"functions":[]}
    , out.written());
}

test "Extractor: step, unit, group, title and description, for a host's controls, from literals only" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source =
        \\u = "in"
        \\width = param(:width, default: 20, step: 0.5, unit: "mm", group: "Size", title: "Width", description: "Across the plate")
        \\label = param(:label, default: "A", group: :Text)
        \\depth = param(:depth, default: 5, unit: u, title: "Depth #{u}")
    ;
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    const schema = try extractor.extractSchema(arena.allocator(), &doc);
    const width = schema.parameters[0];
    try testing.expectEqual(@as(f64, 0.5), width.rule.step.?);
    try testing.expectEqualStrings("mm", width.rule.unit.?);
    try testing.expectEqualStrings("Size", width.group.?);
    try testing.expectEqualStrings("Width", width.rule.title.?);
    try testing.expectEqualStrings("Across the plate", width.description.?);
    try testing.expectEqualStrings("Text", schema.parameters[1].group.?);
    try testing.expect(schema.parameters[1].rule.step == null);
    // Without them a host shows the name
    try testing.expect(schema.parameters[1].rule.title == null and schema.parameters[1].description == null);
    // A variable's value, or a string built from one, is the run's to know
    try testing.expect(schema.parameters[2].rule.unit == null);
    try testing.expect(schema.parameters[2].rule.title == null);
}

test "Extractor: a parameter's type is type:'s, else its default's, else its choices', else a String's" {
    // One without a literal default was a number, whatever the run would make it
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source =
        \\key = param(:key, title: "Key")
        \\none = param(:none, default: nil)
        \\count = param(:count, type: :number)
        \\size = param(:size, type: :symbol, validate: { in: [:m3, :m4] })
        \\pick = param(:pick, validate: { in: [:m3, :m4] })
        \\vec = param(:vec, default: [10, -20, 30], unit: "mm")
        \\pts = param(:pts, default: [[0, 0], [10, 0]])
        \\list = param(:list, type: :array)
        \\made = param(:made, default: [1, made_up])
        \\computed = param(:computed, default: 2 * 3)
    ;
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    const schema = try extractor.extractSchema(arena.allocator(), &doc);

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    for (schema.parameters) |spec| {
        try out.writer.print("{s} {s} {f}\n", .{ spec.name, spec.rule.kind.schemaName(), std.json.fmt(spec.default_value, .{}) });
    }
    // An Array with something computed in it, as any default the run computes, is taken
    // for a number's
    try testing.expectEqualStrings(
        \\key string null
        \\none string null
        \\count number null
        \\size string null
        \\pick string null
        \\vec array [10,-20,30]
        \\pts array [[0,0],[10,0]]
        \\list array null
        \\made number null
        \\computed number null
        \\
    , out.written());
}

test "Extractor: a declaration the run refuses is listed with what its type and default give" {
    // Its default breaks its own rules, then the rules themselves are wrong: the schema
    // still lists each, so a host shows a control the run will say why it refuses
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source =
        \\a = param(:a, default: 5, validate: { min: 10 })
        \\b = param(:b, default: [1], validate: { colour: 1 })
        \\c = param(:c, type: :vector)
    ;
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    const schema = try extractor.extractSchema(arena.allocator(), &doc);
    try testing.expectEqual(.number, schema.parameters[0].rule.kind);
    try testing.expect(schema.parameters[0].rule.min == null);
    try testing.expectEqual(.array, schema.parameters[1].rule.kind);
    try testing.expectEqual(.number, schema.parameters[1].rule.items.?.kind);
    try testing.expectEqual(.string, schema.parameters[2].rule.kind);
}

test "Extractor: lists, tuples and Maps, as their rules and their defaults say" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source =
        \\pts = param(:pts, default: [[0, 0], [10, 0]], validate: { max_items: 8, items: { tuple: [{ type: :number, title: "X" }, { type: :number, title: "Y", max: w }] } }, unit: "mm")
        \\cuts = param(:cuts, default: [{ type: "slot", depth: 5 }])
    ;
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    const schema = try extractor.extractSchema(arena.allocator(), &doc);

    const pts = schema.parameters[0].rule;
    try testing.expectEqual(@as(usize, 8), pts.max_items.?);
    const point = pts.items.?.tuple.?;
    try testing.expectEqualStrings("X", point[0].title.?);
    // A rule the run computes is left out, the rest kept; the parameter's unit is each number's
    try testing.expect(point[1].max == null);
    try testing.expectEqualStrings("Y", point[1].title.?);
    try testing.expectEqualStrings("mm", point[1].unit.?);

    const cut = schema.parameters[1].rule.items.?.fields.?;
    try testing.expectEqualStrings("type", cut[0].name);
    try testing.expectEqual(.string, cut[0].rule.kind);
    try testing.expectEqualStrings("depth", cut[1].name);
    try testing.expectEqual(.number, cut[1].rule.kind);
}

test "Extractor: a def's @doc block above it, its params, return and example, and its signature" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source =
        \\# @title Bolts
        \\
        \\# A plain comment documents nothing
        \\def helper
        \\  1
        \\end
        \\
        \\# @doc A bolt along -z, its head on z = 0.
        \\#   Threads are cosmetic unless asked for.
        \\# @param len The length under the head
        \\# @param thread [Boolean, nil] Whether to cut a thread
        \\# @return [Solid] The bolt
        \\# @example
        \\#   bolt(10)
        \\#   bolt(10, thread: true)
        \\def bolt(len, thread: false, *rest, **opts, &blk)
        \\  cylinder(r: 3, h: len)
        \\end
        \\
        \\# @doc Not this one: a blank line parts it from the def
        \\
        \\def apart
        \\end
        \\
        \\class Nut
        \\  # @doc A method's is read too, under its class
        \\  def solid
        \\  end
        \\end
    ;
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    const schema = try extractor.extractSchema(arena.allocator(), &doc);

    try testing.expectEqual(@as(usize, 2), schema.functions.len);
    try testing.expectEqualStrings("Nut#solid", schema.functions[1].name);
    const bolt = schema.functions[0];
    try testing.expectEqualStrings("bolt", bolt.name);
    try testing.expectEqual(@as(u32, 16), bolt.line);
    try testing.expectEqualStrings("bolt(len, thread: …, *rest, **opts, &blk)", bolt.signature);
    try testing.expectEqualStrings("A bolt along -z, its head on z = 0.\nThreads are cosmetic unless asked for.", bolt.doc.?);
    try testing.expectEqual(@as(usize, 2), bolt.params.len);
    try testing.expectEqualStrings("len", bolt.params[0].name);
    try testing.expectEqualStrings("The length under the head", bolt.params[0].description);
    try testing.expectEqualStrings("thread", bolt.params[1].name);
    try testing.expectEqualStrings("bolt(10)\nbolt(10, thread: true)", bolt.example.?);

    // The JSON `kupcad doc` prints carries them
    const json = try std.fmt.allocPrint(arena.allocator(), "{f}", .{std.json.fmt(schema, .{})});
    try testing.expect(std.mem.find(u8, json, "\"functions\":[{\"name\":\"bolt\",\"line\":16,") != null);
    try testing.expect(std.mem.find(u8, json,
        \\"params":[{"name":"len","types":[],"description":"The length under the head"},{"name":"thread","types":["Boolean","nil"],"description":"Whether to cut a thread"}],"returns":{"types":["Solid"],"description":"The bolt"},
    ) != null);
}

test "Extractor: a class's or module's documented methods are listed under their owner" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source =
        \\class Nut
        \\  # @doc The nut's body.
        \\  # @param size The size
        \\  def solid(size)
        \\    cube(1)
        \\  end
        \\
        \\  # @doc Every size.
        \\  def self.sizes
        \\    [1]
        \\  end
        \\
        \\  def plain
        \\  end
        \\end
        \\module Helpers
        \\  # @return A Number
        \\  def twice(x) = x * 2
        \\end
    ;
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    const functions = try extractor.functionDocs(arena.allocator(), &doc);
    try testing.expectEqual(@as(usize, 3), functions.len);
    try testing.expectEqualStrings("Nut#solid", functions[0].name);
    try testing.expectEqualStrings("Nut#solid(size)", functions[0].signature);
    try testing.expectEqual(@as(u32, 4), functions[0].line);
    try testing.expectEqualStrings("Nut.sizes", functions[1].name);
    try testing.expectEqualStrings("Helpers#twice", functions[2].name);
    try testing.expectEqualStrings("Helpers#twice(x)", functions[2].signature);
}

test "Extractor: a def with one tag alone is documented, a file without any has no functions" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var doc = try Document.parse(testing.allocator, "# @return The count\ndef count\n  1\nend\ndef plain\nend\n");
    defer doc.deinit();
    const functions = try extractor.functionDocs(arena.allocator(), &doc);
    try testing.expectEqual(@as(usize, 1), functions.len);
    try testing.expectEqualStrings("count()", functions[0].signature);
    try testing.expectEqual(@as(?[]const u8, null), functions[0].doc);
    try testing.expectEqualStrings("The count", functions[0].returns.?.description);
    try testing.expectEqual(@as(usize, 0), functions[0].returns.?.types.len);

    var bare = try Document.parse(testing.allocator, "def plain\nend\nplain\n");
    defer bare.deinit();
    try testing.expectEqual(@as(usize, 0), (try extractor.functionDocs(arena.allocator(), &bare)).len);
}
