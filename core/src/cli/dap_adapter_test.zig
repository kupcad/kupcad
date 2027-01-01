//! The debug adapter's sessions: what it answers a client, and what it tells it unasked.

const std = @import("std");
const repeat = @import("../test_support.zig").repeat;
const variables = @import("../debug/variables.zig");
const testing = std.testing;
const dap_adapter = @import("dap_adapter.zig");
const debug_client = @import("dap_test_client.zig");
const TestClient = debug_client.TestClient;
const named = debug_client.named;
const expectText = debug_client.expectText;
const expectNumber = debug_client.expectNumber;
const transcripts = @import("dap_transcripts.zig");

/// main.kup, which imports lib.kup.
const PROJECT = transcripts.FILES;
const ENDLESS = "i = 0\nwhile true\n  i += 1\nend\n";
/// A tetrahedron without a side, which an import closes, and warns of.
const OPEN_MESH =
    \\solid open
    \\facet normal 0 0 0
    \\outer loop
    \\vertex 0 0 0
    \\vertex 0 1 0
    \\vertex 1 0 0
    \\endloop
    \\endfacet
    \\facet normal 0 0 0
    \\outer loop
    \\vertex 0 0 0
    \\vertex 1 0 0
    \\vertex 0 0 1
    \\endloop
    \\endfacet
    \\facet normal 0 0 0
    \\outer loop
    \\vertex 0 0 0
    \\vertex 0 0 1
    \\vertex 0 1 0
    \\endloop
    \\endfacet
    \\endsolid open
    \\
;
/// The longest an answer about any one value may be.
const MAX_ANSWER_BYTES = 256 * 1024;

test "adapter: a session of breakpoints in two files, steps, variables and an end" {
    var client: TestClient = undefined;
    try client.start(&PROJECT);
    defer client.deinit();
    try client.launch();
    // Nothing has compiled yet: their places are told once the files are
    const in_lib = (try client.breakAt("lib.kup", &.{2}))[0].object;
    try testing.expect(!in_lib.get("verified").?.bool);
    _ = try client.breakAt("main.kup", &.{4});
    _ = try client.ask("configurationDone", .{});
    const moved = (try client.event("breakpoint")).get("breakpoint").?.object;
    try testing.expect(moved.get("verified").?.bool);

    const first = try client.event("stopped");
    try expectText("breakpoint", first, "reason");
    try testing.expectEqual(in_lib.get("id").?.integer, first.get("hitBreakpointIds").?.array.items[0].integer);
    const frames = try client.frames();
    try expectText("twice", frames[0].object, "name");
    try expectNumber(2, frames[0].object, "line");
    try expectText(try client.path("lib.kup"), frames[0].object.get("source").?.object, "path");
    // The built-in between the two has no source
    try expectText("label", frames[2].object, "presentationHint");
    try testing.expect(frames[2].object.get("source") == null);
    try expectText("1", try named(try client.scope("Locals"), "n"), "value");

    _ = try client.goOn("next");
    try expectText("2", try named(try client.scope("Locals"), "r"), "value");
    try expectText("step", try client.goOn("stepOut"), "reason");
    _ = try client.breakAt("lib.kup", &.{});
    try expectText("breakpoint", try client.goOn("continue"), "reason");
    const sizes = try named(try client.scope("Globals"), "sizes");
    try expectNumber(2, sizes, "indexedVariables");
    try expectText("14", (try client.inside(sizes))[1].object, "value");
    try testing.expectEqual(@as(i64, 0), try client.runToEnd());
    try testing.expectEqualStrings("[12, 14]\n", (try client.output("stdout")).text);
}

