const std = @import("std");
const testing = std.testing;
const hash_seed = @import("hash_seed.zig");
const value = @import("value.zig");

/// SplitMix64's finalizer, as a Map hashed a number before the seed.
fn unseeded(bits: u64) u64 {
    var x = bits;
    x ^= x >> 30;
    x *%= 0xbf58476d1ce4e5b9;
    x ^= x >> 27;
    x *%= 0x94d049bb133111eb;
    x ^= x >> 31;
    return x;
}

/// The bits `unseeded` gives `hash` for: each step run backwards.
fn unseededFrom(hash: u64) u64 {
    var x = hash;
    x ^= (x >> 31) ^ (x >> 62);
    x *%= 0x319642b2d24d8ec3;
    x ^= (x >> 27) ^ (x >> 54);
    x *%= 0x96de1b173f119089;
    x ^= (x >> 30) ^ (x >> 60);
    return x;
}

test "Hash seed: drawn once, and the same from then on" {
    hash_seed.ensure(testing.io);
    const drawn = hash_seed.get();
    try testing.expect(drawn != 0);
    hash_seed.ensure(testing.io);
    try testing.expectEqual(drawn, hash_seed.get());
}

test "Hash seed: numbers made to share a Map's slot without it are spread with it" {
    hash_seed.ensure(testing.io);
    // What a script's JSON file could hold: numbers whose hash, as it was, is 0 in the 32
    // bits a Map keeps of it, so every one of them landed on one slot and each insert
    // passed all the others. Found by running the hash backwards, which anyone can.
    const count = 4096;
    var hashes: std.AutoHashMapUnmanaged(u32, void) = .empty;
    defer hashes.deinit(testing.allocator);
    var made: usize = 0;
    var high: u64 = 1;
    while (made < count) : (high += 1) {
        const bits = unseededFrom(high << 32);
        try testing.expectEqual(high << 32, unseeded(bits));
        const number: f64 = @bitCast(bits);
        if (std.math.isNan(number)) continue; // not a number a script can write
        made += 1;
        try hashes.put(testing.allocator, (value.ValueContext{}).hash(value.Value.initNumber(number)), {});
    }
    // Spread as random numbers are: all but a few of 4,096 in 2^32 are apart
    try testing.expect(hashes.count() > count - 8);
}

test "Hash seed: a text's hash starts from it, and a table by text finds what it holds" {
    hash_seed.ensure(testing.io);
    try testing.expect(hash_seed.hashText("bracket") != std.hash.Wyhash.hash(0, "bracket"));
    var table: hash_seed.TextMap(u32) = .empty;
    defer table.deinit(testing.allocator);
    try table.put(testing.allocator, "bracket", 1);
    try table.put(testing.allocator, "plate", 2);
    try testing.expectEqual(@as(?u32, 2), table.get("plate"));
    try testing.expectEqual(@as(?u32, null), table.get("pin"));
}
