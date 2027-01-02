//! `kupcad lsp`: the language server on stdin and stdout. `Handler` answers the editor's
//! requests (hover, completion, formatting, diagnostics with what the runs warned of, code
//! actions, symbols, inlay hints, go to definition, the `kupcad.setParams` and
//! `kupcad.preview` commands) and, through a `Preview` (lsp_preview.zig), runs the document
//! the viewport shows (the one last edited, or the one a front end chose) for the viewport
//! WebSocket server (viewport_ws.zig), and for hovers: in a worker process (lsp_worker.zig),
//! so a script whose run crashes leaves the server running.

const std = @import("std");
const builtin = @import("builtin");
const lsp = @import("lsp");
const build_info = @import("build_info");
const api = @import("../api.zig");
const lsp_actions = @import("lsp_actions.zig");
const lsp_inbox = @import("lsp_inbox.zig");
const lsp_hints = @import("lsp_hints.zig");
const lsp_definition = @import("lsp_definition.zig");
const import_path = @import("../core/import_path.zig");
const under = @import("../core/subpath.zig").under;
const ast = @import("../core/ast.zig");
const identifier = @import("../core/identifier.zig");
const manifest = @import("../stdlib/manifest.zig");
const value = @import("../core/value.zig");
const Outcome = @import("outcome.zig").Outcome;
const lsp_preview = @import("lsp_preview.zig");
const lsp_progress = @import("lsp_progress.zig");
const Preview = lsp_preview.Preview;
const SessionPreview = lsp_preview.SessionPreview;
const freeFiles = lsp_preview.freeFiles;
const lsp_worker = @import("lsp_worker.zig");
const memory_flag = @import("memory_flag.zig");
const Args = @import("args.zig").Args;
const Reporter = @import("reporter.zig").Reporter;
const viewport_ws = @import("viewport_ws.zig");
const ViewportWsServer = viewport_ws.ViewportWsServer;
const project_config = @import("config.zig");
const ProjectConfig = project_config.ProjectConfig;
const preview_frame = @import("../preview/frame.zig");
const FrameWarning = preview_frame.Warning;
const ModuleWarnings = lsp_preview.ModuleWarnings;

const logger = std.log.scoped(.lsp);

/// Custom notification telling the editor where the viewport WebSocket listens, and which
/// version of the protocol its frames are (preview/frame.zig): `ViewportReady`.
pub const VIEWPORT_READY_NOTIFICATION = "kupcad/viewportReady";
/// Environment variable overriding the preferred viewport port ("0" = always ephemeral).
pub const VIEWPORT_PORT_ENV = "KUPCAD_VIEWPORT_PORT";
/// What the server's requests to the editor are called (`kupcad/1`, ...), so their answers
/// are known for its own.
const REQUEST_ID_PREFIX = "kupcad/";
/// The registration the data-file watchers are made under (Handler.watchFilesRead).
const WATCH_REGISTRATION_ID = REQUEST_ID_PREFIX ++ "data-files";
const WATCHED_FILES_METHOD = "workspace/didChangeWatchedFiles";
/// The command (`workspace/executeCommand`) a front end gives a document's parameters values
/// with: `[{"uri": "file:///...", "values": {"width": 40}}]`.
pub const SET_PARAMS_COMMAND = "kupcad.setParams";
/// The command a front end chooses the document the viewport shows with, and asks for its
/// frame: `[{"uri": "file:///..."}]`.
pub const PREVIEW_COMMAND = "kupcad.preview";
/// The commands the server runs, as `initialize` declares them.
const COMMANDS = [_][]const u8{ SET_PARAMS_COMMAND, PREVIEW_COMMAND };
/// The flag a language client gives a server it talks to on stdin and stdout (VS Code's adds
/// it for that transport): the server's only one, so it changes nothing. Refused, the server
/// ended before it started, and the extension's never ran.
pub const STDIO_FLAG = "--stdio";
/// The origin of a page of the host's own that may read the viewport socket (the desktop
/// app's webview), as the page's `location.origin` gives it.
pub const VIEWPORT_ORIGIN_FLAG = "--viewport-origin";

