//! Drives the LSP `Handler` the way an editor does, through a transport that keeps every
//! message the server sends.

const std = @import("std");
const testing = std.testing;
const lsp = @import("lsp");
const Handler = @import("lsp.zig").Handler;
const Attention = @import("../vm/attention.zig").Attention;
const documentPath = @import("lsp.zig").documentPath;
const documentPathOn = @import("lsp.zig").documentPathOn;
const fileUri = @import("lsp.zig").fileUri;
const SET_PARAMS_COMMAND = @import("lsp.zig").SET_PARAMS_COMMAND;
const PREVIEW_COMMAND = @import("lsp.zig").PREVIEW_COMMAND;
const Viewport = @import("lsp.zig").Viewport;
const preferredViewportPort = @import("lsp.zig").preferredViewportPort;
const VIEWPORT_PORT_ENV = @import("lsp.zig").VIEWPORT_PORT_ENV;
const DEFAULT_VIEWPORT_PORT = @import("viewport_ws.zig").DEFAULT_PORT;
const FILE_NAME = @import("config.zig").FILE_NAME;
const limits = @import("../core/limits.zig");
const kernel = @import("../kernel/kernel.zig");
const SessionPreview = @import("lsp_preview.zig").SessionPreview;
const test_support = @import("../test_support.zig");

const URI = "file:///work/part.kup";
const LIB_URI = "file:///work/lib.kup";
const MAIN_URI = "file:///work/main.kup";

/// An editor that watches files for the server by paths relative to a folder.
const WATCHING_EDITOR: lsp.types.ClientCapabilities = .{ .workspace = .{
    .didChangeWatchedFiles = .{ .dynamicRegistration = true, .relativePatternSupport = true },
} };
/// An editor that shows the progress of work the server starts.
const PROGRESS_EDITOR: lsp.types.ClientCapabilities = .{ .window = .{ .workDoneProgress = true } };
/// A run that ends only when it is stopped (or at the interactive instruction limit).
const ENDLESS = "n = 0\nwhile true\n  n += 1\nend\n";
const READS_SIZE = "import size from \"./size.json\"\ncube(size[:side])\n";

/// Collects what the server writes; reading ends the stream (the handler is called directly).
const Outbox = struct {
    transport: lsp.Transport = .{ .vtable = &.{ .readJsonMessage = read, .writeJsonMessage = write } },
    messages: std.ArrayList([]u8) = .empty,
    /// Whether the editor has gone: a write fails as one to a closed pipe does.
    broken: bool = false,
    /// Set when the server says a build's progress began: the edit an editor would send,
    /// which stops the build (written on the task that tells of the build).
    cancel_on_begin: ?*Attention = null,

    fn read(_: *lsp.Transport, _: std.Io, _: std.mem.Allocator) lsp.Transport.ReadError![]u8 {
        return error.EndOfStream;
    }

    fn write(transport: *lsp.Transport, _: std.Io, json: []const u8) lsp.Transport.WriteError!void {
        const self: *Outbox = @alignCast(@fieldParentPtr("transport", transport));
        if (self.broken) return error.BrokenPipe;
        const copy = testing.allocator.dupe(u8, json) catch @panic("OOM");
        self.messages.append(testing.allocator, copy) catch @panic("OOM");
        if (self.cancel_on_begin) |cancel| if (std.mem.find(u8, json, "\"kind\":\"begin\"") != null) cancel.endRun();
    }

    /// The method of each message from the `from`th on, and for `$/progress` its kind
    /// (`$/progress begin`), in `arena`.
    fn methodsFrom(self: *const Outbox, arena: std.mem.Allocator, from: usize) ![]const []const u8 {
        var methods: std.ArrayList([]const u8) = .empty;
        for (self.messages.items[from..]) |json| {
            const message = try std.json.parseFromSliceLeaky(struct { method: ?[]const u8 = null, params: ?struct { value: ?struct { kind: []const u8 } = null } = null }, arena, json, .{ .ignore_unknown_fields = true });
            const method = message.method orelse "(response)";
            const kind = if (message.params) |p| if (p.value) |v| v.kind else null else null;
            try methods.append(arena, if (kind) |k| try std.fmt.allocPrint(arena, "{s} {s}", .{ method, k }) else method);
        }
        return methods.items;
    }

    fn deinit(self: *Outbox) void {
        for (self.messages.items) |m| testing.allocator.free(m);
        self.messages.deinit(testing.allocator);
    }

    fn last(self: *const Outbox) []const u8 {
        return self.messages.items[self.messages.items.len - 1];
    }
};

/// A server with no viewport, running its scripts in this process, its documents only in
/// memory. Lives in place: the handler keeps pointers to the rest.
const Server = struct {
    preview: SessionPreview,
    outbox: Outbox,
    handler: Handler,
    arena: std.heap.ArenaAllocator,

    fn init(self: *Server) !void {
        try self.initReading(false);
    }

    /// `read_workspace`: imports read the files in the workspace folder `initialize` names.
    fn initReading(self: *Server, read_workspace: bool) !void {
        try self.preview.init(testing.allocator, testing.io, read_workspace);
        self.outbox = .{};
        self.handler = Handler.init(testing.allocator, testing.io, &self.outbox.transport, self.preview.preview(), null);
        self.arena = std.heap.ArenaAllocator.init(testing.allocator);
    }

    fn deinit(self: *Server) void {
        self.arena.deinit();
        self.handler.deinit();
        self.outbox.deinit();
        self.preview.deinit();
    }

    fn open(self: *Server, uri: []const u8, text: []const u8) !void {
        try self.handler.@"textDocument/didOpen"(self.arena.allocator(), .{
            .textDocument = .{ .uri = uri, .languageId = .{ .custom_value = "kupcad" }, .version = 1, .text = text },
        });
    }

    fn change(self: *Server, uri: []const u8, text: []const u8) !void {
        const changes = [_]lsp.types.TextDocument.ContentChangeEvent{
            .{ .text_document_content_change_whole_document = .{ .text = text } },
        };
        try self.handler.@"textDocument/didChange"(self.arena.allocator(), .{
            .textDocument = .{ .uri = uri, .version = 2 },
            .contentChanges = &changes,
        });
    }

    /// What the inbox does once the editor goes quiet.
    fn settle(self: *Server) void {
        if (self.handler.preview_pending) self.handler.evaluatePreview();
    }

    /// The markdown the server answers a hover at `line`, `character` with.
    fn hover(self: *Server, uri: []const u8, line: u32, character: u32) ?[]const u8 {
        const answer = self.handler.@"textDocument/hover"(self.arena.allocator(), .{
            .textDocument = .{ .uri = uri },
            .position = .{ .line = line, .character = character },
        }) orelse return null;
        return answer.contents.markup_content.value;
    }

    fn close(self: *Server, uri: []const u8) !void {
        try self.handler.@"textDocument/didClose"(self.arena.allocator(), .{ .textDocument = .{ .uri = uri } });
    }

    /// The editor saw the watched file at `uri` change on disk.
    fn changeWatched(self: *Server, uri: []const u8) !void {
        const changes = [_]lsp.types.workspace.FileSystemWatcher.Event{.{ .uri = uri, .type = .Changed }};
        try self.handler.@"workspace/didChangeWatchedFiles"(self.arena.allocator(), .{ .changes = &changes });
    }

    /// How many of the messages the server sent hold `text`.
    fn sent(self: *const Server, text: []const u8) usize {
        var count: usize = 0;
        for (self.outbox.messages.items) |m| count += @intFromBool(std.mem.find(u8, m, text) != null);
        return count;
    }

    /// The editor runs `kupcad.setParams` with `arguments` (JSON text of the arguments' array).
    fn setParams(self: *Server, arguments: []const u8) !void {
        return self.command(SET_PARAMS_COMMAND, arguments);
    }

    /// The editor runs the server's `name` with `arguments` (JSON text of the arguments' array).
    fn command(self: *Server, name: []const u8, arguments: []const u8) !void {
        const arena = self.arena.allocator();
        const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena, arguments, .{});
        _ = try self.handler.@"workspace/executeCommand"(arena, .{ .command = name, .arguments = parsed.array.items });
    }

    fn volumeOf(self: *Server, module_path: []const u8) !f64 {
        const id = self.preview.session.workspace.path_to_id.get(module_path) orelse return error.TestExpectedModule;
        return kernel.volume(self.preview.session.nodes.items[@backingInt(id)].cached_handle orelse return error.TestExpectedModel);
    }
};

