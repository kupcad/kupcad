const std = @import("std");
const testing = std.testing;
const DocCommentRule = @import("doc_comment.zig").DocCommentRule;
const lint_testing = @import("../testing.zig");

/// The rule's messages for `source`, each with the text it points at, must be `expected`.
fn expect(source: []const u8, expected: []const [2][]const u8) !void {
    errdefer std.debug.print("in:\n{s}\n", .{source});
    var engine = try lint_testing.lint(testing.allocator, source, lint_testing.only(DocCommentRule.id));
    defer engine.deinit();
    errdefer for (engine.diagnostics.items) |d| std.debug.print("got: {s}\n", .{d.message});
    try testing.expectEqual(expected.len, engine.diagnostics.items.len);
    for (expected, engine.diagnostics.items) |want, got| {
        try testing.expectEqualStrings(want[0], source[got.loc.offset..][0..got.loc.length]);
        try testing.expectEqualStrings(want[1], got.message);
    }
}

test "Lint: doc-comment compares the @params with the def's own" {
    try expect("# @param lenght [Number] How long\n# @param d How wide\ndef bolt(length, d:)\nend", &.{
        .{ "@param lenght [Number] How long", "'lenght' isn't a parameter of bolt" },
        .{ "length", "'length' has no @param, and other parameters of bolt do" },
    });
    // A block to yield to, a name that says it is unused, and a def that describes none
    try expect("# @param a One\ndef f(a, _b, &blk)\nend", &.{});
    try expect("# @doc It\n# @return One\ndef f(a, b)\nend", &.{});
    try expect("# @param rest The rest\n# @param opts The options\ndef f(*rest, **opts)\nend", &.{});
    // A method's, in its class
    try expect("class Nut\n  # @param b One\n  def solid(a)\n  end\nend", &.{
        .{ "@param b One", "'b' isn't a parameter of solid" },
        .{ "a", "'a' has no @param, and other parameters of solid do" },
    });
}

test "Lint: doc-comment knows the built-in classes, the script's and those it imports" {
    try expect(
        \\import { Gear as Cog, Fasteners } from "./lib.kup"
        \\# @param a [Number, nil, Array<Array<Solid>>] One
        \\# @param b [Nut, Shapes, Later] Two
        \\# @param c [Cog, Fasteners::Bolt] Three
        \\def f(a, b, c)
        \\end
        \\class Nut
        \\end
        \\module Shapes
        \\end
        \\Later = Nut
    , &.{});
    try expect("# @param a [TypeError, StandardError, Exception] One\ndef f(a)\nend", &.{});
    try expect("# @param a [Wall_Mount] One\ndef f(a)\nend\nclass Wall_Mount\nend", &.{});
    // Any shape is a Shape, and a Number none; `@returns` is `@return`
    try expect("# @return [Shape]\ndef f\n  1\nend", &.{
        .{ "@return [Shape]", "f's last line gives a value of class Number, which its @return doesn't name" },
    });
    try expect("# @returns [String] It\ndef f\n  1\nend", &.{
        .{ "@returns [String] It", "f's last line gives a value of class Number, which its @return doesn't name" },
    });
    try expect("# @param a [Nubmer] One\n# @return [Array<Sloid>] Two\ndef f(a)\nend", &.{
        .{ "@param a [Nubmer] One", "Unknown type 'Nubmer': no class here has that name" },
        .{ "@return [Array<Sloid>] Two", "Unknown type 'Sloid': no class here has that name" },
    });
    try expect("# @param a [number] One\ndef f(a)\nend", &.{
        .{ "@param a [number] One", "[number] isn't a type: one is a class, as in [Number], [Solid, Sketch] or [Array<Solid>]" },
    });
}

test "Lint: doc-comment compares @return with what the last line surely gives" {
    const wrong = [_]struct { []const u8, []const u8 }{
        .{ "def f\n  cube(1)\nend", "Solid" },
        .{ "def f\n  return cube(1)\nend", "Solid" },
        .{ "def f\n  s = circle(1)\n  s.extrude(2)\nend", "Solid" },
        .{ "def f\n  s = circle(1)\n  s\nend", "Sketch" },
        .{ "def f\n  cube(1).volume\nend", "Number" },
        .{ "def f\n  [cube(1)]\nend", "Array" },
        .{ "def f\n  { a: 1 }\nend", "Map" },
        .{ "def f\n  nil\nend", "NilClass" },
    };
    for (wrong) |case| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const source = try std.mem.concat(arena.allocator(), u8, &.{ "# @return [String] It\n", case[0] });
        const message = try std.fmt.allocPrint(arena.allocator(), "f's last line gives a value of class {s}, which its @return doesn't name", .{case[1]});
        try expect(source, &.{.{ "@return [String] It", message }});
    }
    const right = [_][]const u8{
        "# @return [Solid]\ndef f\n  cube(1)\nend",
        "# @return [Number, Solid]\ndef f\n  cube(1)\nend",
        "# @return [Shape]\ndef f\n  cube(1)\nend",
        "# @return [Object]\ndef f\n  1\nend",
        "# @return [Number, nil]\ndef f\n  nil\nend",
        "# @return [Array<Solid>]\ndef f\n  [cube(1)]\nend",
        // No type, and lines whose value only a run knows
        "# @return A String\ndef f\n  cube(1)\nend",
        "# @return [String]\ndef f(x)\n  x\nend",
        "s = cube(1)\n# @return [String]\ndef f(s)\n  s\nend",
        "# @return [String]\ndef f(x)\n  if x\n    cube(1)\n  end\nend",
        "# @return [String]\ndef f\nend",
        "# @return [Sketch]\ndef f(x)\n  s = cube(1)\n  s = circle(1) if x\n  s\nend",
    };
    for (right) |source| try expect(source, &.{});
}