test "adapter: a message it can't serve is answered, and the session goes on" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "x = 1\nx\n" }});
    defer client.deinit();
    try testing.expectEqualStrings("kupcad dap doesn't serve this request", try client.refusal("restartFrame", .{}));
    try testing.expectEqualStrings("the script isn't paused", try client.refusal("stackTrace", .{ .threadId = 1 }));
    try testing.expectEqualStrings("its arguments aren't the protocol's", try client.refusal("launch", .{ .program = 5 }));
    try testing.expectEqualStrings("'main.kup' is no absolute path", try client.refusal("launch", .{ .program = "main.kup" }));

    // Cut short, no request, nested past any the protocol has
    const deep = "{\"seq\":1,\"type\":\"request\",\"command\":\"threads\",\"arguments\":" ++ @as([200]u8, @splat('[')) ++ @as([200]u8, @splat(']')) ++ "}";
    for ([_][]const u8{ "{\"seq\":1,\"type\":\"requ", "[1, 2]", "", deep }) |json| {
        const before = client.messages.items.len;
        client.adapter.receive(json);
        try testing.expectEqual(before + 1, client.messages.items.len);
    }

    try client.launch();
    try testing.expectEqualStrings("the script is launched already", try client.refusal("launch", .{ .program = try client.path("main.kup") }));
    _ = try client.breakAt("main.kup", &.{2});
    _ = try client.runToPause();
    try testing.expectEqualStrings("not available", try client.refusal("variables", .{ .variablesReference = 99 }));
    try testing.expectEqualStrings("not available", try client.refusal("scopes", .{ .frameId = 99 }));
    try testing.expectEqualStrings("1", try client.evaluate("x", "watch"));
}

test "adapter: a script that can't be launched is refused with why, and another can be" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "x = 1\n" }});
    defer client.deinit();
    const why = try client.refusal("launch", .{ .program = try client.path("gone.kup") });
    try testing.expect(std.mem.find(u8, why, "gone.kup") != null);
    try client.launch();
}

test "adapter: a script that doesn't compile, and one that fails, tell why and end with 1" {
    for ([_][2][]const u8{ .{ "x = [1\n", "main.kup:2:1" }, .{ "x = 1\nraise \"bad\"\n", "RuntimeError: bad" } }) |case| {
        var client: TestClient = undefined;
        try client.start(&.{.{ .path = "main.kup", .text = case[0] }});
        defer client.deinit();
        try client.launch();
        _ = try client.ask("configurationDone", .{});
        try expectNumber(1, try client.event("exited"), "exitCode");
        _ = try client.event("terminated");
        errdefer std.debug.print("told:\n{s}\n", .{(client.output("stderr") catch unreachable).text});
        try testing.expect(std.mem.find(u8, (try client.output("stderr")).text, case[1]) != null);
    }
}

test "adapter: an uncaught error pauses where it is raised; a rescued one only when asked" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "begin\n  raise \"one\"\nrescue => e\n  e\nend\nraise \"two\"\n" }});
    defer client.deinit();
    try client.launch();
    _ = try client.ask("setExceptionBreakpoints", .{ .filters = .{ "uncaught", "raised" } });
    const first = try client.runToPause();
    try expectText("exception", first, "reason");
    try expectText("RuntimeError: one", first, "text");
    try expectText("always", try client.ask("exceptionInfo", .{ .threadId = 1 }), "breakMode");
    _ = try client.ask("setExceptionBreakpoints", .{ .filters = .{"uncaught"} });
    try expectText("RuntimeError: two", try client.goOn("continue"), "text");
    try expectNumber(6, (try client.frames())[0].object, "line");
    try testing.expectEqual(@as(i64, 1), try client.runToEnd());
}

test "adapter: the console changes the run, a hover runs nothing, a watch is cut at its cap" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "def loud(n)\n  puts(\"ran\")\n  n\nend\nx = 1\nputs(x)\n" }});
    defer client.deinit();
    try client.launch();
    _ = try client.breakAt("main.kup", &.{6});
    _ = try client.runToPause();
    try testing.expectEqualStrings("1", try client.evaluate("x", "hover"));
    try testing.expectEqualStrings("not available", try client.refusal("evaluate", .{ .expression = "loud(1)", .context = "hover" }));
    try testing.expectEqualStrings("", (try client.output("stdout")).text);
    try testing.expectEqualStrings("took too long: over 500 ms", try client.refusal("evaluate", .{ .expression = "while true\nend", .context = "watch" }));
    try testing.expectEqualStrings("5", try client.evaluate("x = 5", "repl"));
    _ = try client.event("invalidated");
    try testing.expectEqual(@as(i64, 0), try client.runToEnd());
    try testing.expectEqualStrings("5\n", (try client.output("stdout")).text);
}

