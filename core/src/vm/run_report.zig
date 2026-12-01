//! What a run tells its host besides its model and its error: its warnings (a mesh mended,
//! a feature the engine lacks), each where the script was when it warned (`VM.warn`), the
//! parameter whose value stopped it (stdlib/params.zig), for a host's control to mark, and,
//! for a preview, what it printed (its frame's, the console beside the model's), and, under
//! `kupcad test`, how each of its test blocks went.
//! A fresh VM's is empty; `VM.resetRunOutput` empties it before a session runs a module.

const std = @import("std");
const Step = @import("../core/param_rules.zig").Step;

/// How many warnings a run keeps: a warning that differs at every pass of a loop keeps the
/// first ones, and the log has them all.
pub const MAX_WARNINGS = 100;
/// How much of what a run prints it keeps: a script that prints in a loop keeps the start.
pub const MAX_OUTPUT_BYTES = 64 * 1024;

/// A place in the running document: its 1-based line, and its 1-based column in UTF-8 bytes.
pub const LinePosition = struct { line: u32, column: u32 };

pub const Warning = struct {
    message: []u8,
    /// Null where the script wasn't running (a warning while the model was meshed).
    position: ?LinePosition,
    /// The module whose code warned, its path in the project, owned; null for the running
    /// document's own code. A library's function warned at the line that called it.
    module: ?[]u8 = null,
};

/// Where a part's name was given (`named`): its call's line and column, in `module` (its path
/// in the project, owned; null for the running document's own code).
pub const Source = struct {
    position: LinePosition,
    module: ?[]u8 = null,
};

/// How a `test("name") do ... end` block went: running while its body runs; skipped when
/// its own `skip:` says so, when `kupcad test --filter` left it out, or `--fail-fast` after
/// a test before it failed.
pub const TestResult = struct {
    name: []u8,
    status: enum { running, passed, failed, skipped } = .running,
    /// Set when its own `skip:` skipped it, which a report shows (one the command's flags
    /// left out isn't shown).
    marked: ?Mark = null,
    /// What failed it, as an uncaught error is told (`AssertionError: expected 3, got 4`,
    /// then the backtrace's lines); owned, null unless failed.
    failure: ?[]u8 = null,
    /// Where the error that failed it was raised; null unless failed, or where the script
    /// wasn't running.
    position: ?LinePosition = null,
};

/// A test's own `skip:`: the reason it gave (`skip: "waiting on the hinge"`), owned; null
/// for one that gave none (`skip: true`).
pub const Mark = struct { reason: ?[]u8 };