pub const USAGE =
    \\Usage: kupcad lsp [--stdio] [--viewport-origin <origin>] [--memory-limit <size>]
    \\
    \\Starts the language server on stdin and stdout (--stdio, which language clients
    \\give, says so; it is the only transport). Editors start it themselves;
    \\the VS Code extension runs it for .kup files. It runs scripts in a worker
    \\process of its own (kupcad lsp --preview-worker), which it restarts if it crashes.
    \\
    \\Options:
    \\  --viewport-origin <origin>  Let the page at <origin> (scheme://host[:port], such as
    \\                              tauri://localhost) read the viewport socket, besides
    \\                              VS Code's webviews
    \\  --memory-limit <size>       Most memory a preview may hold, as 512MB or 8GB, in
    \\                              place of KUPCAD_MEMORY_LIMIT and the project's
    \\                              vm_memory_limit (1GB without any)
    \\
;

/// Resolves the preferred viewport port from the environment, defaulting to DEFAULT_PORT. A
/// value that is no port is warned of, naming it, and the default taken: it became the
/// default silently.
pub fn preferredViewportPort(environ: *const std.process.Environ.Map) u16 {
    const raw = environ.get(VIEWPORT_PORT_ENV) orelse return viewport_ws.DEFAULT_PORT;
    return std.fmt.parseInt(u16, raw, 10) catch {
        logger.warn("{s} is '{s}', which is no port (0 to 65535): the viewport prefers {d}", .{ VIEWPORT_PORT_ENV, raw, viewport_ws.DEFAULT_PORT });
        return viewport_ws.DEFAULT_PORT;
    };
}

pub const DocumentBuffer = struct {
    uri: []const u8,
    /// What the session and imports call it (Handler.modulePath), owned.
    module_path: []const u8,
    source: []const u8,
    doc: ?api.Document = null,
    /// What the runs warned of in it (Handler.warningsIn), in `run_warnings_memory`, shown
    /// beside its lint findings until an edit moves the lines they are on.
    run_warnings: []const FrameWarning = &.{},
    run_warnings_memory: std.heap.ArenaAllocator,

    /// Takes a copy of `warnings` as its runs', in place of the last (none, when the copy fails).
    fn setRunWarnings(self: *DocumentBuffer, warnings: []const FrameWarning) !void {
        self.forgetRunWarnings();
        self.run_warnings = try copyWarnings(self.run_warnings_memory.allocator(), warnings);
    }

    fn forgetRunWarnings(self: *DocumentBuffer) void {
        self.run_warnings = &.{};
        _ = self.run_warnings_memory.reset(.retain_capacity);
    }

    pub fn deinit(self: *DocumentBuffer, allocator: std.mem.Allocator) void {
        self.run_warnings_memory.deinit();
        allocator.free(self.uri);
        allocator.free(self.module_path);
        allocator.free(self.source);
        if (self.doc) |*d| d.deinit();
    }
};

const ScopeContext = struct {
    def_name: ?[]const u8 = null,
    class_name: ?[]const u8 = null,
};

inline fn findEnclosingScope(doc: *const api.Document, start_node: ast.NodeIndex) ScopeContext {
    var current = start_node;
    var ctx = ScopeContext{};

    while (current != .none) {
        const p_idx = doc.parents[@backingInt(current)];
        if (p_idx == .none) break;
        const p_node = doc.tree.getNode(p_idx) orelse break;
        switch (p_node.tag) {
            .def_stmt => {
                if (ctx.def_name == null) {
                    const ds = doc.tree.defStmt(p_node);
                    ctx.def_name = doc.tree.getString(ds.name);
                }
            },
            .class_stmt => {
                if (ctx.class_name == null) {
                    ctx.class_name = doc.tree.getString(doc.tree.className(doc.tree.classStmt(p_node)));
                }
            },
            else => {},
        }
        current = p_idx;
    }
    return ctx;
}

/// `client/registerCapability` of the data-file watchers, as it is sent.
const WatchRegistrations = struct {
    registrations: []const Registration,

    const Registration = struct {
        id: []const u8,
        method: []const u8,
        registerOptions: struct { watchers: []const Watcher },
    };
    /// A file by its path relative to the workspace folder, `baseUri`.
    const Watcher = struct { globPattern: struct { baseUri: []const u8, pattern: []const u8 } };
};

/// `client/unregisterCapability`, as it is sent (`unregisterations` is the protocol's spelling).
const WatchUnregistrations = struct {
    unregisterations: []const struct { id: []const u8, method: []const u8 },
};

/// `path` as a glob pattern matching only it: a glob's own characters are put in brackets
/// (`[*]`). A `]` on its own is no glob character. Caller owns the result.
pub fn globEscaped(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (path) |c| switch (c) {
        '*', '?', '[', '{', '}' => try out.print(allocator, "[{c}]", .{c}),
        else => try out.append(allocator, c),
    };
    return out.toOwnedSlice(allocator);
}

/// Where the preview's frames go: the viewers connected to the viewport socket
/// (viewport_ws.zig, `ofSocket`), or a test's.
pub const Viewport = struct {
    ptr: *anyopaque,
    vtable: *const VTable,
    /// Where viewers connect, which `kupcad/viewportReady` announces.
    port: u16,

    pub const VTable = struct {
        viewers: *const fn (ptr: *anyopaque) usize,
        send: *const fn (ptr: *anyopaque, frame: []const u8) anyerror!void,
    };

    const SOCKET: VTable = .{ .viewers = socketViewers, .send = socketSend };

    /// How many viewers are connected: with none, no frame is made.
    pub fn viewers(self: Viewport) usize {
        return self.vtable.viewers(self.ptr);
    }

    /// Gives `frame` to every viewer connected.
    pub fn send(self: Viewport, frame: []const u8) !void {
        return self.vtable.send(self.ptr, frame);
    }

    pub fn ofSocket(socket: *ViewportWsServer) Viewport {
        return .{ .ptr = socket, .vtable = &SOCKET, .port = socket.port };
    }

    fn socketViewers(ptr: *anyopaque) usize {
        const socket: *ViewportWsServer = @ptrCast(@alignCast(ptr));
        return socket.clientCount();
    }

    fn socketSend(ptr: *anyopaque, frame: []const u8) anyerror!void {
        const socket: *ViewportWsServer = @ptrCast(@alignCast(ptr));
        return socket.broadcastBinary(frame);
    }
};

/// `kupcad/viewportReady`'s params: the port the viewport socket bound, and the protocol
/// version of what it sends.
pub const ViewportReady = struct {
    port: u16,
    protocolVersion: u32 = preview_frame.PROTOCOL_VERSION,
};

/// A diagnostic as `textDocument/publishDiagnostics` sends it.
const PublishedDiagnostic = struct {
    const Position = lsp.types.Position;

    range: struct { start: Position, end: Position },
    severity: u32,
    source: []const u8,
    message: []const u8,
    /// The lint rule's id, which editors show beside the message.
    code: ?[]const u8 = null,
    /// Where the code is explained, which editors link the code to: the rule's section of
    /// the docs, or the compile error codes'.
    codeDescription: ?struct { href: []const u8 } = null,
};

/// The documentation of a finding's code: a lint rule has a section of its own, a syntax or
/// compile error its row in the codes' table.
fn codeDocsUrl(arena: std.mem.Allocator, d: anytype) ![]const u8 {
    if (d.ruleId()) |rule| {
        return std.fmt.allocPrint(arena, "https://docs.kupcad.org/reference/tooling/lint-rules/#{s}", .{rule});
    }
    return "https://docs.kupcad.org/reference/language/errors/#compile-error-codes";
}

pub const Handler = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    transport: *lsp.Transport,
    offset_encoding: lsp.offsets.Encoding = .@"utf-16",
    files: std.StringHashMapUnmanaged(DocumentBuffer) = .empty,

    /// Where scripts run: the preview and the run hovers read (lsp_preview.zig), in a worker
    /// process when the server runs (lsp_worker.zig), in this one in tests.
    preview: Preview,
    /// Null when the viewport server failed to start; language features keep working.
    viewport: ?Viewport,
    /// The workspace folder the editor opened (absolute, owned): documents are known by
    /// their path relative to it, so their relative imports find each other.
    root: ?[]u8 = null,
    /// The workspace folder as the editor named it (owned): the base the data-file watchers
    /// are relative to.
    root_uri: ?[]u8 = null,
    /// The editor can be asked to watch files, by paths relative to a folder
    /// (`workspace.didChangeWatchedFiles` with dynamic registration and relative patterns).
    can_watch_files: bool = false,
    /// The editor shows the progress of work the server starts (`window.workDoneProgress`):
    /// a preview's build that runs past `progress_delay` (lsp_progress.zig).
    shows_progress: bool = false,
    progress_delay: std.Io.Duration = lsp_progress.DELAY,
    /// The data files the editor watches for the preview (owned, sorted; watchFilesRead).
    watched_files: [][]u8 = &.{},
    /// What each module's last run warned of, by its path (owned): a warning is shown in the
    /// document it names (`file`, a library whose code warned), else in the module's own.
    run_warnings: std.StringArrayHashMapUnmanaged(RunWarnings) = .empty,
    /// The number of the last request the server sent the editor.
    last_request: u32 = 0,
    /// The document whose frame the viewport shows (its module path and URI owned): the one
    /// last edited, until a front end chooses one (`kupcad.preview`).
    previewed: ?lsp_preview.Target = null,
    /// A front end chose the document shown: an edit of another no longer shows that one.
    preview_chosen: bool = false,
    /// A setting of the environment the server couldn't take (borrowed): the editor is told
    /// once it is initialized. The server ended on it, which an editor shows as a server that
    /// died before it started.
    setting_problem: ?[]const u8 = null,
    /// An edit hasn't been evaluated yet.
    preview_pending: bool = false,
    /// The hash of the last frame the viewers were sent: the same frame (a run that made it
    /// again) isn't sent again.
    sent_frame: ?u64 = null,
    /// The viewers may lack the frame: one asked for it (`kupcad.preview`), or there were none
    /// to send the last to. The next is sent, the same or not.
    frame_owed: bool = false,

    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        transport: *lsp.Transport,
        preview: Preview,
        viewport: ?Viewport,
    ) Handler {
        return .{
            .allocator = allocator,
            .io = io,
            .transport = transport,
            .offset_encoding = .@"utf-16",
            .files = .empty,
            .preview = preview,
            .viewport = viewport,
        };
    }

    /// Gives the preview the document's source; it is evaluated once the editor goes quiet
    /// (`evaluatePreview`, run by the inbox), not on every keystroke. The module is named
    /// by its path in the project (modulePath), and its unsaved text is what imports of it
    /// read; the modules importing it are evaluated again with it. Its frame names it by
    /// `uri`.
    fn syncSession(self: *Handler, uri: []const u8, module_path: []const u8, source: []const u8) !void {
        defer self.tellOfCrash();
        try self.preview.update(module_path, source);
        // The document chosen may import this one: it runs again with it
        if (!self.preview_chosen) try self.showDocument(uri, module_path);
        if (self.previewed != null) self.preview_pending = true;
    }

    /// The viewport shows the document at `uri` (`module_path`) from now on.
    fn showDocument(self: *Handler, uri: []const u8, module_path: []const u8) !void {
        const uri_copy = try self.allocator.dupe(u8, uri);
        errdefer self.allocator.free(uri_copy);
        const path_copy = try self.allocator.dupe(u8, module_path);
        self.dropPreviewed();
        self.previewed = .{ .module_path = path_copy, .uri = uri_copy };
    }

    fn dropPreviewed(self: *Handler) void {
        const shown = self.previewed orelse return;
        self.allocator.free(shown.module_path);
        self.allocator.free(shown.uri);
        self.previewed = null;
    }

    /// What the session and imports call the document at `uri`: its path relative to the
    /// workspace root (as `./hw.kup` in another file resolves), else its absolute path, else
    /// the URI itself (an unsaved buffer). They used to know it by its URI, which no import
    /// names, so open documents never linked. Caller owns the result.
    fn modulePath(self: *const Handler, allocator: std.mem.Allocator, uri: []const u8) ![]u8 {
        var scratch = std.heap.ArenaAllocator.init(allocator);
        defer scratch.deinit();
        const path = try documentPath(scratch.allocator(), uri) orelse return allocator.dupe(u8, uri);
        if (self.root) |root| if (under(path, root)) |inside| return allocator.dupe(u8, inside);
        return allocator.dupe(u8, path);
    }

    /// Takes the workspace folder from `initialize`: its first folder, else its root URI.
    fn setRoot(self: *Handler, request: lsp.types.InitializeParams) !void {
        const uri = if (request.workspaceFolders) |folders| (if (folders.len > 0) folders[0].uri else null) else null;
        const root_uri = uri orelse request.rootUri orelse return;
        var scratch = std.heap.ArenaAllocator.init(self.allocator);
        defer scratch.deinit();
        const path = try documentPath(scratch.allocator(), root_uri) orelse return;
        const trimmed = std.mem.trimEnd(u8, path, "/");
        self.root = try self.allocator.dupe(u8, trimmed);
        self.root_uri = try self.allocator.dupe(u8, root_uri);
        try self.preview.setRoot(trimmed);
    }

    /// Evaluates the preview and sends the shown document's frame (preview/frame.zig) to the
    /// viewport, unless the viewers have it already (the preview says `unchanged`, or it is
    /// the frame last sent) and can't lack it. An edit that
    /// arrives meanwhile cancels it (the inbox sets the preview's cancel token).
    pub fn evaluatePreview(self: *Handler) void {
        defer self.tellOfCrash();
        self.preview_pending = false;
        const target = self.previewed orelse return;
        const viewport = if (self.viewport) |v| (if (v.viewers() > 0) v else null) else null;
        // None watching: whoever connects next lacks the frame
        if (viewport == null) self.frame_owed = true;
        const want: lsp_preview.Want = if (viewport == null) .none else if (self.frame_owed) .any else .new;
        var report: lsp_progress.Report = .{ .io = self.io, .transport = self.transport, .allocator = self.allocator };
        self.startProgress(&report, target);
        const outcome = self.preview.evaluate(self.allocator, target, want);
        // Ended however the build ended (a cancel by an edit too), before anything else is
        // written to the editor
        report.finish();
        switch (outcome) {
            .frame => |bytes| {
                defer self.allocator.free(bytes);
                self.sendFrame(viewport.?, bytes);
            },
            .nothing, .unchanged => {},
            // Stopped by a message: run again once the editor is quiet. The modules it
            // finished stay evaluated, so the next run picks up where it stopped (and
            // tells which files they all read).
            .cancelled => {
                self.preview_pending = true;
                return;
            },
            // The worker running it ended (tellOfCrash says so); the next edit starts another.
            .crashed => return,
        }
        self.watchFilesRead();
        self.showRunWarnings();
    }

    /// Tells the editor of the build of `target` through `report` once it has run
    /// `progress_delay`, if the editor shows such progress.
    fn startProgress(self: *Handler, report: *lsp_progress.Report, target: lsp_preview.Target) void {
        if (!self.shows_progress) return;
        self.last_request += 1;
        var id_buf: [32]u8 = undefined;
        var token_buf: [48]u8 = undefined;
        var title_buf: [256]u8 = undefined;
        const id = std.fmt.bufPrint(&id_buf, REQUEST_ID_PREFIX ++ "{d}", .{self.last_request}) catch unreachable;
        const token = std.fmt.bufPrint(&token_buf, REQUEST_ID_PREFIX ++ "build/{d}", .{self.last_request}) catch unreachable;
        const title = std.fmt.bufPrint(&title_buf, "Building {s}", .{std.fs.path.basename(target.module_path)}) catch "Building";
        report.start(self.progress_delay, id, token, title);
    }

    /// Shows what the runs warned of on the open documents they are in: a document whose
    /// warnings changed has its diagnostics published again, its lint findings with them. A
    /// library's warning is in the library, whichever module's run called it.
    fn showRunWarnings(self: *Handler) void {
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const modules = self.preview.takeRunWarnings(arena) catch |err| {
            logger.warn("Could not read what the runs warned of: {}", .{err});
            return;
        };
        for (modules) |module| self.keepRunWarnings(module) catch |err| {
            logger.warn("Could not keep what {s} warned of: {}", .{ module.module_path, err });
        };
        var buffers = self.files.valueIterator();
        while (buffers.next()) |buf| {
            const warnings = self.warningsIn(arena, buf.module_path) catch continue;
            if (sameWarnings(buf.run_warnings, warnings)) continue;
            buf.setRunWarnings(warnings) catch |err| {
                logger.warn("Could not keep what was warned of in {s}: {}", .{ buf.module_path, err });
                continue;
            };
            self.runDiagnostics(arena, buf) catch |err| logger.warn("Could not publish {s}'s diagnostics: {}", .{ buf.uri, err });
        }
    }

    /// Keeps `module`'s run's warnings in place of its last run's.
    fn keepRunWarnings(self: *Handler, module: ModuleWarnings) !void {
        const entry = try self.run_warnings.getOrPut(self.allocator, module.module_path);
        if (!entry.found_existing) {
            // The key is the module's own copy: what the worker sent goes with its arena
            entry.key_ptr.* = self.allocator.dupe(u8, module.module_path) catch |err| {
                _ = self.run_warnings.orderedRemove(module.module_path);
                return err;
            };
            entry.value_ptr.* = .{ .memory = .init(self.allocator) };
        }
        const run = entry.value_ptr;
        run.warnings = &.{};
        _ = run.memory.reset(.retain_capacity);
        run.warnings = try copyWarnings(run.memory.allocator(), module.warnings);
    }

    /// What the runs warned of in the module at `module_path`, each once (a library's top
    /// level warns in its own run and in each importer's), owned by `arena`.
    fn warningsIn(self: *const Handler, arena: std.mem.Allocator, module_path: []const u8) ![]const FrameWarning {
        var found: std.ArrayList(FrameWarning) = .empty;
        for (self.run_warnings.keys(), self.run_warnings.values()) |ran, run| {
            for (run.warnings) |w| {
                if (!std.mem.eql(u8, w.file orelse ran, module_path)) continue;
                if (containsWarning(found.items, w)) continue;
                try found.append(arena, .{ .message = w.message, .line = w.line, .column = w.column });
            }
        }
        return found.items;
    }

    /// Forgets what the runs warned of in the module at `module_path`: it was edited, and its
    /// lines moved. A run of it, or of a module that calls it, says what it warns of now.
    fn forgetWarningsIn(self: *Handler, module_path: []const u8) void {
        for (self.run_warnings.keys(), self.run_warnings.values()) |ran, *run| {
            const kept = run.memory.allocator().alloc(FrameWarning, run.warnings.len) catch continue;
            var count: usize = 0;
            for (run.warnings) |w| {
                if (std.mem.eql(u8, w.file orelse ran, module_path)) continue;
                kept[count] = w;
                count += 1;
            }
            run.warnings = kept[0..count];
        }
    }

    /// The open document the session knows as `module_path`, if one is.
    fn bufferOf(self: *Handler, module_path: []const u8) ?*DocumentBuffer {
        var buffers = self.files.valueIterator();
        while (buffers.next()) |buf| {
            if (std.mem.eql(u8, buf.module_path, module_path)) return buf;
        }
        return null;
    }

    /// Gives the viewers `frame`, unless it is the one they were last sent (a run made the
    /// same frame again) and they can't lack it (frame_owed).
    fn sendFrame(self: *Handler, viewport: Viewport, frame: []const u8) void {
        const hash = std.hash.Wyhash.hash(0, frame);
        if (!self.frame_owed and self.sent_frame == hash) return;
        viewport.send(frame) catch |err| {
            logger.warn("Viewport broadcast failed: {}", .{err});
            return;
        };
        self.sent_frame = hash;
        self.frame_owed = false;
    }

    /// Asks the editor to watch the files the preview's runs read as data (`import_json`,
    /// `import_stl`), when they differ from those it watches: saving one then runs the
    /// modules that read it again (`workspace/didChangeWatchedFiles`). The preview read them
    /// once, and showed the old data until the document was edited.
    fn watchFilesRead(self: *Handler) void {
        if (!self.can_watch_files) return;
        const root_uri = self.root_uri orelse return;
        const files = self.preview.filesRead(self.allocator) catch |err| {
            logger.warn("Could not learn which files the preview read: {}", .{err});
            return;
        };
        if (sameFiles(files, self.watched_files)) return freeFiles(self.allocator, files);
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        self.sendWatchers(arena.allocator(), root_uri, files) catch |err| {
            logger.warn("Could not ask the editor to watch the files the preview read: {}", .{err});
            return freeFiles(self.allocator, files);
        };
        freeFiles(self.allocator, self.watched_files);
        self.watched_files = files;
    }

    /// Replaces the watchers registered for the data files with ones for `files`.
    fn sendWatchers(self: *Handler, arena: std.mem.Allocator, root_uri: []const u8, files: []const []u8) !void {
        if (self.watched_files.len > 0) {
            try self.sendRequest(arena, "client/unregisterCapability", WatchUnregistrations, .{
                .unregisterations = &.{.{ .id = WATCH_REGISTRATION_ID, .method = WATCHED_FILES_METHOD }},
            });
        }
        if (files.len == 0) return;
        const watchers = try arena.alloc(WatchRegistrations.Watcher, files.len);
        for (files, watchers) |path, *watcher| {
            watcher.* = .{ .globPattern = .{ .baseUri = root_uri, .pattern = try globEscaped(arena, path) } };
        }
        try self.sendRequest(arena, "client/registerCapability", WatchRegistrations, .{ .registrations = &.{.{
            .id = WATCH_REGISTRATION_ID,
            .method = WATCHED_FILES_METHOD,
            .registerOptions = .{ .watchers = watchers },
        }} });
    }

    fn sendRequest(self: *Handler, arena: std.mem.Allocator, method: []const u8, comptime Params: type, params: Params) !void {
        self.last_request += 1;
        const id = try arena.print(REQUEST_ID_PREFIX ++ "{d}", .{self.last_request});
        try self.transport.writeRequest(self.io, arena, .{ .string = id }, method, Params, params, .{});
    }

    fn sameFiles(a: []const []const u8, b: []const []const u8) bool {
        if (a.len != b.len) return false;
        for (a, b) |x, y| if (!std.mem.eql(u8, x, y)) return false;
        return true;
    }

    /// Tells the user the process running scripts ended, whichever call noticed: they would
    /// otherwise see only a viewport that stopped updating, or hovers without values.
    fn tellOfCrash(self: *Handler) void {
        const subject = self.preview.takeCrash() orelse return;
        var buf: [512]u8 = undefined;
        const text = std.mem.print(&buf, "KupCAD: the worker process running scripts for the preview and hovers crashed (with {s}). The editor keeps working; the next edit starts a new one (the output panel says more).", .{subject}) catch "KupCAD: the worker process running scripts for the preview crashed; the next edit starts a new one.";
        self.transport.writeNotification(self.io, self.allocator, "window/showMessage", lsp.types.window.ShowMessageParams, .{ .type = .Warning, .message = text }, .{}) catch |err| {
            logger.warn("Could not tell the editor the preview crashed: {}", .{err});
        };
    }

    /// The preview as the inbox's slow work.
    pub fn previewWork(self: *Handler) lsp_inbox.Work {
        const Hooks = struct {
            fn pending(context: *anyopaque) bool {
                const handler: *Handler = @ptrCast(@alignCast(context));
                return handler.preview_pending;
            }
            fn run(context: *anyopaque) void {
                const handler: *Handler = @ptrCast(@alignCast(context));
                handler.evaluatePreview();
            }
        };
        return .{ .context = self, .pending = Hooks.pending, .run = Hooks.run, .cancel = self.preview.cancelToken() };
    }

    pub fn deinit(self: *Handler) void {
        self.dropPreviewed();
        if (self.root) |r| self.allocator.free(r);
        if (self.root_uri) |r| self.allocator.free(r);
        freeFiles(self.allocator, self.watched_files);
        for (self.run_warnings.keys(), self.run_warnings.values()) |path, *run| {
            self.allocator.free(path);
            run.memory.deinit();
        }
        self.run_warnings.deinit(self.allocator);
        var it = self.files.iterator();
        while (it.next()) |entry| {
            entry.value_ptr.deinit(self.allocator);
        }
        self.files.deinit(self.allocator);
    }

    pub fn initialize(
        self: *Handler,
        _: std.mem.Allocator,
        request: lsp.types.InitializeParams,
    ) lsp.types.InitializeResult {
        logger.info("Initializing server", .{});
        self.setRoot(request) catch |err| logger.warn("Could not open the workspace folder: {}; each document's imports are read from its project's folder", .{err});

        // The client's preferred encoding among the two columns are computed in: UTF-8 or
        // UTF-16 (the default every client supports). UTF-32 was announced when offered
        // first, while every column was still counted in UTF-16.
        if (request.capabilities.general) |general| {
            for (general.positionEncodings orelse &.{}) |encoding| {
                self.offset_encoding = switch (encoding) {
                    .@"utf-8" => .@"utf-8",
                    .@"utf-16" => .@"utf-16",
                    .@"utf-32", .custom_value => continue,
                };
                break;
            }
        }

        if (request.capabilities.workspace) |workspace| if (workspace.didChangeWatchedFiles) |watched| {
            self.can_watch_files = (watched.dynamicRegistration orelse false) and (watched.relativePatternSupport orelse false);
        };
        if (request.capabilities.window) |window| self.shows_progress = window.workDoneProgress orelse false;

        const server_capabilities = serverCapabilities(self.offset_encoding);
        if (builtin.mode == .debug) {
            lsp.basic_server.validateServerCapabilities(Handler, server_capabilities);
        }

        return .{
            .serverInfo = .{
                .name = "kupcad-lsp",
                .version = build_info.version,
            },
            .capabilities = server_capabilities,
        };
    }

    /// What the server offers. Every capability needs its handler: lsp_kit checks that in
    /// Debug builds, so declaring inlay hints as plain `true` (which promises
    /// `inlayHint/resolve` too) made a Debug server panic on `initialize`.
    pub fn serverCapabilities(encoding: lsp.offsets.Encoding) lsp.types.ServerCapabilities {
        return .{
            .positionEncoding = switch (encoding) {
                .@"utf-8" => .@"utf-8",
                .@"utf-16" => .@"utf-16",
                .@"utf-32" => .@"utf-32",
            },
            .textDocumentSync = .{
                .text_document_sync_options = .{
                    .openClose = true,
                    .change = .Full,
                },
            },
            .documentFormattingProvider = .{ .bool = true },
            .hoverProvider = .{ .bool = true },
            .definitionProvider = .{ .bool = true },
            // The hints are complete when sent: nothing to resolve later.
            .inlayHintProvider = .{ .inlay_hint_options = .{ .resolveProvider = false } },
            .completionProvider = .{
                .triggerCharacters = &.{ ".", ":" },
            },
            .documentSymbolProvider = .{ .bool = true },
            .codeActionProvider = .{ .bool = true },
            // The lenses are complete when sent: nothing to resolve later.
            .codeLensProvider = .{ .resolveProvider = false },
            .executeCommandProvider = .{ .commands = &COMMANDS },
        };
    }

    pub fn initialized(self: *Handler, arena: std.mem.Allocator, _: lsp.types.InitializedParams) void {
        if (self.setting_problem) |problem| {
            self.transport.writeNotification(self.io, arena, "window/showMessage", lsp.types.window.ShowMessageParams, .{ .type = .Warning, .message = problem }, .{}) catch |err| {
                logger.warn("Could not tell the editor of the setting it can't take: {}", .{err});
            };
        }
        // Tell the editor which port the viewport actually bound (it may be ephemeral), so the
        // extension never has to hard-code it. Sent after `initialized` per LSP lifecycle rules.
        const viewport = self.viewport orelse return;
        self.transport.writeNotification(self.io, arena, VIEWPORT_READY_NOTIFICATION, ViewportReady, .{ .port = viewport.port }, .{}) catch |err| {
            logger.warn("Failed to announce viewport port: {}", .{err});
        };
    }

    pub fn shutdown(_: *Handler, _: std.mem.Allocator, _: void) ?void {
        return null;
    }

    pub fn exit(_: *Handler, _: std.mem.Allocator, _: void) void {}

    inline fn useUtf8(self: *const Handler) bool {
        return self.offset_encoding == .@"utf-8";
    }

    /// `offset` as the editor counts it (lsp_actions.position, in the negotiated encoding).
    fn lspPosition(self: *const Handler, line_index: *const api.LineIndex, offset: u32) lsp.types.Position {
        const at = lsp_actions.position(line_index, offset, if (self.useUtf8()) .utf8 else .utf16);
        return .{ .line = at.line, .character = at.character };
    }

    pub fn @"textDocument/didOpen"(
        self: *Handler,
        arena: std.mem.Allocator,
        params: lsp.types.TextDocument.DidOpenParams,
    ) !void {
        logger.debug("Opened {s}", .{params.textDocument.uri});
        const buf = try self.hold(params.textDocument.uri, params.textDocument.text);
        try self.syncSession(buf.uri, buf.module_path, buf.source);
        const held = self.files.getPtr(params.textDocument.uri).?;
        // What a run warned of in it before it was opened (a library an open script calls)
        try held.setRunWarnings(try self.warningsIn(arena, held.module_path));
        try self.runDiagnostics(arena, held);
    }

    /// Holds the document at `uri` with `text`, in place of one held there before. Held, it
    /// is the files' to free: what fails after (its diagnostics not sent) leaves it there.
    fn hold(self: *Handler, uri: []const u8, text: []const u8) !*const DocumentBuffer {
        if (self.files.fetchRemove(uri)) |kv| {
            var old_doc = kv.value;
            old_doc.deinit(self.allocator);
        }

        const uri_dup = try self.allocator.dupe(u8, uri);
        errdefer self.allocator.free(uri_dup);
        const module_path = try self.modulePath(self.allocator, uri);
        errdefer self.allocator.free(module_path);
        const source_dup = try self.allocator.dupe(u8, text);
        errdefer self.allocator.free(source_dup);

        var parsed_doc = api.Document.parse(self.allocator, source_dup) catch null;
        errdefer if (parsed_doc) |*d| d.deinit();
        const entry = try self.files.getOrPut(self.allocator, uri_dup);
        entry.value_ptr.* = .{
            .uri = uri_dup,
            .module_path = module_path,
            .source = source_dup,
            .doc = parsed_doc,
            .run_warnings_memory = .init(self.allocator),
        };
        return entry.value_ptr;
    }

    pub fn @"textDocument/didChange"(
        self: *Handler,
        arena: std.mem.Allocator,
        params: lsp.types.TextDocument.DidChangeParams,
    ) !void {
        logger.debug("Changed {s}", .{params.textDocument.uri});
        // The server syncs whole texts: of several, the last is the document's
        if (params.contentChanges.len > 0) {
            switch (params.contentChanges[params.contentChanges.len - 1]) {
                .text_document_content_change_whole_document => |doc_change| {
                    if (self.files.getPtr(params.textDocument.uri)) |buf| {
                        // Copied before the old source goes: a copy that fails leaves the
                        // buffer whole, not with a source freed twice
                        const source = try self.allocator.dupe(u8, doc_change.text);
                        self.allocator.free(buf.source);
                        if (buf.doc) |*d| d.deinit();
                        // Its lines moved: its next run says what it warns of now
                        buf.forgetRunWarnings();
                        self.forgetWarningsIn(buf.module_path);

                        buf.source = source;
                        buf.doc = api.Document.parse(self.allocator, buf.source) catch null;

                        try self.syncSession(buf.uri, buf.module_path, buf.source);
                        try self.runDiagnostics(arena, buf);
                    }
                },
                else => {},
            }
        }
    }

    pub fn @"textDocument/didClose"(
        self: *Handler,
        arena: std.mem.Allocator,
        params: lsp.types.TextDocument.DidCloseParams,
    ) !void {
        const uri = params.textDocument.uri;
        logger.debug("Closed {s}", .{uri});
        // The editor keeps the last diagnostics it was sent for a file until told otherwise.
        try self.publishDiagnostics(arena, uri, &.{});
        var closed = (self.files.fetchRemove(uri) orelse return).value;
        defer closed.deinit(self.allocator);
        defer self.tellOfCrash();
        // Shown no more: the next document edited is, until a front end chooses one. Chosen,
        // it stayed shown, and no edit of another showed that one
        if (self.previewed) |shown| if (std.mem.eql(u8, shown.uri, uri)) {
            self.dropPreviewed();
            self.preview_chosen = false;
        };
        try self.preview.remove(closed.module_path);
        // A document another one imports is read from disk now, which may differ from the
        // text the editor had
        if (self.previewed != null) self.preview_pending = true;
    }

    /// The server's commands (COMMANDS). An unknown one, or arguments of another shape, is
    /// error.InvalidParams, the reason logged.
    pub fn @"workspace/executeCommand"(
        self: *Handler,
        arena: std.mem.Allocator,
        params: lsp.types.workspace.execute_command.Params,
    ) !?lsp.types.LSPAny {
        const arguments = params.arguments orelse &.{};
        if (std.mem.eql(u8, params.command, SET_PARAMS_COMMAND)) {
            try self.setParams(arena, try setParamsArgument(arena, arguments));
        } else if (std.mem.eql(u8, params.command, PREVIEW_COMMAND)) {
            try self.choosePreview(arena, (try oneArgument(struct { uri: []const u8 }, arena, PREVIEW_COMMAND, "{\"uri\": ...}", arguments)).uri);
        } else {
            logger.warn("Unknown command: {s}", .{params.command});
            return error.InvalidParams;
        }
        return null;
    }

    /// `kupcad.setParams` (SET_PARAMS_COMMAND): the document at `uri` runs with `values`, a
    /// JSON object of names and values as `kupcad build -P` reads, from now on (its preview
    /// and its hovers; another call replaces them). A document the preview shows runs again,
    /// and its frame says what came of them.
    fn setParams(self: *Handler, arena: std.mem.Allocator, set: SetParams) !void {
        const module_path = try self.modulePath(arena, set.uri);
        defer self.tellOfCrash();
        try self.preview.setParams(module_path, &set.values);
        if (self.previewed) |shown| {
            if (std.mem.eql(u8, shown.module_path, module_path)) self.preview_pending = true;
        }
    }

    /// `kupcad.preview` (PREVIEW_COMMAND): the viewport shows the document at `uri`, whatever
    /// is edited, and its frame is sent once the editor is quiet, though the viewers had it:
    /// a viewer just opened asks for it so.
    fn choosePreview(self: *Handler, arena: std.mem.Allocator, uri: []const u8) !void {
        try self.showDocument(uri, try self.modulePath(arena, uri));
        self.preview_chosen = true;
        self.frame_owed = true;
        self.preview_pending = true;
    }

    /// A file was saved, created or deleted on disk: one the editor watches for the preview
    /// (watchFilesRead), or a `.kup` file, which the extension reports. The modules that
    /// read it, as data or as an import of a module that isn't open, run again once the
    /// editor is quiet. An open document's own text is what the preview reads, not the disk.
    pub fn @"workspace/didChangeWatchedFiles"(
        self: *Handler,
        arena: std.mem.Allocator,
        params: lsp.types.workspace.did_change_watched_files.Params,
    ) !void {
        defer self.tellOfCrash();
        var changed = false;
        for (params.changes) |change| {
            if (self.files.contains(change.uri)) continue;
            const path = try self.modulePath(arena, change.uri);
            if (!try self.preview.fileChanged(path)) continue;
            logger.debug("{s} changed on disk", .{path});
            changed = true;
        }
        if (changed and self.previewed != null) self.preview_pending = true;
    }

    pub fn @"textDocument/formatting"(
        self: *Handler,
        arena: std.mem.Allocator,
        params: lsp.types.document_formatting.Params,
    ) !?[]const lsp.types.TextEdit {
        logger.debug("Formatting requested for {s}", .{params.textDocument.uri});
        const doc_buf = self.files.get(params.textDocument.uri) orelse return null;
        const source = doc_buf.source;

        const doc = doc_buf.doc orelse return null;

        const config = self.projectConfig(arena, params.textDocument.uri);
        const formatted = api.formatCode(arena, source, config.fmt) catch |err| {
            logger.debug("Not formatted: {}", .{err});
            return null;
        };

        const line_index = &doc.line_index;
        var edits = std.ArrayList(lsp.types.TextEdit).empty;
        try edits.append(arena, .{
            .range = .{
                .start = .{ .line = 0, .character = 0 },
                .end = self.lspPosition(line_index, @intCast(source.len)),
            },
            .newText = formatted,
        });
        return edits.items;
    }

    /// Context-Aware Hover Provider using doc.parents, doc.symbols, and lsp.offsets.positionToIndex
    pub fn @"textDocument/hover"(
        self: *Handler,
        arena: std.mem.Allocator,
        params: lsp.types.Hover.Params,
    ) ?lsp.types.Hover {
        logger.debug("Hover requested for {s}", .{params.textDocument.uri});
        const buf = self.files.get(params.textDocument.uri) orelse return null;
        const doc = buf.doc orelse return null;

        const target_offset = lsp.offsets.positionToIndex(buf.source, params.position, self.offset_encoding);
        const tok_idx = lsp_definition.tokenAt(&doc, target_offset) orelse return null;
        const found_node_idx = lsp_definition.nodeOfToken(&doc, tok_idx);
        if (found_node_idx == .none) return null;
        const target_node = doc.tree.getNode(found_node_idx).?;
        const scope = findEnclosingScope(&doc, found_node_idx);

        // The text is the arena's, as the answer is: freed at the end here (the arena reclaims
        // its last allocation), the answer read memory that the next allocation reused
        var out: std.Io.Writer.Allocating = .init(arena);

        // AST Base Formatting
        if (target_node.tag == .identifier or target_node.tag == .assignment) {
            const name = if (target_node.tag == .assignment) doc.tree.getString(doc.tree.assignment(target_node).name) else doc.tree.nodeString(target_node);
            const sym = doc.symbols[@backingInt(found_node_idx)];
            out.writer.print("```kupcad\n(variable) {s}\n```\n", .{name}) catch return null;
            out.writer.print("**Scope:** `{s}`\n\n", .{@tagName(sym)}) catch return null;
        } else if (target_node.tag == .method_call or target_node.tag == .def_stmt) {
            const m_name = if (target_node.tag == .def_stmt) doc.tree.getString(doc.tree.defStmt(target_node).name) else doc.tree.getString(doc.tree.methodCall(target_node).method_name);
            if (functionDocNamed(arena, &doc, m_name)) |function| {
                writeFunctionDoc(&out.writer, function) catch return null;
            } else {
                out.writer.print("```kupcad\n(method) {s}(...)\n```\n", .{m_name}) catch return null;
            }
        } else if (target_node.tag == .number) {
            const num_val = doc.tree.number(target_node);
            out.writer.print("```kupcad\n(number) {d}\n```\n", .{num_val}) catch return null;
        }

        // What running the document says about it (bounds, volume, ...). A variable's value
        // is in the run's globals only for a script-level variable: one outside any def
        // (the resolver leaves the script's own unresolved or local), or a top-level one
        // read inside a def (resolved as a global there). A def's parameter or local of
        // the same name used to show the global's facts.
        const sym_kind = doc.symbols[@backingInt(found_node_idx)];
        const is_variable = target_node.tag == .identifier or target_node.tag == .assignment;
        const script_variable = sym_kind == .global or (scope.def_name == null and (sym_kind == .local or sym_kind == .unresolved));
        if (!is_variable or script_variable) {
            defer self.tellOfCrash();
            if (self.preview.hoverFacts(arena, buf.module_path, found_node_idx)) |facts| {
                if (facts) |text| out.writer.writeAll(text) catch return null;
            } else |err| logger.warn("Hover: could not run the document: {}", .{err});
        }

        // Add scope footer
        if (scope.def_name) |dn| {
            out.writer.print("\n*Enclosing Method:* `{s}`\n", .{dn}) catch return null;
        }
        if (scope.class_name) |cn| {
            out.writer.print("*Enclosing Class:* `{s}`\n", .{cn}) catch return null;
        }

        return .{
            .contents = .{
                .markup_content = .{
                    .kind = .markdown,
                    .value = out.toOwnedSlice() catch return null,
                },
            },
        };
    }

    /// Where the name under the cursor is defined (lsp_definition.zig): in the document,
    /// or the module an `import` reads, which opens at its start.
    pub fn @"textDocument/definition"(
        self: *Handler,
        arena: std.mem.Allocator,
        params: lsp.types.Definition.Params,
    ) !?lsp.types.Definition.Result {
        const buf = self.files.get(params.textDocument.uri) orelse return null;
        const doc = buf.doc orelse return null;
        const offset = lsp.offsets.positionToIndex(buf.source, params.position, self.offset_encoding);
        const target = lsp_definition.definitionAt(&doc, offset) orelse return null;
        const location: lsp.types.Location = switch (target) {
            .here => |span| .{ .uri = params.textDocument.uri, .range = .{
                .start = self.lspPosition(&doc.line_index, span.offset),
                .end = self.lspPosition(&doc.line_index, span.offset + span.length),
            } },
            .module => |spec| .{ .uri = try self.moduleUri(arena, buf.module_path, spec) orelse return null, .range = .{
                .start = .{ .line = 0, .character = 0 },
                .end = .{ .line = 0, .character = 0 },
            } },
        };
        return .{ .definition = .{ .location = location } };
    }

    /// The `file:` URI of the module the document at `module_path` imports as `spec`, as
    /// the session resolves it (core/import_path.zig): under the workspace folder, or where
    /// it says for a document outside one; null for a relative one with no folder open.
    fn moduleUri(self: *const Handler, arena: std.mem.Allocator, module_path: []const u8, spec: []const u8) !?[]const u8 {
        const resolved = try import_path.resolve(arena, module_path, spec);
        if (try fileUri(builtin.target.os.tag, arena, resolved)) |uri| return uri;
        const root_uri = self.root_uri orelse return null;
        var out: std.Io.Writer.Allocating = .init(arena);
        try out.writer.print("{s}/", .{std.mem.trimEnd(u8, root_uri, "/")});
        try (std.Uri.Component{ .raw = resolved }).formatPath(&out.writer);
        return out.written();
    }

    pub fn @"textDocument/inlayHint"(
        self: *Handler,
        arena: std.mem.Allocator,
        params: lsp.types.InlayHint.Params,
    ) !?[]const lsp.types.InlayHint {
        logger.debug("Inlay hints requested for {s}", .{params.textDocument.uri});
        const buf = self.files.get(params.textDocument.uri) orelse return null;
        const doc = buf.doc orelse return null;

        var hints = std.ArrayList(lsp.types.InlayHint).empty;
        const line_index = &doc.line_index;

        for (try lsp_hints.hints(arena, &doc)) |hint| {
            const label = switch (hint.kind) {
                .parameter => try arena.print("{s}:", .{hint.name}),
                .type => try arena.print(": {s}", .{hint.name}),
            };
            try hints.append(arena, .{
                .position = self.lspPosition(line_index, hint.offset),
                .label = .{ .string = label },
                .kind = if (hint.kind == .parameter) .Parameter else .Type,
                .paddingLeft = false,
                .paddingRight = hint.kind == .parameter,
            });
        }

        return hints.items;
    }

    pub fn @"textDocument/completion"(
        self: *Handler,
        arena: std.mem.Allocator,
        params: lsp.types.completion.Params,
    ) !lsp.ResultType("textDocument/completion") {
        logger.debug("Completion requested for {s}", .{params.textDocument.uri});

        var items = std.ArrayList(lsp.types.completion.Item).empty;

        // Safely fetch the current document source buffer
        const doc_buf = self.files.get(params.textDocument.uri) orelse return .{ .completion_items = items.items };

        // Find the exact byte index of the user's cursor
        const cursor_offset = lsp.offsets.positionToIndex(doc_buf.source, params.position, self.offset_encoding);
        // No name is typed in a string or a comment: every global was offered there
        if (doc_buf.doc) |*doc| if (inText(doc, cursor_offset)) return .{ .completion_items = items.items };

        var is_method_call = false;
        var i = cursor_offset;

        // Scan backwards through the source code from the cursor
        while (i > 0) {
            i -= 1;
            const c = doc_buf.source[i];

            // Skip over the characters of the word the user is currently typing (e.g. "tra")
            if (std.ascii.isAlphanumeric(c) or c == '_' or c == '?' or c == '!') {
                continue;
            }

            // We hit a boundary! If it's a dot, we are inside a method chain, unless it is a
            // number's decimal point (`1.`), which no method follows
            if (c == '.') {
                if (doc_buf.doc) |*doc| if (afterNumber(doc, i)) return .{ .completion_items = items.items };
                is_method_call = true;
            }
            break;
        }

        if (is_method_call) {
            // CONTEXT: After a dot `.`
            // Suggest strictly mesh methods
            for (manifest.mesh_methods) |mm| {
                try items.append(arena, .{
                    .label = mm.name,
                    .kind = .Method,
                });
            }
            // An assembly's own (its exports are a solid's too, already listed).
            for (manifest.assembly_methods) |am| {
                for (manifest.mesh_methods) |mm| {
                    if (std.mem.eql(u8, mm.name, am.name)) break;
                } else try items.append(arena, .{ .label = am.name, .kind = .Method });
            }
        } else {
            // CONTEXT: Standard Scope
            // Suggest Classes, Global Functions, and Primitives
            for (manifest.lsp_completions) |name| {
                const is_class = identifier.kindOf(name) == .constant;
                try items.append(arena, .{
                    .label = name,
                    .kind = if (is_class) .Class else .Function, // "Function" icon fits globals better
                });
            }
        }

        return .{ .completion_items = items.items };
    }

    pub fn @"textDocument/documentSymbol"(
        self: *Handler,
        arena: std.mem.Allocator,
        params: lsp.types.DocumentSymbol.Params,
    ) !lsp.ResultType("textDocument/documentSymbol") {
        logger.debug("Document symbol requested for {s}", .{params.textDocument.uri});
        const doc_buf = self.files.get(params.textDocument.uri) orelse return null;
        const doc = doc_buf.doc orelse return null;

        var symbols = std.ArrayList(lsp.types.DocumentSymbol).empty;
        const line_index = &doc.line_index;

        // Capture node by reference using `*node`
        for (doc.tree.nodes.items, 0..) |*node, i| {
            var sym_name: ?[]const u8 = null;
            var sym_kind: lsp.types.SymbolKind = .Variable;

            switch (node.tag) {
                .def_stmt => {
                    const ds = doc.tree.defStmt(node);
                    if (ds.name != .none) sym_name = doc.tree.getString(ds.name);
                    sym_kind = .Function;
                },
                .class_stmt => {
                    sym_name = doc.tree.getString(doc.tree.className(doc.tree.classStmt(node)));
                    sym_kind = .Class;
                },
                .module_stmt => {
                    const ms = doc.tree.moduleStmt(node);
                    if (ms.name != .none) sym_name = doc.tree.getString(ms.name);
                    sym_kind = .Module;
                },
                .assignment => {
                    // The script's own variables: its block's statements (the check for no
                    // parent at all listed none, since the block is every statement's parent).
                    if (doc.parents[i] == doc.tree.root) {
                        const assign = doc.tree.assignment(node);
                        if (assign.name != .none) sym_name = doc.tree.getString(assign.name);
                        sym_kind = .Variable;
                    }
                },
                else => continue,
            }

            if (sym_name) |name| {
                const start_offset = doc.tokens.starts[node.main_token];
                const length = doc.tokens.lengths[node.main_token];
                const end_offset = start_offset + length;

                const range = lsp.types.Range{ .start = self.lspPosition(line_index, start_offset), .end = self.lspPosition(line_index, end_offset) };

                try symbols.append(arena, .{
                    .name = name,
                    .kind = sym_kind,
                    .range = range,
                    .selectionRange = range,
                });
            }
        }

        return .{ .document_symbols = symbols.items };
    }

    /// Quick fixes for the lint findings on the asked lines (cli/lsp_actions.zig): each
    /// finding's fix, and an action that disables its rule for the line.
    pub fn @"textDocument/codeAction"(
        self: *Handler,
        arena: std.mem.Allocator,
        params: lsp.types.CodeAction.Params,
    ) !lsp.ResultType("textDocument/codeAction") {
        const doc_buf = self.files.get(params.textDocument.uri) orelse return null;
        const encoding: lsp_actions.Encoding = if (self.useUtf8()) .utf8 else .utf16;
        const config = self.projectConfig(arena, params.textDocument.uri);
        const doc = doc_buf.doc orelse return null;
        const found = try lsp_actions.actionsFor(arena, self.io, &doc, config.lint, params.range.start.line, params.range.end.line, encoding);

        const results = try arena.alloc(lsp.types.CodeAction.Result, found.len);
        for (found, results) |action, *result| {
            const edits = try arena.alloc(lsp.types.TextEdit, action.edits.len);
            for (action.edits, edits) |e, *out| out.* = .{
                .range = .{
                    .start = .{ .line = e.start.line, .character = e.start.character },
                    .end = .{ .line = e.end.line, .character = e.end.character },
                },
                .newText = e.text,
            };
            var changes: std.json.ArrayHashMap([]const lsp.types.TextEdit) = .{};
            try changes.map.put(arena, params.textDocument.uri, edits);
            result.* = .{ .code_action = .{
                .title = action.title,
                .kind = .quickfix,
                .isPreferred = action.preferred,
                .edit = .{ .changes = changes },
            } };
        }
        return results;
    }

    /// The code lenses of the document at `uri`: a run button on each test block, and one for
    /// all of them on the first, each a `kupcad.runTest` command the editor's extension runs.
    pub fn @"textDocument/codeLens"(
        self: *Handler,
        arena: std.mem.Allocator,
        params: lsp.types.code_lens.Params,
    ) !lsp.ResultType("textDocument/codeLens") {
        const buf = self.files.get(params.textDocument.uri) orelse return null;
        const doc = buf.doc orelse return null;
        const blocks = try api.testBlocks(arena, &doc.tree);
        if (blocks.len == 0) return &.{};
        const encoding: lsp_actions.Encoding = if (self.useUtf8()) .utf8 else .utf16;
        var lenses = try std.ArrayList(lsp.types.code_lens.Response).initCapacity(arena, blocks.len + 1);
        for (blocks, 0..) |block, i| {
            const at = lsp_actions.position(&doc.line_index, doc.tokens.starts[block.token], encoding);
            const range: lsp.types.Range = .{ .start = .{ .line = at.line, .character = at.character }, .end = .{ .line = at.line, .character = at.character } };
            lenses.appendAssumeCapacity(.{ .range = range, .command = try runTestCommand(arena, "Run test", params.textDocument.uri, block.name) });
            if (i == 0) lenses.appendAssumeCapacity(.{ .range = range, .command = try runTestCommand(arena, "Run all tests", params.textDocument.uri, null) });
        }
        return lenses.items;
    }

    /// The settings for the document at `uri`, from the `.kupcad.json` nearest its folder, so
    /// they don't depend on the directory the editor started the server in. The defaults
    /// when there is none, or when it can't be read (logged).
    fn projectConfig(self: *Handler, arena: std.mem.Allocator, uri: []const u8) ProjectConfig {
        const document = documentPath(arena, uri) catch return .{};
        const path = document orelse return .{};
        const dir = std.fs.path.dirname(path) orelse return .{};
        const found = ProjectConfig.find(self.io, arena, dir) catch |err| {
            logger.warn("Could not look for {s} above {s}: {}", .{ project_config.FILE_NAME, dir, err });
            return .{};
        } orelse return .{};
        var failure: ?ProjectConfig.Failure = null; // in the arena
        return ProjectConfig.load(self.io, arena, found, &failure) catch {
            if (failure) |f| logger.warn("{f}; using the default settings", .{f});
            return .{};
        };
    }

    /// Publishes the diagnostics of `buf`, from the document parsed when it arrived (every
    /// request reads that one; the linter used to parse the text again, and each request
    /// built its own line index): its lint findings, and what its last run warned of.
    fn runDiagnostics(self: *Handler, arena: std.mem.Allocator, buf: *const DocumentBuffer) !void {
        const doc = &(buf.doc orelse return);
        const config = self.projectConfig(arena, buf.uri);
        const diags = api.checkDocument(self.allocator, self.io, doc, config.lint) catch |err| {
            logger.err("Linter failed: {}", .{err});
            return;
        };
        defer api.freeDiagnostics(self.allocator, diags);

        const line_index = &doc.line_index;
        var lsp_diags: std.ArrayList(PublishedDiagnostic) = .empty;

        for (diags) |d| {
            const start = self.lspPosition(line_index, d.loc.offset);
            // A zero-length finding (end of file, a missing token) gets a one-character
            // squiggle on its line.
            const end = if (d.loc.length > 0)
                self.lspPosition(line_index, d.loc.offset + d.loc.length)
            else
                lsp.types.Position{ .line = start.line, .character = start.character + 1 };

            try lsp_diags.append(arena, .{
                .range = .{ .start = start, .end = end },
                .severity = switch (d.severity) {
                    .@"error" => 1,
                    .warning => 2,
                    .info => 3,
                },
                .message = d.message,
                .source = "kupcad",
                .code = d.code(),
                .codeDescription = .{ .href = try codeDocsUrl(arena, d) },
            });
        }
        // A warning is placed from its call to the end of that line; one with no place (the
        // model was being meshed, or it is empty) on the line that makes the model
        const model_line = line_index.humanPosition(modelOffset(doc)).line;
        for (buf.run_warnings) |w| {
            const line = w.line orelse model_line;
            const start = line_index.offsetOf(line, if (w.line == null) 1 else w.column orelse 1) orelse continue;
            const end = line_index.offsetOf(line, std.math.maxInt(u32)) orelse continue;
            try lsp_diags.append(arena, .{
                .range = .{ .start = self.lspPosition(line_index, start), .end = self.lspPosition(line_index, end) },
                .severity = 2,
                .message = w.message,
                .source = "kupcad",
            });
        }
        try self.publishDiagnostics(arena, buf.uri, lsp_diags.items);
    }

    /// Replaces the diagnostics the editor shows for `uri` (none clears them).
    fn publishDiagnostics(self: *Handler, arena: std.mem.Allocator, uri: []const u8, diagnostics: []const PublishedDiagnostic) !void {
        const Params = struct { uri: []const u8, diagnostics: []const PublishedDiagnostic };
        // A run's warning has no code: the field is left out, which LSP's optional means
        // (`"code": null` is no string or number)
        try self.transport.writeNotification(self.io, arena, "textDocument/publishDiagnostics", Params, .{
            .uri = uri,
            .diagnostics = diagnostics,
        }, .{ .emit_null_optional_fields = false });
    }

    /// The editor's answer to a request: the server's own (sendRequest) need saying only
    /// when refused.
    pub fn onResponse(
        _: *Handler,
        _: std.mem.Allocator,
        response: lsp.JsonRPCMessage.Response,
    ) void {
        if (response.id) |id| if (id == .string and std.mem.startsWith(u8, id.string, REQUEST_ID_PREFIX)) {
            switch (response.result_or_error) {
                .result => {},
                .@"error" => |refusal| logger.warn("The editor refused request {s}: {s}", .{ id.string, refusal.message }),
            }
            return;
        };
        logger.warn("Received unexpected response: {?}", .{response.id});
    }
};

