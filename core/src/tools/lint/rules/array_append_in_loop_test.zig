const std = @import("std");
const testing = std.testing;
const linter_mod = @import("../linter.zig");
const ArrayAppendInLoopRule = @import("array_append_in_loop.zig").ArrayAppendInLoopRule;
const lint_testing = @import("../testing.zig");

const MESSAGE = "'list' grows by '+' in a loop, which copies the whole Array at every step: add to it in place with push (push(*items) for several)";

fn runRule(allocator: std.mem.Allocator, source: []const u8) !linter_mod.Linter {
    return lint_testing.lint(allocator, source, lint_testing.only(ArrayAppendInLoopRule.id));
}

test "Linter Rule: ArrayAppendInLoopRule catches an Array that grows from turn to turn of a loop" {
    const cases = [_]struct { source: []const u8, findings: usize }{
        // Every kind of loop, and every way an Array is written
        .{ .source = "list = []\n10.times { |i| list += [i] }\nlist", .findings = 1 },
        .{ .source = "list = []\ni = 0\nwhile i < 10\n  list += [i, i * 2]\n  i += 1\nend\nlist", .findings = 1 },
        .{ .source = "list = []\nfor r in [1..3, 5..6]\n  list += r.to_a\nend\nlist", .findings = 1 },
        .{ .source = "list = []\n[1, 2].each do |v|\n  list = list + [v] + [v]\nend\nlist", .findings = 1 },
        .{ .source = "list = []\n[\"a b\"].each { |line| list += line.split(\" \") }\nlist", .findings = 1 },
        .{ .source = "list = []\n[{ a: 1 }].each { |m| list += m.keys + m.values }\nlist", .findings = 1 },
        // In a branch of the loop, it still grows every turn; twice in one loop: both
        .{ .source = "list = []\n10.times do |i|\n  if i > 2\n    list += [i]\n  end\nend\nlist", .findings = 1 },
        .{ .source = "list = []\n3.times { list += [1]\n list += [2] }\nlist", .findings = 2 },
        // A loop in a loop: the append is the inner one's, reported once
        .{ .source = "list = []\n3.times { 4.times { list += [0] } }\nlist", .findings = 1 },

        // Outside any loop, or in a block that runs once
        .{ .source = "list = [1]\nlist += [2]\nlist", .findings = 0 },
        .{ .source = "list = [1]\nCAD.with_config(tolerance: 0.1) { list += [2] }\nlist", .findings = 0 },
        // Set anew in the loop: a row built each turn
        .{ .source = "out = []\n10.times do |i|\n  list = []\n  list += [i]\n  out.push(list)\nend\nout", .findings = 0 },
        // Added in place, a number counted up, a String, or a value of a kind the script
        // doesn't show
        .{ .source = "list = []\n10.times { |i| list.push(i) }\nlist", .findings = 0 },
        .{ .source = "list = 0\n10.times { |i| list += i }\nlist", .findings = 0 },
        .{ .source = "list = \"\"\n10.times { |i| list += \"x\" }\nlist", .findings = 0 },
        .{ .source = "list = []\n10.times { |i| list += more(i) }\nlist", .findings = 0 },
        // Code of a lambda written in a loop runs when it is called
        .{ .source = "list = []\n3.times do\n  add = ->(v) { list += [v] }\n  add.call(1)\nend\nlist", .findings = 0 },
    };
    for (cases) |case| {
        errdefer std.debug.print("source:\n{s}\n", .{case.source});
        var engine = try runRule(testing.allocator, case.source);
        defer engine.deinit();
        try testing.expectEqual(case.findings, engine.diagnostics.items.len);
        for (engine.diagnostics.items) |finding| try testing.expectEqualStrings(MESSAGE, finding.message);
    }
}

test "Linter Rule: ArrayAppendInLoopRule points at the assignment, and is a suggestion" {
    const source = "list = []\n10.times { |i| list += [i] }\nlist";
    var engine = try lint_testing.lint(testing.allocator, source, .{});
    defer engine.deinit();
    try testing.expectEqual(@as(usize, 1), engine.diagnostics.items.len);
    const finding = engine.diagnostics.items[0];
    try testing.expectEqual(.info, finding.severity);
    try testing.expectEqualStrings("array-append-in-loop", finding.code());
    try testing.expectEqualStrings("list +=", source[finding.loc.offset..][0..7]);
}
