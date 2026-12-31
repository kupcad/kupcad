//! A body by its content, fed to a hasher: every entity and every record of its geometry, its
//! tolerance and its kind. Two bodies made alike feed it alike, and one that differs in any
//! number, index or attribute does not; the tags, which say where an entity came from and nothing of
//! the shape, are left out. A host asks it whether what it shows or exports has changed, without a
//! mesh of it.

const std = @import("std");
const Geometry = @import("../geometry/arena.zig").Geometry;
const types = @import("types.zig");
const Body = @import("body.zig").Body;

pub fn feed(hasher: *std.hash.Wyhash, body: *const Body) void {
    feedValue(hasher, body.kind);
    feedValue(hasher, body.tol);
    feedValue(hasher, body.first_shell);
    inline for (.{ "vertices", "edges", "coedges", "loops", "faces", "shells" }) |name| feedList(hasher, @field(body, name).items);
    inline for (comptime std.meta.fieldNames(Geometry)) |name| feedList(hasher, @field(body.geometry, name).items);
    // Last, and only the vertices that have one: a body of given points is fed as it was before
    // `Vertex.computed_at`
    for (body.vertices.items, 0..) |v, i| {
        if (v.computed_at == 0) continue;
        feedValue(hasher, i);
        feedValue(hasher, v.computed_at);
    }
}

/// The items after their count, so that one list's end is not the next one's start.
fn feedList(hasher: *std.hash.Wyhash, items: anytype) void {
    feedValue(hasher, items.len);
    for (items) |item| feedValue(hasher, item);
}

/// `value` field by field: the bytes of a struct hold padding, which nothing sets.
pub fn feedValue(hasher: *std.hash.Wyhash, value: anytype) void {
    const T = @TypeOf(value);
    if (T == types.Tag) return;
    switch (@typeInfo(T)) {
        .float, .int => hasher.update(std.mem.asBytes(&value)),
        .bool => hasher.update(&.{@intFromBool(value)}),
        .@"enum" => feedValue(hasher, @backingInt(value)),
        .array => for (value) |item| feedValue(hasher, item),
        .optional => {
            feedValue(hasher, value != null);
            if (value) |held| feedValue(hasher, held);
        },
        .@"struct" => inline for (comptime std.meta.fieldNames(T)) |name| {
            // Fed by `feed`, where there is one
            if (T == types.Vertex and comptime std.mem.eql(u8, name, "computed_at")) continue;
            feedValue(hasher, @field(value, name));
        },
        else => @compileError("a body holds no " ++ @typeName(T)),
    }
}
