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

test "Shapes: what a def or a class body assigns ends with it" {
    const right = [_][]const u8{
        "s = circle(2)\ndef f\n  s = cube(1)\n  s.volume\nend\ns.area",
        "s = circle(2)\nclass A\n  s = cube(1)\n  s.volume\nend\ns.area",
        "s = circle(2)\ndef f\n  [1].each do |x|\n    s = cube(1)\n    s.volume\n  end\nend\ns.area",
        "def f\n  s = circle(1)\nend\ns.volume",
    };
    for (right) |source| {
        errdefer std.debug.print("in:\n{s}\n", .{source});
        try testing.expectEqual(@as(usize, 0), try mismatches(source));
    }
    try testing.expectEqual(@as(usize, 1), try mismatches("s = circle(2)\ndef f\n  s.volume\nend"));
    try testing.expectEqual(@as(usize, 1), try mismatches("s = circle(2)\ndef f\n  s = cube(1)\nend\ns.volume"));
}

test "Shapes: a variable has a shape only when it has it whichever way the run went" {
    // None is a Sketch where its volume is asked for: an error was reported in most of them
    const right = [_][]const u8{
        "s = circle(1)\nif true\n  s = cube(1)\nelse\n  s = circle(2)\nend\ns.volume",
        "s = circle(1)\nif false\n  s = circle(2)\nelsif true\n  s = cube(1)\nelse\n  s = circle(3)\nend\ns.volume",
        "s = cube(1)\ns = circle(1) if false\ns.volume",
        "s = cube(1)\nfalse && (s = circle(1))\ns.volume",
        "s = cube(1)\ntrue ? (s = cube(2)) : (s = circle(1))\ns.volume",
        "s = circle(1)\ncase 1\nwhen 1\n  s = cube(1)\nwhen 2\n  s = circle(2)\nend\ns.volume",
        "s = cube(1)\n[].each do |x|\n  s = circle(1)\nend\ns.volume",
        "s = circle(1)\n[1].each do |x|\n  s = cube(1)\nend\ns.volume",
        "s = cube(1)\nwhile false\n  s = circle(1)\nend\ns.volume",
        "s = cube(1)\nf = -> { s = circle(1) }\ns.volume",
        // The next time round, and as far as the body got
        "s = circle(1)\nn = 0\nwhile n < 2\n  s.volume if n == 1\n  s = cube(1)\n  n += 1\nend",
        "s = circle(1)\nt = circle(1)\n2.times do |n|\n  s.volume if n == 1\n  s = t if n == 1\n  s = cube(1)\nend",
        "s = circle(1)\nfor n in [0, 1]\n  s.volume if n == 1\n  s = cube(1)\nend",
        // A few times round, and more than are followed
        "s = circle(1)\nt = circle(1)\nn = 0\nwhile n < 3\n  s.volume if n == 2\n  s = t\n  t = cube(1)\n  n += 1\nend",
        "a = circle(1)\nb = circle(1)\nc = circle(1)\nd = circle(1)\ne = circle(1)\n" ++
            "f = circle(1)\ng = circle(1)\nh = circle(1)\ni = circle(1)\nj = circle(1)\nn = 0\nwhile n < 11\n  a.volume if n == 10\n  n += 1\n" ++
            "  a = b\n  b = c\n  c = d\n  d = e\n  e = f\n  f = g\n  g = h\n  h = i\n  i = j\n  j = cube(1)\nend",
        // A block's parameter of an outer variable's name
        "s = circle(1)\nt = circle(1)\nn = 0\nwhile n < 2\n  s.volume if n == 1\n  [cube(1)].each { |t| s = t }\n  n += 1\nend",
        "s = circle(1)\nbegin\n  s = cube(1)\n  raise \"x\"\n  s = circle(1)\nrescue\n  s.volume\nend",
        "s = circle(1)\nbegin\n  s = cube(1)\nrescue\n  s = circle(1)\nensure\n  s.volume\nend",
        // Called when the variable holds something else
        "s = circle(1)\ndef f\n  s.volume\nend\ns = cube(1)\nf",
        "s = circle(1)\nf = -> { s.volume }\ns = cube(1)\nf.call",
        // What a statement gives a variable but by `=`
        "s = circle(1)\ns, t = cube(1), 2\ns.volume",
        "s = circle(1)\nfor s in [cube(1)]\n  s.volume\nend",
        "s = circle(1)\nbegin\n  raise \"x\"\nrescue => s\n  s.volume\nend",
        "s = circle(1)\ns &&= cube(1)\ns.volume",
        // Two ways of three, or one of two: what the other leaves is what was there
        "s = cube(1)\nif true\n  s = circle(1)\nelse\n  n = 1\nend\ns.volume",
        "s = cube(1)\ncase 3\nwhen 1\n  s = circle(1)\nwhen 2\n  s = circle(2)\nelse\n  n = 1\nend\ns.volume",
        // A lambda may have run, and `a && b` may be `a`
        "s = circle(1)\nf = -> { s = cube(1) }\nf.call\ns.volume",
        "def f(a)\n  s = a && circle(1)\n  s.volume\nend",
        // No way through the loop but its own end
        "s = circle(1)\n3.times { s = cube(1) }\ns.volume",
    };
    for (right) |source| {
        errdefer std.debug.print("in:\n{s}\n", .{source});
        try testing.expectEqual(@as(usize, 0), try mismatches(source));
    }
    // Every way leaves it a Sketch
    const wrong = [_][]const u8{
        "if true\n  s = circle(1)\nelse\n  s = square(2)\nend\ns.volume",
        "if true\n  s = circle(1)\nelsif false\n  s = square(1)\nelse\n  s = square(2)\nend\ns.volume",
        "case 1\nwhen 1\n  s = circle(1)\nelse\n  s = square(2)\nend\ns.volume",
        "begin\n  s = circle(1)\nrescue\n  s = square(2)\nend\ns.volume",
        "true ? (s = circle(1)) : (s = square(2))\ns.volume",
        "s = circle(1)\ns = square(1) if true\ns.volume",
        "s = circle(1)\n3.times do |n|\n  s = s + square(n + 1)\nend\ns.volume",
        "s = circle(1)\n3.times do |n|\n  s += square(n + 1)\n  s.volume\nend",
        "s = circle(1)\nn = 0\nwhile n < 2\n  n += 1\n  s.volume\nend",
        "s = circle(1)\ns ||= cube(1)\ns.volume",
        "s = circle(1)\nf = -> { s.volume }",
        "s = circle(1)\n3.times { s = circle(2) }\ns.volume",
        "s = circle(1)\n3.times { s += square(1) }\ns.volume",
        "s = cube(1) && circle(1)\ns.volume",
        // After a lambda the line is the script's again, whatever the variable holds later
        "s = circle(1)\nf = -> { 1 }\ns.volume\ns = cube(1)",
    };
    for (wrong) |source| {
        errdefer std.debug.print("in:\n{s}\n", .{source});
        try testing.expectEqual(@as(usize, 1), try mismatches(source));
    }
}