pub const RunReport = struct {
    warnings: std.ArrayList(Warning) = .empty,
    /// The test blocks run so far, in order (stdlib/diagnostics.zig).
    tests: std.ArrayList(TestResult) = .empty,
    /// Where each part's name was first given, by the name (owned): a viewer shows the part's
    /// line, its source, from the part.
    part_sources: std.StringHashMapUnmanaged(Source) = .empty,
    /// The name of the parameter whose value stopped the run, owned.
    refused_param: ?[]u8 = null,
    /// Where in its value, owned: `[1, "depth"]` for `:cutouts[1][:depth]`; empty for the whole.
    refused_path: []Step = &.{},
    /// What the run printed (`puts`, `print`, `inspect`), as it printed it, where its host keeps it
    /// (a preview's run: stdlib/registry.zig); up to MAX_OUTPUT_BYTES, `output_cut` past them.
    output: std.ArrayList(u8) = .empty,
    output_cut: bool = false,

    pub fn deinit(self: *RunReport, allocator: std.mem.Allocator) void {
        self.clear(allocator);
        self.warnings.deinit(allocator);
        self.tests.deinit(allocator);
        self.part_sources.deinit(allocator);
        self.output.deinit(allocator);
    }

    pub fn clear(self: *RunReport, allocator: std.mem.Allocator) void {
        for (self.warnings.items) |w| {
            allocator.free(w.message);
            if (w.module) |m| allocator.free(m);
        }
        self.warnings.clearRetainingCapacity();
        for (self.tests.items) |t| {
            allocator.free(t.name);
            if (t.failure) |f| allocator.free(f);
            if (t.marked) |mark| if (mark.reason) |r| allocator.free(r);
        }
        self.tests.clearRetainingCapacity();
        var sources = self.part_sources.iterator();
        while (sources.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            if (entry.value_ptr.module) |m| allocator.free(m);
        }
        self.part_sources.clearRetainingCapacity();
        self.forgetRefusal(allocator);
        self.output.clearRetainingCapacity();
        self.output_cut = false;
    }

    /// Starts the test `name` (copied): running until endTest.
    pub fn beginTest(self: *RunReport, allocator: std.mem.Allocator, name: []const u8) !void {
        try self.addTest(allocator, name, .running);
    }

    /// Whether a test has failed so far.
    pub fn anyTestFailed(self: *const RunReport) bool {
        for (self.tests.items) |t| if (t.status == .failed) return true;
        return false;
    }

    /// Notes the test `name` (copied) as skipped: the filter left it out, or a test before
    /// it failed under `--fail-fast`.
    pub fn skipTest(self: *RunReport, allocator: std.mem.Allocator, name: []const u8) !void {
        try self.addTest(allocator, name, .skipped);
    }

    /// Notes the test `name` (copied) as skipped by its own `skip:`, for `reason` (copied)
    /// when it gave one.
    pub fn skipMarkedTest(self: *RunReport, allocator: std.mem.Allocator, name: []const u8, reason: ?[]const u8) !void {
        const owned: ?[]u8 = if (reason) |r| try allocator.dupe(u8, r) else null;
        errdefer if (owned) |r| allocator.free(r);
        try self.addTest(allocator, name, .skipped);
        self.tests.items[self.tests.items.len - 1].marked = .{ .reason = owned };
    }

    fn addTest(self: *RunReport, allocator: std.mem.Allocator, name: []const u8, status: @FieldType(TestResult, "status")) !void {
        const owned = try allocator.dupe(u8, name);
        errdefer allocator.free(owned);
        try self.tests.append(allocator, .{ .name = owned, .status = status });
    }

    /// Ends the running test: passed, or failed by `failure` (copied), raised at `position`.
    /// Nothing without one running (its body can't end twice, so none is lost).
    pub fn endTest(self: *RunReport, allocator: std.mem.Allocator, failure: ?[]const u8, position: ?LinePosition) !void {
        const last = self.tests.getLastOrNull() orelse return;
        if (last.status != .running) return;
        const current = &self.tests.items[self.tests.items.len - 1];
        if (failure) |f| {
            current.failure = try allocator.dupe(u8, f);
            current.status = .failed;
            current.position = position;
        } else {
            current.status = .passed;
        }
    }

    /// Keeps `text` the run printed, as much of it as MAX_OUTPUT_BYTES leaves room for, cut
    /// between characters, not inside one.
    pub fn addOutput(self: *RunReport, allocator: std.mem.Allocator, text: []const u8) !void {
        var end = @min(text.len, MAX_OUTPUT_BYTES - self.output.items.len);
        if (end < text.len) {
            self.output_cut = true;
            // A UTF-8 continuation byte (10xxxxxx) is inside a character
            while (end > 0 and text[end] & 0xC0 == 0x80) end -= 1;
        }
        try self.output.appendSlice(allocator, text[0..end]);
    }

    /// Forgets the parameter named as the one that stopped the run: its error was rescued.
    pub fn forgetRefusal(self: *RunReport, allocator: std.mem.Allocator) void {
        if (self.refused_param) |name| allocator.free(name);
        self.refused_param = null;
        freePath(allocator, self.refused_path);
        self.refused_path = &.{};
    }

    /// Keeps `message` (owned by `allocator`, which the report takes) at `position`; one kept
    /// already, word for word, is freed instead (a run warns of a thing once: a loop's pass,
    /// a module imported twice), and so is one past MAX_WARNINGS.
    pub fn addWarning(self: *RunReport, allocator: std.mem.Allocator, message: []u8, position: ?LinePosition) !void {
        return self.addWarningIn(allocator, message, position, null);
    }

    /// addWarning, of the code of the module at `module` (copied; null: the document's own).
    pub fn addWarningIn(self: *RunReport, allocator: std.mem.Allocator, message: []u8, position: ?LinePosition, module: ?[]const u8) !void {
        if (self.warnings.items.len >= MAX_WARNINGS or self.has(message, module)) return allocator.free(message);
        errdefer allocator.free(message);
        const owned_module = if (module) |m| try allocator.dupe(u8, m) else null;
        errdefer if (owned_module) |m| allocator.free(m);
        try self.warnings.append(allocator, .{ .message = message, .position = position, .module = owned_module });
    }

    /// Notes that the part `name` was named at `position` in `module` (copied; null: the
    /// document's own), unless it was named before: its first naming is its source. Nothing
    /// for a naming of no place.
    pub fn nameAt(self: *RunReport, allocator: std.mem.Allocator, name: []const u8, position: ?LinePosition, module: ?[]const u8) !void {
        const at = position orelse return;
        if (self.part_sources.contains(name)) return;
        const key = try allocator.dupe(u8, name);
        errdefer allocator.free(key);
        const owned_module = if (module) |m| try allocator.dupe(u8, m) else null;
        errdefer if (owned_module) |m| allocator.free(m);
        try self.part_sources.put(allocator, key, .{ .position = at, .module = owned_module });
    }

    fn has(self: *const RunReport, message: []const u8, module: ?[]const u8) bool {
        for (self.warnings.items) |kept| {
            if (std.mem.eql(u8, kept.message, message) and sameModule(kept.module, module)) return true;
        }
        return false;
    }

    /// Notes that the value of the parameter `name`, at `path` in it, stopped the run.
    pub fn refuse(self: *RunReport, allocator: std.mem.Allocator, name: []const u8, path: []const Step) !void {
        const owned = try allocator.dupe(u8, name);
        errdefer allocator.free(owned);
        const owned_path = try allocator.alloc(Step, path.len);
        var made: usize = 0;
        errdefer freePath(allocator, owned_path[0..made]);
        for (path, owned_path) |step, *copy| {
            copy.* = switch (step) {
                .index => step,
                .field => |f| .{ .field = try allocator.dupe(u8, f) },
            };
            made += 1;
        }
        self.forgetRefusal(allocator);
        self.refused_param = owned;
        self.refused_path = owned_path;
    }
};

fn sameModule(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null or b == null) return a == null and b == null;
    return std.mem.eql(u8, a.?, b.?);
}

fn freePath(allocator: std.mem.Allocator, path: []Step) void {
    for (path) |step| switch (step) {
        .field => |f| allocator.free(f),
        .index => {},
    };
    allocator.free(path);
}
