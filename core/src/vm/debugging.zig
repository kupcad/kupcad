//! `Debugging`: a debug run, from its host's side: the breakpoints of each file, which errors
//! to stop at, and how the run goes on from a pause. A VM given one (`VM.debugging`) compiles
//! every file of its run with stops (stops.zig) and asks it at each stop that is of
//! interest. It outlives the VM.
//!
//! Breakpoints and filters may be set from any thread, at any time; the rest is the VM's
//! thread's.

const std = @import("std");
const value = @import("../core/value.zig");
const chunk = @import("chunk.zig");
const stops_mod = @import("stops.zig");
const vm_mod = @import("vm.zig");

const VM = vm_mod.VM;
const Stop = stops_mod.Stop;
const StopTable = stops_mod.StopTable;

/// The script's own file, among the modules known by their path in the project.
pub const SCRIPT: []const u8 = "";

/// Why a run is paused.
pub const Reason = enum { debugger_call, breakpoint, step, pause, raised };

/// How a run goes on from a pause.
pub const Resume = enum { run, step_in, step_over, step_out };

/// What a step counts: a line, or each statement on it.
pub const Granularity = enum { line, statement };

pub const Place = stops_mod.Place;

/// A breakpoint asked for: on a line, or in it at a column.
pub const Wanted = struct {
    line: u32,
    column: ?u32 = null,
    /// What its host tells it apart by, when it is hit (`Debugging.hit`).
    id: u32 = 0,
};

/// A breakpoint of a file: where it is, null past the file's last stop, and in a file the run
/// hasn't compiled.
pub const Placed = struct { wanted: Wanted, place: ?Place };

/// Told that a file was compiled, on the VM's thread: its breakpoints have their places now.
pub const Compiled = struct {
    context: *anyopaque,
    call: *const fn (context: *anyopaque, file: []const u8) void,
};