test "LSP: editing a document logs nothing above debug" {
    // The runner fails a test that logs an error and prints its warnings: the handler used
    // to log every message it handled, and a script's own errors, at error level.
    var server: Server = undefined;
    try server.init();
    defer server.deinit();

    try server.open(URI, "cube(10)\n");
    server.settle();
    try server.change(URI, "cube(\n"); // doesn't parse
    server.settle();
    // The failure reaches the editor as a diagnostic, not the log.
    try testing.expect(std.mem.find(u8, server.outbox.last(), "publishDiagnostics") != null);
    try testing.expect(std.mem.find(u8, server.outbox.last(), "\"severity\":1") != null);
    try server.change(URI, "undefined_thing(1)\n"); // doesn't run
    server.preview.session.vm.mute_errors = true; // its runtime error would print to the test log
    server.settle();
    // A runtime error is the preview's to report, not a diagnostic: the document is clean.
    try testing.expect(std.mem.find(u8, server.outbox.last(), "\"diagnostics\":[]") != null);
    try server.change(URI, "cube(20)\n");
    server.settle();
    try testing.expect(std.mem.find(u8, server.outbox.last(), "\"diagnostics\":[]") != null);
    try server.close(URI);
}

test "LSP: closing a document clears its diagnostics and forgets its module" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();

    try server.open(URI, "cube(-1)\n"); // nonpositive-size
    try testing.expect(std.mem.find(u8, server.outbox.last(), "nonpositive-size") != null);
    try testing.expectEqual(@as(usize, 1), server.preview.session.workspace.modules.items.len);

    try server.close(URI);
    // An editor keeps showing what it was last sent for a closed file.
    try testing.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{\"uri\":\"" ++ URI ++ "\",\"diagnostics\":[]}}",
        server.outbox.last(),
    );
    try testing.expectEqual(@as(usize, 0), server.preview.session.workspace.modules.items.len);
    try testing.expectEqual(@as(usize, 0), server.preview.session.nodes.items.len);
    try testing.expectError(error.FileNotFound, server.preview.documents.vfs().readFile(testing.allocator, "/work/part.kup"));

    // Opening it again starts over.
    try server.open(URI, "cube(1)\n");
    try testing.expectEqual(@as(usize, 1), server.preview.session.workspace.modules.items.len);
}

test "LSP: a document opened as the editor goes is held once, and freed once" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();

    server.outbox.broken = true;
    // Its diagnostics can't be sent: the document is still held, and the server's end frees it
    try testing.expectError(error.BrokenPipe, server.open(URI, "cube(1)\n"));
    try testing.expect(server.handler.files.contains(URI));
}

test "LSP: of a change's several texts the last is the document's" {
    // The first was taken: an editor that sends two whole texts in one change left the
    // server with the older
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    try server.open(URI, "cube(1)\n");
    const changes = [_]lsp.types.TextDocument.ContentChangeEvent{
        .{ .text_document_content_change_whole_document = .{ .text = "cube(2)\n" } },
        .{ .text_document_content_change_whole_document = .{ .text = "cube(3)\n" } },
    };
    try server.handler.@"textDocument/didChange"(server.arena.allocator(), .{
        .textDocument = .{ .uri = URI, .version = 2 },
        .contentChanges = &changes,
    });
    try testing.expectEqualStrings("cube(3)\n", server.handler.files.get(URI).?.source);
}

test "LSP: documentPath reads file URIs and nothing else" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("/work/part.kup", (try documentPath(a, URI)).?);
    try testing.expectEqualStrings("/work/my part.kup", (try documentPath(a, "file:///work/my%20part.kup")).?);
    try testing.expect(try documentPath(a, "untitled:Untitled-1") == null);
}

test "LSP: a Windows drive's file URI is its path, and its path that URI" {
    // Windows-only code that no CI runner ran: the drive letter is the path's start, not a
    // folder under the root, both ways (go to definition of a module outside the workspace)
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("C:/dir/part.kup", (try documentPathOn(.windows, a, "file:///C:/dir/part.kup")).?);
    // VS Code writes the colon as %3A
    try testing.expectEqualStrings("c:/My Parts/a.kup", (try documentPathOn(.windows, a, "file:///c%3A/My%20Parts/a.kup")).?);
    try testing.expectEqualStrings("/work/part.kup", (try documentPathOn(.windows, a, "file:///work/part.kup")).?);
    try testing.expectEqualStrings("/C:/dir/part.kup", (try documentPathOn(.linux, a, "file:///C:/dir/part.kup")).?);

    try testing.expectEqualStrings("file:///C:/dir/my%20part.kup", (try fileUri(.windows, a, "C:/dir/my part.kup")).?);
    try testing.expectEqualStrings("C:/dir/my part.kup", (try documentPathOn(.windows, a, (try fileUri(.windows, a, "C:/dir/my part.kup")).?)).?);
    try testing.expectEqualStrings("file:///work/my%20part.kup", (try fileUri(.linux, a, "/work/my part.kup")).?);
    try testing.expectEqualStrings("file:///work/part.kup", (try fileUri(.windows, a, "/work/part.kup")).?);
    // Relative: joined to the workspace folder by the caller
    try testing.expect(try fileUri(.windows, a, "parts/lib.kup") == null);
    try testing.expect(try fileUri(.linux, a, "C:/dir/part.kup") == null);
}

test "LSP: diagnostics follow the .kupcad.json nearest the document, not the cwd" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "parts");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = FILE_NAME, .data = "{ \"lint\": { \"unused-variable\": \"error\" } }" });
    var names = std.heap.ArenaAllocator.init(testing.allocator);
    defer names.deinit();
    const uri = try uriIn(names.allocator(), tmp, "parts/part.kup");

    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    try server.open(uri, "def f\n  spare = 1\n  2\nend\nf\n");
    // LSP severity 1 is an error: the project's level, where the default is a warning.
    try testing.expect(std.mem.find(u8, server.outbox.last(), "\"severity\":1,") != null);
    try testing.expect(std.mem.find(u8, server.outbox.last(), "unused-variable") != null);
    // The code links to the rule's documentation
    try testing.expect(std.mem.find(u8, server.outbox.last(), "\"codeDescription\":{\"href\":\"https://docs.kupcad.org/reference/tooling/lint-rules/#unused-variable\"}") != null);
}

test "LSP: a script that never ends doesn't hang the server" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    try testing.expectEqual(limits.INTERACTIVE_INSTRUCTION_LIMIT, server.preview.session.vm.hooks.limit);

    // The same stop, sooner, so the test is quick.
    server.preview.session.vm.hooks.setLimit(10_000);
    server.preview.session.vm.mute_errors = true;
    try server.open(URI, "n = 0\nwhile true\n  n += 1\nend\n");
    server.settle(); // returns: the evaluation gave up
    try testing.expect(server.preview.session.nodes.items[0].is_stale);
}

test "LSP: edits are evaluated once, when the editor goes quiet" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();

    try server.open(URI, "cube(1)\n");
    try server.change(URI, "cube(2)\n");
    try server.change(URI, "cube(3)\n");
    // Each keystroke used to evaluate the whole model before the next one was read.
    try testing.expect(server.handler.preview_pending);
    try testing.expect(server.preview.session.nodes.items[0].cached_handle == null);

    server.settle();
    try testing.expect(!server.handler.preview_pending);
    try testing.expectApproxEqAbs(@as(f64, 27.0), kernel.volume(server.preview.session.nodes.items[0].cached_handle.?), 1e-9);
}

test "LSP: hovering a document that doesn't compile neither runs it nor logs an error" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();

    // Assigning to a built-in is a compile error. The hover logged it as an error, then ran
    // the half-compiled chunk, which crashed the VM (an assertion; undefined in release).
    try server.open(URI, "cube = 5\nx = 1\n");
    const answer = server.handler.@"textDocument/hover"(server.arena.allocator(), .{
        .textDocument = .{ .uri = URI },
        .position = .{ .line = 1, .character = 0 },
    });
    // The variable is described from the syntax alone; no run happened.
    try testing.expect(std.mem.find(u8, answer.?.contents.markup_content.value, "(variable) x") != null);
    try testing.expect(std.mem.find(u8, answer.?.contents.markup_content.value, "Volume") == null);
    try testing.expect(server.preview.hover == null);
}