/// The file a `file:` URI names (percent-decoding it), or null for another scheme, such as
/// an editor's unsaved `untitled:` buffer.
pub fn documentPath(arena: std.mem.Allocator, uri: []const u8) !?[]const u8 {
    return documentPathOn(builtin.target.os.tag, arena, uri);
}

/// documentPath on `os`, which only Windows changes: file:///C:/dir/part.kup is the path
/// C:/dir/part.kup (VS Code writes the colon as %3A). Taken as an argument, so it is
/// tested on any system.
pub fn documentPathOn(os: std.Target.Os.Tag, arena: std.mem.Allocator, uri: []const u8) !?[]const u8 {
    const parsed = std.Uri.parse(uri) catch return null;
    if (!std.mem.eql(u8, parsed.scheme, "file")) return null;
    const path = try parsed.path.toRawMaybeAlloc(arena);
    if (os == .windows and path.len > 0 and path[0] == '/' and isDrivePath(path[1..])) return path[1..];
    return path;
}

/// The `file:` URI of an absolute `path` on `os`, as documentPathOn reads it back; null for a
/// relative one. A Windows drive's path is absolute there, and its URI file:///C:/dir/part.kup:
/// taken for relative, it was joined to the workspace folder's URI.
pub fn fileUri(os: std.Target.Os.Tag, arena: std.mem.Allocator, path: []const u8) !?[]const u8 {
    const drive = os == .windows and isDrivePath(path);
    if (!drive and !std.fs.path.isAbsolutePosix(path)) return null;
    var out: std.Io.Writer.Allocating = .init(arena);
    try out.writer.writeAll(if (drive) "file:///" else "file://");
    try (std.Uri.Component{ .raw = path }).formatPath(&out.writer);
    return out.written();
}