pub const Debugging = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    /// Guards `files`.
    mutex: std.Io.Mutex = .init,
    /// By module path; the script's under SCRIPT.
    files: std.StringHashMapUnmanaged(File) = .empty,
    compiled: ?Compiled = null,
    /// Stop where an error is raised that no `rescue` is open for.
    stop_on_uncaught: std.atomic.Value(bool) = .init(false),
    /// Stop wherever an error is raised.
    stop_on_raised: std.atomic.Value(bool) = .init(false),

    /// Why the run is paused, while it is.
    reason: Reason = .debugger_call,
    /// The breakpoint it is paused at, by its id; null at any other pause.
    hit: ?u32 = null,
    /// The step going on, if the run is in one.
    step: ?Step = null,
    /// The error last stopped at, by its bits: thrown on by an `ensure`, it isn't stopped at
    /// again.
    stopped_error: ?u64 = null,

    /// A step of lines, where it began: another stop there is no new line.
    const Step = struct {
        granularity: Granularity,
        code: ?*const chunk.Chunk,
        depth: usize,
        line: u32,
    };

    const File = struct {
        breakpoints: std.ArrayList(Breakpoint) = .empty,
        /// Null until the run compiles the file.
        table: ?*StopTable = null,

        /// Finds where each breakpoint is, sets those stops' and clears the others'.
        fn apply(self: *const File) void {
            const table = self.table orelse return;
            for (self.breakpoints.items) |*breakpoint| breakpoint.offset = if (stopFor(table, breakpoint.wanted)) |stop| stop.offset else null;
            for (table.stops.items) |*stop| stop.breakpoint.store(@intFromBool(self.at(stop) != null), .release);
        }

        /// The breakpoint at `stop`: code compiled twice, as a macro's is, has a stop for each.
        fn at(self: *const File, stop: *const Stop) ?*const Breakpoint {
            for (self.breakpoints.items) |*breakpoint| {
                if (breakpoint.offset == stop.offset) return breakpoint;
            }
            return null;
        }
    };

    const Breakpoint = struct {
        wanted: Wanted,
        /// Where its stop is in the file, once it is compiled.
        offset: ?u32 = null,
    };

    pub fn init(allocator: std.mem.Allocator, io: std.Io) Debugging {
        return .{ .allocator = allocator, .io = io };
    }

    /// Once the run is over, and its VM.
    pub fn deinit(self: *Debugging) void {
        var files = self.files.iterator();
        while (files.next()) |entry| {
            if (entry.value_ptr.table) |table| table.release();
            entry.value_ptr.breakpoints.deinit(self.allocator);
            self.allocator.free(entry.key_ptr.*);
        }
        self.files.deinit(self.allocator);
    }

    /// Makes `wanted` the breakpoints of `file`, in place of those it had.
    pub fn setBreakpoints(self: *Debugging, file: []const u8, wanted: []const Wanted) error{OutOfMemory}!void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const entry = try self.fileEntry(file);
        try entry.breakpoints.ensureTotalCapacity(self.allocator, wanted.len);
        entry.breakpoints.clearRetainingCapacity();
        for (wanted) |one| entry.breakpoints.appendAssumeCapacity(.{ .wanted = one });
        entry.apply();
    }

    /// The breakpoints of `file`, in the order they were given, and where each is; owned by
    /// the caller.
    pub fn breakpointsOf(self: *Debugging, allocator: std.mem.Allocator, file: []const u8) error{OutOfMemory}![]Placed {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const entry = self.files.getPtr(file) orelse return &.{};
        const placed = try allocator.alloc(Placed, entry.breakpoints.items.len);
        for (entry.breakpoints.items, placed) |breakpoint, *to| {
            to.* = .{ .wanted = breakpoint.wanted, .place = if (breakpoint.offset) |offset| entry.table.?.placeOf(offset) else null };
        }
        return placed;
    }

    /// The places from line `first` to line `last` of `file` a breakpoint can be at, in order,
    /// owned by the caller.
    pub fn placesBetween(self: *Debugging, allocator: std.mem.Allocator, file: []const u8, first: u32, last: u32) error{OutOfMemory}![]Place {
        var places: std.ArrayList(Place) = .empty;
        errdefer places.deinit(allocator);
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            const entry = self.files.getPtr(file) orelse return &.{};
            const table = entry.table orelse return &.{};
            for (table.stops.items) |stop| {
                if (stop.line >= first and stop.line <= last) try places.append(allocator, .{ .line = stop.line, .column = stop.column });
            }
        }
        std.mem.sort(Place, places.items, {}, struct {
            fn before(_: void, a: Place, b: Place) bool {
                return if (a.line != b.line) a.line < b.line else a.column < b.column;
            }
        }.before);
        var kept: usize = 0;
        for (places.items) |place| {
            if (kept > 0 and std.meta.eql(places.items[kept - 1], place)) continue;
            places.items[kept] = place;
            kept += 1;
        }
        places.shrinkRetainingCapacity(kept);
        return places.toOwnedSlice(allocator);
    }

    /// The paths of the files compiled, owned by the caller with each path.
    pub fn compiledFiles(self: *Debugging, allocator: std.mem.Allocator) error{OutOfMemory}![][]u8 {
        var paths: std.ArrayList([]u8) = .empty;
        errdefer {
            for (paths.items) |path| allocator.free(path);
            paths.deinit(allocator);
        }
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        var files = self.files.iterator();
        while (files.next()) |entry| {
            if (entry.value_ptr.table == null) continue;
            try paths.ensureUnusedCapacity(allocator, 1);
            paths.appendAssumeCapacity(try allocator.dupe(u8, entry.key_ptr.*));
        }
        return paths.toOwnedSlice(allocator);
    }

    /// `file` was compiled, its stops `table`'s: the compiler's call, before it runs.
    pub fn fileCompiled(self: *Debugging, file: []const u8, table: *StopTable) error{OutOfMemory}!void {
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            const entry = try self.fileEntry(file);
            if (entry.table) |old| old.release();
            entry.table = table.retain();
            entry.apply();
        }
        if (self.compiled) |compiled| compiled.call(compiled.context, file);
    }

    fn fileEntry(self: *Debugging, file: []const u8) error{OutOfMemory}!*File {
        try self.files.ensureUnusedCapacity(self.allocator, 1);
        if (self.files.getPtr(file)) |entry| return entry;
        const entry = self.files.getOrPutAssumeCapacity(try self.allocator.dupe(u8, file));
        entry.value_ptr.* = .{};
        return entry.value_ptr;
    }

    /// How the run goes on once its pause is over, from its innermost frame.
    pub fn goOn(self: *Debugging, vm: *VM, how: Resume, granularity: Granularity) void {
        const depth = vm.frames.items.len;
        vm.stop_within = switch (how) {
            .run => 0,
            .step_in => std.math.maxInt(usize),
            .step_over => depth,
            .step_out => depth -| 1,
        };
        self.step = null;
        if (how == .run or depth == 0) return;
        const frame = &vm.frames.items[depth - 1];
        self.step = .{
            .granularity = granularity,
            .code = vm_mod.chunkOf(frame),
            .depth = depth,
            .line = if (vm.positionOf(frame)) |at| at.line else 0,
        };
    }

    /// The run is asked to pause: at its next stop, wherever that is.
    pub fn pauseNext(self: *Debugging, vm: *VM) void {
        self.step = null;
        vm.stop_within = std.math.maxInt(usize);
    }

    /// The run is at a stop that has a breakpoint, or that a step or a pause ends at.
    pub fn atStop(self: *Debugging, vm: *VM, code: *const chunk.Chunk, stop: *const Stop) void {
        const reason: Reason = if (stop.breakpoint.load(.monotonic) != 0)
            .breakpoint
        else if (self.step) |step| stepped: {
            if (step.granularity == .line and !stop.entry and step.code == code and
                step.depth == vm.frames.items.len and step.line == stop.line) return;
            break :stepped .step;
        } else .pause;
        self.hit = if (reason == .breakpoint) self.breakpointAt(code.debug.?.table, stop) else null;
        defer self.hit = null;
        self.open(vm, reason);
    }

    /// An error is raised, `err`, or thrown on: nothing is unwound yet, so the whole stack is
    /// there to see.
    pub fn atThrow(self: *Debugging, vm: *VM, err: value.Value) void {
        if (vm.evaluating or vm.frames.items.len == 0) return;
        const frame = &vm.frames.items[vm.frames.items.len - 1];
        const info = if (vm_mod.chunkOf(frame)) |code| code.debug else null;
        const thrown_on = info != null and info.?.rethrowsAt(frame.ip);
        const bits: u64 = @bitCast(err);
        const told = thrown_on and self.stopped_error == bits;
        self.stopped_error = null;
        const wanted = (self.stop_on_raised.load(.acquire) and !thrown_on) or
            (self.stop_on_uncaught.load(.acquire) and !told and uncaught(vm));
        if (wanted or told) self.stopped_error = bits;
        if (wanted) self.open(vm, .raised);
    }

    /// The id of the breakpoint at `stop` of `table`; null where it was taken back just now.
    fn breakpointAt(self: *Debugging, table: *const StopTable, stop: *const Stop) ?u32 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        var files = self.files.valueIterator();
        while (files.next()) |file| {
            if (file.table == table) return (file.at(stop) orelse return null).wanted.id;
        }
        return null;
    }

    fn open(self: *Debugging, vm: *VM, reason: Reason) void {
        const handler = vm.debugger_handler orelse return;
        // One asked for while a built-in ran, which then raised, is this pause
        _ = vm.attention.takePause();
        self.reason = reason;
        defer self.reason = .debugger_call;
        vm.openDebugger(handler);
    }
};

/// Whether no `rescue` is open: what is open only runs its `ensure`, and throws on.
fn uncaught(vm: *const VM) bool {
    for (vm.rescue_frames.items) |rescue| {
        const code = vm_mod.chunkOf(&vm.frames.items[rescue.frame_count - 1]) orelse return false;
        const op: chunk.OpCode = @fromBackingInt(code.code.items[rescue.handler_ip]);
        if (op != .op_ensure_enter) return false;
    }
    return true;
}

/// The stop a breakpoint asked for is at: the first on its line, or at its column or after
/// where one is given, and on the next line that has one where the line has none.
fn stopFor(table: *const StopTable, wanted: Wanted) ?*const Stop {
    var found: ?*const Stop = null;
    for (table.stops.items) |*stop| {
        if (stop.line < wanted.line) continue;
        if (stop.line == wanted.line and stop.column < wanted.column orelse 0) continue;
        if (found == null or stop.offset < found.?.offset) found = stop;
    }
    return found;
}
