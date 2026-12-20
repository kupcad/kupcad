//! The `prefer-import` lint rule (`PreferImportRule`): a script's own statement reading a file
//! whose name is written out (`scan = import_stl("scan.stl")`), which an import says better.

const std = @import("std");
const ast = @import("../../../core/ast.zig");
const import_kind = @import("../../../core/import_kind.zig");
const linter = @import("../linter.zig");
const LintRule = @import("rule.zig").LintRule;

/// The longest file name the message turns into a variable's name.
const MAX_NAME = 40;

/// Flags `import_stl("scan.stl")` (any of the built-ins an import stands for) at the top of a
/// script, with a string literal for its path and only the keywords `with { }` takes, written
/// out: `import scan from "./scan.stl"` reads the same file, but declared where the tools see
/// it before the script runs, with its path from the file, so a package's files work too. A
/// call whose path or need is decided as the script runs (a computed path, one inside a method,
/// a block or a branch, `tolerance:` or `paths:`) is what the built-ins are for, and is left
/// alone. No fix: the call's path is from the project's folder and the import's from the file,
/// which the linter can't tell apart.
pub const PreferImportRule = struct {
    pub const id = "prefer-import";
    pub const description = "a file with a fixed name read by a call at the top of the script, where an import declares it";

    pub fn rule(self: *@This()) LintRule {
        return .{
            .id = id,
            .ptr = self,
            .vtable = &.{
                .checkNode = checkNode,
            },
        };
    }

    fn checkNode(ptr: *anyopaque, engine: *linter.Linter, tree: *const ast.Tree, node_idx: ast.NodeIndex) !void {
        _ = ptr;
        if (engine.body_depth > 0) return;
        const node = tree.getNode(node_idx) orelse return;
        if (node.tag != .method_call) return;
        const call = tree.methodCall(node);
        if (call.receiver != .none or call.block != .none) return;
        const name = tree.getString(call.method_name);
        const kind = import_kind.Kind.fromImporter(name) orelse return;

        var path: ?[]const u8 = null;
        var options = false;
        for (tree.getNamedArgs(call.args)) |arg| {
            if (arg.modifier != null) return;
            if (arg.name == .none) {
                // One positional argument, the path, written out
                if (path != null) return;
                const value = tree.getNode(arg.value) orelse return;
                if (value.tag != .string) return;
                path = tree.nodeString(value);
                continue;
            }
            const option = std.meta.stringToEnum(import_kind.Option, tree.getString(arg.name)) orelse return;
            if (!option.allows(kind) or !import_kind.isOptionLiteral(tree, option, arg.value)) return;
            options = true;
        }
        const file = path orelse return;
        if (file.len == 0) return;

        var buffer: [MAX_NAME]u8 = undefined;
        const variable = nameFor(file, &buffer);
        const loc = engine.getLoc(node.main_token);
        try engine.report(id, loc, "{s}(\"{s}\") reads a file named in the script: an import declares it, as `import {s} from \"./{s}\"{s}`, so the tools know of it before the script runs (an import's path is from this file, the call's from the project's folder)", .{ name, file, variable, file, if (options) " with { ... }" else "" });
    }

    /// A name for the file's value in the message: its file name without the extension, as
    /// a variable (`Scan Part.stl` is `scan_part`), or `part` when that makes none.
    fn nameFor(path: []const u8, buffer: *[MAX_NAME]u8) []const u8 {
        const base = std.fs.path.basename(path);
        const stem = base[0 .. std.mem.indexOfScalar(u8, base, '.') orelse base.len];
        if (stem.len == 0 or stem.len > MAX_NAME or !std.ascii.isAlphabetic(stem[0])) return "part";
        for (stem, 0..) |c, i| buffer[i] = if (std.ascii.isAlphanumeric(c)) std.ascii.toLower(c) else '_';
        return buffer[0..stem.len];
    }
};
