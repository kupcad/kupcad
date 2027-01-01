//! Between a debugger's client, which names a file by its absolute path, and the run, which
//! knows the script and its modules by their paths in the project.

const std = @import("std");
const builtin = @import("builtin");
const under = @import("../core/subpath.zig").under;
const SCRIPT = @import("../vm/debugging.zig").SCRIPT;
const ScriptRoot = @import("script_root.zig").ScriptRoot;

pub const Paths = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    /// The project's folder and the script, absolute, and where the disk has them once its
    /// links are followed; owned.
    folder: []u8,
    script: []u8,
    real_folder: []u8,
    real_script: []u8,
    /// How the client spells the files it named, by module; owned.
    spelled: std.StringHashMapUnmanaged([]u8) = .empty,

    /// Of the run `root` is for.
    pub fn of(allocator: std.mem.Allocator, io: std.Io, root: *const ScriptRoot) !Paths {
        const cwd = try std.process.currentPathAlloc(io, allocator);
        defer allocator.free(cwd);
        return init(allocator, io, &.{ cwd, root.prefix }, &.{ cwd, root.input });
    }

    /// Of a project's folder and its script, each the path its parts lead to.
    pub fn init(allocator: std.mem.Allocator, io: std.Io, folder_parts: []const []const u8, script_parts: []const []const u8) error{OutOfMemory}!Paths {
        const folder = try normalized(allocator, folder_parts, builtin.os.tag == .windows);
        errdefer allocator.free(folder);
        const script = try normalized(allocator, script_parts, builtin.os.tag == .windows);
        errdefer allocator.free(script);
        const real_folder = try realPath(allocator, io, folder);
        errdefer allocator.free(real_folder);
        return .{ .allocator = allocator, .io = io, .folder = folder, .script = script, .real_folder = real_folder, .real_script = try realPath(allocator, io, script) };
    }

    pub fn deinit(self: *Paths) void {
        for ([_][]u8{ self.folder, self.script, self.real_folder, self.real_script }) |path| self.allocator.free(path);
        var it = self.spelled.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.spelled.deinit(self.allocator);
    }

    /// The module the client's `path` is, or SCRIPT, known until `deinit`; null for a file
    /// outside the project. From then on the file is named to the client as it named it.
    pub fn moduleOf(self: *Paths, path: []const u8) error{OutOfMemory}!?[]const u8 {
        if (!std.fs.path.isAbsolute(path)) return null;
        const asked = try normalized(self.allocator, &.{path}, builtin.os.tag == .windows);
        defer self.allocator.free(asked);
        const real = try realPath(self.allocator, self.io, asked);
        defer self.allocator.free(real);
        const module = if (std.mem.eql(u8, asked, self.script) or std.mem.eql(u8, real, self.real_script))
            SCRIPT
        else
            under(asked, self.folder) orelse under(real, self.real_folder) orelse return null;

        try self.spelled.ensureUnusedCapacity(self.allocator, 1);
        const key = try self.allocator.dupe(u8, module);
        if (builtin.os.tag == .windows) std.mem.replaceScalar(u8, key, '\\', '/');
        const spelling = self.allocator.dupe(u8, path) catch |err| {
            self.allocator.free(key);
            return err;
        };
        const entry = self.spelled.getOrPutAssumeCapacity(key);
        if (entry.found_existing) {
            self.allocator.free(key);
            self.allocator.free(entry.value_ptr.*);
        }
        entry.value_ptr.* = spelling;
        return entry.key_ptr.*;
    }

    /// The path the client knows `module` by, owned by `arena`.
    pub fn fileOf(self: *const Paths, arena: std.mem.Allocator, module: []const u8) error{OutOfMemory}![]const u8 {
        if (self.spelled.get(module)) |spelling| return arena.dupe(u8, spelling);
        if (std.mem.eql(u8, module, SCRIPT)) return arena.dupe(u8, self.script);
        return std.fs.path.resolve(arena, &.{ self.folder, module });
    }
};

/// The path `parts` lead to, resolved as text, a Windows drive's letter upper case: an editor
/// writes `c:\`, the system `C:\`.
pub fn normalized(allocator: std.mem.Allocator, parts: []const []const u8, windows: bool) error{OutOfMemory}![]u8 {
    const path = if (windows)
        try std.fs.path.resolveWindows(allocator, parts)
    else
        try std.fs.path.resolvePosix(allocator, parts);
    if (windows and path.len >= 2 and path[1] == ':') path[0] = std.ascii.toUpper(path[0]);
    return path;
}

/// Where the disk has `path`; `path` itself for a file that isn't there.
fn realPath(allocator: std.mem.Allocator, io: std.Io, path: []const u8) error{OutOfMemory}![]u8 {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const length = std.Io.Dir.realPathFileAbsolute(io, path, &buf) catch return allocator.dupe(u8, path);
    return normalized(allocator, &.{buf[0..length]}, builtin.os.tag == .windows);
}