/// Whether `path` starts at a Windows drive: `C:/` or `C:\`, or the drive alone.
fn isDrivePath(path: []const u8) bool {
    return path.len >= 2 and std.ascii.isAlphabetic(path[0]) and path[1] == ':' and
        (path.len == 2 or path[2] == '/' or path[2] == '\\');
}

/// Where `doc` makes its model: its last statement, the value a run leaves (0, its start, for a
/// document of none). A warning of no place (an empty model, Sketches the preview left out)
/// is shown there.
fn modelOffset(doc: *const api.Document) u32 {
    const root = doc.tree.getNode(doc.tree.root) orelse return 0;
    if (root.tag != .block) return 0;
    const statements = doc.tree.getNodes(doc.tree.block(root).stmts);
    if (statements.len == 0) return 0;
    const last = doc.tree.getNode(statements[statements.len - 1]) orelse return 0;
    return doc.tokens.starts[last.main_token];
}

/// What a module's last run warned of (Preview.takeRunWarnings), owned by `memory`.
const RunWarnings = struct {
    warnings: []const FrameWarning = &.{},
    memory: std.heap.ArenaAllocator,
};

/// A copy of `warnings` in `memory`, their messages and files with them.
fn copyWarnings(memory: std.mem.Allocator, warnings: []const FrameWarning) ![]const FrameWarning {
    const copy = try memory.alloc(FrameWarning, warnings.len);
    for (copy, warnings) |*to, from| to.* = .{
        .message = try memory.dupe(u8, from.message),
        .line = from.line,
        .column = from.column,
        .file = if (from.file) |f| try memory.dupe(u8, f) else null,
    };
    return copy;
}