test "LSP: open documents import each other, and one previewed again runs with its import's edit" {
    // Documents were known by their URIs, which no import names: an import read the file
    // from wherever the server started, never the open (unsaved) one, and editing it
    // left the files importing it stale.
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = .{}, .rootUri = "file:///work" });

    try server.open("file:///work/parts/hw.kup", "def bolt\n  cube(2)\nend\nexport bolt\n");
    try server.open("file:///work/parts/main.kup", "import { bolt } from \"./hw.kup\"\nbolt()\n");
    server.settle();
    const main_id = server.preview.session.workspace.path_to_id.get("parts/main.kup") orelse return error.TestExpectedModule;
    const hw_id = server.preview.session.workspace.path_to_id.get("parts/hw.kup") orelse return error.TestExpectedModule;
    try testing.expectEqualSlices(@TypeOf(hw_id), &.{hw_id}, server.preview.session.workspace.modules.items[@backingInt(main_id)].deps.items);
    try testing.expectApproxEqAbs(@as(f64, 8), kernel.volume(server.preview.session.nodes.items[@backingInt(main_id)].cached_handle.?), 1e-9);

    // The edited document is the one previewed, and runs with what it imports; its importer
    // runs with the edit once it is previewed again
    try server.change("file:///work/parts/hw.kup", "def bolt\n  cube(3)\nend\nexport bolt\n");
    server.settle();
    try testing.expect(server.preview.session.nodes.items[@backingInt(main_id)].is_stale);
    try server.change("file:///work/parts/main.kup", "import { bolt } from \"./hw.kup\"\nbolt()\n");
    server.settle();
    try testing.expectApproxEqAbs(@as(f64, 27), kernel.volume(server.preview.session.nodes.items[@backingInt(main_id)].cached_handle.?), 1e-9);
}

test "LSP: a document that doesn't parse doesn't stop the preview of another" {
    // The preview ran every open document, and stopped at the first that failed
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = .{}, .rootUri = "file:///work" });
    try server.open("file:///work/part.kup", "cube(1)\n");
    try server.open("file:///work/broken.kup", "cube(\n");
    try server.change("file:///work/part.kup", "cube(2)\n");
    server.settle();
    try testing.expectApproxEqAbs(@as(f64, 8), try server.volumeOf("part.kup"), 1e-9);
}

test "LSP: hovers are answered from one run of the document, until something changes" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    try server.open(URI, "a = cube(2)\nb = a.translate(1, 0, 0)\n");

    try testing.expect(std.mem.find(u8, server.hover(URI, 0, 0).?, "**Volume:** `8.00`") != null);
    const revision = server.preview.session.global_revision;
    // It used to run the whole document again for each hover.
    try testing.expect(std.mem.find(u8, server.hover(URI, 1, 0).?, "**Volume:** `8.00`") != null);
    try testing.expectEqual(revision, server.preview.session.global_revision);

    // An edit (here, or in a file it imports) makes the next hover run it again.
    try server.change(URI, "a = cube(3)\n");
    try testing.expect(server.preview.hover == null);
    try testing.expect(std.mem.find(u8, server.hover(URI, 0, 0).?, "**Volume:** `27.00`") != null);
}

test "LSP: a hover reads the preview's run, and never makes a call again" {
    // The first hover after an edit ran the document again in a VM of its own, which nothing
    // could stop, and a hovered call was made again at each hover: `add` pushed again
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    try server.open(URI, "parts = []\ndef add(x)\n  parts.push(x)\n  parts.length.to_s\nend\nadd(cube(1))\nn = add(cube(1))\nb = cube(2)\nsphere(1)\n");
    server.settle();
    const revision = server.preview.session.global_revision;
    // A call whose value the run kept nowhere has no facts
    for (0..3) |_| try testing.expect(std.mem.find(u8, server.hover(URI, 5, 0).?, "(String)") == null);
    // A call assigned whole is its variable's value: made again after those, it would say 5
    try testing.expect(std.mem.find(u8, server.hover(URI, 6, 4).?, "*(String)* `\"2\"`") != null);
    try testing.expect(std.mem.find(u8, server.hover(URI, 7, 4).?, "**Volume:** `8.00`") != null);
    // The last statement is the run's value
    try testing.expect(std.mem.find(u8, server.hover(URI, 8, 0).?, "3D Solid") != null);
    // The preview's run, not one of its own
    try testing.expectEqual(revision, server.preview.session.global_revision);
}

test "LSP: a hover's run stops on a cancel, and the next hover runs it again" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    try server.open(URI, "a = cube(2)\n");
    // As the inbox does when the editor cancels the hover, or edits, while it runs
    server.preview.session.vm.attention.endRun();
    try testing.expect(std.mem.find(u8, server.hover(URI, 0, 0).?, "Volume") == null);
    try testing.expect(server.preview.hover == null);
    server.preview.session.vm.attention.beginRun();
    try testing.expect(std.mem.find(u8, server.hover(URI, 0, 0).?, "**Volume:** `8.00`") != null);
}

test "LSP: a string's value is shown in a code span no backtick in it can end" {
    // It went in single backticks: one in the string closed the span, and what followed was
    // read as Markdown and HTML
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    try server.open(URI, "s = \"a`` <img src=x> `b\"\n");
    try testing.expect(std.mem.find(u8, server.hover(URI, 0, 0).?, "*(String)* ```\"a`` <img src=x> `b\"```") != null);
}

test "LSP: a hover counts a solid's vertices and faces without building its mesh" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    try server.open(URI, "a = cube(2)\n");
    try testing.expect(std.mem.find(u8, server.hover(URI, 0, 0).?, "**Topology:** `8` Vertices, `12` Faces") != null);
}

test "LSP: hovering the last token of a document, and past it, finds the right token" {
    // Tokens are found by binary search; its edges are the first token, the last, and a
    // position after the last.
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    try server.open(URI, "first = 1\nsecond = 2\nlast = 3");
    try testing.expect(std.mem.find(u8, server.hover(URI, 0, 0).?, "(variable) first") != null);
    try testing.expect(std.mem.find(u8, server.hover(URI, 2, 0).?, "(variable) last") != null);
    try testing.expect(std.mem.find(u8, server.hover(URI, 2, 7).?, "(number) 3") != null);
    try testing.expect(server.hover(URI, 2, 9) == null);
}

test "LSP: a model that takes long to run still gets its hovers" {
    // The hover's run stopped at 500k instructions, before `a` existed, and showed nothing.
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    try server.open(URI, "n = 0\nwhile n < 200000\n  n += 1\nend\na = cube(2)\n");
    try testing.expect(std.mem.find(u8, server.hover(URI, 4, 0).?, "**Volume:** `8.00`") != null);
}

test "LSP: a preview a message stopped runs again once the editor is quiet" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    try server.open(URI, "cube(2)\n");

    // As the inbox does when a request arrives during the run.
    server.preview.session.vm.attention.endRun();
    server.handler.evaluatePreview();
    try testing.expect(server.handler.preview_pending);
    try testing.expect(server.preview.session.nodes.items[0].cached_handle == null);

    server.preview.session.vm.attention.beginRun();
    server.settle();
    try testing.expect(!server.handler.preview_pending);
    try testing.expectApproxEqAbs(@as(f64, 8), kernel.volume(server.preview.session.nodes.items[0].cached_handle.?), 1e-9);
}

test "LSP: hovering a parameter or local doesn't show a same-named global's facts" {
    // Facts were looked up by name in the run's globals, so `x` inside a def showed the
    // script's `x`.
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    try server.open(URI, "x = cube(10)\ndef f(x)\n  x\nend\n");
    server.settle();
    const global = server.hover(URI, 0, 0) orelse return error.NoHover;
    try testing.expect(std.mem.find(u8, global, "3D Solid") != null);
    const param = server.hover(URI, 2, 2) orelse return error.NoHover;
    try testing.expect(std.mem.find(u8, param, "3D Solid") == null);
}

