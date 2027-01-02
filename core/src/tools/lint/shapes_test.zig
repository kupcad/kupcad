const std = @import("std");
const testing = std.testing;
const lint_testing = @import("testing.zig");

/// How many shape-mismatch errors `source` gets: each call below is right or wrong by what the
/// variable holds there.
fn mismatches(source: []const u8) !usize {
    var engine = try lint_testing.lint(testing.allocator, source, lint_testing.only("shape-mismatch"));
    defer engine.deinit();
    return engine.diagnostics.items.len;
}

test "Shapes: a parameter isn't the variable outside of the same name" {
    const right = [_][]const u8{
        "s = circle(2)\ndef f(s)\n  s.volume\nend\ns.area",
        "s = circle(2)\ndef f(s: nil)\n  s.volume\nend\ns.area",
        "s = circle(2)\n[1].each do |s|\n  s.volume\nend\ns.area",
        "s = circle(2)\n[1].each do |(a, s), b|\n  s.volume\nend\ns.area",
        "s = circle(2)\nf = ->(s) { s.volume }\ns.area",
        "s = circle(2)\n[1].each do |s|\n  s = cube(1)\n  s.volume\nend\ns.area",
    };
    for (right) |source| {
        errdefer std.debug.print("in:\n{s}\n", .{source});
        try testing.expectEqual(@as(usize, 0), try mismatches(source));
    }
    // Outside it again, the variable is what it was
    try testing.expectEqual(@as(usize, 1), try mismatches("s = circle(2)\ndef f(s)\nend\ns.volume"));
    try testing.expectEqual(@as(usize, 1), try mismatches("s = circle(2)\n[1].each do |s|\nend\ns.volume"));
}

test "Shapes: what a def or a class body assigns ends with it, and what a block assigns stays" {
    const right = [_][]const u8{
        "s = circle(2)\ndef f\n  s = cube(1)\n  s.volume\nend\ns.area",
        "s = circle(2)\nclass A\n  s = cube(1)\n  s.volume\nend\ns.area",
        "s = circle(2)\ndef f\n  [1].each do |x|\n    s = cube(1)\n  end\n  s.volume\nend\ns.area",
        "s = circle(2)\n[1].each do |x|\n  s = cube(1)\nend\ns.volume",
        "def f\n  s = circle(1)\nend\ns.volume",
    };
    for (right) |source| {
        errdefer std.debug.print("in:\n{s}\n", .{source});
        try testing.expectEqual(@as(usize, 0), try mismatches(source));
    }
    try testing.expectEqual(@as(usize, 1), try mismatches("s = circle(2)\n[1].each do |x|\n  s = cube(1)\nend\ns.area"));
    try testing.expectEqual(@as(usize, 1), try mismatches("s = circle(2)\ndef f\n  s.volume\nend"));
}
