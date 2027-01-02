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

/// What a chunk of a debug run keeps for the debugger. The functions written in it hold it
/// too, and may outlive the chunk: each holds a reference, as of a StopTable.
pub const DebugInfo = struct {
    allocator: std.mem.Allocator,
    references: usize = 1,
    table: *StopTable,
    /// The function's variables by slot, a hidden one's slot an empty name.
    variables: std.ArrayList(Variable) = .empty,
    /// The function this one is written in, and where in its code; null for a file's own.
    around: ?struct { info: *DebugInfo, at: u32 } = null,
    /// Whether it is a `def`, whose `self` is its receiver.
    is_method: bool = false,
    /// The classes and modules it is written in ("Fasteners::Nut"), owned; empty outside any.
    namespace: []const u8 = "",
    /// The class, module and `class << x` bodies in its code, each after the one it is in.
    bodies: std.ArrayList(Body) = .empty,
    /// The names of the outer variables its closure captures, by upvalue.
    captured_names: std.ArrayList([]const u8) = .empty,
    /// Where the throws the compiler wrote end, in order: an error no `rescue` of a `begin`
    /// takes, thrown on, and one thrown on after an `ensure`. They raise nothing new.
    rethrows: std.ArrayList(u32) = .empty,
    /// Whether the chunk has a stop yet, while it is compiled.
    entered: bool = false,

    /// A variable, in reach of the code from the offset `from` on, where it is first assigned,
    /// to the end of the body (its index in `bodies`) that assigns it, or of the function.
    pub const Variable = struct { name: []const u8, from: u32, body: ?u32 };

    /// The code from `from` to `to` is a body's: what its names are looked up in, and the
    /// hidden slot that holds its `self`.
    pub const Body = struct {
        from: u32,
        to: u32 = std.math.maxInt(u32),
        namespace: []const u8,
        self_slot: u16,
    };

    pub fn create(allocator: std.mem.Allocator, table: *StopTable) error{OutOfMemory}!*DebugInfo {
        const self = try allocator.create(DebugInfo);
        self.* = .{ .allocator = allocator, .table = table.retain() };
        return self;
    }

    pub fn retain(self: *DebugInfo) *DebugInfo {
        self.references += 1;
        return self;
    }

    pub fn release(self: *DebugInfo) void {
        self.references -= 1;
        if (self.references > 0) return;
        const allocator = self.allocator;
        if (self.around) |around| around.info.release();
        self.table.release();
        for (self.variables.items) |variable| allocator.free(variable.name);
        self.variables.deinit(allocator);
        allocator.free(self.namespace);
        for (self.bodies.items) |body| allocator.free(body.namespace);
        self.bodies.deinit(allocator);
        for (self.captured_names.items) |name| allocator.free(name);
        self.captured_names.deinit(allocator);
        self.rethrows.deinit(allocator);
        allocator.destroy(self);
    }

    /// Whether the code that ends at `ip` can name what is in `slot`: assigned further on, a
    /// variable is none yet, and its name what it is outside the function; a class body's own
    /// hides one of its name around it, whose slot is an earlier one.
    pub fn declares(self: *const DebugInfo, slot: usize, ip: usize) bool {
        if (!self.reaches(slot, ip)) return false;
        if (self.bodyAt(ip) == null) return true;
        for (self.variables.items[slot + 1 ..], slot + 1..) |later, i| {
            if (std.mem.eql(u8, later.name, self.variables.items[slot].name) and self.reaches(i, ip)) return false;
        }
        return true;
    }

    fn reaches(self: *const DebugInfo, slot: usize, ip: usize) bool {
        if (slot >= self.variables.items.len) return false;
        const variable = self.variables.items[slot];
        return variable.from <= ip and (variable.body == null or ip <= self.bodies.items[variable.body.?].to);
    }

    /// Whether `name`, in the code that ends at `ip`, is a variable outside the innermost body
    /// that code is in, whichever function's the body is.
    pub fn isPastBody(self: *const DebugInfo, name: []const u8, ip: usize) bool {
        var info = self;
        var at = ip;
        var in_def = false;
        var past = false;
        while (true) {
            const body = info.bodyIndexAt(at);
            for (info.variables.items, 0..) |variable, slot| {
                if (!std.mem.eql(u8, variable.name, name) or !info.declares(slot, at)) continue;
                if (variable.body == null) return past or body != null;
                if (!in_def) return past or variable.body != body;
            }
            past = past or body != null;
            in_def = in_def or info.is_method;
            const around = info.around orelse return false;
            info = around.info;
            at = around.at;
        }
    }

    /// The innermost body the code that ends at `ip` is in.
    pub fn bodyAt(self: *const DebugInfo, ip: usize) ?*const Body {
        return &self.bodies.items[self.bodyIndexAt(ip) orelse return null];
    }

    fn bodyIndexAt(self: *const DebugInfo, ip: usize) ?u32 {
        var i = self.bodies.items.len;
        while (i > 0) {
            i -= 1;
            const body = &self.bodies.items[i];
            if (body.from <= ip and ip <= body.to) return @intCast(i);
        }
        return null;
    }

    /// The classes and modules the code that ends at `ip` is written in.
    pub fn namespaceAt(self: *const DebugInfo, ip: usize) []const u8 {
        return if (self.bodyAt(ip)) |body| body.namespace else self.namespace;
    }

    /// The variables of the functions around, innermost first: what the code could have named,
    /// whether it captured it or not. Not a class body's own past a def, which doesn't see them.
    pub fn outerVariables(self: *const DebugInfo) OuterVariables {
        return .{ .around = self };
    }

    pub const OuterVariables = struct {
        around: *const DebugInfo,
        slot: usize = 0,
        in_def: bool = false,

        pub fn next(self: *OuterVariables) ?[]const u8 {
            while (self.around.around) |outer| {
                const in_def = self.in_def or self.around.is_method;
                while (self.slot < outer.info.variables.items.len) {
                    defer self.slot += 1;
                    const variable = outer.info.variables.items[self.slot];
                    if (variable.name.len == 0 or (in_def and variable.body != null)) continue;
                    if (outer.info.declares(self.slot, outer.at)) return variable.name;
                }
                self.* = .{ .around = outer.info, .in_def = in_def };
            }
            return null;
        }
    };

    /// Whether `name` is a variable of a function around.
    pub fn isOuter(self: *const DebugInfo, name: []const u8) bool {
        var outer = self.outerVariables();
        while (outer.next()) |known| if (std.mem.eql(u8, known, name)) return true;
        return false;
    }

    /// Whether the instruction that ends at `ip` is a throw the compiler wrote.
    pub fn rethrowsAt(self: *const DebugInfo, ip: usize) bool {
        return std.mem.findScalar(u32, self.rethrows.items, @intCast(ip)) != null;
    }
};