fn containsWarning(warnings: []const FrameWarning, w: FrameWarning) bool {
    for (warnings) |kept| {
        if (std.mem.eql(u8, kept.message, w.message) and kept.line == w.line and kept.column == w.column) return true;
    }
    return false;
}

/// Whether two runs warned of the same, at the same places.
fn sameWarnings(a: []const FrameWarning, b: []const FrameWarning) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (!std.mem.eql(u8, x.message, y.message) or x.line != y.line or x.column != y.column) return false;
    }
    return true;
}

/// What a `kupcad.setParams` is given: the document's URI, and its values.
const SetParams = struct { uri: []const u8, values: api.ParamValues };

/// A command's one argument, an object read as `T` (`shape` says it in the log), owned by
/// `arena`; error.InvalidParams, the reason logged, for arguments of another shape.
fn oneArgument(comptime T: type, arena: std.mem.Allocator, comptime command: []const u8, comptime shape: []const u8, arguments: []const std.json.Value) !T {
    const parsed: ?T = if (arguments.len == 1) std.json.parseFromValueLeaky(T, arena, arguments[0], .{ .ignore_unknown_fields = true }) catch null else null;
    return parsed orelse {
        logger.warn("{s} takes one argument, {s}", .{ command, shape });
        return error.InvalidParams;
    };
}

