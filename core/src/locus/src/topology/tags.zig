//! Naming (docs/architecture.md §8): every face, edge and vertex carries a `Tag` into this
//! table, a row saying which operation made it from what. A split copies the tag, a merge
//! takes the union (a new row naming both), so a host's "the same face" survives a
//! rebuild. An operation also logs its changes (entities added, removed, split from what)
//! for a host mapping selections across a rebuild: the "bulletin board" (S p.262). Tags
//! are stable; indices are not (`Body.compact` renumbers).

const std = @import("std");
const types = @import("types.zig");
const Tag = types.Tag;

pub const Error = error{ OutOfMemory, TooMany };

/// What made an entity: the operation's number (the host's, opaque to Locus) and the
/// source: a host-given name, a parent tag (a split), or two parents (a merge).
pub const Row = struct {
    op: u32,
    source: Source,

    pub const Source = union(enum) {
        /// Given by the host when the entity was built: its own identifier.
        named: u32,
        /// Split from the entity with this tag.
        split: Tag,
        /// Merged from these two.
        merged: [2]Tag,
        /// Made from the entities with these two tags (a boolean's section edge from two
        /// faces).
        pair: [2]Tag,
    };

    /// Whether the row's parents are tags made before `own`, its own tag: rows are added in
    /// order, so a parent always comes first, which keeps every walk up the table
    /// (`descendsFrom`, `nameOf`) finite and in range. A split's and a merge's parents are
    /// tagged, as `split` and `merged` make them; a pair's may be untagged, as `pair` takes
    /// them. The one rule for every row, made here (`Table.add`) or read from a file
    /// (`body_json.load`, audit G2, 2026-12-06).
    pub fn parentsBefore(self: Row, own: Tag) bool {
        const before = struct {
            fn tagged(parent: Tag, tag: Tag) bool {
                return parent != .untagged and @backingInt(parent) < @backingInt(tag);
            }
        };
        return switch (self.source) {
            .named => true,
            .split => |parent| before.tagged(parent, own),
            .merged => |parents| before.tagged(parents[0], own) and before.tagged(parents[1], own),
            .pair => |parents| @backingInt(parents[0]) < @backingInt(own) and @backingInt(parents[1]) < @backingInt(own),
        };
    }
};