test "adapter: a cancel ends the evaluation that runs, and one that waits, and the pause goes on" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "x = 1\nx\n" }});
    defer client.deinit();
    try client.launch();
    _ = try client.breakAt("main.kup", &.{2});
    _ = try client.runToPause();
    const running = try client.send("evaluate", .{ .expression = "while true\nend", .context = "repl" });
    const waiting = try client.send("evaluate", .{ .expression = "x", .context = "watch" });
    _ = try client.ask("cancel", .{ .requestId = waiting });
    try expectText("cancelled", try client.answerTo(waiting), "message");
    _ = try client.ask("cancel", .{ .requestId = running });
    try expectText("cancelled", try client.answerTo(running), "message");
    try testing.expectEqualStrings("1", try client.evaluate("x", "watch"));
}

test "adapter: a script that prints in a loop is paused at once, its output in few events" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "while true\n  puts(\"a line of some length, printed again and again\")\nend\n" }});
    defer client.deinit();
    try client.launch();
    _ = try client.ask("configurationDone", .{});
    _ = try client.event("output");
    try testing.expectEqualStrings("the script isn't paused", try client.refusal("stackTrace", .{ .threadId = 1 }));
    _ = try client.ask("pause", .{ .threadId = 1 });
    try expectText("pause", try client.event("stopped"), "reason");
    const printed = try client.output("stdout");
    try testing.expect(printed.events * 20 < std.mem.countScalar(u8, printed.text, '\n'));
    // Asked again while it is paused, it doesn't pause once more
    _ = try client.ask("pause", .{ .threadId = 1 });
    _ = try client.ask("continue", .{ .threadId = 1 });
    try testing.expectEqualStrings("the script isn't paused", try client.refusal("stackTrace", .{ .threadId = 1 }));
}

test "adapter: a huge string and a huge array are answered in bounded messages" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "long = \"0123456789ab\"\n23.times { |i| long = long + long }\nmany = (1..1_000_000).to_a\nmany\n" }});
    defer client.deinit();
    try client.launch();
    _ = try client.breakAt("main.kup", &.{4});
    _ = try client.runToPause();
    const from = client.messages.items.len;
    const many = try named(try client.scope("Globals"), "many");
    try expectNumber(1_000_000, many, "indexedVariables");
    const shown = try client.inside(many);
    try expectText("999000 more", shown[shown.len - 1].object, "value");
    const last = try client.ask("variables", .{ .variablesReference = many.get("variablesReference").?.integer, .start = 999_998, .count = 50 });
    try expectText("1000000", last.get("variables").?.array.items[1].object, "value");
    _ = try client.evaluate("long", "watch");
    for (client.messages.items[from..]) |message| try testing.expect(message.len < MAX_ANSWER_BYTES);
}

test "adapter: a shape's measures are worked out when asked for" {
    var client: TestClient = undefined;
    try client.start(&PROJECT);
    defer client.deinit();
    try client.launch();
    _ = try client.breakAt("main.kup", &.{6});
    _ = try client.runToPause();
    const volume = try named(try client.inside(try named(try client.scope("Globals"), "part")), "volume");
    try testing.expect(volume.get("presentationHint").?.object.get("lazy").?.bool);
    try expectText("8", (try client.inside(volume))[0].object, "value");
}

test "adapter: run without debugging, the script passes its breakpoints and can't be paused" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "x = param(:x, default: 1)\ndebugger\nputs(x)\n" }});
    defer client.deinit();
    _ = try client.ask("initialize", .{});
    _ = try client.ask("launch", .{ .program = try client.path("main.kup"), .noDebug = true, .params = .{ .x = 7 }, .unsaved = .{try client.path("main.kup")} });
    try expectText("main.kup has changes that aren't saved: the script runs as it is on disk.\n", try client.event("output"), "output");
    const refused = (try client.breakAt("main.kup", &.{3}))[0].object;
    try expectText("the script runs without debugging", refused, "message");
    try testing.expectEqualStrings("no debug run to pause", try client.refusal("pause", .{ .threadId = 1 }));
    _ = try client.ask("configurationDone", .{});
    try expectNumber(0, try client.event("exited"), "exitCode");
    try testing.expectEqualStrings("7\n", (try client.output("stdout")).text);
}

