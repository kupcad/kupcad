//! The places a debug run can stop at. Its code has an op_stop before each statement and at
//! each turn of a loop, whose operand is the place's index in its file's `StopTable`. Code
//! compiled for any other run has neither.

const std = @import("std");
const LineIndex = @import("../core/line_index.zig").LineIndex;

/// A place in a file, 1-based, its column in UTF-16 units: a debugger's client counts so.
pub const Place = struct { line: u32, column: u32 };

/// A place a debug run can stop at: where a statement starts.
pub const Stop = struct {
    offset: u32,
    /// As a Place's.
    line: u32,
    column: u32,
    /// The first of its function: reached in a frame just entered.
    entry: bool,
    /// Whether a breakpoint is set here. Written from another thread while the run goes on,
    /// the one thing in the table that changes once its file is compiled.
    breakpoint: std.atomic.Value(u8) = .init(0),
};

/// The stops of one file, shared by the chunks compiled from it and the debugger that sets
/// its breakpoints; each holds a reference, taken and given back on the VM's thread, or once
/// the run is over.
pub const StopTable = struct {
    allocator: std.mem.Allocator,
    stops: std.ArrayList(Stop) = .empty,
    /// The file's text as it was compiled, owned, for the places of what is between two stops.
    lines: LineIndex,
    references: usize = 1,

    pub fn create(allocator: std.mem.Allocator, source: []const u8) error{OutOfMemory}!*StopTable {
        const text = try allocator.dupe(u8, source);
        errdefer allocator.free(text);
        const lines: LineIndex = try .init(allocator, text);
        errdefer lines.deinit(allocator);
        const self = try allocator.create(StopTable);
        self.* = .{ .allocator = allocator, .lines = lines };
        return self;
    }

    /// A stop at `offset`, `entry` when its function's first; its index.
    pub fn add(self: *StopTable, offset: u32, entry: bool) error{OutOfMemory}!u32 {
        const at = self.placeOf(offset);
        try self.stops.append(self.allocator, .{ .offset = offset, .line = at.line, .column = at.column, .entry = entry });
        return @intCast(self.stops.items.len - 1);
    }

    /// The line and column of `offset`, as a stop's are counted.
    pub fn placeOf(self: *const StopTable, offset: u32) Place {
        return .{ .line = self.lines.getLine(offset) + 1, .column = self.lines.getUtf16Column(offset) + 1 };
    }

    pub fn retain(self: *StopTable) *StopTable {
        self.references += 1;
        return self;
    }

    pub fn release(self: *StopTable) void {
        self.references -= 1;
        if (self.references > 0) return;
        self.stops.deinit(self.allocator);
        self.lines.deinit(self.allocator);
        self.allocator.free(self.lines.source);
        self.allocator.destroy(self);
    }
};

/// What a chunk of a debug run keeps for the debugger.
pub const DebugInfo = struct {
    table: *StopTable,
    /// The names of the outer variables its closure captures, by upvalue.
    captured_names: std.ArrayList([]const u8) = .empty,
    /// Where the throws the compiler wrote end, in order: an error no `rescue` of a `begin`
    /// takes, thrown on, and one thrown on after an `ensure`. They raise nothing new.
    rethrows: std.ArrayList(u32) = .empty,
    /// Whether the chunk has a stop yet, while it is compiled.
    entered: bool = false,

    pub fn create(allocator: std.mem.Allocator, table: *StopTable) error{OutOfMemory}!*DebugInfo {
        const self = try allocator.create(DebugInfo);
        self.* = .{ .table = table.retain() };
        return self;
    }

    pub fn destroy(self: *DebugInfo, allocator: std.mem.Allocator) void {
        self.table.release();
        for (self.captured_names.items) |name| allocator.free(name);
        self.captured_names.deinit(allocator);
        self.rethrows.deinit(allocator);
        allocator.destroy(self);
    }

    /// Whether the instruction that ends at `ip` is a throw the compiler wrote.
    pub fn rethrowsAt(self: *const DebugInfo, ip: usize) bool {
        return std.mem.findScalar(u32, self.rethrows.items, @intCast(ip)) != null;
    }
};
