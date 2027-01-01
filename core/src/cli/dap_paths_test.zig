//! The client's files and the run's modules.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const Paths = @import("dap_paths.zig").Paths;
const normalized = @import("dap_paths.zig").normalized;
const SCRIPT = @import("../vm/debugging.zig").SCRIPT;

test "paths: the script and its modules, and no file outside the project" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "parts");
    for ([_][]const u8{ "main.kup", "parts/lid.kup" }) |name| try tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = "1\n" });
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const script = try std.fs.path.join(arena, &.{ folder, "main.kup" });
    var paths = try Paths.init(testing.allocator, testing.io, &.{folder}, &.{script});
    defer paths.deinit();

    const lid = try std.fs.path.join(arena, &.{ folder, "parts", "lid.kup" });
    try testing.expectEqualStrings(SCRIPT, (try paths.moduleOf(script)).?);
    try testing.expectEqualStrings("parts/lid.kup", (try paths.moduleOf(lid)).?);
    try testing.expectEqualStrings(lid, try paths.fileOf(arena, "parts/lid.kup"));
    try testing.expectEqual(null, try paths.moduleOf(try std.fs.path.resolve(arena, &.{ paths.folder, "..", "else.kup" })));
    try testing.expectEqual(null, try paths.moduleOf("main.kup"));

    // Through a link, the file is the same one, named from then on as the client does
    if (builtin.os.tag == .windows) return;
    var outer = testing.tmpDir(.{});
    defer outer.cleanup();
    try outer.dir.symLink(testing.io, folder, "project", .{ .is_directory = true });
    const outside = try std.fs.path.join(arena, &.{ try outer.dir.realPathFileAlloc(testing.io, ".", arena), "project", "parts", "lid.kup" });
    try testing.expectEqualStrings("parts/lid.kup", (try paths.moduleOf(outside)).?);
    try testing.expectEqualStrings(outside, try paths.fileOf(arena, "parts/lid.kup"));
}

test "paths: a Windows drive's letter is one in either case" {
    for ([_][]const u8{ "c:\\box\\main.kup", "C:/box/./lid/../main.kup" }) |path| {
        const clean = try normalized(testing.allocator, &.{path}, true);
        defer testing.allocator.free(clean);
        try testing.expectEqualStrings("C:\\box\\main.kup", clean);
    }
}
