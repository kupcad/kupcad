//! The process's hash seed: a random number, drawn once, that every hash of a key a script
//! chooses starts from (a Map's keys in value.zig, the VM's interned strings and symbols).
//! The hashes are public functions that can be run backwards, so without it a script, or a
//! JSON file it reads, could hold thousands of keys made to land on one slot of a table,
//! each insert then passing all the others. No order a script sees depends on a hash (a Map
//! keeps the order its entries were added in), so the seed changes no output.

const std = @import("std");

/// No seed drawn yet: the hashes are as they were without one.
const UNSET: u64 = 0;

var seed: std.atomic.Value(u64) = .init(UNSET);

/// Draws the seed, if the process has none yet. Before the first table that hashes with it
/// is filled: a seed drawn later would lose the table its entries. A VM draws it as it
/// starts (VM.init).
pub fn ensure(io: std.Io) void {
    if (seed.load(.acquire) != UNSET) return;
    var bytes: [@sizeOf(u64)]u8 = undefined;
    io.random(&bytes);
    // Never UNSET; and the first to draw wins, where two VMs start at once
    _ = seed.cmpxchgStrong(UNSET, std.mem.readInt(u64, &bytes, .little) | 1, .release, .acquire);
}

pub fn get() u64 {
    return seed.load(.monotonic);
}

/// The hash of `chars` as a table of texts keyed by the seed takes it.
pub fn hashText(chars: []const u8) u64 {
    return std.hash.Wyhash.hash(get(), chars);
}

/// A hash table's context for texts, hashed with the seed.
pub const TextContext = struct {
    pub fn hash(_: TextContext, chars: []const u8) u64 {
        return hashText(chars);
    }

    pub fn eql(_: TextContext, a: []const u8, b: []const u8) bool {
        return std.mem.eql(u8, a, b);
    }
};

/// Values by text, hashed with the seed: the texts are a script's to choose.
pub fn TextMap(comptime V: type) type {
    return std.HashMapUnmanaged([]const u8, V, TextContext, std.hash_map.default_max_load_percentage);
}
