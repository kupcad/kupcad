//! `--watch` of `kupcad build` and `run`: polls the files of a session's workspace (the script and every module it
//! imports), the modules its imports couldn't read and the data files their runs read
//! (`import_json`, `import_stl`), and rebuilds when one changes, telling its host what
//! happened through a Listener.

const std = @import("std");
const session_mod = @import("session.zig");
const ScriptSession = session_mod.ScriptSession;
const owned_keys = @import("../core/owned_keys.zig");

/// Poll interval for mtime checks.
pub const POLL_INTERVAL_MS: i64 = 500;
/// Upper bound on a watched source file: the largest source a document takes.
pub const MAX_WATCHED_FILE_SIZE = @import("../core/limits.zig").MAX_SOURCE_BYTES;

/// What a watcher tells its host. (It logged at info level, which release builds hide,
/// and a failed build after a change printed no diagnostics at all.)
pub const Event = union(enum) {
    /// A build begins (the first, or after a change); `built` or `failed` ends it.
    building,
    /// A watched file changed on disk.
    changed: []const u8,
    /// Every module built.
    built,
    /// The build failed with this error: a module didn't parse or compile
    /// (error.ParseError, error.CompileError; the session's `failure` says which and why), or
    /// a run failed (a runtime error, which the VM has reported).
    failed: anyerror,
    /// A changed file couldn't be read again.
    reload_failed: struct { path: []const u8, err: anyerror },
};

pub const Listener = struct {
    ptr: *anyopaque,
    onEvent: *const fn (ptr: *anyopaque, event: Event) void,

    pub fn notify(self: Listener, event: Event) void {
        self.onEvent(self.ptr, event);
    }
};

