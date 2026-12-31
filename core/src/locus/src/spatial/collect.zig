//! What a search of a tree or a grid found, listed: the visitors that keep every item, or every
//! pair, as it comes. A visitor returns no error, so a list that could not grow stops the search
//! and is told of after it (`done`). The order is the search's; the caller sorts.

const std = @import("std");

/// The items a search visits, onto the end of `out`.
pub const Items = struct {
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u32),
    failed: bool = false,

    pub fn visit(self: *Items, item: u32) bool {
        self.out.append(self.allocator, item) catch {
            self.failed = true;
            return false;
        };
        return true;
    }

    /// The error the search met, after it.
    pub fn done(self: *const Items) error{OutOfMemory}!void {
        if (self.failed) return error.OutOfMemory;
    }
};

/// The pairs a search of two trees, or of one against itself, visits, onto the end of `out`.
pub const Pairs = struct {
    allocator: std.mem.Allocator,
    out: *std.ArrayList([2]u32),
    failed: bool = false,

    pub fn visit(self: *Pairs, x: u32, y: u32) bool {
        self.out.append(self.allocator, .{ x, y }) catch {
            self.failed = true;
            return false;
        };
        return true;
    }

    /// The error the search met, after it.
    pub fn done(self: *const Pairs) error{OutOfMemory}!void {
        if (self.failed) return error.OutOfMemory;
    }
};
