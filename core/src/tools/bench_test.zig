const std = @import("std");
const testing = std.testing;
const bench = @import("bench.zig");

test "bench: medians over repeated runs, with the geometry evaluated as a phase" {
    var report = try bench.run(testing.allocator, testing.io, "x = 0\n50.times { |i| x += i }\ncube(2)\n", .{ .repeat = 3, .profile = false });
    defer report.deinit();
    try testing.expectEqual(@as(usize, 3), report.repeat);
    try testing.expect(report.evaluated);
    try testing.expect(report.median_ns.get(.run) > 0);
    try testing.expect(report.median_ns.get(.evaluate) > 0);
    try testing.expect(report.profile == null);

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try report.writeJson(&out.writer);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, out.written(), .{});
    defer parsed.deinit();
    try testing.expectEqual(@as(i64, 3), parsed.value.object.get("repeat").?.integer);
    try testing.expect(parsed.value.object.get("median_ns").?.object.get("evaluate").?.integer > 0);
}

test "bench: a Sketch, an Assembly's parts and an Array's items are evaluated too" {
    // Only a Solid was: every heavy example ends in an assemble or an Array, and was timed at
    // 0 ms of evaluation, "the script left no geometry to evaluate"
    for ([_][]const u8{
        "square(2)\n",
        "assemble(name: \"kit\", parts: [cube(1), cube(2).translate(x: 3)])\n",
        "[cube(1), [square(1)], 5]\n",
    }) |source| {
        errdefer std.debug.print("script: {s}\n", .{source});
        var report = try bench.run(testing.allocator, testing.io, source, .{ .repeat = 1, .profile = false });
        defer report.deinit();
        try testing.expect(report.evaluated);
    }
}

test "bench: a script without geometry has no evaluate phase, and the profile is optional" {
    var report = try bench.run(testing.allocator, testing.io, "x = 1 + 2\n", .{ .repeat = 1, .profile = true });
    defer report.deinit();
    try testing.expect(!report.evaluated);
    try testing.expectEqual(@as(u64, 0), report.median_ns.get(.evaluate));
    try testing.expect(report.profile != null);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try report.writeText(&out.writer, "x.kup");
    try testing.expect(std.mem.find(u8, out.written(), "no geometry to evaluate") != null);
}

test "bench: an empty script is timed without anything to run or evaluate" {
    var report = try bench.run(testing.allocator, testing.io, "", .{ .repeat = 1, .profile = true });
    defer report.deinit();
    try testing.expect(!report.evaluated);
}

test "bench: a script that doesn't parse, compile or run is an error" {
    try testing.expectError(error.ParseError, bench.run(testing.allocator, testing.io, "x = )", .{ .repeat = 1, .profile = false }));
    try testing.expectError(error.CompileError, bench.run(testing.allocator, testing.io, "cube = 5", .{ .repeat = 1, .profile = false }));
    try testing.expectError(error.RuntimeError, bench.run(testing.allocator, testing.io, "undefined_thing(1)", .{ .repeat = 1, .profile = false }));
}

test "bench: the memory a run held, as the limit counts it, and the process's peak" {
    var solid = try bench.run(testing.allocator, testing.io, "sphere(10, segments: 64)\n", .{ .repeat = 2, .profile = false });
    defer solid.deinit();
    try testing.expect(solid.counted.geometry > 0);
    try testing.expect(solid.counted.total > solid.counted.geometry);
    // The count is the script's, not the machine's: a second measure gives the same
    var again = try bench.run(testing.allocator, testing.io, "sphere(10, segments: 64)\n", .{ .repeat = 1, .profile = false });
    defer again.deinit();
    try testing.expectEqual(solid.counted, again.counted);
    if (solid.process_peak) |peak| try testing.expect(peak >= solid.counted.total);

    // Without the evaluation, no shape is built and the kernel holds nothing
    var unbuilt = try bench.run(testing.allocator, testing.io, "sphere(10, segments: 64)\n", .{ .repeat = 1, .profile = false, .evaluate = false });
    defer unbuilt.deinit();
    try testing.expectEqual(@as(usize, 0), unbuilt.counted.geometry);
    try testing.expect(unbuilt.counted.total > 0);

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try solid.writeJson(&out.writer);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, out.written(), .{});
    defer parsed.deinit();
    const memory = parsed.value.object.get("memory").?.object;
    try testing.expectEqual(@as(i64, @intCast(solid.counted.total)), memory.get("counted_bytes").?.integer);
    try testing.expectEqual(@as(i64, @intCast(solid.counted.geometry)), memory.get("geometry_bytes").?.integer);
    try testing.expect(memory.contains("process_peak_bytes"));

    out.clearRetainingCapacity();
    try solid.writeText(&out.writer, "ball.kup");
    try testing.expect(std.mem.find(u8, out.written(), "Memory counted") != null);
    try testing.expect(std.mem.find(u8, out.written(), "(geometry ") != null);
}
