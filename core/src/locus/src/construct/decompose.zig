//! A body's parts (KupCAD's `decompose`): each outer shell, with the voids it holds, a body
//! of its own. A void belongs to the innermost outer shell around it (a solid in another's
//! cavity is a part, and so is the one around it with its cavity), as the overlap rules
//! decide it (`overlap.Solids`: by a point strictly inside one of the void's faces, which
//! a vertex is not where a solid touches the void). The mesh engine splits by its mesh's
//! connected components, so a void comes back from it as a part of its own, inside out;
//! here it stays with its solid. Each part holds what its shells use and no more
//! (`topology/extract.zig`), its faces and edges with their geometry, tags and attributes. A sheet's
//! shells are its parts too.

const std = @import("std");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const extract = @import("../topology/extract.zig");
const overlap = @import("../query/overlap.zig");
const Body = body_mod.Body;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// The parts of `body`, in the order of their outer shells in its table; owned by `allocator`, each
/// part too. The empty body has none.
pub fn decompose(allocator: std.mem.Allocator, body: *const Body, options: diagnostics.Options, diag: *Diagnostics) Error![]Body {
    try options.checkCancel();
    var solids = try overlap.Solids.init(allocator, body, options, diag);
    defer solids.deinit(allocator);
    var outers: std.ArrayList(types.ShellIndex) = .empty;
    defer outers.deinit(allocator);
    var shells = traverse.Shells.init(body);
    while (shells.next() catch return corrupt(diag)) |s| {
        const owner = solids.owner[@backingInt(s)];
        // A void around no outer shell is no part of any (the overlap rules' `shell_overlaps`)
        if (owner == overlap.NO_SOLID) return diag.fail(error.NotValid, .{ .code = .shell_overlaps, .entity = .of(.shell, @backingInt(s)), .label = "a void inside no outer shell", .threshold = 1 });
        if (owner == @backingInt(s)) try outers.append(allocator, s);
    }
    // In the order of the shells' table, whatever their list's links
    const ByIndex = struct {
        fn lessThan(_: void, x: types.ShellIndex, y: types.ShellIndex) bool {
            return @backingInt(x) < @backingInt(y);
        }
    };
    std.mem.sort(types.ShellIndex, outers.items, {}, ByIndex.lessThan);

    var parts: std.ArrayList(Body) = .empty;
    errdefer {
        for (parts.items) |*p| p.deinit();
        parts.deinit(allocator);
    }
    // Each part's shells, in the body's order
    const place = try allocator.alloc(u32, body.shells.items.len);
    defer allocator.free(place);
    for (outers.items, 0..) |s, k| place[@backingInt(s)] = @intCast(k);
    const held = try allocator.alloc(std.ArrayList(types.ShellIndex), outers.items.len);
    @memset(held, .empty);
    defer {
        for (held) |*list| list.deinit(allocator);
        allocator.free(held);
    }
    shells = traverse.Shells.init(body);
    while (shells.next() catch return corrupt(diag)) |s| try held[place[solids.owner[@backingInt(s)]]].append(allocator, s);
    var extractor = try extract.Extractor.init(allocator, body);
    defer extractor.deinit();
    for (held) |list| {
        try options.checkCancel();
        try parts.ensureUnusedCapacity(allocator, 1);
        parts.appendAssumeCapacity(extractor.of(list.items) catch |e| return switch (e) {
            error.Corrupt => corrupt(diag),
            error.OutOfMemory, error.TooMany => |err| diagnostics.tooMany(diag, err),
        });
    }
    return parts.toOwnedSlice(allocator);
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