test "LSP: positions are UTF-8 or UTF-16, never UTF-32, whatever the client offers first" {
    // UTF-32 was announced when offered first, while every column was counted in UTF-16.
    const General = std.meta.Child(@FieldType(@FieldType(lsp.types.InitializeParams, "capabilities"), "general"));
    const PositionEncoding = std.meta.Child(std.meta.Child(@FieldType(General, "positionEncodings")));
    const Offer = struct { offered: []const PositionEncoding, chosen: lsp.offsets.Encoding };
    for ([_]Offer{
        .{ .offered = &.{ .@"utf-32", .@"utf-16" }, .chosen = .@"utf-16" },
        .{ .offered = &.{ .@"utf-32", .@"utf-8" }, .chosen = .@"utf-8" },
        .{ .offered = &.{.@"utf-32"}, .chosen = .@"utf-16" },
    }) |offer| {
        var server: Server = undefined;
        try server.init();
        defer server.deinit();
        _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = .{ .general = .{ .positionEncodings = offer.offered } }, .rootUri = "file:///work" });
        try testing.expectEqual(offer.chosen, server.handler.offset_encoding);
    }
}

test "LSP: formatting answers the whole document formatted, and nothing for one that doesn't parse" {
    var s: Server = undefined;
    try s.init();
    defer s.deinit();
    try s.open(URI, "x=1+2\ncube( x )\n");
    const options: lsp.types.FormattingOptions = .{ .tabSize = 2, .insertSpaces = true };
    const edits = (try s.handler.@"textDocument/formatting"(s.arena.allocator(), .{ .textDocument = .{ .uri = URI }, .options = options })) orelse return error.NoEdits;
    try testing.expectEqual(@as(usize, 1), edits.len);
    try testing.expectEqualStrings("x = 1 + 2\ncube(x)\n", edits[0].newText);
    try testing.expectEqual(@as(u32, 0), edits[0].range.start.line);
    try testing.expectEqual(@as(u32, 0), edits[0].range.start.character);

    try s.change(URI, "x = )\n");
    const none = try s.handler.@"textDocument/formatting"(s.arena.allocator(), .{ .textDocument = .{ .uri = URI }, .options = options });
    try testing.expect(none == null or none.?.len == 0);
}

test "LSP: inlay hints name a built-in's positional arguments" {
    var s: Server = undefined;
    try s.init();
    defer s.deinit();
    try s.open(URI, "cylinder(2, 5)\n");
    const hints = (try s.handler.@"textDocument/inlayHint"(s.arena.allocator(), .{
        .textDocument = .{ .uri = URI },
        .range = .{ .start = .{ .line = 0, .character = 0 }, .end = .{ .line = 1, .character = 0 } },
    })) orelse return error.NoHints;
    try testing.expectEqual(@as(usize, 2), hints.len);
    try testing.expectEqualStrings("r:", hints[0].label.string);
    try testing.expectEqual(@as(u32, 9), hints[0].position.character);
    try testing.expectEqualStrings("h:", hints[1].label.string);
}

test "LSP: completion offers methods after a dot and globals elsewhere" {
    var s: Server = undefined;
    try s.init();
    defer s.deinit();
    try s.open(URI, "part = cube(1)\npart.tra\ncu");
    const Labels = struct {
        fn of(items: []const lsp.types.completion.Item, label: []const u8) ?lsp.types.completion.Item {
            for (items) |item| if (std.mem.eql(u8, item.label, label)) return item;
            return null;
        }
    };
    const after_dot = (try s.handler.@"textDocument/completion"(s.arena.allocator(), .{ .textDocument = .{ .uri = URI }, .position = .{ .line = 1, .character = 8 } })).?.completion_items;
    try testing.expectEqual(lsp.types.completion.Item.Kind.Method, Labels.of(after_dot, "translate").?.kind.?);
    try testing.expect(Labels.of(after_dot, "cube") == null);
    const global = (try s.handler.@"textDocument/completion"(s.arena.allocator(), .{ .textDocument = .{ .uri = URI }, .position = .{ .line = 2, .character = 2 } })).?.completion_items;
    try testing.expectEqual(lsp.types.completion.Item.Kind.Function, Labels.of(global, "cube").?.kind.?);
    try testing.expect(Labels.of(global, "translate") == null);
}

test "LSP: no completion in a string, a comment or after a number's decimal point; a method once each" {
    // Every global was offered inside a string or a comment, and a solid's methods after `1.`
    var s: Server = undefined;
    try s.init();
    defer s.deinit();
    try s.open(URI, "x = \"cu\" # cu\ny = 1.\ncube(1).\n");
    const arena = s.arena.allocator();
    const Case = struct { line: u32, character: u32 };
    for ([_]Case{ .{ .line = 0, .character = 7 }, .{ .line = 0, .character = 14 }, .{ .line = 1, .character = 6 } }) |at| {
        errdefer std.debug.print("at {d}:{d}\n", .{ at.line, at.character });
        const items = (try s.handler.@"textDocument/completion"(arena, .{ .textDocument = .{ .uri = URI }, .position = .{ .line = at.line, .character = at.character } })).?.completion_items;
        try testing.expectEqual(@as(usize, 0), items.len);
    }
    // Past the string's closing quote is code again
    const after_string = (try s.handler.@"textDocument/completion"(arena, .{ .textDocument = .{ .uri = URI }, .position = .{ .line = 0, .character = 8 } })).?.completion_items;
    try testing.expect(after_string.len > 0);
    // A solid's methods and an assembly's own, each once
    const methods = (try s.handler.@"textDocument/completion"(arena, .{ .textDocument = .{ .uri = URI }, .position = .{ .line = 2, .character = 8 } })).?.completion_items;
    try testing.expect(methods.len > 0);
    for (methods, 0..) |item, i| {
        for (methods[i + 1 ..]) |other| try testing.expect(!std.mem.eql(u8, item.label, other.label));
    }
}

test "LSP: every request about a document that isn't open is answered with nothing" {
    var s: Server = undefined;
    try s.init();
    defer s.deinit();
    const arena = s.arena.allocator();
    const closed: lsp.types.TextDocument.Identifier = .{ .uri = "file:///work/never.kup" };
    const at: lsp.types.Position = .{ .line = 0, .character = 0 };
    const range: lsp.types.Range = .{ .start = at, .end = at };
    try testing.expect(s.hover(closed.uri, 0, 0) == null);
    try testing.expect(try s.handler.@"textDocument/definition"(arena, .{ .textDocument = closed, .position = at }) == null);
    try testing.expect(try s.handler.@"textDocument/formatting"(arena, .{ .textDocument = closed, .options = .{ .tabSize = 2, .insertSpaces = true } }) == null);
    try testing.expect(try s.handler.@"textDocument/inlayHint"(arena, .{ .textDocument = closed, .range = range }) == null);
    try testing.expect(try s.handler.@"textDocument/documentSymbol"(arena, .{ .textDocument = closed }) == null);
    try testing.expect(try s.handler.@"textDocument/codeAction"(arena, .{ .textDocument = closed, .range = range, .context = .{ .diagnostics = &.{} } }) == null);
    try testing.expectEqual(@as(usize, 0), (try s.handler.@"textDocument/completion"(arena, .{ .textDocument = closed, .position = at })).?.completion_items.len);
}

test "LSP: the first workspace folder is the root, before rootUri" {
    var s: Server = undefined;
    try s.init();
    defer s.deinit();
    const folders = [_]lsp.types.workspace.Folder{.{ .uri = "file:///work/folder", .name = "folder" }};
    _ = s.handler.initialize(s.arena.allocator(), .{ .capabilities = .{}, .rootUri = "file:///work/other", .workspaceFolders = &folders });
    try testing.expectEqualStrings("/work/folder", s.handler.root.?);
}