pub const Watcher = struct {
    session: *ScriptSession,
    io: std.Io,
    /// The folder the session's file system is rooted at, which its module paths are from
    root: std.Io.Dir,
    listener: Listener,
    /// The mtime last seen for each watched file, keyed by the workspace's path slices.
    mtimes: std.StringHashMapUnmanaged(i128) = .empty,
    /// The same for the data files the runs read, keyed by owned copies of their paths (a
    /// run's list of them is replaced by the next). A missing file is 0, so creating one
    /// a run couldn't read is a change.
    data_mtimes: std.StringHashMapUnmanaged(i128) = .empty,
    /// The same for the modules imports couldn't read (ScriptSession.unread_imports), keys
    /// owned: creating one (writing it, a `kupcad pkg install`) rebuilds, where only the
    /// modules read were watched.
    unread_mtimes: std.StringHashMapUnmanaged(i128) = .empty,
    /// The module whose run the VM must hold after every build: it runs again though nothing
    /// it reads changed, for a host that reads what the run left (`kupcad build --watch` exports
    /// the root's model). An edit of an import that left its output the same ran only the
    /// import, whose model was then exported.
    run_again: ?[]const u8 = null,
    is_one_shot: bool = false,

    pub fn init(session: *ScriptSession, io: std.Io, root: std.Io.Dir, listener: Listener) !Watcher {
        var self: Watcher = .{ .session = session, .io = io, .root = root, .listener = listener };
        errdefer self.deinit();
        try self.rememberMtimes();
        return self;
    }

    pub fn deinit(self: *Watcher) void {
        const allocator = self.session.allocator;
        self.mtimes.deinit(allocator);
        owned_keys.deinit(&self.data_mtimes, allocator, .borrowed);
        owned_keys.deinit(&self.unread_mtimes, allocator, .borrowed);
    }

    /// Builds (or rebuilds) the workspace and reports how it went; false when it failed.
    /// Either way, the data files the runs read are watched from here on.
    pub fn evaluate(self: *Watcher) bool {
        self.listener.notify(.building);
        const ok = if (self.build()) true else |err| blk: {
            self.listener.notify(.{ .failed = err });
            break :blk false;
        };
        self.rememberDataMtimes() catch |err| self.listener.notify(.{ .failed = err });
        if (ok) self.listener.notify(.built);
        return ok;
    }

    fn build(self: *Watcher) !void {
        if (self.run_again) |path| try self.session.runAgain(path);
        try self.session.evaluateWorkspace();
    }

    /// One look at the watched files: the ones whose mtime differs from the last seen
    /// (older too: `>` missed a `git checkout` restoring an older file; gone, 0, as a data
    /// file's: its reload fails, which is told once) are read again, and the workspace
    /// rebuilt. Returns whether anything had changed.
    pub fn poll(self: *Watcher) !bool {
        var changed = false;
        var i: usize = 0;
        // A reload may add modules (new imports), which later iterations then see.
        while (i < self.session.workspace.modules.items.len) : (i += 1) {
            const path = self.session.workspace.modules.items[i].path;
            const mtime = self.mtimeOf(path) orelse 0;
            if (self.mtimes.get(path)) |seen| if (seen == mtime) continue;
            try self.mtimes.put(self.session.allocator, path, mtime);
            self.listener.notify(.{ .changed = path });
            self.reload(path) catch |err| {
                self.listener.notify(.{ .reload_failed = .{ .path = path, .err = err } });
                continue;
            };
            changed = true;
        }
        if (try self.pollUnreadImports()) changed = true;
        if (try self.pollDataFiles()) changed = true;
        if (changed) _ = self.evaluate();
        return changed;
    }

    /// The modules imports couldn't read whose mtime differs from the last seen (one made,
    /// at last): the imports are read again, and what they read now runs with its importers.
    /// Returns whether one had changed.
    fn pollUnreadImports(self: *Watcher) !bool {
        var changed = false;
        var unread = self.session.unread_imports.keyIterator();
        while (unread.next()) |key| {
            const path = key.*;
            const seen = self.unread_mtimes.getPtr(path) orelse continue;
            const mtime = self.mtimeOf(path) orelse 0;
            if (seen.* == mtime) continue;
            seen.* = mtime;
            self.listener.notify(.{ .changed = path });
            changed = true;
        }
        if (!changed) return false;
        _ = try self.session.loadUnreadImports();
        try self.rememberMtimes();
        return true;
    }

    /// The data files the last runs read whose mtime differs from the last seen: the
    /// modules that read them are marked stale. Returns whether one had changed.
    fn pollDataFiles(self: *Watcher) !bool {
        var changed = false;
        for (self.session.nodes.items) |node| {
            for (node.files_read.items) |path| {
                const seen = self.data_mtimes.getPtr(path) orelse continue;
                const mtime = self.mtimeOf(path) orelse 0;
                if (seen.* == mtime) continue;
                seen.* = mtime;
                self.listener.notify(.{ .changed = path });
                _ = try self.session.markDataFileEdited(path);
                changed = true;
            }
        }
        return changed;
    }

    /// Records the mtime of every data file the runs read that isn't watched yet.
    fn rememberDataMtimes(self: *Watcher) !void {
        for (self.session.nodes.items) |node| {
            for (node.files_read.items) |path| {
                const entry = try owned_keys.getOrPutOwned(&self.data_mtimes, self.session.allocator, path);
                if (!entry.found_existing) entry.value_ptr.* = self.mtimeOf(path) orelse 0;
            }
        }
    }

    pub fn start(self: *Watcher) !void {
        while (true) {
            // Sleep using the native async IO engine, bound to the awake clock
            self.io.sleep(std.Io.Duration.fromMilliseconds(POLL_INTERVAL_MS), .awake) catch |err| {
                std.log.scoped(.watcher).warn("Watcher sleep interrupted: {}", .{err});
            };
            _ = try self.poll();
            if (self.is_one_shot) break;
        }
    }

    /// Reads a changed file into the workspace, picks up imports it gained, and marks it
    /// and its importers stale.
    fn reload(self: *Watcher, path: []const u8) !void {
        const allocator = self.session.allocator;
        const source = try self.root.readFileAlloc(self.io, path, allocator, .limited(MAX_WATCHED_FILE_SIZE));
        defer allocator.free(source);
        _ = try self.session.workspace.upsertModule(path, source);
        try self.session.loadImports();
        try self.rememberMtimes();
        try self.session.markFileEdited(path);
    }

    /// Records the mtime of every module, and of every module imports couldn't read, not yet
    /// watched.
    fn rememberMtimes(self: *Watcher) !void {
        for (self.session.workspace.modules.items) |mod| {
            const entry = try self.mtimes.getOrPut(self.session.allocator, mod.path);
            if (!entry.found_existing) entry.value_ptr.* = self.mtimeOf(mod.path) orelse 0;
        }
        var unread = self.session.unread_imports.keyIterator();
        while (unread.next()) |path| {
            const entry = try owned_keys.getOrPutOwned(&self.unread_mtimes, self.session.allocator, path.*);
            if (!entry.found_existing) entry.value_ptr.* = self.mtimeOf(path.*) orelse 0;
        }
    }

    fn mtimeOf(self: *const Watcher, path: []const u8) ?i128 {
        const stat = self.root.statFile(self.io, path, .{}) catch return null;
        return stat.mtime.nanoseconds;
    }
};