test "adapter: a client that counts from 0 is told lines and columns from 0" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "x = 1\nx\n" }});
    defer client.deinit();
    _ = try client.ask("initialize", .{ .linesStartAt1 = false, .columnsStartAt1 = false });
    _ = try client.ask("launch", .{ .program = try client.path("main.kup") });
    _ = try client.event("initialized");
    _ = try client.breakAt("main.kup", &.{1});
    _ = try client.runToPause();
    const top = (try client.frames())[0].object;
    try expectNumber(1, top, "line");
    try expectNumber(0, top, "column");
    const places = try client.ask("breakpointLocations", .{ .source = .{ .path = try client.path("main.kup") }, .line = 0, .endLine = 1 });
    try testing.expectEqual(@as(usize, 2), places.get("breakpoints").?.array.items.len);
    try testing.expectEqual(@as(usize, 1), (try client.ask("loadedSources", .{})).get("sources").?.array.items.len);
}

test "adapter: a breakpoint outside the project is unverified, one set while running is hit" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = ENDLESS }});
    defer client.deinit();
    try client.launch();
    const outside = try client.ask("setBreakpoints", .{ .source = .{ .path = "/nowhere/else.kup" }, .breakpoints = .{.{ .line = 1 }} });
    try expectText("no file of the script's project", outside.get("breakpoints").?.array.items[0].object, "message");
    _ = try client.ask("configurationDone", .{});
    _ = try client.ask("pause", .{ .threadId = 1 });
    _ = try client.event("stopped");
    _ = try client.ask("continue", .{ .threadId = 1 });
    try testing.expect((try client.breakAt("main.kup", &.{3}))[0].object.get("verified").?.bool);
    try expectText("breakpoint", try client.event("stopped"), "reason");
}

test "adapter: a client that is done ends a run that wouldn't, paused or not" {
    for ([_]bool{ false, true }) |pauses| {
        var client: TestClient = undefined;
        try client.start(&.{.{ .path = "main.kup", .text = ENDLESS }});
        defer client.deinit();
        try client.launch();
        _ = try client.ask("configurationDone", .{});
        if (pauses) {
            _ = try client.ask("pause", .{ .threadId = 1 });
            _ = try client.event("stopped");
        }
        _ = try client.ask("terminate", .{});
        try expectNumber(1, try client.event("exited"), "exitCode");
        _ = try client.event("terminated");
        // The client ended it: nothing failed
        try testing.expectEqualStrings("", (try client.output("stderr")).text);
    }
}

test "adapter: an end before the script ran is told as any other" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = ENDLESS }});
    defer client.deinit();
    try client.launch();
    _ = try client.ask("terminate", .{});
    _ = try client.event("terminated");
}

test "adapter: a cancel right behind its evaluation ends it, however far it has come" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "x = 1\nx\n" }});
    defer client.deinit();
    try client.launch();
    _ = try client.breakAt("main.kup", &.{2});
    _ = try client.runToPause();
    const began = std.Io.Clock.now(.awake, testing.io);
    for (0..100) |_| {
        const typed = try client.send("evaluate", .{ .expression = "while true\nend", .context = "repl" });
        _ = try client.ask("cancel", .{ .requestId = typed });
        try expectText("cancelled", try client.answerTo(typed), "message");
        // What comes after isn't ended by it
        try testing.expectEqualStrings("1", try client.evaluate("x", "watch"));
    }
    // One that was lost would have run its ten seconds
    try testing.expect(began.durationTo(std.Io.Clock.now(.awake, testing.io)).toMilliseconds() < 10_000);
}

test "adapter: breakpoints set as their file compiles are told before any event about them" {
    // The file compiles on the VM's thread before, while or after they are set
    for (0..20) |_| {
        var client: TestClient = undefined;
        try client.start(&PROJECT);
        defer client.deinit();
        try client.launch();
        _ = try client.send("configurationDone", .{});
        _ = try client.breakAt("lib.kup", &.{ 2, 3 });
        client.adapter.stop();
        _ = try client.event("terminated");

        var told = false;
        for (client.messages.items) |json| {
            const message = (try std.json.parseFromSliceLeaky(std.json.Value, client.arena.allocator(), json, .{})).object;
            if (message.get("command")) |command| told = told or std.mem.eql(u8, command.string, "setBreakpoints");
            const event = message.get("event") orelse continue;
            if (std.mem.eql(u8, event.string, "breakpoint")) try testing.expect(told);
        }
    }
}