/// The one argument of a `kupcad.setParams`, owned by `arena`; error.InvalidParams, the reason
/// logged, for arguments of another shape or a value no parameter takes.
fn setParamsArgument(arena: std.mem.Allocator, arguments: []const std.json.Value) !SetParams {
    const argument = try oneArgument(struct { uri: []const u8, values: std.json.Value }, arena, SET_PARAMS_COMMAND, "{\"uri\": ..., \"values\": {...}}", arguments);
    const object = switch (argument.values) {
        .object => |o| o,
        else => {
            logger.warn("{s}: the values are no JSON object of names and values", .{SET_PARAMS_COMMAND});
            return error.InvalidParams;
        },
    };
    var values: api.ParamValues = .{};
    var why: ?[]u8 = null;
    values.putObject(arena, object, &why) catch |err| {
        if (why) |reason| logger.warn("{s}: {s}", .{ SET_PARAMS_COMMAND, reason });
        return err;
    };
    return .{ .uri = argument.uri, .values = values };
}

/// Whether `offset` of `doc` is inside a string or a comment, where no name is typed.
fn inText(doc: *const api.Document, offset: usize) bool {
    for (doc.comments) |comment| {
        if (offset > comment.loc.offset and offset <= comment.loc.offset + comment.lexeme.len) return true;
    }
    // The last token starting at or before it: a string's token is its text between the
    // quotes, so its end is still inside, before the closing quote
    const starts = doc.tokens.starts;
    var lo: usize = 0;
    var hi: usize = starts.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (starts[mid] <= offset) lo = mid + 1 else hi = mid;
    }
    if (lo == 0) return false;
    const tok = lo - 1;
    const end = starts[tok] + doc.tokens.lengths[tok];
    return switch (doc.tokens.tags[tok]) {
        .string, .raw_string, .string_start, .string_mid, .string_end, .quoted_symbol, .raw_symbol, .symbol_start, .comment => offset <= end,
        // It runs to the end of the file
        .unterminated_string => true,
        else => false,
    };
}

