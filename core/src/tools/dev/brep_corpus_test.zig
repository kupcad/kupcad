const std = @import("std");
const testing = std.testing;
const readiness = @import("brep_readiness.zig");
const corpus = @import("brep_corpus.zig");

fn verdictOf(source: []const u8) !corpus.Verdict {
    var outcome = try readiness.check(testing.allocator, testing.io, source, .none);
    defer outcome.deinit(testing.allocator);
    return corpus.classify(testing.allocator, outcome, corpus.isSwept(source));
}

test "B-Rep corpus: a part made, one refused in scope, one pinched, one out of scope, one swept, one that is no part" {
    const Case = struct { source: []const u8, bucket: corpus.Bucket, reason: []const u8, operation: ?[]const u8 = null };
    const cases = [_]Case{
        .{ .source = "cube(10) - cube(4).translate(3, 3, 8)", .bucket = .made, .reason = "" },
        // Operands the intersection tolerance apart to rounding (D27; parity_test.zig's)
        .{ .source = "cube(2) + cube(2).translate(2.00002, 0, 0)", .bucket = .in_scope, .reason = "at_tolerance", .operation = "union" },
        // A difference leaving a solid that touches itself along a line (parity_test.zig's)
        .{ .source = "cube(2, 2, 1) - polygon([[1, 0], [2, 2], [0, 2]]).extrude(2).rotate(x: 90).translate(y: 1)", .bucket = .pinched, .reason = "pinched", .operation = "difference" },
        .{ .source = "cube(4) - cylinder(d: 2, h: 6).translate(2, 2, -1)", .bucket = .out_of_scope, .reason = "curved_boolean" },
        .{ .source = "# @corpus swept\nsquare(2).sweep(line([0, 0], [10, 0]))", .bucket = .out_of_scope, .reason = "swept (M6)" },
        .{ .source = "square(2)", .bucket = .other, .reason = "" },
    };
    for (cases) |case| {
        errdefer std.debug.print("script: {s}\n", .{case.source});
        var verdict = try verdictOf(case.source);
        defer verdict.deinit(testing.allocator);
        try testing.expectEqual(case.bucket, verdict.bucket);
        if (case.bucket == .other) continue;
        try testing.expectEqualStrings(case.reason, verdict.reason);
        if (case.operation) |operation| try testing.expectEqualStrings(operation, verdict.operation.?) else try testing.expectEqual(null, verdict.operation);
    }
}

test "B-Rep corpus: the report lists each part, then each bucket's count and its reasons" {
    var results = [_]corpus.Result{
        .{ .path = "a.kup", .verdict = .{ .bucket = .made, .reason = try testing.allocator.dupe(u8, "") } },
        .{ .path = "b.kup", .verdict = .{ .bucket = .in_scope, .reason = try testing.allocator.dupe(u8, "at_tolerance"), .operation = try testing.allocator.dupe(u8, "union") } },
        .{ .path = "c.kup", .verdict = .{ .bucket = .in_scope, .reason = try testing.allocator.dupe(u8, "at_tolerance"), .operation = try testing.allocator.dupe(u8, "difference") } },
        .{ .path = "d.kup", .verdict = .{ .bucket = .out_of_scope, .reason = try testing.allocator.dupe(u8, "curved_boolean") } },
    };
    defer for (&results) |*r| r.verdict.deinit(testing.allocator);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try corpus.writeReport(testing.allocator, &out.writer, &results);
    try testing.expectEqualStrings(
        \\a.kup: made
        \\b.kup: refused in scope: at_tolerance (union)
        \\c.kup: refused in scope: at_tolerance (difference)
        \\d.kup: out of scope: curved_boolean
        \\
        \\4 parts
        \\made: 1
        \\refused in scope: 2
        \\  at_tolerance: 2
        \\pinched: 0
        \\out of scope: 1
        \\  curved_boolean: 1
        \\other: 0
        \\  unowned: 0
        \\
    , out.written());
}

test "B-Rep corpus: the report names each known part of other with its note and counts the rest unowned" {
    var results = [_]corpus.Result{
        .{ .path = "examples/cup.kup", .verdict = .{ .bucket = .other, .reason = try testing.allocator.dupe(u8, "TypeError: a sketch") } },
        .{ .path = "e.kup", .verdict = .{ .bucket = .other, .reason = try testing.allocator.dupe(u8, "OutOfMemory") } },
    };
    defer for (&results) |*r| r.verdict.deinit(testing.allocator);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try corpus.writeReport(testing.allocator, &out.writer, &results);
    try testing.expect(std.mem.indexOf(u8, out.written(), "\n  known: examples/cup.kup: a 2D example: its model is a Sketch") != null);
    try testing.expect(std.mem.endsWith(u8, out.written(), "\n  unowned: 1\n"));
}
