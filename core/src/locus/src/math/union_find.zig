//! Groups of numbered things joined two by two (union–find): `root[i]` is `i`'s parent, a root
//! its own, and of two groups joined the lesser root stands for both, so a group is named by its
//! least member whatever the order of the joins. A find halves its path (Tarjan's path halving):
//! the roots are those the joins make, in near-constant time a find.

const std = @import("std");

/// Each of `root`'s things alone in its group.
pub fn alone(root: []u32) void {
    for (root, 0..) |*r, i| r.* = @intCast(i);
}

/// The least member of `i`'s group.
pub fn rootOf(root: []u32, i: u32) u32 {
    var r = i;
    while (root[r] != r) {
        root[r] = root[root[r]];
        r = root[r];
    }
    return r;
}

/// Joins the groups of `a` and `b`.
pub fn unite(root: []u32, a: u32, b: u32) void {
    const ra = rootOf(root, a);
    const rb = rootOf(root, b);
    if (ra != rb) root[@max(ra, rb)] = @min(ra, rb);
}

/// Every entry its group's root: what `byRoot` reads, and a pass that joins no more.
pub fn flatten(root: []u32) void {
    for (root, 0..) |*r, i| r.* = rootOf(root, @intCast(i));
}

/// By group, then by number (`flatten`ed).
pub fn byRoot(root: []const u32, x: u32, y: u32) bool {
    if (root[x] != root[y]) return root[x] < root[y];
    return x < y;
}
