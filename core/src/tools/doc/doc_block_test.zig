const std = @import("std");
const testing = std.testing;
const doc_block = @import("doc_block.zig");

test "Doc block: the types in brackets after a name are its types, anything else its text" {
    const cases = [_]struct { text: []const u8, types: []const []const u8, description: []const u8 }{
        .{ .text = "x The width", .types = &.{}, .description = "The width" },
        .{ .text = "x", .types = &.{}, .description = "" },
        .{ .text = "x [Number] The width", .types = &.{"Number"}, .description = "The width" },
        .{ .text = "x [Number]", .types = &.{"Number"}, .description = "" },
        .{ .text = "x\n[Number]\nThe width", .types = &.{"Number"}, .description = "The width" },
        .{ .text = "x [ String ,nil ] The code", .types = &.{ "String", "nil" }, .description = "The code" },
        .{ .text = "x [Array<Array<Number>>] Points", .types = &.{"Array<Array<Number>>"}, .description = "Points" },
        .{ .text = "x [Fasteners::Bolt] One", .types = &.{"Fasteners::Bolt"}, .description = "One" },
        // Brackets further on are text, and so are ones that hold no types
        .{ .text = "x The corner, [x, y]", .types = &.{}, .description = "The corner, [x, y]" },
        .{ .text = "x [number] The width", .types = &.{}, .description = "[number] The width" },
        .{ .text = "x [String or nil] The code", .types = &.{}, .description = "[String or nil] The code" },
        .{ .text = "x [Number, ] The width", .types = &.{}, .description = "[Number, ] The width" },
        .{ .text = "x [] The width", .types = &.{}, .description = "[] The width" },
        .{ .text = "x [Array<>] Points", .types = &.{}, .description = "[Array<>] Points" },
        .{ .text = "x [Array<Number] Points", .types = &.{}, .description = "[Array<Number] Points" },
        .{ .text = "x [A::] One", .types = &.{}, .description = "[A::] One" },
        .{ .text = "x [Number The width", .types = &.{}, .description = "[Number The width" },
    };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for (cases) |case| {
        errdefer std.debug.print("in: {s}\n", .{case.text});
        const param: doc_block.Param = try .of(arena.allocator(), case.text);
        try testing.expectEqualStrings("x", param.name);
        try testing.expectEqualStrings(case.description, param.description);
        try testing.expectEqual(case.types.len, param.types.len);
        for (case.types, param.types) |want, got| try testing.expectEqualStrings(want, got);
    }
}

test "Doc block: a type's class and what it lists" {
    try testing.expectEqualStrings("Array", doc_block.classOf("Array<Solid>"));
    try testing.expectEqualStrings("NilClass", doc_block.classOf("nil"));
    try testing.expectEqualStrings("Solid", doc_block.classOf("Solid"));
    try testing.expectEqualStrings("Solid", doc_block.elementOf("Array<Array<Solid>>"));
    try testing.expectEqualStrings("Solid", doc_block.elementOf("Solid"));
}

test "Doc block: each tag right above a statement, and where it is" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source = "# @doc Apart\n\n# plain\n  # @doc Two\n  #   lines\r\n  # @return [Solid] It  \n  def x";
    const tags = try doc_block.tagsAbove(arena.allocator(), source, std.mem.find(u8, source, "def").?);
    try testing.expectEqual(@as(usize, 2), tags.len);
    try testing.expectEqualStrings("Two\nlines", tags[0].text);
    try testing.expectEqualStrings("@doc Two", source[tags[0].offset..][0..tags[0].length]);
    try testing.expect(tags[1].isReturn());
    try testing.expectEqualStrings("@return [Solid] It", source[tags[1].offset..][0..tags[1].length]);

    // The file's first line, and a statement with nothing above it
    try testing.expectEqual(@as(usize, 1), (try doc_block.tagsAbove(arena.allocator(), "# @doc A\ndef x", 9)).len);
    try testing.expectEqual(@as(usize, 0), (try doc_block.tagsAbove(arena.allocator(), "def x", 0)).len);
}
