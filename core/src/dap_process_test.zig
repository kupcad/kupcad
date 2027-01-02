//! `kupcad dap` as an editor runs it: the built binary, spoken to over its pipes, for whole
//! sessions, for its end with its client, and for what may be on its stdout.

const std = @import("std");
const testing = std.testing;
const options = @import("cli_test_options");
const process = @import("cli_process_test.zig");
const transcripts = @import("cli/dap_transcripts.zig");
const MAX_MESSAGE_BYTES = @import("cli/dap_protocol.zig").MAX_MESSAGE_BYTES;

const Conversation = process.Conversation;
const Sandbox = process.Sandbox;

/// How long the process may take to end once its client is gone: it gives the run half a
/// second. Above that for a loaded machine, and far below what the runs here would take.
const END_DEADLINE: std.Io.Duration = .fromSeconds(10);
/// More than any system's pipe holds unread.
const UNREAD_BYTES = 1024 * 1024;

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

/// How many files and folders are in `folder`.
fn filesIn(folder: []const u8) !usize {
    var dir = try std.Io.Dir.openDirAbsolute(testing.io, folder, .{ .iterate = true });
    defer dir.close(testing.io);
    var entries = dir.iterate();
    var count: usize = 0;
    while (try entries.next(testing.io)) |_| count += 1;
    return count;
}

test "kupcad dap: it ends with a client that stopped reading it, and leaves nothing behind" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.tmp.dir.writeFile(testing.io, .{ .sub_path = "busy.kup", .data = "puts(1)\nwhile true\n  puts(\"x\" * 1000)\nend\n" });
    const files = try filesIn(sb.path);
    // An answer that names it back, longer than what a pipe holds
    const unknown = "{\"seq\":3,\"type\":\"request\",\"command\":\"" ++ @as([UNREAD_BYTES]u8, @splat('x')) ++ "\"}";
    for ([_]enum { disconnects, closes }{ .disconnects, .closes }) |how| {
        errdefer std.debug.print("a client that {t}\n", .{how});
        var adapter: Conversation = undefined;
        try adapter.start(sb.path, &.{"dap"});
        errdefer if (adapter.child.id != null) adapter.child.kill(testing.io);
        try replay(&adapter,
            \\> {"seq":1,"type":"request","command":"launch","arguments":{"program":"$DIR/busy.kup"}}
            \\< "event":"initialized"
            \\> {"seq":2,"type":"request","command":"configurationDone"}
            \\< "output":"1\n
        , sb.path);
        // Nothing is read from here on
        try adapter.sendJson(unknown);
        switch (how) {
            .disconnects => try adapter.sendJson("{\"seq\":4,\"type\":\"request\",\"command\":\"disconnect\"}"),
            .closes => {
                adapter.child.stdin.?.close(testing.io);
                adapter.child.stdin = null;
            },
        }
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try adapter.endWithin(END_DEADLINE));
        try testing.expectEqual(files, try filesIn(sb.path));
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

/// A session that reads `value` of a script's variable.
const READS_A_VALUE =
    \\> {"seq":1,"type":"request","command":"launch","arguments":{"program":"$DIR/told.kup"}}
    \\< "event":"initialized"
    \\> {"seq":2,"type":"request","command":"configurationDone"}
    \\< "event":"stopped"
    \\> {"seq":3,"type":"request","command":"evaluate","arguments":{"expression":"told","context":"repl"}}
    \\< "result":"\"sesame\""
    \\> {"seq":4,"type":"request","command":"disconnect"}
    \\< "request_seq":4,"success":true
;

