//! `EarlierNames`: the names set before a source begins, for one typed into a run that has
//! some already: a line of a session, an expression at a debugger's pause. The parser, the
//! resolver and the compiler read a name set further up their own source by it having been
//! (`x -1` subtracts from a variable and calls a function); these they take as set so.
//! Empty for a file.

const std = @import("std");

pub const EarlierNames = struct {
    pub const Kind = enum {
        /// Assigned: read, and written by a block.
        variable,
        /// A `def`'s, or imported, when a source can't tell what it is: called, or read when
        /// it holds no function.
        function,
    };

    pub const none: EarlierNames = .{};

    /// Borrowed names.
    kinds: std.StringHashMapUnmanaged(Kind) = .empty,

    pub fn deinit(self: *EarlierNames, allocator: std.mem.Allocator) void {
        self.kinds.deinit(allocator);
    }

    pub fn put(self: *EarlierNames, allocator: std.mem.Allocator, name: []const u8, kind: Kind) error{OutOfMemory}!void {
        try self.kinds.put(allocator, name, kind);
    }

    pub fn contains(self: *const EarlierNames, name: []const u8) bool {
        return self.kinds.contains(name);
    }

    pub fn isVariable(self: *const EarlierNames, name: []const u8) bool {
        return self.kinds.get(name) == .variable;
    }
};