test "adapter: many breakpoints in a long script are set at once" {
    const lines = 5_000;
    var text: std.Io.Writer.Allocating = .init(testing.allocator);
    defer text.deinit();
    for (0..lines) |i| try text.writer.print("x = {d}\n", .{i});
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = text.written() }});
    defer client.deinit();
    try client.launch();
    _ = try client.breakAt("main.kup", &.{lines});
    _ = try client.runToPause();
    var every_tenth: [lines / 10]u32 = undefined;
    for (&every_tenth, 0..) |*line, i| line.* = @intCast(10 * i + 1);
    const set = try client.breakAt("main.kup", &every_tenth);
    for (set, every_tenth) |breakpoint, line| try expectNumber(line, breakpoint.object, "line");
}

test "adapter: the stack by parts, and an expression in the frame it names" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "class Box\n  def initialize\n    @size = 4\n  end\n  def open(n)\n    n\n  end\nend\nwidth = 3\n[1].each { |x| Box.new.open(x + 1) }\n" }});
    defer client.deinit();
    try client.launch();
    _ = try client.breakAt("main.kup", &.{6});
    _ = try client.runToPause();
    const whole = try client.ask("stackTrace", .{ .threadId = 1 });
    try expectNumber(4, whole, "totalFrames"); // open, the block, each, the script
    const part = (try client.ask("stackTrace", .{ .threadId = 1, .startFrame = 1, .levels = 2 })).get("stackFrames").?.array.items;
    try testing.expectEqual(@as(usize, 2), part.len);
    try expectText("block", part[0].object, "name");
    try expectText("each", part[1].object, "name");
    // The built-in's line holds nothing
    const none = try client.ask("scopes", .{ .frameId = part[1].object.get("id").?.integer });
    try testing.expectEqual(@as(usize, 0), none.get("scopes").?.array.items.len);

    const block = part[0].object.get("id").?.integer;
    try expectText("13", try client.ask("evaluate", .{ .expression = "x + width * 4", .frameId = block, .context = "repl" }), "result");
    try expectText("4", try named(try client.scope("self"), "@size"), "value");
    try testing.expectEqualStrings("4", try client.evaluate("@size", "hover"));
    try testing.expectEqualStrings("not available", try client.refusal("evaluate", .{ .expression = "n", .frameId = 99 }));
}

test "adapter: a value is looked into level by level, and a name made at the pause is listed" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "m = { a: [1, { b: 2 }], \"c\" => 1..3 }\nm\nm\n" }});
    defer client.deinit();
    try client.launch();
    _ = try client.breakAt("main.kup", &.{2});
    _ = try client.runToPause();
    const m = try client.inside(try named(try client.scope("Globals"), "m"));
    const inner = (try client.inside(m[0].object))[1].object;
    try expectText("2", (try client.inside(inner))[0].object, "value");
    try expectText("3", try named(try client.inside(m[1].object), "last"), "value");
    _ = try client.evaluate("made = [7]", "repl");
    try expectText("7", (try client.inside(try named(try client.scope("This Pause"), "made")))[0].object, "value");
    // A step later, its references and what was made there are gone
    _ = try client.goOn("next");
    try testing.expectEqualStrings("not available", try client.refusal("variables", .{ .variablesReference = m[0].object.get("variablesReference").?.integer }));
    try testing.expectError(error.NoSuchScope, client.scope("This Pause"));
}

test "adapter: a run past its time limit says so, the time at a pause not counted" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "debugger\nputs(\"on\")\nwhile true\nend\n" }});
    defer client.deinit();
    try client.environ.put("KUPCAD_TIMEOUT", "300ms");
    try client.launch();
    try expectText("Paused at a debugger call", try client.runToPause(), "description");
    try testing.io.sleep(.fromMilliseconds(400), .awake);
    try testing.expectEqual(@as(i64, 1), try client.runToEnd());
    try testing.expectEqualStrings("on\n", (try client.output("stdout")).text);
    try testing.expect(std.mem.find(u8, (try client.output("stderr")).text, "Time limit: the run took longer than 300 ms") != null);
}

test "adapter: a warning is told as it is made, before the run goes on" {
    var client: TestClient = undefined;
    try client.start(&.{
        .{ .path = "main.kup", .text = "import part from \"./open.stl\"\ndebugger\nputs(1)\n" },
        .{ .path = "open.stl", .text = OPEN_MESH },
    });
    defer client.deinit();
    try client.launch();
    _ = try client.runToPause();
    try testing.expect(std.mem.startsWith(u8, (try client.output("stderr")).text, "warning: "));
    try testing.expectEqual(@as(i64, 0), try client.runToEnd());
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, (try client.output("stderr")).text, "warning:"));
}