test "LSP: positions past non-ASCII text are the editor's, in UTF-16 and in UTF-8" {
    // `😀` is two UTF-16 units and four bytes, `é` one unit and two bytes
    const General = std.meta.Child(@FieldType(@FieldType(lsp.types.InitializeParams, "capabilities"), "general"));
    const PositionEncoding = std.meta.Child(std.meta.Child(@FieldType(General, "positionEncodings")));
    const text = "s = \"😀é\"; w = 3; spare = 1\ncube(w)\nputs(s)\n";
    const Encoding = struct { offered: PositionEncoding, w: u32, spare: u32 };
    for ([_]Encoding{ .{ .offered = .@"utf-16", .w = 11, .spare = 18 }, .{ .offered = .@"utf-8", .w = 14, .spare = 21 } }) |encoding| {
        errdefer std.debug.print("{t}\n", .{encoding.offered});
        var s: Server = undefined;
        try s.init();
        defer s.deinit();
        const arena = s.arena.allocator();
        _ = s.handler.initialize(arena, .{ .capabilities = .{ .general = .{ .positionEncodings = &.{encoding.offered} } }, .rootUri = "file:///work" });
        try s.open(URI, text);
        // The unused variable's warning
        const diagnostics = try diagnosticsOf(&s, arena, URI);
        try testing.expectEqual(@as(usize, 1), diagnostics.len);
        try testing.expectEqual(encoding.spare, diagnostics[0].range.start.character);
        // Hover and definition of `w`, and its symbol
        try testing.expect(std.mem.find(u8, s.hover(URI, 0, encoding.w).?, "(variable) w") != null);
        const defined = (try s.handler.@"textDocument/definition"(arena, .{ .textDocument = .{ .uri = URI }, .position = .{ .line = 1, .character = 5 } })).?;
        try testing.expectEqual(lsp.types.Position{ .line = 0, .character = encoding.w }, defined.definition.location.range.start);
        const symbols = (try s.handler.@"textDocument/documentSymbol"(arena, .{ .textDocument = .{ .uri = URI } })).?.document_symbols;
        for (symbols) |symbol| {
            if (std.mem.eql(u8, symbol.name, "w")) try testing.expectEqual(encoding.w, symbol.selectionRange.start.character);
        }
    }
}

test "LSP: document symbols list the defs, classes, modules and top-level variables" {
    var s: Server = undefined;
    try s.init();
    defer s.deinit();
    try s.open(URI, "def plate(w)\n  inner = w\n  cube(inner)\nend\nclass Box\nend\nmodule Parts\nend\nwidth = 3\nplate(width)");
    const result = (try s.handler.@"textDocument/documentSymbol"(s.arena.allocator(), .{ .textDocument = .{ .uri = URI } })) orelse return error.NoSymbols;
    const symbols = result.document_symbols;
    var names: std.ArrayList(u8) = .empty;
    defer names.deinit(testing.allocator);
    for (symbols) |sym| try names.print(testing.allocator, "{s}:{t} ", .{ sym.name, sym.kind });
    try testing.expectEqualStrings("plate:Function Box:Class Parts:Module width:Variable ", names.items);
}

test "LSP: a code action fixes the finding on the requested lines" {
    var s: Server = undefined;
    try s.init();
    defer s.deinit();
    try s.open(URI, "unused = 5\ncube(1)\n");
    const result = (try s.handler.@"textDocument/codeAction"(s.arena.allocator(), .{
        .textDocument = .{ .uri = URI },
        .range = .{ .start = .{ .line = 0, .character = 0 }, .end = .{ .line = 0, .character = 0 } },
        .context = .{ .diagnostics = &.{} },
    })) orelse return error.NoActions;
    var renames: usize = 0;
    for (result) |r| {
        const action = r.code_action;
        const edits = action.edit.?.changes.?.map.get(URI).?;
        if (std.mem.find(u8, action.title, "_unused") != null) {
            renames += 1;
            try testing.expectEqualStrings("_unused", edits[0].newText);
        }
    }
    try testing.expectEqual(@as(usize, 1), renames);
}

test "LSP: saving a data file the document read updates the preview" {
    // The preview read it once, and showed the old data until the document was edited.
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = WATCHING_EDITOR, .rootUri = "file:///work" });
    // As the file on disk would be
    try server.preview.documents.vfs().writeFile("size.json", "{\"side\": 10}");
    try server.open("file:///work/part.kup", READS_SIZE);
    server.settle();
    try testing.expectApproxEqAbs(@as(f64, 1000), try server.volumeOf("part.kup"), 1e-9);
    // The editor is asked to watch the file, by its path in the workspace folder
    try testing.expectEqual(@as(usize, 1), server.sent("\"method\":\"client/registerCapability\""));
    try testing.expect(std.mem.find(u8, server.outbox.last(), "\"globPattern\":{\"baseUri\":\"file:///work\",\"pattern\":\"size.json\"}") != null);
    // A run that reads the same files asks nothing more
    try server.change("file:///work/part.kup", READS_SIZE ++ "# the same files\n");
    server.settle();
    try testing.expectEqual(@as(usize, 1), server.sent("\"method\":\"client/registerCapability\""));

    // A change to a file no run read (the extension reports every .kup file) runs nothing
    try server.changeWatched("file:///work/other.kup");
    try testing.expect(!server.handler.preview_pending);
    try server.preview.documents.vfs().writeFile("size.json", "{\"side\": 20}");
    try server.changeWatched("file:///work/size.json");
    try testing.expect(server.handler.preview_pending);
    server.settle();
    try testing.expectApproxEqAbs(@as(f64, 8000), try server.volumeOf("part.kup"), 1e-9);

    // Once nothing reads it, the editor stops watching it
    try server.change("file:///work/part.kup", "cube(1)\n");
    server.settle();
    try testing.expectEqual(@as(usize, 1), server.sent("\"method\":\"client/unregisterCapability\""));
    try testing.expectEqual(@as(usize, 1), server.sent("\"method\":\"client/registerCapability\""));
    try testing.expectEqual(@as(usize, 0), server.handler.watched_files.len);
}

test "LSP: an editor that can't watch files by relative path isn't asked to" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = .{}, .rootUri = "file:///work" });
    try server.preview.documents.vfs().writeFile("size.json", "{\"side\": 10}");
    try server.open("file:///work/part.kup", READS_SIZE);
    server.settle();
    try testing.expectEqual(@as(usize, 0), server.sent("registerCapability"));
}

test "LSP: the preview's run is a preview (CAD.preview?), where a script can lighten its model" {
    var server: Server = undefined;
    try server.initReading(false);
    defer server.deinit();
    try server.open("file:///p/main.kup", "CAD.preview? ? cube(1) : cube(2)\n");
    server.settle();
    try testing.expectApproxEqAbs(@as(f64, 1), try server.volumeOf("/p/main.kup"), 1e-9);
}

test "LSP: go to definition finds a name in the document, and an import's file under the workspace" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    const root_uri = "file:///work/my%20project";
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = .{}, .rootUri = root_uri });
    const uri = root_uri ++ "/parts/main.kup";
    try server.open(uri, "import { bolt } from \"../lib/hw parts.kup\"\nwidth = 4\ncube(width)\n");
    const arena = server.arena.allocator();

    const local = (try server.handler.@"textDocument/definition"(arena, .{ .textDocument = .{ .uri = uri }, .position = .{ .line = 2, .character = 6 } })) orelse return error.NoDefinition;
    try testing.expectEqualStrings(uri, local.definition.location.uri);
    try testing.expectEqual(lsp.types.Range{ .start = .{ .line = 1, .character = 0 }, .end = .{ .line = 1, .character = 5 } }, local.definition.location.range);

    // The path, resolved from the document's folder and percent-encoded
    const module = (try server.handler.@"textDocument/definition"(arena, .{ .textDocument = .{ .uri = uri }, .position = .{ .line = 0, .character = 25 } })) orelse return error.NoDefinition;
    try testing.expectEqualStrings(root_uri ++ "/lib/hw%20parts.kup", module.definition.location.uri);

    // A built-in is nothing the document defines
    try testing.expect(try server.handler.@"textDocument/definition"(arena, .{ .textDocument = .{ .uri = uri }, .position = .{ .line = 2, .character = 1 } }) == null);
}

test "LSP: a watched file's glob pattern matches only its path" {
    const pattern = try @import("lsp.zig").globEscaped(testing.allocator, "data/[a]*{b}?.json");
    defer testing.allocator.free(pattern);
    try testing.expectEqualStrings("data/[[]a][*][{]b[}][?].json", pattern);
}