/// Whether the `.` at `dot` of `doc` ends a number, as its decimal point.
fn afterNumber(doc: *const api.Document, dot: usize) bool {
    for ([_]usize{ dot, dot -| 1 }) |at| {
        const tok = lsp_definition.tokenAt(doc, at) orelse continue;
        if (doc.tokens.tags[tok] == .number) return true;
    }
    return false;
}

pub fn execute(init: std.process.Init, allocator: std.mem.Allocator, args: *Args) !Outcome {
    var host_origin: ?[]const u8 = null;
    // A host's setting, or the environment's: previews hold up to it in place of the
    // project's and the interactive limit, so a model the host exports (`kupcad build
    // --memory-limit`, the same setting) previews too
    var memory_limit: ?usize = null;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, lsp_worker.WORKER_FLAG)) {
            try lsp_worker.runWorker(init.io, allocator, memory_limit);
            return .success;
        }
        if (std.mem.eql(u8, arg, STDIO_FLAG)) continue;
        switch (memory_flag.take(arg, args, &memory_limit, Reporter.forProcess(init))) {
            .taken => continue,
            .refused => return .failure,
            .other => {},
        }
        if (std.mem.eql(u8, arg, VIEWPORT_ORIGIN_FLAG)) {
            const origin = args.next() orelse "";
            if (!viewport_ws.isOriginValue(origin)) {
                Reporter.forProcess(init).err("Error: {s} takes an origin (scheme://host[:port]), got '{s}'\n\n" ++ USAGE, .{ VIEWPORT_ORIGIN_FLAG, origin });
                return .failure;
            }
            host_origin = origin;
            continue;
        }
        Reporter.forProcess(init).err("Error: Unknown option '{s}'\n\n" ++ USAGE, .{arg});
        return .failure;
    }

    // 1. Where scripts run: in a worker process (this executable, lsp_worker.zig), so one
    // that crashes leaves the server running. Without a path to the executable, here.
    const exe = std.process.executablePathAlloc(init.io, allocator) catch |err| blk: {
        logger.warn("Running previews in the server itself: its executable wasn't found ({})", .{err});
        break :blk null;
    };
    defer if (exe) |e| allocator.free(e);
    // A KUPCAD_MEMORY_LIMIT that is no size: previews keep the default cap, and the editor is
    // told why once it is initialized (the server ended before it, which only looked dead)
    var problem_buf: [256]u8 = undefined;
    var setting_problem: ?[]const u8 = null;
    memory_limit = memory_flag.given(memory_limit, init.environ_map, Reporter.forProcess(init)) catch blk: {
        setting_problem = std.fmt.bufPrint(&problem_buf, "KupCAD: {s} takes {s}, got '{s}'; previews hold up to the default limit", .{ memory_flag.ENV, memory_flag.EXPECTED, init.environ_map.get(memory_flag.ENV).? }) catch "KupCAD: KUPCAD_MEMORY_LIMIT isn't a size; previews hold up to the default limit";
        break :blk null;
    };
    // The limit before the worker's flag: the worker's argument loop runs it on seeing that
    var limit_text: [24]u8 = undefined;
    const plain_argv = [_][]const u8{ exe orelse "", "lsp", lsp_worker.WORKER_FLAG };
    const limited_argv = [_][]const u8{ exe orelse "", "lsp", memory_flag.FLAG, if (memory_limit) |bytes| std.fmt.bufPrint(&limit_text, "{d}", .{bytes}) catch unreachable else "", lsp_worker.WORKER_FLAG };
    const worker_argv: []const []const u8 = if (memory_limit != null) &limited_argv else &plain_argv;
    var worker_preview = lsp_worker.WorkerPreview.init(allocator, init.io, worker_argv);
    defer worker_preview.deinit();
    var session_preview: SessionPreview = undefined;
    if (exe == null) {
        try session_preview.init(allocator, init.io, true);
        if (memory_limit) |bytes| session_preview.limitMemory(bytes);
    }
    defer if (exe == null) session_preview.deinit();
    const preview = if (exe != null) worker_preview.preview() else session_preview.preview();

    // 2. Viewport WebSocket server. Failure here must not take down language features.
    const preferred_port = preferredViewportPort(init.environ_map);
    var ws_storage: ViewportWsServer = undefined;
    var ws_server: ?*ViewportWsServer = null;
    if (ViewportWsServer.initWithFallback(allocator, init.io, preferred_port)) |srv| {
        ws_storage = srv;
        ws_storage.host_origin = host_origin;
        if (ws_storage.start()) |_| {
            ws_server = &ws_storage;
        } else |err| {
            logger.warn("Viewport server failed to start: {}; continuing without it", .{err});
            ws_storage.deinit();
        }
    } else |err| {
        logger.warn("Viewport server unavailable: {}; continuing without it", .{err});
    }
    defer if (ws_server) |ws| ws.deinit();

    // 3. Bind everything to the LSP Handler
    var read_buffer: [4096]u8 = undefined;
    var stdio_transport: lsp.Transport.Stdio = .init(&read_buffer, .stdin(), .stdout());
    const transport: *lsp.Transport = &stdio_transport.transport;

    var handler = Handler.init(allocator, init.io, transport, preview, if (ws_server) |ws| Viewport.ofSocket(ws) else null);
    defer handler.deinit();
    handler.setting_problem = setting_problem;

    // Messages come through the inbox, which evaluates the preview when the editor goes
    // quiet, cancels a stale evaluation and drops cancelled requests (cli/lsp_inbox.zig).
    var inbox = lsp_inbox.Inbox.init(allocator, init.io, transport, handler.previewWork());
    try inbox.start();
    defer inbox.deinit();

    try lsp.basic_server.run(init.io, allocator, &inbox.transport, &handler, logger.err);
    return .success;
}