test "adapter: a run that ends while its output is being sent is told whole, and as over" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "puts(\"first\")\ni = 0\nwhile i < 400000\n  i += 1\nend\n" }});
    defer client.deinit();
    // Longer than the script runs, which prints nothing more that would wait for it
    client.reads_output_in = .fromMilliseconds(1500);
    try client.launch();
    _ = try client.ask("configurationDone", .{});
    try expectNumber(0, try client.event("exited"), "exitCode");
    _ = try client.event("terminated");
    try testing.expectEqualStrings("first\n", (try client.output("stdout")).text);
}

test "adapter: what waits as the run is ended is answered" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "x = 1\nx\n" }});
    defer client.deinit();
    try client.launch();
    _ = try client.breakAt("main.kup", &.{2});
    _ = try client.runToPause();
    const endless = try client.send("evaluate", .{ .expression = "while true\nend", .context = "repl" });
    const stack = try client.send("stackTrace", .{ .threadId = 1 });
    const watch = try client.send("evaluate", .{ .expression = "x", .context = "watch" });
    _ = try client.ask("terminate", .{});
    for ([_]i64{ endless, stack, watch }) |request| try testing.expect(!(try client.answerTo(request)).get("success").?.bool);
    try expectText("the run has ended", try client.answerTo(watch), "message");
    _ = try client.event("terminated");
}

test "adapter: the errors to stop at may be set before the launch" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "raise \"no\"\n" }});
    defer client.deinit();
    _ = try client.ask("setExceptionBreakpoints", .{ .filters = .{"uncaught"} });
    try client.launch();
    try expectText("exception", try client.runToPause(), "reason");
}

test "adapter: what an evaluation prints is sent before its answer, and a long message is cut between characters" {
    var client: TestClient = undefined;
    try client.start(&.{.{ .path = "main.kup", .text = "def loud(n)\n  puts(\"ran\")\n  n\nend\nraise \"" ++ comptime ("x" ++ repeat("é", variables.MAX_SHOWN_BYTES)) ++ "\"\n" }});
    defer client.deinit();
    try client.launch();
    _ = try client.ask("setExceptionBreakpoints", .{ .filters = .{"uncaught"} });
    const text = (try client.runToPause()).get("text").?.string;
    try testing.expect(std.mem.endsWith(u8, text, "é"));
    try testing.expectEqualStrings("2", try client.evaluate("loud(2)", "repl"));
    try testing.expectEqualStrings("ran\n", (try client.output("stdout")).text);
    try testing.expectEqual(@as(i64, 1), try client.runToEnd());
}

test "adapter: a disconnect is the client's last message, and nothing else is" {
    const deep = "{\"type\":\"request\",\"command\":\"disconnect\",\"arguments\":" ++ @as([200]u8, @splat('[')) ++ @as([200]u8, @splat(']')) ++ "}";
    for ([_]struct { json: []const u8, last: bool }{
        .{ .json = "{\"seq\":4,\"type\":\"request\",\"command\":\"disconnect\"}", .last = true },
        .{ .json = "{\"arguments\":{\"restart\":false,\"list\":[1,{}]},\"command\":\"disconnect\",\"type\":\"request\",\"seq\":4}", .last = true },
        .{ .json = "{\"seq\":4,\"type\":\"request\",\"command\":\"terminate\"}", .last = false },
        .{ .json = "{\"seq\":4,\"type\":\"event\",\"command\":\"disconnect\"}", .last = false },
        .{ .json = "{\"seq\":4,\"type\":\"request\",\"command\":\"evaluate\",\"arguments\":{\"expression\":\"disconnect\",\"command\":\"disconnect\"}}", .last = false },
        .{ .json = deep, .last = false },
        .{ .json = "{\"type\":\"request\",\"command\":\"disconn", .last = false },
        .{ .json = "", .last = false },
    }) |case| {
        errdefer std.debug.print("message: {s}\n", .{case.json});
        try testing.expectEqual(case.last, dap_adapter.isLast(testing.allocator, case.json));
    }
}