test "LSP: a module a document imports, changed on disk while not open, updates the preview" {
    // It ran from the VM's import cache, which kept the first version it read.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "hw.kup", .data = "def bolt\n  cube(2)\nend\nexport bolt\n" });
    var names = std.heap.ArenaAllocator.init(testing.allocator);
    defer names.deinit();
    const root_uri = try uriIn(names.allocator(), tmp, "");
    const main_uri = try uriIn(names.allocator(), tmp, "main.kup");
    const hw_uri = try uriIn(names.allocator(), tmp, "hw.kup");

    var server: Server = undefined;
    try server.initReading(true);
    defer server.deinit();
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = .{}, .rootUri = root_uri });
    try server.open(main_uri, "import { bolt } from \"./hw.kup\"\nbolt()\n");
    server.settle();
    try testing.expectApproxEqAbs(@as(f64, 8), try server.volumeOf("main.kup"), 1e-9);

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "hw.kup", .data = "def bolt\n  cube(3)\nend\nexport bolt\n" });
    try server.changeWatched(hw_uri);
    try testing.expect(server.handler.preview_pending);
    server.settle();
    try testing.expectApproxEqAbs(@as(f64, 27), try server.volumeOf("main.kup"), 1e-9);

    // A .kup file nothing imports runs nothing
    try server.changeWatched(try std.mem.concat(server.arena.allocator(), u8, &.{ root_uri, "/other.kup" }));
    try testing.expect(!server.handler.preview_pending);

    // Open, its text is what the preview reads, not the disk; closed, the disk again
    try server.open(hw_uri, "def bolt\n  cube(4)\nend\nexport bolt\n");
    try server.change(main_uri, "import { bolt } from \"./hw.kup\"\nbolt()\n");
    server.settle();
    try testing.expectApproxEqAbs(@as(f64, 64), try server.volumeOf("main.kup"), 1e-9);
    try server.changeWatched(hw_uri);
    try testing.expect(!server.handler.preview_pending);
    try server.close(hw_uri);
    server.settle();
    try testing.expectApproxEqAbs(@as(f64, 27), try server.volumeOf("main.kup"), 1e-9);

    // Deleted, it is forgotten, and the import says it is missing
    try tmp.dir.deleteFile(testing.io, "hw.kup");
    try server.changeWatched(hw_uri);
    try testing.expect(server.handler.preview_pending);
    try testing.expect(server.preview.session.workspace.path_to_id.get("hw.kup") == null);
}

test "LSP: viewportReady gives the socket's port and the protocol version of its frames" {
    var ws = try @import("viewport_ws.zig").ViewportWsServer.init(testing.allocator, testing.io, 0);
    defer ws.deinit();
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    server.handler.viewport = Viewport.ofSocket(&ws);
    server.handler.initialized(server.arena.allocator(), .{});
    const Notification = struct { method: []const u8, params: @import("lsp.zig").ViewportReady };
    const parsed = try std.json.parseFromSlice(Notification, testing.allocator, server.outbox.last(), .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    try testing.expectEqualStrings(@import("lsp.zig").VIEWPORT_READY_NOTIFICATION, parsed.value.method);
    try testing.expectEqual(ws.port, parsed.value.params.port);
    try testing.expectEqual(@import("../preview/frame.zig").PROTOCOL_VERSION, parsed.value.params.protocolVersion);
}

test "LSP: kupcad.setParams gives a document values, and the preview of it runs again with them" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = .{}, .rootUri = "file:///work" });
    try testing.expectEqualStrings(SET_PARAMS_COMMAND, Handler.serverCapabilities(.@"utf-16").executeCommandProvider.?.commands[0]);
    try server.open("file:///work/other.kup", "cube(1)\n");
    try server.open(URI, "a = cube(param(:w, default: 2))\n");
    server.settle();
    try testing.expectApproxEqAbs(@as(f64, 8), try server.volumeOf("part.kup"), 1e-9);

    try server.setParams("[{\"uri\": \"" ++ URI ++ "\", \"values\": {\"w\": 3}}]");
    try testing.expect(server.handler.preview_pending);
    server.settle();
    try testing.expectApproxEqAbs(@as(f64, 27), try server.volumeOf("part.kup"), 1e-9);
    // A hover reads a run with them too
    try testing.expect(std.mem.find(u8, server.hover(URI, 0, 0).?, "**Volume:** `27.00`") != null);

    // Values for a document the preview doesn't show wait for it
    try server.setParams("[{\"uri\": \"file:///work/other.kup\", \"values\": {\"w\": 4}}]");
    try testing.expect(!server.handler.preview_pending);
}

test "LSP: kupcad.setParams and kupcad.preview refuse arguments of another shape, and an unknown command is refused" {
    const warnings = @import("../test_support.zig").expectWarnings(); // each refusal is logged with why
    defer warnings.restore();
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    try server.open(URI, "cube(param(:w, default: 2))\n");
    server.settle();
    const refused = [_][]const u8{
        "[]",
        "[{\"uri\": \"" ++ URI ++ "\"}]",
        "[{\"uri\": \"" ++ URI ++ "\", \"values\": [3]}]",
        "[{\"uri\": \"" ++ URI ++ "\", \"values\": {\"w\": [null]}}]",
    };
    for (refused) |arguments| try testing.expectError(error.InvalidParams, server.setParams(arguments));
    for ([_][]const u8{ "[]", "[{\"url\": \"" ++ URI ++ "\"}]", "[\"" ++ URI ++ "\"]" }) |arguments| {
        try testing.expectError(error.InvalidParams, server.command(PREVIEW_COMMAND, arguments));
    }
    try testing.expect(!server.handler.preview_pending);
    try testing.expectError(error.InvalidParams, server.handler.@"workspace/executeCommand"(server.arena.allocator(), .{ .command = "kupcad.unknown" }));
}

/// A viewport whose one viewer is the test: the frames sent, kept.
const Viewers = struct {
    frames: std.ArrayList([]u8) = .empty,
    /// How many are connected.
    count: usize = 1,

    const VTABLE: Viewport.VTable = .{ .viewers = viewers, .send = send };

    fn viewport(self: *Viewers) Viewport {
        return .{ .ptr = self, .vtable = &VTABLE, .port = 9001 };
    }

    fn viewers(ptr: *anyopaque) usize {
        const self: *Viewers = @ptrCast(@alignCast(ptr));
        return self.count;
    }

    fn send(ptr: *anyopaque, frame: []const u8) anyerror!void {
        const self: *Viewers = @ptrCast(@alignCast(ptr));
        try self.frames.append(testing.allocator, try testing.allocator.dupe(u8, frame));
    }

    fn deinit(self: *Viewers) void {
        for (self.frames.items) |frame| testing.allocator.free(frame);
        self.frames.deinit(testing.allocator);
    }

    /// The header of the last frame sent, read into `arena`.
    fn last(self: *const Viewers, arena: std.mem.Allocator) !test_support.FrameHeader {
        return (try test_support.readFrame(arena, self.frames.items[self.frames.items.len - 1])).header;
    }
};

test "LSP: an edited document that didn't run has its last run's warnings put back nowhere" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = .{}, .rootUri = "file:///work" });
    const arena = server.arena.allocator();
    const warns = "CAD.config(engine: :brep)\npart = cube(1)\nwarn(\"thin wall: \", part.volume)\nnil\n";
    try server.open(LIB_URI, warns);
    server.settle();
    try testing.expectEqual(@as(usize, 1), (try diagnosticsOf(&server, arena, LIB_URI)).len);

    // Another document shown: an edit of this one runs that one, not this
    try server.open(MAIN_URI, "cube(2)\n");
    try server.command(PREVIEW_COMMAND, "[{\"uri\": \"" ++ MAIN_URI ++ "\"}]");
    server.settle();
    try server.change(LIB_URI, "\n" ++ warns);
    server.settle();
    try testing.expectEqual(@as(usize, 0), (try diagnosticsOf(&server, arena, LIB_URI)).len);
}

test "LSP: kupcad.preview shows the document chosen, again when a module it imports is edited" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    var viewers: Viewers = .{};
    defer viewers.deinit();
    server.handler.viewport = viewers.viewport();
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = .{}, .rootUri = "file:///work" });
    try testing.expectEqualStrings(PREVIEW_COMMAND, Handler.serverCapabilities(.@"utf-16").executeCommandProvider.?.commands[1]);

    try server.open(LIB_URI, "side = param(:side, default: 2)\nexport side\n");
    try server.open(MAIN_URI, "import { side } from \"./lib.kup\"\ncube(param(:w, default: side))\n");
    try server.command(PREVIEW_COMMAND, "[{\"uri\": \"" ++ MAIN_URI ++ "\"}]");
    server.settle();
    const arena = server.arena.allocator();
    try testing.expectEqualStrings(MAIN_URI, (try viewers.last(arena)).document.?);

    // Editing the module it imports shows it again, not the module: it ran with the edit
    try server.change(LIB_URI, "side = param(:side, default: 3)\nexport side\n");
    server.settle();
    const shown = try viewers.last(arena);
    try testing.expectEqualStrings(MAIN_URI, shown.document.?);
    try testing.expectEqual(@as(i64, 3), shown.params.values.object.get("w").?.integer);
}