test "LSP: every declared capability has its handler" {
    inline for (.{ .@"utf-8", .@"utf-16", .@"utf-32" }) |encoding| {
        lsp.basic_server.validateServerCapabilities(Handler, Handler.serverCapabilities(encoding));
    }
}

/// The documented `def` named `name` of the document (its `# @doc` block), if one.
fn functionDocNamed(arena: std.mem.Allocator, doc: *const api.Document, name: []const u8) ?api.FunctionDoc {
    const functions = api.functionDocs(arena, doc) catch return null;
    for (functions) |function| {
        if (std.mem.eql(u8, function.name, name)) return function;
        // A class's `Nut#solid` or `Nut.sizes`, by the method's own name
        const bare = std.mem.lastIndexOfAny(u8, function.name, "#.") orelse continue;
        if (std.mem.eql(u8, function.name[bare + 1 ..], name)) return function;
    }
    return null;
}

/// A hover's markdown of a documented `def`: its signature, what it does, its parameters,
/// what it returns and its example.
fn writeFunctionDoc(w: *std.Io.Writer, function: api.FunctionDoc) !void {
    try w.print("```kupcad\n(method) {s}\n```\n", .{function.signature});
    if (function.doc) |text| try w.print("{s}\n\n", .{text});
    if (function.params.len > 0) {
        try w.writeAll("**Parameters**\n");
        for (function.params) |param| {
            try w.print("- `{s}`", .{param.name});
            try writeTyped(w, param.types, param.description);
            try w.writeByte('\n');
        }
        try w.writeAll("\n");
    }
    if (function.returns) |returns| {
        try w.writeAll("**Returns**");
        try writeTyped(w, returns.types, returns.description);
        try w.writeAll("\n\n");
    }
    if (function.example) |text| try w.print("**Example**\n```kupcad\n{s}\n```\n", .{text});
}

/// What a doc block's tag says, after what it is about: ` (`Solid` or `Sketch`): The plate`.
fn writeTyped(w: *std.Io.Writer, types: []const []const u8, description: []const u8) !void {
    for (types, 0..) |name, i| try w.print("{s}`{s}`", .{ if (i == 0) " (" else " or ", name });
    if (types.len > 0) try w.writeByte(')');
    if (description.len > 0) try w.print(": {s}", .{description});
}

/// The command (`workspace/executeCommand` isn't its route: the editor's extension runs it)
/// a test's code lens carries: `[{"uri": ..., "name": ...}]`, the name null for every test
/// of the file.
pub const RUN_TEST_COMMAND = "kupcad.runTest";

fn runTestCommand(arena: std.mem.Allocator, title: []const u8, uri: []const u8, name: ?[]const u8) !lsp.types.Command {
    var argument: std.json.ObjectMap = .empty;
    try argument.put(arena, "uri", .{ .string = uri });
    if (name) |n| try argument.put(arena, "name", .{ .string = n });
    const arguments = try arena.alloc(std.json.Value, 1);
    arguments[0] = .{ .object = argument };
    return .{ .title = title, .command = RUN_TEST_COMMAND, .arguments = arguments };
}
