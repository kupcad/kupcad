//! A body's content (`content.feed`): alike for bodies made alike, different for each number,
//! index and attribute that differs, the tags no part of it.

const std = @import("std");
const testing = std.testing;
const mat = @import("../math/mat.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const primitives = @import("../construct/primitives.zig");
const transform = @import("../construct/transform.zig");
const Body = @import("body.zig").Body;
const content = @import("content.zig");

const tol = Tolerance.fromZone(1e-5);

fn hashOf(body: *const Body) u64 {
    var hasher = std.hash.Wyhash.init(0);
    content.feed(&hasher, body);
    return hasher.final();
}

test "content: a body made again or cloned hashes alike, one moved, resized, coloured or at another tolerance does not" {
    var diag = diagnostics.Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var body = try primitives.cone(testing.allocator, tol, 2, 1, 3, false, &diag);
    defer body.deinit();
    var again = try primitives.cone(testing.allocator, tol, 2, 1, 3, false, &diag);
    defer again.deinit();
    const want = hashOf(&body);
    try testing.expectEqual(want, hashOf(&again));
    var copy = try body.clone(testing.allocator);
    defer copy.deinit();
    try testing.expectEqual(want, hashOf(&copy));
    // A name is not the shape
    copy.faces.items[0].tag = try copy.tags.named(testing.allocator, 1, 1);
    try testing.expectEqual(want, hashOf(&copy));
    copy.faces.items[0].attribute = 1;
    try testing.expect(want != hashOf(&copy));
    var wider = try primitives.cone(testing.allocator, tol, 2, std.math.nextAfter(f64, 1, 2), 3, false, &diag);
    defer wider.deinit();
    try testing.expect(want != hashOf(&wider));
    var moved = try transform.transform(testing.allocator, &body, &mat.Affine.translate(.{ 0, 0, 1 }), .{}, &diag);
    defer moved.deinit();
    try testing.expect(want != hashOf(&moved));
    again.tol = Tolerance.fromZone(2e-5);
    try testing.expect(want != hashOf(&again));
}
