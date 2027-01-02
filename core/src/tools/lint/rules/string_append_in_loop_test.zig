const std = @import("std");
const testing = std.testing;
const linter_mod = @import("../linter.zig");
const StringAppendInLoopRule = @import("string_append_in_loop.zig").StringAppendInLoopRule;
const lint_testing = @import("../testing.zig");

const MESSAGE = "'text' grows by '+' in a loop, which copies the whole String at every step: collect the pieces in an Array and join them once";

fn runRule(allocator: std.mem.Allocator, source: []const u8) !linter_mod.Linter {
    return lint_testing.lint(allocator, source, lint_testing.only(StringAppendInLoopRule.id));
}

test "Linter Rule: StringAppendInLoopRule catches a String that grows from turn to turn of a loop" {
    const cases = [_]struct { source: []const u8, findings: usize }{
        // Every kind of loop, and every way a String is written
        .{ .source = "text = \"\"\n10.times { |i| text += \"line #{i}\\n\" }\ntext", .findings = 1 },
        .{ .source = "text = \"\"\ni = 0\nwhile i < 10\n  text += \"x\"\n  i += 1\nend\ntext", .findings = 1 },
        .{ .source = "text = \"\"\nfor i in 1..3\n  text += i.to_s\nend\ntext", .findings = 1 },
        .{ .source = "text = \"\"\n[1, 2].each do |row|\n  text = text + row.inspect + \",\"\nend\ntext", .findings = 1 },
        .{ .source = "text = \"\"\nrows = [[1, 2]]\nrows.each_with_index { |row, i| text += row.join(\" \") }\ntext", .findings = 1 },
        // In a branch or a once-run block of the loop, it still grows every turn
        .{ .source = "text = \"\"\n10.times do |i|\n  if i > 2\n    CAD.with_config(tolerance: 0.1) { text += \"x\" }\n  end\nend\ntext", .findings = 1 },
        // Twice in one loop: both
        .{ .source = "text = \"\"\n3.times { text += \"a\"\n text += \"b\" }\ntext", .findings = 2 },
        // A loop in a loop: the append is the inner one's, reported once
        .{ .source = "text = \"\"\n3.times { 4.times { text += \"x\" } }\ntext", .findings = 1 },

        // The String on either side of a longer sum
        .{ .source = "text = \"\"\n10.times { |i| text += \"n\" + label(i) }\ntext", .findings = 1 },
        // After a lambda written in the loop, the line is the loop's again
        .{ .source = "text = \"\"\n3.times do\n  add = ->(s) { 1 }\n  text += \"x\"\nend\ntext", .findings = 1 },
        // Made of another variable each turn, or of itself further along
        .{ .source = "text = \"\"\nline = \"\"\n10.times { |i| text = line + \"x\" }\ntext", .findings = 0 },
        .{ .source = "text = \"\"\n10.times { |i| text = i.to_s + \"x\" + \"y\" }\ntext", .findings = 0 },

        // Outside any loop, or in a block that runs once
        .{ .source = "text = \"a\"\ntext += \"b\"\ntext", .findings = 0 },
        .{ .source = "text = \"a\"\nCAD.with_config(tolerance: 0.1) { text += \"b\" }\ntext", .findings = 0 },
        // Set anew in the loop: a line built each turn, however it is put together
        .{ .source = "out = []\n10.times do |i|\n  text = \"\"\n  text += \"cell #{i}\"\n  out.push(text)\nend\nout", .findings = 0 },
        .{ .source = "10.times do |i|\n  text, n = \"\", i\n  text += \"cell #{n}\"\n  puts(text)\nend", .findings = 0 },
        // A number counted up, or a value of a kind the script doesn't show
        .{ .source = "text = 0\n10.times { |i| text += i }\ntext", .findings = 0 },
        .{ .source = "text = \"\"\n10.times { |i| text += label(i) }\ntext", .findings = 0 },
        .{ .source = "text = []\n10.times { |i| text += [i] }\ntext", .findings = 0 },
        // Code of a method or a lambda written in a loop runs when it is called
        .{ .source = "text = \"\"\n3.times do\n  add = ->(s) { text += \"x\" }\n  add.call(1)\nend\ntext", .findings = 0 },
    };
    for (cases) |case| {
        errdefer std.debug.print("source:\n{s}\n", .{case.source});
        var engine = try runRule(testing.allocator, case.source);
        defer engine.deinit();
        try testing.expectEqual(case.findings, engine.diagnostics.items.len);
        for (engine.diagnostics.items) |finding| try testing.expectEqualStrings(MESSAGE, finding.message);
    }
}

test "Linter Rule: StringAppendInLoopRule points at the assignment, and is a suggestion" {
    var engine = try lint_testing.lint(testing.allocator, "text = \"\"\n10.times { text += \"x\" }\ntext", .{});
    defer engine.deinit();
    try testing.expectEqual(@as(usize, 1), engine.diagnostics.items.len);
    const finding = engine.diagnostics.items[0];
    try testing.expectEqual(.info, finding.severity);
    try testing.expectEqualStrings("string-append-in-loop", finding.code());
    try testing.expectEqualStrings("text +=", "text = \"\"\n10.times { text += \"x\" }\ntext"[finding.loc.offset..][0..7]);
}
