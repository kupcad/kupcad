//! The process's hash seed: a random number, drawn once, that every hash of a key a script
//! chooses starts from (a Map's keys in value.zig, the VM's interned strings and symbols).
//! The hashes are public functions that can be run backwards, so without it a script, or a
//! JSON file it reads, could hold thousands of keys made to land on one slot of a table,
//! each insert then passing all the others. No order a script sees depends on a hash (a Map
//! keeps the order its entries were added in), so the seed changes no output.

const std = @import("std");

/// The seed, written once by the VM that wins `state`, read by every hash after: a plain
/// word, since a 64-bit atomic isn't to be had on 32-bit WebAssembly, and a hash reads it
/// only after its VM's `ensure` has seen it written.
var seed: u64 = 0;
var state: std.atomic.Value(State) = .init(.unset);

const State = enum(u8) { unset, drawing, drawn };

/// Draws the seed, if the process has none yet; back only once it is there. Before the
/// first table that hashes with it is filled: a seed drawn later would lose the table its
/// entries. A VM draws it as it starts (VM.init).
pub fn ensure(io: std.Io) void {
    if (state.load(.acquire) == .drawn) return;
    if (state.cmpxchgStrong(.unset, .drawing, .acquire, .acquire) == null) {
        var bytes: [@sizeOf(u64)]u8 = undefined;
        io.random(&bytes);
        // Never 0, which would leave the hashes as they are without a seed
        seed = std.mem.readInt(u64, &bytes, .little) | 1;
        state.store(.drawn, .release);
        return;
    }
    // Another VM, starting at the same moment, is drawing it: a few instructions' wait
    while (state.load(.acquire) != .drawn) std.atomic.spinLoopHint();
}

pub fn get() u64 {
    return seed;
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
