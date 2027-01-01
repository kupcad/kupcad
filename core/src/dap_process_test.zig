//! `kupcad dap` as an editor runs it: the built binary, spoken to over its pipes, for whole
//! sessions, for its end with its client, and for what may be on its stdout.

const std = @import("std");
const testing = std.testing;
const options = @import("cli_test_options");
const process = @import("cli_process_test.zig");
const transcripts = @import("cli/dap_transcripts.zig");

const Conversation = process.Conversation;
const Sandbox = process.Sandbox;

/// How long the process may take to end once its client is gone: it gives the run half a
/// second. Above that for a loaded machine, and far below what the runs here would take.
const END_DEADLINE: std.Io.Duration = .fromSeconds(10);

fn projectIn(sb: *Sandbox) !void {
    for (transcripts.FILES) |file| try sb.tmp.dir.writeFile(testing.io, .{ .sub_path = file.path, .data = file.text });
}

/// Sends and awaits what `transcript` says, in the project `folder`.
fn replay(adapter: *Conversation, transcript: []const u8, folder: []const u8) !void {
    const quoted = try std.json.Stringify.valueAlloc(testing.allocator, folder, .{});
    defer testing.allocator.free(quoted);
    var lines = std.mem.splitScalar(u8, transcript, '\n');
    while (lines.next()) |line| {
        const text = try std.mem.replaceOwned(u8, testing.allocator, line[2..], "$DIR", quoted[1 .. quoted.len - 1]);
        defer testing.allocator.free(text);
        errdefer std.debug.print("at: {s}\n", .{line});
        if (line[0] == '>') {
            try adapter.sendJson(text);
            continue;
        }
        while (true) {
            const message = try adapter.receiveJson();
            defer testing.allocator.free(message);
            if (std.mem.find(u8, message, text) != null) break;
        }
    }
}

test "kupcad dap: sessions written down, each to its end" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try projectIn(&sb);
    for (transcripts.ALL) |transcript| {
        var adapter: Conversation = undefined;
        try adapter.start(sb.path, &.{"dap"});
        errdefer adapter.child.kill(testing.io);
        try replay(&adapter, transcript, sb.path);
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try adapter.child.wait(testing.io));
    }
}

test "kupcad dap: it ends with its client, whatever the script is at" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    // A loop, a sketch's offset and a file's import, which hear nothing of a cancel
    const facets = 200_000;
    var mesh: std.Io.Writer.Allocating = .init(testing.allocator);
    defer mesh.deinit();
    try mesh.writer.writeAll("solid big\n");
    for (0..facets) |i| try mesh.writer.print("facet normal 0 0 1\nouter loop\nvertex {d} 0 0\nvertex {d} 0 0\nvertex {d} 1 {d}\nendloop\nendfacet\n", .{ i, i + 1, i, i % 7 });
    try mesh.writer.writeAll("endsolid big\n");
    try sb.tmp.dir.writeFile(testing.io, .{ .sub_path = "big.stl", .data = mesh.written() });
    for ([_][]const u8{
        "puts(1)\nwhile true\nend\n",
        "puts(1)\nrow = circle(1, segments: 2048).repeat_linear(2000, 0.5, 0)\nputs row.offset(0.3).area\n",
        "puts(1)\n1000.times { |i| import_stl(\"big.stl\").volume }\n",
    }) |script| {
        try sb.tmp.dir.writeFile(testing.io, .{ .sub_path = "busy.kup", .data = script });
        var adapter: Conversation = undefined;
        try adapter.start(sb.path, &.{"dap"});
        errdefer adapter.child.kill(testing.io);
        try replay(&adapter,
            \\> {"seq":1,"type":"request","command":"launch","arguments":{"program":"$DIR/busy.kup"}}
            \\< "event":"initialized"
            \\> {"seq":2,"type":"request","command":"configurationDone"}
            \\< "output":"1\n"
        , sb.path);
        const began = std.Io.Clock.now(.awake, testing.io);
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try adapter.finish());
        const took = began.durationTo(std.Io.Clock.now(.awake, testing.io));
        errdefer std.debug.print("took {d} ms for:\n{s}\n", .{ took.toMilliseconds(), script });
        try testing.expect(took.nanoseconds < END_DEADLINE.nanoseconds);
    }
}

test "kupcad dap: only the protocol is on its stdout" {
    const joined = try std.fs.path.resolve(testing.allocator, &.{ options.core_dir, options.dap_stream_check });
    defer testing.allocator.free(joined);
    const run = try std.process.run(testing.allocator, testing.io, .{ .argv = &.{joined} });
    defer testing.allocator.free(run.stdout);
    defer testing.allocator.free(run.stderr);
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, run.term);
    try testing.expectEqualStrings("the protocol's\n", run.stdout);
    try testing.expect(std.mem.find(u8, run.stderr, "from C") != null);
    try testing.expect(std.mem.find(u8, run.stderr, "from Zig") != null);
}