test "kupcad dap: the script's values are in its log only when asked for" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.tmp.dir.writeFile(testing.io, .{ .sub_path = "told.kup", .data = "told = \"ses\" + \"ame\"\ndebugger\ntold\n" });
    for ([_]struct { args: []const []const u8, requests: bool, values: bool }{
        .{ .args = &.{"dap"}, .requests = false, .values = false },
        .{ .args = &.{ "dap", "--trace", "requests" }, .requests = true, .values = false },
        .{ .args = &.{ "dap", "--trace", "values" }, .requests = true, .values = true },
    }) |case| {
        const log = try sb.tmp.dir.createFile(testing.io, "log", .{});
        {
            defer log.close(testing.io);
            var adapter: Conversation = undefined;
            try adapter.startLogged(sb.path, case.args, log);
            errdefer adapter.child.kill(testing.io);
            try replay(&adapter, READS_A_VALUE, sb.path);
            _ = try adapter.child.wait(testing.io);
        }
        const logged = try sb.tmp.dir.readFileAlloc(testing.io, "log", testing.allocator, .limited(1024 * 1024));
        defer testing.allocator.free(logged);
        try testing.expectEqual(case.requests, std.mem.find(u8, logged, "evaluate") != null);
        try testing.expectEqual(case.values, std.mem.find(u8, logged, "sesame") != null);
    }
}

test "kupcad dap: values given on its command line are the script's, a launch's own over them" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try sb.tmp.dir.writeFile(testing.io, .{ .sub_path = "sized.kup", .data = "puts(param(:width, default: 1), param(:depth, default: 1), param(:label, default: \"none\"))\n" });
    try sb.tmp.dir.writeFile(testing.io, .{ .sub_path = "given.json", .data = "{\"label\": \"lid\"}" });
    for ([_][2][]const u8{
        .{ "", "20\\n30\\nlid" },
        .{ ",\"params\":{}", "20\\n30\\nlid" },
        .{ ",\"params\":{\"depth\":7}", "20\\n7\\nlid" },
    }) |case| {
        var adapter: Conversation = undefined;
        try adapter.start(sb.path, &.{ "dap", "-p", "width=20", "-p", "depth=30", "-P", "given.json" });
        errdefer adapter.child.kill(testing.io);
        const session = try testing.allocator.print(
            \\> {{"seq":1,"type":"request","command":"launch","arguments":{{"program":"$DIR/sized.kup"{s}}}}}
            \\< "event":"initialized"
            \\> {{"seq":2,"type":"request","command":"configurationDone"}}
            \\< "output":"{s}\n"
            \\< "event":"terminated"
            \\> {{"seq":3,"type":"request","command":"disconnect"}}
            \\< "request_seq":3,"success":true
        , .{ case[0], case[1] });
        defer testing.allocator.free(session);
        try replay(&adapter, session, sb.path);
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try adapter.child.wait(testing.io));
    }
}

test "kupcad dap: a KUPCAD_MEMORY_LIMIT it can't take is refused before a session starts" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    var env = try testing.environ.createMap(testing.allocator);
    defer env.deinit();
    try env.put("KUPCAD_MEMORY_LIMIT", "lots");
    const run = try process.kupcadIn(sb.path, &.{"dap"}, &env);
    defer run.deinit();
    try testing.expectEqual(1, run.code);
    try testing.expect(std.mem.find(u8, run.stderr, "KUPCAD_MEMORY_LIMIT takes a size greater than zero") != null);
}

test "kupcad dap: a message too long is refused, and the session goes on" {
    var sb = try Sandbox.init();
    defer sb.deinit();
    try projectIn(&sb);
    var adapter: Conversation = undefined;
    try adapter.start(sb.path, &.{"dap"});
    errdefer adapter.child.kill(testing.io);
    const long = try testing.allocator.alloc(u8, MAX_MESSAGE_BYTES + 1);
    defer testing.allocator.free(long);
    @memset(long, ' ');
    try adapter.sendJson(long);
    const answer = try adapter.receiveJson();
    defer testing.allocator.free(answer);
    try testing.expect(std.mem.find(u8, answer, "a message longer than") != null);
    try replay(&adapter, transcripts.WHOLE, sb.path);
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try adapter.child.wait(testing.io));
}