test "LSP: a frame the viewers have isn't sent again, unless one asks for it" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    var viewers: Viewers = .{};
    defer viewers.deinit();
    server.handler.viewport = viewers.viewport();
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = .{}, .rootUri = "file:///work" });
    try server.open(MAIN_URI, "cube(2)\n");
    try server.open(LIB_URI, "x = 1\n");
    try server.command(PREVIEW_COMMAND, "[{\"uri\": \"" ++ MAIN_URI ++ "\"}]");
    server.settle();
    try testing.expectEqual(@as(usize, 1), viewers.frames.items.len);

    // An edit of a document it doesn't read runs nothing it shows
    try server.change(LIB_URI, "x = 2\n");
    server.settle();
    try testing.expectEqual(@as(usize, 1), viewers.frames.items.len);
    // A viewer just opened asks, and is sent it
    try server.command(PREVIEW_COMMAND, "[{\"uri\": \"" ++ MAIN_URI ++ "\"}]");
    server.settle();
    try testing.expectEqual(@as(usize, 2), viewers.frames.items.len);
    try testing.expectEqualSlices(u8, viewers.frames.items[0], viewers.frames.items[1]);
}

test "LSP: viewers that connect after none was watching are sent the frame, though it didn't change" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    var viewers: Viewers = .{};
    defer viewers.deinit();
    server.handler.viewport = viewers.viewport();
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = .{}, .rootUri = "file:///work" });
    try server.open(MAIN_URI, "cube(2)\n");
    try server.open(LIB_URI, "x = 1\n");
    try server.command(PREVIEW_COMMAND, "[{\"uri\": \"" ++ MAIN_URI ++ "\"}]");
    server.settle();
    try testing.expectEqual(@as(usize, 1), viewers.frames.items.len);

    // They left, and an edit was evaluated without them
    viewers.count = 0;
    try server.change(LIB_URI, "x = 2\n");
    server.settle();
    // Back: the next evaluation gives them the frame, which nothing changed
    viewers.count = 1;
    try server.change(LIB_URI, "x = 3\n");
    server.settle();
    try testing.expectEqual(@as(usize, 2), viewers.frames.items.len);
    try testing.expectEqualSlices(u8, viewers.frames.items[0], viewers.frames.items[1]);
}

test "LSP: the document chosen, closed, is shown no more: the next edited is" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    var viewers: Viewers = .{};
    defer viewers.deinit();
    server.handler.viewport = viewers.viewport();
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = .{}, .rootUri = "file:///work" });
    try server.open(MAIN_URI, "cube(2)\n");
    try server.open(LIB_URI, "square(1)\n");
    try server.command(PREVIEW_COMMAND, "[{\"uri\": \"" ++ MAIN_URI ++ "\"}]");
    server.settle();
    try server.close(MAIN_URI);
    try server.change(LIB_URI, "square(2)\n");
    server.settle();
    try testing.expectEqualStrings(LIB_URI, (try viewers.last(server.arena.allocator())).document.?);
}

test "LSP: without kupcad.preview, the document last edited is shown" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    var viewers: Viewers = .{};
    defer viewers.deinit();
    server.handler.viewport = viewers.viewport();
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = .{}, .rootUri = "file:///work" });
    try server.open(MAIN_URI, "cube(2)\n");
    try server.open(LIB_URI, "square(1)\n");
    server.settle();
    try testing.expectEqualStrings(LIB_URI, (try viewers.last(server.arena.allocator())).document.?);
}

/// The file URI of `name` (`/` between its folders) in the folder `tmp`, as an editor names it
/// on this system (`file:///D:/...` on Windows); the folder's own for "".
fn uriIn(arena: std.mem.Allocator, tmp: testing.TmpDir, name: []const u8) ![]const u8 {
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    std.mem.replaceScalar(u8, root, '\\', '/');
    const path = if (name.len == 0) root else try std.mem.join(arena, "/", &.{ root, name });
    return (try fileUri(@import("builtin").target.os.tag, arena, path)).?;
}

/// What a test reads of a published diagnostic.
const Diagnostic = struct { range: struct { start: struct { line: u32, character: u32 } }, severity: u32, message: []const u8 };

/// The diagnostics last published for `uri`, read into `arena`.
fn diagnosticsOf(server: *const Server, arena: std.mem.Allocator, uri: []const u8) ![]const Diagnostic {
    const Published = struct { method: []const u8, params: struct { uri: []const u8, diagnostics: []const Diagnostic } };
    var at = server.outbox.messages.items.len;
    while (at > 0) {
        at -= 1;
        const message = std.json.parseFromSliceLeaky(Published, arena, server.outbox.messages.items[at], .{ .ignore_unknown_fields = true }) catch continue;
        if (std.mem.eql(u8, message.method, "textDocument/publishDiagnostics") and std.mem.eql(u8, message.params.uri, uri)) return message.params.diagnostics;
    }
    return error.TestExpectedDiagnostics;
}

test "LSP: what a run warned of is a diagnostic on the line of its call, beside the lint findings, until an edit" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    const arena = server.arena.allocator();
    // An unused variable (a lint finding) and a warning the run gives
    try server.open(URI, "unused = 1\nCAD.config(engine: :brep)\npart = cube(1)\nwarn(\"thin wall: \", part.volume)\nnil\n");
    try testing.expectEqual(@as(usize, 1), (try diagnosticsOf(&server, arena, URI)).len);
    server.settle();
    const shown = try diagnosticsOf(&server, arena, URI);
    try testing.expectEqual(@as(usize, 2), shown.len);
    try testing.expectEqual(@as(u32, 3), shown[1].range.start.line);
    try testing.expectEqual(@as(u32, 2), shown[1].severity);
    try testing.expect(std.mem.find(u8, shown[1].message, "thin wall") != null);
    // It has no code, and says none: `"code": null` is no code
    try testing.expectEqual(@as(usize, 0), server.sent("\"code\":null"));

    // Edited, its lines may have moved: the warning goes until the next run says it again
    try server.change(URI, "unused = 1\n\nCAD.config(engine: :brep)\npart = cube(1)\nwarn(\"thin wall: \", part.volume)\nnil\n");
    try testing.expectEqual(@as(usize, 1), (try diagnosticsOf(&server, arena, URI)).len);
    server.settle();
    try testing.expectEqual(@as(u32, 4), (try diagnosticsOf(&server, arena, URI))[1].range.start.line);
}

test "LSP: a library's warning is a diagnostic in the library, at its own line, not at the script's call" {
    // It was placed at the script's call of the library's function
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = .{}, .rootUri = "file:///work" });
    const arena = server.arena.allocator();
    try server.open(LIB_URI, "def tinted(s)\n  warn(\"tinted \", s.volume)\n  s\nend\nexport tinted\n");
    try server.open(MAIN_URI, "CAD.config(engine: :brep)\nimport { tinted } from \"./lib.kup\"\ntinted(cube(1))\n");
    server.settle();
    try testing.expectEqual(@as(usize, 0), (try diagnosticsOf(&server, arena, MAIN_URI)).len);
    const in_lib = try diagnosticsOf(&server, arena, LIB_URI);
    try testing.expectEqual(@as(usize, 1), in_lib.len);
    try testing.expectEqual(@as(u32, 1), in_lib[0].range.start.line);
    try testing.expect(std.mem.find(u8, in_lib[0].message, "tinted") != null);

    // The library edited, its lines moved: gone until the script's next run says it again
    try server.change(LIB_URI, "\ndef tinted(s)\n  warn(\"tinted \", s.volume)\n  s\nend\nexport tinted\n");
    try testing.expectEqual(@as(usize, 0), (try diagnosticsOf(&server, arena, LIB_URI)).len);
    try server.command(PREVIEW_COMMAND, "[{\"uri\": \"" ++ MAIN_URI ++ "\"}]");
    server.settle();
    try testing.expectEqual(@as(u32, 2), (try diagnosticsOf(&server, arena, LIB_URI))[0].range.start.line);
}

