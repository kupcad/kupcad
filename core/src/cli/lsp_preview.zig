//! Where the language server runs scripts: the preview of the document the viewport shows,
//! its frame (preview/frame.zig), what the modules that ran warned of, and the run its
//! hovers read values from.
//! `Preview` is what the handler (lsp.zig) calls. `SessionPreview` does the work in this
//! process, over a `ScriptSession`; the server runs it in a worker process (lsp_worker.zig),
//! so a run that crashes (an abort in the C++ kernel, which no Zig code can catch) ends the
//! worker, not the server. Tests drive a `SessionPreview` directly.

const std = @import("std");
const api = @import("../api.zig");
const ast = @import("../core/ast.zig");
const value = @import("../core/value.zig");
const Attention = @import("../vm/attention.zig").Attention;
const kernel = @import("../kernel/kernel.zig");
const owned_keys = @import("../core/owned_keys.zig");
const limits = @import("../core/limits.zig");
const preview_build = @import("../preview/build.zig");
const VM = @import("../vm/vm.zig").VM;
const session_mod = @import("../session/session.zig");
const ScriptSession = session_mod.ScriptSession;
const ModuleRun = session_mod.ModuleRun;
const ModuleId = @import("../frontend/workspace.zig").ModuleId;
const MemoryVfs = @import("../vfs/memory.zig").MemoryVfs;
const NativeVfs = @import("../vfs/native.zig").NativeVfs;
const ReadOnlyVfs = @import("../vfs/readonly.zig").ReadOnlyVfs;
const Folders = @import("../vfs/folders.zig").Folders;
const script_root = @import("script_root.zig");
const project_config = @import("config.zig");
const ProjectConfig = project_config.ProjectConfig;
const memory_flag = @import("memory_flag.zig");
const ParamValues = api.ParamValues;
const FrameWarning = @import("../preview/frame.zig").Warning;

const logger = std.log.scoped(.lsp);
/// What a document runs with before kupcad.setParams gives it values: its defaults.
const NO_PARAMS: ParamValues = .{};

/// How a preview's evaluation ended.
pub const Outcome = union(enum) {
    /// The document's frame, for the viewport: its model, or why it has none (owned by the
    /// allocator passed).
    frame: []u8,
    /// No frame: none was wanted (no viewer is watching), the document isn't one the preview
    /// knows (closed), or making it failed (logged).
    nothing,
    /// A message stopped it: it runs again once the editor is quiet.
    cancelled,
    /// The process running it ended (the worker's, which the server replaces).
    crashed,
    /// The frame is the one last given (nothing the document reads changed), and a new one
    /// was wanted: the viewers have it.
    unchanged,
};

/// What an evaluation's caller wants of the document's frame.
pub const Want = enum(u8) {
    /// None: no viewer is watching.
    none,
    /// One unless it is the frame last given: the viewers have that one.
    new,
    /// The frame, though it was given before: a viewer asked for it.
    any,
};

/// The document a preview is of: its path in the project, which the session knows it by, and
/// its URI, which its frame names it by (the header's `document`).
pub const Target = struct {
    module_path: []const u8,
    uri: []const u8,
};

/// What a module's run warned of: its path in the project, and each warning, placed as a
/// frame places them (the module's own lines). JSON as the worker sends it.
pub const ModuleWarnings = struct {
    module_path: []const u8,
    warnings: []const FrameWarning,
};

/// Frees what Preview.filesRead gave.
pub fn freeFiles(allocator: std.mem.Allocator, files: []const []u8) void {
    for (files) |path| allocator.free(path);
    allocator.free(files);
}

