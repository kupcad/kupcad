const std = @import("std");
const testing = std.testing;
const substring = @import("substring.zig");
const rep = @import("../test_support.zig").repeat;

/// Every place `needle` occurs in `text`, as std.mem finds them one byte on from the last.
fn expectFinds(text: []const u8, needle: []const u8) !void {
    const finder: substring.Finder = .init(needle);
    var from: usize = 0;
    while (true) {
        const expected = if (from <= text.len) std.mem.findPos(u8, text, from, needle) else null;
        const found = finder.next(text, from);
        if (expected != found) {
            std.debug.print("needle '{s}' in '{s}' from {d}: expected {?d}, found {?d}\n", .{ needle, text, from, expected, found });
            return error.TestExpectedEqual;
        }
        from = (found orelse return) + 1;
    }
}

test "Substring: a Finder finds what std.mem finds, for needles short and long, repeating or not" {
    const long = "the bracket holds the bracket that holds the bracket of the bracketed bracket";
    const thrice = long ++ long ++ long;
    const cases = comptime [_]struct { text: []const u8, needle: []const u8 }{
        .{ .text = "bracket", .needle = "b" },
        .{ .text = "bracket", .needle = "bracket" },
        .{ .text = "bracket", .needle = "brackets" },
        .{ .text = "", .needle = "a" },
        .{ .text = thrice, .needle = long },
        .{ .text = thrice, .needle = long[5..60] },
        .{ .text = thrice, .needle = long ++ long[0..40] },
        .{ .text = rep("a", 300), .needle = rep("a", 40) },
        .{ .text = rep("a", 300), .needle = rep("a", 40) ++ "b" },
        .{ .text = rep("a", 100) ++ "b" ++ rep("a", 100), .needle = rep("a", 40) ++ "b" },
        .{ .text = rep("a", 100) ++ "b" ++ rep("a", 100), .needle = "b" ++ rep("a", 40) },
        .{ .text = rep("ab", 200), .needle = rep("ab", 20) },
        .{ .text = rep("ab", 200), .needle = rep("ba", 20) ++ "b" },
        .{ .text = rep("abc", 100) ++ "abd" ++ rep("abc", 100), .needle = rep("abc", 12) ++ "abd" ++ rep("abc", 3) },
        .{ .text = rep("abaab", 80), .needle = rep("abaab", 9) ++ "aba" },
    };
    for (cases) |case| try expectFinds(case.text, case.needle);
}

test "Substring: a Finder agrees with std.mem on random texts of few letters" {
    var prng: std.Random.DefaultPrng = .init(0x5eed);
    const random = prng.random();
    var text: [400]u8 = undefined;
    var needle: [90]u8 = undefined;
    for (0..4000) |round| {
        // Two or three letters: repeats and near matches are the hard cases
        const letters: u8 = if (round % 2 == 0) 2 else 3;
        const text_len = random.intRangeAtMost(usize, 0, text.len);
        for (text[0..text_len]) |*c| c.* = 'a' + random.uintLessThan(u8, letters);
        const needle_len = random.intRangeAtMost(usize, 1, needle.len);
        if (round % 3 == 0 and needle_len <= text_len) {
            // A piece of the text, so it is there
            const at = random.intRangeAtMost(usize, 0, text_len - needle_len);
            @memcpy(needle[0..needle_len], text[at..][0..needle_len]);
        } else if (round % 3 == 1) {
            // One with a period
            const period = random.intRangeAtMost(usize, 1, 7);
            for (needle[0..needle_len], 0..) |*c, i| c.* = if (i < period) 'a' + random.uintLessThan(u8, letters) else needle[i - period];
            // and the text of the same period, broken here and there
            for (text[0..text_len], 0..) |*c, i| c.* = if (random.uintLessThan(u8, 40) == 0) 'a' + random.uintLessThan(u8, letters) else needle[i % @min(period, needle_len)];
        } else {
            for (needle[0..needle_len]) |*c| c.* = 'a' + random.uintLessThan(u8, letters);
        }
        try expectFinds(text[0..text_len], needle[0..needle_len]);
    }
}

test "Substring: a needle of one letter and another, in a text of the one, takes a time linear in both" {
    // Each position compared the whole needle: 2e10 comparisons here, minutes, where this
    // is 600,000 bytes read a few times
    const allocator = testing.allocator;
    const text = try allocator.alloc(u8, 400_000);
    defer allocator.free(text);
    @memset(text, 'a');
    const needle = try allocator.alloc(u8, 200_000);
    defer allocator.free(needle);
    @memset(needle, 'a');
    needle[needle.len - 1] = 'b';
    try testing.expectEqual(null, substring.Finder.init(needle).next(text, 0));
    needle[needle.len - 1] = 'a';
    needle[0] = 'b';
    try testing.expectEqual(null, substring.Finder.init(needle).next(text, 0));
    text[150_000] = 'b';
    try testing.expectEqual(150_000, substring.Finder.init(needle).next(text, 0));
}