pub const Table = struct {
    rows: std.ArrayList(Row) = .empty,

    pub const empty: Table = .{};

    pub fn deinit(self: *Table, allocator: std.mem.Allocator) void {
        self.rows.deinit(allocator);
        self.* = undefined;
    }

    pub fn clone(self: *const Table, allocator: std.mem.Allocator) Error!Table {
        var out: Table = .empty;
        errdefer out.deinit(allocator);
        try out.rows.appendSlice(allocator, self.rows.items);
        return out;
    }

    /// A new tag with `row`, whose parents come before it (`Row.parentsBefore`). Tag 0 is
    /// reserved for "untagged".
    pub fn add(self: *Table, allocator: std.mem.Allocator, entry: Row) Error!Tag {
        if (self.rows.items.len + 1 >= std.math.maxInt(u32)) return error.TooMany;
        std.debug.assert(entry.parentsBefore(Tag.of(self.rows.items.len + 1)));
        try self.rows.append(allocator, entry);
        return Tag.of(self.rows.items.len);
    }

    /// Adds a copy of `other`'s rows after this table's and returns how far their tags moved:
    /// tag `t` of `other` is `t` and that here (`moved`), an untagged one untagged.
    pub fn append(self: *Table, allocator: std.mem.Allocator, other: *const Table) Error!u32 {
        const by: u32 = @intCast(self.rows.items.len);
        if (self.rows.items.len + other.rows.items.len >= std.math.maxInt(u32)) return error.TooMany;
        try self.rows.appendSlice(allocator, other.rows.items);
        for (self.rows.items[by..]) |*r| switch (r.source) {
            .named => {},
            .split => |*parent| parent.* = moved(parent.*, by),
            .merged, .pair => |*parents| for (parents) |*parent| {
                parent.* = moved(parent.*, by);
            },
        };
        return by;
    }

    pub fn moved(tag: Tag, by: u32) Tag {
        return if (tag == .untagged) .untagged else .of(@backingInt(tag) + by);
    }

    /// The tag a host names: `op` and its own `name`.
    pub fn named(self: *Table, allocator: std.mem.Allocator, op: u32, name: u32) Error!Tag {
        return self.add(allocator, .{ .op = op, .source = .{ .named = name } });
    }

    /// The tag of a piece split from `parent` by `op`: an untagged parent gives an
    /// untagged piece.
    pub fn split(self: *Table, allocator: std.mem.Allocator, op: u32, parent: Tag) Error!Tag {
        if (parent == .untagged) return .untagged;
        return self.add(allocator, .{ .op = op, .source = .{ .split = parent } });
    }

    /// The tag of the entity `op` merged from `a` and `b`: the one that is tagged when
    /// only one is, a new row naming both when both are.
    pub fn merged(self: *Table, allocator: std.mem.Allocator, op: u32, a: Tag, b: Tag) Error!Tag {
        if (a == .untagged) return b;
        if (b == .untagged) return a;
        if (a == b) return a;
        return self.add(allocator, .{ .op = op, .source = .{ .merged = .{ a, b } } });
    }

    /// The tag of an entity `op` made from the pair `a`, `b`.
    pub fn pair(self: *Table, allocator: std.mem.Allocator, op: u32, a: Tag, b: Tag) Error!Tag {
        return self.add(allocator, .{ .op = op, .source = .{ .pair = .{ a, b } } });
    }

    pub fn row(self: *const Table, tag: Tag) ?Row {
        if (tag == .untagged) return null;
        return self.rows.items[@backingInt(tag) - 1];
    }

    /// Whether `tag` descends from `ancestor` (or is it): follows splits and merges. Each row
    /// between the two is visited once, from `tag` down: a row's parents come before it
    /// (`Row.parentsBefore`), so nothing before `ancestor` reaches it, and a row is marked
    /// when a row marked after it names it. Following both parents of every merge and pair
    /// again for each path took time exponential in the table: a valid table whose merges
    /// reuse earlier rows, which a 64 KB file can hold, could hang a host (found fixing the
    /// audit of 2026-12-06's G2).
    pub fn descendsFrom(self: *const Table, allocator: std.mem.Allocator, tag: Tag, ancestor: Tag) error{OutOfMemory}!bool {
        if (tag == .untagged or ancestor == .untagged) return false;
        if (tag == ancestor) return true;
        const top = @backingInt(tag);
        const root = @backingInt(ancestor);
        if (root > top) return false;
        var marked = try std.DynamicBitSetUnmanaged.initEmpty(allocator, top - root + 1);
        defer marked.deinit(allocator);
        marked.set(top - root);
        var i = top;
        while (i > root) : (i -= 1) {
            if (!marked.isSet(i - root)) continue;
            const parents: [2]Tag = switch (self.rows.items[i - 1].source) {
                .named => continue,
                .split => |parent| .{ parent, .untagged },
                .merged, .pair => |both| both,
            };
            for (parents) |p| {
                if (p == .untagged or @backingInt(p) < root) continue;
                if (p == ancestor) return true;
                marked.set(@backingInt(p) - root);
            }
        }
        return false;
    }

    /// The host's name at the root of `tag`, if it has one.
    pub fn nameOf(self: *const Table, tag: Tag) ?u32 {
        const r = self.row(tag) orelse return null;
        return switch (r.source) {
            .named => |n| n,
            .split => |parent| self.nameOf(parent),
            .merged, .pair => null,
        };
    }
};

/// One entry of an operation's change log.
pub const Change = struct {
    kind: types.EntityKind,
    what: What,
    /// The entity's tag after the operation (the removed one's before).
    tag: Tag,

    pub const What = enum(u8) { added, removed, split, merged };
};

/// What an operation did to the named entities, for a host mapping selections across a
/// rebuild.
pub const ChangeLog = struct {
    changes: std.ArrayList(Change) = .empty,

    pub const empty: ChangeLog = .{};

    pub fn deinit(self: *ChangeLog, allocator: std.mem.Allocator) void {
        self.changes.deinit(allocator);
        self.* = undefined;
    }

    pub fn record(self: *ChangeLog, allocator: std.mem.Allocator, change: Change) Error!void {
        if (change.tag == .untagged) return; // nothing a host could have named
        try self.changes.append(allocator, change);
    }
};