pub const Preview = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        setRoot: *const fn (ptr: *anyopaque, root: []const u8) anyerror!void,
        update: *const fn (ptr: *anyopaque, module_path: []const u8, source: []const u8) anyerror!void,
        remove: *const fn (ptr: *anyopaque, module_path: []const u8) anyerror!void,
        setParams: *const fn (ptr: *anyopaque, module_path: []const u8, values: *const ParamValues) anyerror!void,
        fileChanged: *const fn (ptr: *anyopaque, path: []const u8) anyerror!bool,
        filesRead: *const fn (ptr: *anyopaque, allocator: std.mem.Allocator) anyerror![][]u8,
        takeRunWarnings: *const fn (ptr: *anyopaque, arena: std.mem.Allocator) anyerror![]const ModuleWarnings,
        evaluate: *const fn (ptr: *anyopaque, allocator: std.mem.Allocator, target: Target, want: Want) Outcome,
        hoverFacts: *const fn (ptr: *anyopaque, allocator: std.mem.Allocator, module_path: []const u8, node: ast.NodeIndex) anyerror!?[]u8,
        cancelToken: *const fn (ptr: *anyopaque) *Attention,
        takeCrash: *const fn (ptr: *anyopaque) ?[]const u8,
    };

    /// Imports read the project's files from `root` (absolute), the workspace folder.
    pub fn setRoot(self: Preview, root: []const u8) !void {
        return self.vtable.setRoot(self.ptr, root);
    }

    /// The document at `module_path` (its path in the project) now reads `source`.
    pub fn update(self: Preview, module_path: []const u8, source: []const u8) !void {
        return self.vtable.update(self.ptr, module_path, source);
    }

    /// Forgets the document at `module_path` (the editor closed it), and its values: one
    /// another document imports is read from disk again.
    pub fn remove(self: Preview, module_path: []const u8) !void {
        return self.vtable.remove(self.ptr, module_path);
    }

    /// The document at `module_path` runs with `values` from now on (kupcad.setParams), in
    /// place of any it was given: its preview, and the run its hovers read.
    pub fn setParams(self: Preview, module_path: []const u8, values: *const ParamValues) !void {
        return self.vtable.setParams(self.ptr, module_path, values);
    }

    /// The file at `path` (its path in the project) changed on disk: a module a document
    /// imports, not open itself, is read again, and the modules that read the file as data
    /// (`import_json`, `import_stl`) or import it run again. False when nothing read it, so
    /// nothing has to run.
    pub fn fileChanged(self: Preview, path: []const u8) !bool {
        return self.vtable.fileChanged(self.ptr, path);
    }

    /// The files the modules' last runs read as data, and the modules their imports couldn't
    /// read, by their paths in the project, sorted and each once (owned by `allocator`;
    /// freeFiles frees them): what the editor is asked to watch, so creating one is seen.
    pub fn filesRead(self: Preview, allocator: std.mem.Allocator) ![][]u8 {
        return self.vtable.filesRead(self.ptr, allocator);
    }

    /// What each module that ran since the last call warned of (none, for one that warned of
    /// nothing), owned by `arena`: the editor shows an open document's as diagnostics. A
    /// module that didn't run is left out (an edit dropped its warnings, its lines having
    /// moved, and its last run's would be put back where they were); the runs of an
    /// evaluation a message stopped are in the next call's.
    pub fn takeRunWarnings(self: Preview, arena: std.mem.Allocator) ![]const ModuleWarnings {
        return self.vtable.takeRunWarnings(self.ptr, arena);
    }

    /// Runs `target` and the modules it imports, as far as they changed, and gives its frame
    /// as `want` says (`nothing` for `none`: no viewer is watching; `unchanged` for `new`,
    /// when it is the frame last given); `cancelToken` stops it.
    pub fn evaluate(self: Preview, allocator: std.mem.Allocator, target: Target, want: Want) Outcome {
        return self.vtable.evaluate(self.ptr, allocator, target, want);
    }

    /// What a run of `module_path` knows about the value at `node` of its syntax tree, as
    /// Markdown (owned by `allocator`; empty when it has no value there), or null when the
    /// document doesn't compile.
    pub fn hoverFacts(self: Preview, allocator: std.mem.Allocator, module_path: []const u8, node: ast.NodeIndex) !?[]u8 {
        return self.vtable.hoverFacts(self.ptr, allocator, module_path, node);
    }

    /// Set to stop an evaluation (the inbox sets it when a message arrives).
    pub fn cancelToken(self: Preview) *Attention {
        return self.vtable.cancelToken(self.ptr);
    }

    /// What the process running the scripts was doing when it ended unexpectedly, once per
    /// end (valid until the next call), or null: whichever call noticed, the user is told.
    pub fn takeCrash(self: Preview) ?[]const u8 {
        return self.vtable.takeCrash(self.ptr);
    }
};