test "LSP: a warning of no line, and a script's warn(), are diagnostics too: on the model's line, and the call's" {
    // An empty model was said in the viewer alone, and warn() printed to its console alone
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    var viewers: Viewers = .{};
    defer viewers.deinit();
    server.handler.viewport = viewers.viewport();
    const arena = server.arena.allocator();
    try server.open(URI, "# a wall\nwarn(\"thin wall\")\ncube(2) - cube(3)\n");
    server.settle();
    const shown = try diagnosticsOf(&server, arena, URI);
    try testing.expectEqual(@as(usize, 2), shown.len);
    try testing.expectEqualStrings("thin wall", shown[0].message);
    try testing.expectEqual(@as(u32, 1), shown[0].range.start.line);
    try testing.expect(std.mem.find(u8, shown[1].message, "empty") != null);
    try testing.expectEqual(@as(u32, 2), shown[1].range.start.line);
    try testing.expectEqual(@as(u32, 0), shown[1].range.start.character);
}

test "LSP: the viewport's port comes from KUPCAD_VIEWPORT_PORT, a value that is no port warned of" {
    // One that wasn't a port became the default silently
    const warnings = test_support.expectWarnings();
    defer warnings.restore();
    var environ: std.process.Environ.Map = .init(testing.allocator);
    defer environ.deinit();
    try testing.expectEqual(DEFAULT_VIEWPORT_PORT, preferredViewportPort(&environ));
    try environ.put(VIEWPORT_PORT_ENV, "0");
    try testing.expectEqual(@as(u16, 0), preferredViewportPort(&environ));
    for ([_][]const u8{ "90o1", "70000", "-1" }) |bad| {
        try environ.put(VIEWPORT_PORT_ENV, bad);
        try testing.expectEqual(DEFAULT_VIEWPORT_PORT, preferredViewportPort(&environ));
    }
}

test "LSP: a build that runs past the delay is shown as work-done progress, ended when it stops" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = PROGRESS_EDITOR, .rootUri = "file:///work" });
    server.handler.progress_delay = .fromMilliseconds(0);
    server.preview.session.vm.mute_errors = true;
    // The build never ends of itself: the edit an editor sends stops it, once it shows
    server.outbox.cancel_on_begin = server.handler.preview.cancelToken();
    try server.open(URI, ENDLESS);
    const before = server.outbox.messages.items.len;
    server.settle();
    // Cancelled by the edit, it runs again once the editor is quiet
    try testing.expect(server.handler.preview_pending);
    const arena = server.arena.allocator();
    const methods = try server.outbox.methodsFrom(arena, before);
    try testing.expectEqual(@as(usize, 3), methods.len);
    try testing.expectEqualStrings("window/workDoneProgress/create", methods[0]);
    try testing.expectEqualStrings("$/progress begin", methods[1]);
    try testing.expectEqualStrings("$/progress end", methods[2]);
    // Titled after the document, under the token the create asked for
    const create = server.outbox.messages.items[before];
    const begin = server.outbox.messages.items[before + 1];
    try testing.expect(std.mem.find(u8, create, "\"token\":\"kupcad/build/") != null);
    try testing.expect(std.mem.find(u8, begin, "\"title\":\"Building part.kup\"") != null);
    const token_at = std.mem.find(u8, begin, "kupcad/build/").?;
    const token = begin[token_at..][0..std.mem.findScalar(u8, begin[token_at..], '"').?];
    try testing.expect(std.mem.find(u8, create, token) != null);
    try testing.expect(std.mem.find(u8, server.outbox.last(), token) != null);
    // The editor's answer to the create is one of the server's own requests: nothing to say
    server.handler.onResponse(arena, .{ .id = .{ .string = "kupcad/1" }, .result_or_error = .{ .result = null } });
}

test "LSP: a build that ends within the delay, or for an editor without progress, tells nothing" {
    for ([_]struct { editor: lsp.types.ClientCapabilities, delay: std.Io.Duration }{
        // Ended before the delay: the status bar would only flicker
        .{ .editor = PROGRESS_EDITOR, .delay = .fromSeconds(3600) },
        // Past it, but the editor doesn't show progress
        .{ .editor = .{}, .delay = .fromMilliseconds(0) },
    }) |case| {
        var server: Server = undefined;
        try server.init();
        defer server.deinit();
        _ = server.handler.initialize(server.arena.allocator(), .{ .capabilities = case.editor, .rootUri = "file:///work" });
        server.handler.progress_delay = case.delay;
        try server.open(URI, "cube(1)\n");
        const before = server.outbox.messages.items.len;
        server.settle();
        for (server.outbox.messages.items[before..]) |json| {
            errdefer std.debug.print("sent: {s}\n", .{json});
            try testing.expect(std.mem.find(u8, json, "workDoneProgress") == null);
            try testing.expect(std.mem.find(u8, json, "$/progress") == null);
        }
    }
}

test "LSP: a hover on a documented def, or a call of it, shows its @doc block" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    try server.open(URI, "# @doc A bolt along -z.\n# @param len [Number, nil] The length\n# @param thread Cut it\n# @return [Solid] The bolt\n# @example\n#   bolt(10)\ndef bolt(len, thread: false)\n  cylinder(r: 3, h: len)\nend\nb = bolt(10)\ndef plain\nend\nplain()\n");
    const on_call = server.hover(URI, 9, 4).?;
    errdefer std.debug.print("on call:\n{s}\n", .{on_call});
    try testing.expect(std.mem.find(u8, on_call, "```kupcad\n(method) bolt(len, thread: …)\n```\nA bolt along -z.\n\n**Parameters**\n- `len` (`Number` or `nil`): The length\n- `thread`: Cut it\n\n**Returns** (`Solid`): The bolt\n\n**Example**\n```kupcad\nbolt(10)\n```\n") != null);
    const on_def = server.hover(URI, 6, 0).?;
    errdefer std.debug.print("on def:\n{s}\n", .{on_def});
    try testing.expect(std.mem.find(u8, on_def, "(method) bolt(len, thread: …)") != null);
    // One without a block keeps the bare line
    try testing.expect(std.mem.find(u8, server.hover(URI, 12, 0).?, "(method) plain(...)") != null);
}

test "LSP: a code lens runs each test block, and one the whole file's, on the first" {
    var server: Server = undefined;
    try server.init();
    defer server.deinit();
    const arena = server.arena.allocator();
    try server.open(URI, "x = 1\ntest(\"one\") do\n  assert_equal(x, 1)\nend\n  test(\"two\") do\nend\ntest(:bad) do\nend\n");
    const lenses = (try server.handler.@"textDocument/codeLens"(arena, .{ .textDocument = .{ .uri = URI } })).?;
    try testing.expectEqual(@as(usize, 3), lenses.len);
    try testing.expectEqualStrings("Run test", lenses[0].command.?.title);
    try testing.expectEqualStrings("kupcad.runTest", lenses[0].command.?.command);
    try testing.expectEqual(@as(u32, 1), lenses[0].range.start.line);
    try testing.expectEqualStrings("one", lenses[0].command.?.arguments.?[0].object.get("name").?.string);
    try testing.expectEqualStrings(URI, lenses[0].command.?.arguments.?[0].object.get("uri").?.string);
    try testing.expectEqualStrings("Run all tests", lenses[1].command.?.title);
    try testing.expectEqual(@as(u32, 1), lenses[1].range.start.line);
    try testing.expect(lenses[1].command.?.arguments.?[0].object.get("name") == null);
    // The second block, where it stands; the malformed one gets no lens
    try testing.expectEqualStrings("two", lenses[2].command.?.arguments.?[0].object.get("name").?.string);
    try testing.expectEqual(@as(u32, 4), lenses[2].range.start.line);
    try testing.expectEqual(@as(u32, 2), lenses[2].range.start.character);

    // A file without tests: no lenses; a closed one: nothing
    try server.open(LIB_URI, "cube(1)\n");
    try testing.expectEqual(@as(usize, 0), (try server.handler.@"textDocument/codeLens"(arena, .{ .textDocument = .{ .uri = LIB_URI } })).?.len);
    try testing.expect(try server.handler.@"textDocument/codeLens"(arena, .{ .textDocument = .{ .uri = "file:///work/closed.kup" } }) == null);
}