/// The documents, the session evaluating them, and the run hovers read, in this process.
/// Lives in place: the session, its observer and the sandbox point into it.
pub const SessionPreview = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    /// The open documents' text, as imports read it before the files on disk.
    documents: MemoryVfs,
    /// The project's files, read-only, once a folder is named (setRoot): the working
    /// directory the server was started in is no project of the user's, whatever is in it.
    /// Null before, and when there are none to read (tests).
    workspace: ?NativeVfs,
    /// Whether the files of a workspace folder are read, once one is named.
    read_workspace: bool,
    /// The directory `workspace` was re-rooted at, closed with the preview.
    workspace_dir: ?std.Io.Dir = null,
    /// The project folders of documents opened from outside the workspace's (their module
    /// paths absolute), read by absolute paths, when the workspace's files are read
    outside: Folders,
    /// What every run here reads through, and can't write: the documents are untrusted.
    sandbox: ReadOnlyVfs,
    session: ScriptSession,
    /// The module whose run the session's VM holds, the last that ran, until a document
    /// changes (imports make any change matter): hovers read what it left.
    last_run: ?LastRun = null,
    /// The parse of the document hovers read `last_run` for.
    hover: ?Hover = null,
    /// The frame of a module's last run, kept while no other run of it was made: a module
    /// that is up to date doesn't run again to be shown again.
    frame: ?Frame = null,
    /// The values each document runs with (setParams), by module path, keys owned.
    params: std.StringHashMapUnmanaged(ParamValues) = .empty,
    /// What the evaluation running now is for, and what the session's observer saw of it.
    round: ?Round = null,
    /// The modules that ran since their warnings were last taken (takeRunWarnings), keys owned.
    ran_since_taken: std.StringHashMapUnmanaged(void) = .empty,
    /// The workspace folder's path (setRoot), owned: where a document's project settings are
    /// looked for, as its files are.
    root: ?[]u8 = null,
    /// The host's `--memory-limit` (limitMemory), every run's limit in place of its project's
    /// `vm_memory_limit`. Null: none, the project's or the interactive limit in its place.
    host_memory_limit: ?usize = null,

    const LastRun = struct {
        /// Owned
        module_path: []u8,
        /// It ended without an error, so its last value is the script's.
        ok: bool,
    };

    const Hover = struct {
        module_path: []u8,
        doc: api.Document,
    };

    const Frame = struct {
        module_path: []u8,
        /// The name the frame gives its document.
        uri: []u8,
        bytes: []u8,
        /// An evaluation gave it: one that wants a new frame isn't given it again.
        given: bool = false,
    };

    const Round = struct {
        /// The document whose frame is wanted, whose module runs last.
        target: Target,
        wants_frame: bool,
        /// The target ran: `frame` is of this run, unless none was wanted or it couldn't be made.
        target_ran: bool = false,
        /// The last module the target imports that ran (the workspace's path): when the
        /// evaluation stops with a runtime error before the target ran, the one that failed, in
        /// its run or in making its output.
        last_import: ?[]const u8 = null,
    };

    /// `read_workspace`: imports may read the files of the workspace folder, once `setRoot`
    /// names it.
    pub fn init(self: *SessionPreview, allocator: std.mem.Allocator, io: std.Io, read_workspace: bool) !void {
        self.* = .{
            .allocator = allocator,
            .io = io,
            .documents = MemoryVfs.init(allocator),
            .workspace = null,
            .read_workspace = read_workspace,
            .outside = Folders.init(allocator, io),
            .sandbox = undefined,
            .session = undefined,
        };
        errdefer self.documents.deinit();
        self.sandbox = ReadOnlyVfs.init(self.documents.vfs(), null);
        self.sandbox.layers[2] = self.outside.vfs();
        self.session = try ScriptSession.init(allocator, io, self.sandbox.vfs());
        self.session.observer = .{ .context = self, .ran = ranImpl };
        self.session.vm.useInteractiveLimits();
        self.session.vm.previewing = true;
    }

    /// Holds each run to `bytes` of script heap at most, in place of the project's and the
    /// interactive limit: the host's setting (`kupcad lsp --memory-limit`), which holds its
    /// exports the same way, so a model it exports previews too.
    pub fn limitMemory(self: *SessionPreview, bytes: usize) void {
        self.host_memory_limit = bytes;
    }

    /// The most script heap a run of `module_path` (the preview's, a hover's) may hold, as
    /// `kupcad build` gives it: the host's limit; else the `vm_memory_limit` of its project on
    /// disk; else the interactive one.
    pub fn memoryLimitOf(self: *SessionPreview, module_path: []const u8) usize {
        // The host's wins, so with one the project's settings aren't read
        const project = if (self.host_memory_limit == null) self.projectMemoryLimit(module_path) else null;
        return memory_flag.limitFor(project, self.host_memory_limit, limits.INTERACTIVE_MEMORY_LIMIT).?;
    }

    /// The `vm_memory_limit` of the `.kupcad.json` nearest `module_path`'s folder, read at each
    /// run, so an edit of it holds from the next. Null where the files on disk aren't read, for
    /// a relative path before a workspace folder is named, and for settings that can't be read
    /// (logged, as the editor's other settings are).
    fn projectMemoryLimit(self: *SessionPreview, module_path: []const u8) ?usize {
        if (!self.read_workspace) return null;
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const path = if (std.fs.path.isAbsolute(module_path))
            module_path
        else if (self.root) |root|
            std.fs.path.join(a, &.{ root, module_path }) catch return null
        else
            return null;
        var failure: ?ProjectConfig.Failure = null; // in the arena
        const config = ProjectConfig.forScript(self.io, a, path, &failure) catch {
            if (failure) |f| logger.warn("{f}; the memory limit of {s} isn't applied", .{ f, module_path });
            return null;
        };
        return config.vm_memory_limit;
    }

    pub fn deinit(self: *SessionPreview) void {
        self.forgetRuns();
        self.dropFrame();
        owned_keys.deinit(&self.params, self.allocator, .owned);
        owned_keys.deinit(&self.ran_since_taken, self.allocator, .borrowed);
        self.session.deinit();
        self.documents.deinit();
        self.outside.deinit();
        if (self.workspace_dir) |d| d.close(self.io);
        if (self.root) |r| self.allocator.free(r);
    }

    pub fn preview(self: *SessionPreview) Preview {
        return .{ .ptr = self, .vtable = &.{
            .setRoot = setRootImpl,
            .update = updateImpl,
            .remove = removeImpl,
            .setParams = setParamsImpl,
            .fileChanged = fileChangedImpl,
            .filesRead = filesReadImpl,
            .takeRunWarnings = takeRunWarningsImpl,
            .evaluate = evaluateImpl,
            .hoverFacts = hoverFactsImpl,
            .cancelToken = cancelTokenImpl,
            .takeCrash = takeCrashImpl,
        } };
    }

    pub fn setRoot(self: *SessionPreview, root: []const u8) !void {
        if (!self.read_workspace) return;
        const owned = try self.allocator.dupe(u8, root);
        errdefer self.allocator.free(owned);
        const dir = try std.Io.Dir.cwd().openDir(self.io, root, .{});
        if (self.root) |old| self.allocator.free(old);
        self.root = owned;
        if (self.workspace_dir) |old| old.close(self.io);
        self.workspace_dir = dir;
        self.workspace = NativeVfs.init(self.io, dir);
        // The sandbox reads it after the open documents; the preview lives in place
        if (self.workspace) |*w| self.sandbox.layers[1] = w.vfs();
    }

    /// Replaces the module's source; the modules importing it are evaluated again with it.
    /// The modules it imports that aren't open are read from disk into the session, so a
    /// change to one on disk shows (fileChanged): they ran from the VM's import cache, which
    /// kept the first version it read.
    pub fn update(self: *SessionPreview, module_path: []const u8, source: []const u8) !void {
        self.forgetRuns();
        // From outside the workspace's folder: its own project's files are read, as `kupcad
        // run` reads them (a folder that can't be opened leaves its imports unread)
        if (self.read_workspace and std.fs.path.isAbsolute(module_path)) {
            if (std.fs.path.dirname(module_path)) |folder| {
                const project = try script_root.projectFolder(self.io, self.allocator, folder);
                defer self.allocator.free(project);
                self.outside.add(project) catch |err| if (err == error.OutOfMemory) return err;
            }
        }
        try self.documents.vfs().writeFile(module_path, source);
        _ = try self.session.workspace.upsertModule(module_path, source);
        try self.session.loadImports();
        try self.session.markFileEdited(module_path);
    }

    /// Forgets a document the editor closed, and its values. One that another document
    /// imports is read from disk again, as it is now.
    pub fn remove(self: *SessionPreview, module_path: []const u8) !void {
        self.forgetRuns();
        if (self.keepsFrameOf(module_path)) self.dropFrame();
        if (self.params.fetchRemove(module_path)) |kv| owned_keys.freeEntry(self.allocator, kv, .owned);
        try self.session.removeModule(module_path);
        _ = self.documents.deleteFile(module_path);
        try self.session.loadImports();
    }

    /// The session runs with them when it next runs the document (useParamsOf); its hovers
    /// read a run with them.
    pub fn setParams(self: *SessionPreview, module_path: []const u8, values: *const ParamValues) !void {
        var copy = try values.clone(self.allocator);
        errdefer copy.deinit(self.allocator);
        const gop = try owned_keys.getOrPutOwned(&self.params, self.allocator, module_path);
        if (gop.found_existing) gop.value_ptr.deinit(self.allocator);
        gop.value_ptr.* = copy;
        if (self.holdsRunOf(module_path)) self.forgetRuns();
    }

    fn paramsOf(self: *const SessionPreview, module_path: []const u8) *const ParamValues {
        return self.params.getPtr(module_path) orelse &NO_PARAMS;
    }

    /// Gives the session the values of `module_path` when it ran with others: every module
    /// then runs again (ScriptSession.setParams).
    fn useParamsOf(self: *SessionPreview, module_path: []const u8) !void {
        const wanted = self.paramsOf(module_path);
        if (wanted.eql(self.session.params)) return;
        var copy = try wanted.clone(self.allocator);
        self.session.setParams(&copy);
    }

    pub fn fileChanged(self: *SessionPreview, path: []const u8) !bool {
        var affected = try self.session.markDataFileEdited(path);
        if (self.session.workspace.path_to_id.contains(path) and !self.documents.nodes.contains(path)) {
            try self.reloadModule(path);
            affected = true;
        }
        // A module an import couldn't read, made (a package installed): fileChanged ignored it
        if (self.session.unread_imports.contains(path) and try self.session.loadUnreadImports()) affected = true;
        if (affected) self.forgetRuns();
        return affected;
    }

    /// Reads a module that isn't open again, with the imports it gained; one that can't be
    /// read (deleted) is forgotten, and its importers say it is missing.
    fn reloadModule(self: *SessionPreview, path: []const u8) !void {
        const source = self.sandbox.vfs().readFile(self.allocator, path) catch {
            return self.session.removeModule(path);
        };
        defer self.allocator.free(source);
        _ = try self.session.workspace.upsertModule(path, source);
        try self.session.loadImports();
        try self.session.markFileEdited(path);
    }

    pub fn takeRunWarnings(self: *SessionPreview, arena: std.mem.Allocator) ![]const ModuleWarnings {
        var modules = try std.ArrayList(ModuleWarnings).initCapacity(arena, self.ran_since_taken.count());
        var since = self.ran_since_taken.keyIterator();
        while (since.next()) |key| {
            const path = key.*;
            // Removed since it ran
            const id = self.session.workspace.path_to_id.get(path) orelse continue;
            const node = &self.session.nodes.items[@backingInt(id)];
            const warnings = try arena.alloc(FrameWarning, node.warnings.items.len);
            for (warnings, node.warnings.items) |*placed, w| placed.* = preview_build.warningOf(try arena.dupe(u8, w.message), w.position, if (w.module) |m| try arena.dupe(u8, m) else null);
            modules.appendAssumeCapacity(.{ .module_path = try arena.dupe(u8, path), .warnings = warnings });
        }
        // Taken once they are all copied: a copy that failed leaves them for the next call
        var taken = self.ran_since_taken.keyIterator();
        while (taken.next()) |path| self.allocator.free(path.*);
        self.ran_since_taken.clearRetainingCapacity();
        return modules.items;
    }

    pub fn filesRead(self: *SessionPreview, allocator: std.mem.Allocator) ![][]u8 {
        var unique: std.StringArrayHashMapUnmanaged(void) = .empty;
        defer unique.deinit(allocator);
        for (self.session.nodes.items) |node| {
            for (node.files_read.items) |path| try unique.put(allocator, path, {});
        }
        var unread = self.session.unread_imports.keyIterator();
        while (unread.next()) |path| try unique.put(allocator, path.*, {});
        const files = try allocator.alloc([]u8, unique.count());
        var copied: usize = 0;
        errdefer freeFiles(allocator, files[0..copied]);
        for (unique.keys(), files) |path, *file| {
            file.* = try allocator.dupe(u8, path);
            copied += 1;
        }
        std.mem.sortUnstable([]u8, files, {}, lessThan);
        return files;
    }

    fn lessThan(_: void, a: []u8, b: []u8) bool {
        return std.mem.order(u8, a, b) == .lt;
    }

    /// Runs `target` and the modules it imports, as far as they changed (the modules it
    /// finished stay evaluated, even when a message stops it), and gives its frame: of its
    /// run, made while the VM held what the run left (`ran`); the last one, when nothing it
    /// reads changed; or why it didn't run, when it or a module it imports doesn't parse or
    /// compile, or a module it imports fails.
    pub fn evaluate(self: *SessionPreview, allocator: std.mem.Allocator, target: Target, want: Want) Outcome {
        const module_path = target.module_path;
        const want_frame = want != .none;
        // Closed, and nothing open imports it. Its values (none now) given to the session
        // first made every module run again
        if (!self.session.workspace.path_to_id.contains(module_path)) return .nothing;
        self.useParamsOf(module_path) catch |err| return notEvaluated(module_path, err);
        // The frame is made by a run: the last run made none (no viewer was watching), or
        // was of another document
        if (want_frame and !self.hasFrameFor(target)) self.session.runAgain(module_path) catch |err| return notEvaluated(module_path, err);
        self.round = .{ .target = target, .wants_frame = want_frame };
        defer self.round = null;
        // Under the limit an export of it would have
        self.session.vm.setMemoryLimit(self.memoryLimitOf(module_path));
        const evaluated = self.session.evaluateWithImports(module_path);
        if (self.cancelled()) return .cancelled;
        evaluated catch |err| switch (err) {
            // A script that doesn't parse, compile or run is the user's to fix, not a fault:
            // the frame says why
            error.ParseError, error.CompileError, error.RuntimeError => logger.debug("{s} did not evaluate: {}", .{ module_path, err }),
            error.Canceled => return .cancelled,
            else => return notEvaluated(module_path, err),
        };
        if (!want_frame) return .nothing;
        const round = self.round.?;
        if (!round.target_ran) if (evaluated) |_| {} else |err| {
            // The viewers are told why it didn't run: the frame kept is no longer the one they
            // have, and once nothing stops it (the import put back) it is theirs to be given again
            if (self.frame) |*kept| kept.given = false;
            return self.stopped(allocator, target, err, round.last_import);
        };
        // Of this run, or of the last when nothing it reads changed: not copied again for
        // viewers that have it
        const frame = if (self.frame) |*kept| kept else return .nothing;
        if (want == .new and frame.given) return .unchanged;
        const bytes = allocator.dupe(u8, frame.bytes) catch return .nothing;
        frame.given = true;
        return .{ .frame = bytes };
    }

    fn notEvaluated(module_path: []const u8, err: anyerror) Outcome {
        logger.warn("Could not evaluate {s}: {}", .{ module_path, err });
        return .nothing;
    }

    /// The session ran a module: the target's run makes its frame, and a module it imports
    /// that failed is why it didn't run. Any run of a module makes the frame kept of it out
    /// of date.
    fn ran(self: *SessionPreview, run: ModuleRun) void {
        _ = owned_keys.getOrPutOwned(&self.ran_since_taken, self.allocator, run.path) catch |err|
            logger.warn("{s}'s warnings won't be shown: {}", .{ run.path, err });
        self.rememberRun(run);
        // A run for hovers, outside a round, too: the frame kept was made before it
        if (self.keepsFrameOf(run.path)) self.dropFrame();
        const round = &(self.round orelse return);
        const is_target = std.mem.eql(u8, run.path, round.target.module_path);
        if (is_target) self.dropFrame();
        if (!is_target) {
            round.last_import = run.path;
            return;
        }
        round.target_ran = true;
        // A run a message stopped is shown by the next one
        if (!round.wants_frame or self.cancelled()) return;
        self.keepFrame(round.target.uri, run) catch |err| switch (err) {
            // A message stopped it while it meshed: the next run shows it
            error.Canceled => {},
            else => logger.warn("Could not make the preview of {s}: {}", .{ run.path, err }),
        };
    }

    fn keepFrame(self: *SessionPreview, uri: []const u8, run: ModuleRun) !void {
        const script: preview_build.Script = .{ .doc = run.doc, .source = run.source, .name = uri };
        const bytes = try preview_build.ofRun(self.allocator, script, .{ .vm = run.vm, .ok = run.ok, .run_ns = run.run_ns });
        errdefer self.allocator.free(bytes);
        const module_path = try self.allocator.dupe(u8, run.path);
        errdefer self.allocator.free(module_path);
        self.frame = .{ .module_path = module_path, .uri = try self.allocator.dupe(u8, uri), .bytes = bytes };
    }

    /// Whether the frame kept is of the module at `module_path`, by whatever name.
    fn keepsFrameOf(self: *const SessionPreview, module_path: []const u8) bool {
        const frame = self.frame orelse return false;
        return std.mem.eql(u8, frame.module_path, module_path);
    }

    /// Whether the frame kept is `target`'s: of its module, under its name.
    fn hasFrameFor(self: *const SessionPreview, target: Target) bool {
        const frame = self.frame orelse return false;
        return std.mem.eql(u8, frame.module_path, target.module_path) and std.mem.eql(u8, frame.uri, target.uri);
    }

    fn dropFrame(self: *SessionPreview) void {
        const frame = self.frame orelse return;
        self.allocator.free(frame.module_path);
        self.allocator.free(frame.uri);
        self.allocator.free(frame.bytes);
        self.frame = null;
    }

    /// The frame of `target`, which didn't run because the evaluation stopped with `err`.
    fn stopped(self: *SessionPreview, allocator: std.mem.Allocator, target: Target, err: anyerror, last_import: ?[]const u8) Outcome {
        const ws = &self.session.workspace;
        const id = ws.path_to_id.get(target.module_path) orelse return .nothing;
        const module = &ws.modules.items[@backingInt(id)];
        const script: preview_build.Script = .{ .doc = &module.doc, .source = module.source, .name = target.uri };
        const made = self.stoppedFrame(allocator, script, id, err, last_import) catch |e| {
            logger.warn("Could not make the preview of {s}: {}", .{ target.module_path, e });
            return .nothing;
        };
        return if (made) |bytes| .{ .frame = bytes } else .nothing;
    }

    /// Why `script`, the module `id`, didn't run: it doesn't parse or compile, or a module it
    /// imports doesn't (the session's failure), or the last import that ran failed, in its
    /// run or in making its output (`last_import`, the VM's last error). Null when nothing
    /// says why.
    fn stoppedFrame(self: *SessionPreview, allocator: std.mem.Allocator, script: preview_build.Script, id: ModuleId, err: anyerror, last_import: ?[]const u8) !?[]u8 {
        if (err == error.RuntimeError) {
            const path = last_import orelse return null;
            return try preview_build.ofImportFailure(allocator, script, path, preview_build.failureOf(&self.session.vm));
        }
        const failure = self.session.failure orelse return null;
        const failed = &self.session.workspace.modules.items[@backingInt(failure.module)];
        const why = preview_build.failureOfDiagnostic(&failed.doc, failure.diagnostics[0]);
        if (failure.module == id) return try preview_build.ofFailure(allocator, script, why);
        return try preview_build.ofImportFailure(allocator, script, failed.path, why);
    }

    fn cancelled(self: *SessionPreview) bool {
        return self.session.vm.attention.ending();
    }

    /// What the run of `module_path` knows of the value at `node` of it (writeFacts): the run
    /// the session's VM holds, else one it makes now, as `evaluate` runs it (its values, its
    /// memory limit, a cancel stops it). It ran in a VM of its own, which no cancel or edit
    /// could stop, the document's second run after every edit. Null when the document
    /// doesn't run (it doesn't compile, a cancel stopped it).
    pub fn hoverFacts(self: *SessionPreview, allocator: std.mem.Allocator, module_path: []const u8, node: ast.NodeIndex) !?[]u8 {
        const hover = try self.hoverFor(module_path) orelse return null;
        var out: std.Io.Writer.Allocating = .init(allocator);
        errdefer out.deinit();
        writeFacts(&self.session.vm, &hover.doc, node, self.last_run.?.ok, &out.writer) catch |err| switch (err) {
            error.NoValue => {},
            else => |e| return e,
        };
        return try out.toOwnedSlice();
    }

    /// The document `module_path` hovers point into, the session's VM holding its run; null
    /// when it doesn't run.
    fn hoverFor(self: *SessionPreview, module_path: []const u8) !?*Hover {
        if (self.hover) |*hover| {
            if (std.mem.eql(u8, hover.module_path, module_path) and self.holdsRunOf(module_path)) return hover;
            self.dropHover();
        }
        if (!self.holdsRunOf(module_path) and !try self.runForHovers(module_path)) return null;
        const source = try self.documents.vfs().readFile(self.allocator, module_path);
        defer self.allocator.free(source);
        const path = try self.allocator.dupe(u8, module_path);
        errdefer self.allocator.free(path);
        self.hover = .{ .module_path = path, .doc = try api.Document.parse(self.allocator, source) };
        return &self.hover.?;
    }

    /// Runs `module_path`, as `evaluate` runs it, for its hovers: whether the VM holds its run
    /// now. A run a cancel stopped isn't kept: it holds less than the document defines.
    fn runForHovers(self: *SessionPreview, module_path: []const u8) !bool {
        if (!self.session.workspace.path_to_id.contains(module_path)) return false;
        try self.useParamsOf(module_path);
        try self.session.runAgain(module_path);
        self.session.vm.setMemoryLimit(self.memoryLimitOf(module_path));
        self.session.evaluateWithImports(module_path) catch |err| switch (err) {
            // A run that stops early still leaves what it defined before stopping
            error.ParseError, error.CompileError, error.RuntimeError, error.Canceled => {},
            else => return err,
        };
        if (self.cancelled()) {
            self.forgetRuns();
            return false;
        }
        return self.holdsRunOf(module_path);
    }

    /// Whether the session's VM holds a run of `module_path` from its sources as they are.
    fn holdsRunOf(self: *const SessionPreview, module_path: []const u8) bool {
        const last = self.last_run orelse return false;
        return std.mem.eql(u8, last.module_path, module_path);
    }

    fn rememberRun(self: *SessionPreview, run: ModuleRun) void {
        if (self.last_run) |last| if (std.mem.eql(u8, last.module_path, run.path)) {
            self.last_run.?.ok = run.ok;
            return;
        };
        self.forgetRuns();
        const path = self.allocator.dupe(u8, run.path) catch return;
        self.last_run = .{ .module_path = path, .ok = run.ok };
    }

    /// Forgets which run the session's VM holds, as a change makes it out of date.
    fn forgetRuns(self: *SessionPreview) void {
        self.dropHover();
        const last = self.last_run orelse return;
        self.allocator.free(last.module_path);
        self.last_run = null;
    }

    fn dropHover(self: *SessionPreview) void {
        const hover = &(self.hover orelse return);
        hover.doc.deinit();
        self.allocator.free(hover.module_path);
        self.hover = null;
    }

    fn setRootImpl(ptr: *anyopaque, root: []const u8) anyerror!void {
        return cast(ptr).setRoot(root);
    }
    fn updateImpl(ptr: *anyopaque, module_path: []const u8, source: []const u8) anyerror!void {
        return cast(ptr).update(module_path, source);
    }
    fn removeImpl(ptr: *anyopaque, module_path: []const u8) anyerror!void {
        return cast(ptr).remove(module_path);
    }
    fn setParamsImpl(ptr: *anyopaque, module_path: []const u8, values: *const ParamValues) anyerror!void {
        return cast(ptr).setParams(module_path, values);
    }
    fn fileChangedImpl(ptr: *anyopaque, path: []const u8) anyerror!bool {
        return cast(ptr).fileChanged(path);
    }
    fn filesReadImpl(ptr: *anyopaque, allocator: std.mem.Allocator) anyerror![][]u8 {
        return cast(ptr).filesRead(allocator);
    }
    fn takeRunWarningsImpl(ptr: *anyopaque, arena: std.mem.Allocator) anyerror![]const ModuleWarnings {
        return cast(ptr).takeRunWarnings(arena);
    }
    fn evaluateImpl(ptr: *anyopaque, allocator: std.mem.Allocator, target: Target, want: Want) Outcome {
        return cast(ptr).evaluate(allocator, target, want);
    }
    fn hoverFactsImpl(ptr: *anyopaque, allocator: std.mem.Allocator, module_path: []const u8, node: ast.NodeIndex) anyerror!?[]u8 {
        return cast(ptr).hoverFacts(allocator, module_path, node);
    }
    fn ranImpl(ptr: *anyopaque, run: ModuleRun) void {
        cast(ptr).ran(run);
    }
    fn cancelTokenImpl(ptr: *anyopaque) *Attention {
        return &cast(ptr).session.vm.attention;
    }
    /// A crash here ends the server too, so there is never one to tell of.
    fn takeCrashImpl(_: *anyopaque) ?[]const u8 {
        return null;
    }
    fn cast(ptr: *anyopaque) *SessionPreview {
        return @ptrCast(@alignCast(ptr));
    }
};

/// One measurement's line, left out where the engine refused to take it (NaN).
fn writeMeasure(writer: anytype, name: []const u8, n: f64, unit: []const u8) !void {
    if (std.math.isNan(n)) return;
    try writer.print("- **{s}:** `{d:.2}` {s}\n", .{ name, n, unit });
}

/// What the run `vm` holds of the document `doc` knows about the value at `target_node`: a
/// script-level variable's value, or a call's, with a shape's measurements. A call's value
/// is the one the run left for it, the variable it was assigned to or, as the script's last
/// statement, the run's last value (when `run_ok`); never the call made again, which
/// computed a kernel operation again at each hover and changed the run's state
/// (`parts.push(x)` pushed again). error.NoValue when the run holds none.
pub fn writeFacts(vm: *VM, doc: *const api.Document, target_node: ast.NodeIndex, run_ok: bool, writer: anytype) !void {
    const node = doc.tree.getNode(target_node) orelse return error.NoValue;
    var val: value.Value = value.Value.initNil();

    if (node.tag == .identifier or node.tag == .assignment) {
        const name = if (node.tag == .identifier) doc.tree.nodeString(node) else doc.tree.getString(doc.tree.assignment(node).name);
        val = vm.globals.get(name) orelse return error.NoValue;
    } else if (node.tag == .method_call) {
        val = valueOfCall(vm, doc, target_node, run_ok) orelse return error.NoValue;
    } else {
        return;
    }

    // Concretized and measured as the run left it
    if (val.isGeometry()) {
        try writer.print("\n---\n### 🧊 3D Solid\n", .{});

        if (vm.ensureConcrete(val)) |handle| {
            // Only what the engine can measure: a B-Rep part would otherwise show zeros.
            const engine = handle.engine;
            if (kernel.supports(engine, .bounding_box)) if (kernel.boundingBox(handle)) |bx| {
                const extent = bx.size();
                try writer.print("- **Bounds:** W: `{d:.2}` L: `{d:.2}` H: `{d:.2}` mm\n", .{ extent[0], extent[1], extent[2] });
            };

            if (kernel.supports(engine, .volume)) try writeMeasure(writer, "Volume", kernel.volume(handle), "mm³");
            if (kernel.supports(engine, .surface_area)) try writeMeasure(writer, "Surface Area", kernel.surfaceArea(handle), "mm²");
            if (kernel.supports(engine, .genus)) {
                const gen = kernel.genus(handle);
                if (gen > 0) try writer.print("- **Holes (Genus):** `{d}`\n", .{gen});
            }

            // Counted, not tessellated: the mesh used to be built and copied for this line.
            if (kernel.numTris(handle)) |tris| try writer.print("- **Topology:** `{d}` Vertices, `{d}` Faces\n", .{ kernel.numVerts(handle), tris });
        } else |_| {}
    } else if (val.isCrossSection()) { //2D SAFE RESOLUTION
        try writer.print("\n---\n### 📐 2D Profile\n", .{});

        if (vm.ensureConcreteCrossSection(val)) |cs_handle| {
            if (kernel.supports(cs_handle.engine, .sketch_measure)) {
                const area = kernel.crossSectionArea(cs_handle);
                if (kernel.crossSectionBounds(cs_handle)) |rect| {
                    const w = rect.max[0] - rect.min[0];
                    const l = rect.max[1] - rect.min[1];
                    try writer.print("- **Bounds:** W: `{d:.2}` L: `{d:.2}` mm\n", .{ w, l });
                } else {
                    try writer.print("- **Bounds:** empty\n", .{});
                }
                try writeMeasure(writer, "Area", area, "mm²");
            }
        } else |_| {}
    } else if (val.isString()) {
        var quoted: std.Io.Writer.Allocating = .init(vm.allocator);
        defer quoted.deinit();
        try val.stringify(true, &quoted.writer);
        try writer.writeAll("\n---\n*(String)* ");
        try writeCodeSpan(writer, quoted.written());
        try writer.writeAll("\n");
    } else if (val.isBool()) {
        try writer.print("\n---\n*(Boolean)* `{}`\n", .{val.asBool()});
    }
}

/// `text` as a Markdown code span: between runs of backticks longer than any in it, as
/// CommonMark reads one, with a space inside each when it starts or ends with a backtick. A
/// string's value went in single backticks, so one of its own ended the span and the rest
/// was read as Markdown and HTML.
pub fn writeCodeSpan(writer: anytype, text: []const u8) !void {
    var longest: usize = 0;
    var run: usize = 0;
    for (text) |c| {
        run = if (c == '`') run + 1 else 0;
        longest = @max(longest, run);
    }
    const pad = text.len > 0 and (text[0] == '`' or text[text.len - 1] == '`');
    try writer.splatByteAll('`', longest + 1);
    if (pad) try writer.writeByte(' ');
    try writer.writeAll(text);
    if (pad) try writer.writeByte(' ');
    try writer.splatByteAll('`', longest + 1);
}

/// The value the run `vm` holds left for the call `node`: the script-level variable it is the
/// whole value of, or, as the script's last statement, the run's last value when it ran to
/// its end. Null for any other call, which only making it again would give.
fn valueOfCall(vm: *VM, doc: *const api.Document, node: ast.NodeIndex, run_ok: bool) ?value.Value {
    const root = doc.tree.getNode(doc.tree.root) orelse return null;
    const statements = doc.tree.getNodes(doc.tree.block(root).stmts);
    for (statements, 0..) |statement, i| {
        if (statement == node) return if (i + 1 == statements.len and run_ok and vm.stack_top > 0) vm.stack[0] else null;
        const assigned = doc.tree.getNode(statement) orelse continue;
        if (assigned.tag != .assignment) continue;
        const assignment = doc.tree.assignment(assigned);
        if (assignment.value == node and assignment.op == null) return vm.globals.get(doc.tree.getString(assignment.name));
    }
    return null;
}
