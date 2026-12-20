//! What an `import` reads: a KupCAD module, or a file a built-in reads as a value (an STL,
//! OBJ, 3MF or STEP mesh, a drawing, JSON data, a font). The `type` its `with { }` gives says which (`import machine from
//! "./machine.dat" with { type: "json" }`); without one, the path's extension does (in any
//! case: `.STL` too), and any other path is a module. The compiler, the parser's checks, the
//! workspace and the watcher all ask here, so they agree on what an import is.
//!
//! `with { }` may also give the reading built-in a keyword of its own, as a literal: `repair`
//! for a mesh (`with { repair: false }`, as `import_stl(path, repair: false)`), `layers` for a
//! DXF drawing. What depends on the run (a tolerance from the script's settings) or changes what
//! the import binds (`paths: true`) stays the built-in's.

const std = @import("std");
const ast = @import("ast.zig");

/// The extensions that make an import a file's, without a `type`.
const EXTENSIONS = [_]struct { extension: []const u8, kind: Kind }{
    .{ .extension = ".stl", .kind = .stl },
    .{ .extension = ".obj", .kind = .obj },
    .{ .extension = ".3mf", .kind = .@"3mf" },
    .{ .extension = ".step", .kind = .step },
    .{ .extension = ".stp", .kind = .step },
    .{ .extension = ".json", .kind = .json },
    .{ .extension = ".dxf", .kind = .dxf },
    .{ .extension = ".svg", .kind = .svg },
    .{ .extension = ".ttf", .kind = .font },
    .{ .extension = ".otf", .kind = .font },
};
/// The key that says what a file is.
const TYPE_KEY = "type";

/// The keywords `with { }` passes to the built-in that reads the file, and the kinds each is
/// for: a literal Boolean or one or more literal Strings.
pub const Option = enum {
    repair,
    layers,

    pub fn kinds(self: Option) []const Kind {
        return switch (self) {
            .repair => &.{ .stl, .obj, .@"3mf" },
            .layers => &.{.dxf},
        };
    }

    /// Which files it is for, in an error: "meshes (stl, obj, 3mf)".
    pub fn forWhat(self: Option) []const u8 {
        return switch (self) {
            .repair => "meshes (stl, obj, 3mf)",
            .layers => "DXF drawings",
        };
    }

    /// An example of its value, in an error.
    pub fn example(self: Option) []const u8 {
        return switch (self) {
            .repair => "`repair: false`",
            .layers => "`layers: \"cut\"` or `layers: [\"cut\", \"engrave\"]`",
        };
    }

    pub fn allows(self: Option, kind: Kind) bool {
        return std.mem.indexOfScalar(Kind, self.kinds(), kind) != null;
    }
};

/// Every key `with { }` takes, for an error that lists them.
pub const KEY_NAMES = "`type`, `repair` or `layers`";

/// Every type name, for an error that lists them: `"kup", "stl", "obj" or "json"`.
pub const TYPE_NAMES = blk: {
    const kinds = std.enums.values(Kind);
    var text: []const u8 = "";
    for (kinds, 0..) |kind, i| {
        const separator = if (i == 0) "" else if (i + 1 == kinds.len) " or " else ", ";
        text = text ++ separator ++ "\"" ++ kind.typeName() ++ "\"";
    }
    break :blk text;
};

pub const Kind = enum {
    module,
    stl,
    obj,
    @"3mf",
    step,
    json,
    font,
    dxf,
    svg,

    /// The built-in that reads a file of this kind, or null for a module, which the VM
    /// imports itself.
    pub fn importer(self: Kind) ?[]const u8 {
        return switch (self) {
            .module => null,
            .stl => "import_stl",
            .obj => "import_obj",
            .@"3mf" => "import_3mf",
            .step => "import_step",
            .json => "import_json",
            .font => "import_font",
            .dxf => "import_dxf",
            .svg => "import_svg",
        };
    }

    /// The extension of a file of this kind, without the dot, for an example in an error:
    /// "ttf" for a font, whose type name isn't one. A module's is "kup".
    pub fn extension(self: Kind) []const u8 {
        for (EXTENSIONS) |entry| {
            if (entry.kind == self) return entry.extension[1..];
        }
        return self.typeName();
    }

    /// What `with { type: ... }` calls it.
    pub fn typeName(self: Kind) []const u8 {
        return switch (self) {
            .module => "kup",
            .stl => "stl",
            .obj => "obj",
            .@"3mf" => "3mf",
            .step => "step",
            .json => "json",
            .font => "font",
            .dxf => "dxf",
            .svg => "svg",
        };
    }

    /// Braces name what it has (`import { a, b } from`): a module's exports, the keys of a
    /// JSON file's object. A mesh or a font has nothing to name.
    pub fn hasKeys(self: Kind) bool {
        return switch (self) {
            .module, .json => true,
            .stl, .obj, .@"3mf", .step, .font, .dxf, .svg => false,
        };
    }

    /// The kind whose built-in is `name` (`import_stl` is .stl), or null for any other name.
    pub fn fromImporter(name: []const u8) ?Kind {
        for (std.enums.values(Kind)) |kind| {
            const importer_name = kind.importer() orelse continue;
            if (std.mem.eql(u8, importer_name, name)) return kind;
        }
        return null;
    }

    pub fn fromTypeName(name: []const u8) ?Kind {
        for (std.enums.values(Kind)) |kind| {
            if (std.mem.eql(u8, kind.typeName(), name)) return kind;
        }
        return null;
    }
};

/// What the extension of `path` makes it.
pub fn ofPath(path: []const u8) Kind {
    for (EXTENSIONS) |entry| {
        if (std.ascii.endsWithIgnoreCase(path, entry.extension)) return entry.kind;
    }
    return .module;
}

/// What an import's (or a re-export's) `with { }` says, read from `attributes` (the hash
/// literal, or .none without one).
pub const Attributes = union(enum) {
    given: Given,
    /// What is wrong with them, and the node it is about, for the parser to report.
    invalid: Invalid,

    pub const Given = struct {
        /// The `type`, or null for the path's extension to decide.
        kind: ?Kind = null,
        /// Each option's value node (a literal), or .none when it isn't given.
        options: std.EnumArray(Option, ast.NodeIndex) = .initFill(.none),
    };

    pub const Invalid = struct {
        node: ast.NodeIndex,
        problem: Problem,
        /// The key or type name it is about (in the tree's strings); empty when it has none.
        name: []const u8 = "",
    };

    pub const Problem = enum {
        /// A key `with { }` doesn't take.
        unknown_key,
        /// A key given twice.
        key_twice,
        /// A `type` that isn't a string or a symbol literal.
        not_a_name,
        /// A string or symbol that names no Kind.
        unknown_type,
        /// An option's value that isn't the literal it takes.
        bad_value,
        /// An option the file's kind doesn't take (`repair` on a DXF).
        not_for_kind,
    };
};

/// Reads `attributes` as written; whether an option suits the file's kind is `check`'s.
pub fn readAttributes(tree: *const ast.Tree, attributes: ast.NodeIndex) Attributes {
    var given: Attributes.Given = .{};
    const node = tree.getNode(attributes) orelse return .{ .given = given };
    if (node.tag != .hash_literal) return .{ .given = given };
    var seen_type = false;
    for (tree.getHashEntries(tree.nodeSpan(node))) |entry| {
        const key = literalName(tree, entry.key) orelse return .{ .invalid = .{ .node = entry.key, .problem = .unknown_key } };
        if (std.mem.eql(u8, key, TYPE_KEY)) {
            if (seen_type) return .{ .invalid = .{ .node = entry.key, .problem = .key_twice, .name = key } };
            seen_type = true;
            const name = literalName(tree, entry.value) orelse return .{ .invalid = .{ .node = entry.value, .problem = .not_a_name } };
            given.kind = Kind.fromTypeName(name) orelse return .{ .invalid = .{ .node = entry.value, .problem = .unknown_type, .name = name } };
            continue;
        }
        const option = std.meta.stringToEnum(Option, key) orelse return .{ .invalid = .{ .node = entry.key, .problem = .unknown_key, .name = key } };
        if (given.options.get(option) != .none) return .{ .invalid = .{ .node = entry.key, .problem = .key_twice, .name = key } };
        if (!isOptionLiteral(tree, option, entry.value)) return .{ .invalid = .{ .node = entry.value, .problem = .bad_value, .name = key } };
        given.options.set(option, entry.value);
    }
    return .{ .given = given };
}

/// What is wrong with `attributes` for a file of `kind`, its options included, or null.
pub fn check(tree: *const ast.Tree, attributes: ast.NodeIndex, kind: Kind) ?Attributes.Invalid {
    const given = switch (readAttributes(tree, attributes)) {
        .invalid => |bad| return bad,
        .given => |given| given,
    };
    for (std.enums.values(Option)) |option| {
        const value = given.options.get(option);
        if (value != .none and !option.allows(kind)) {
            return .{ .node = value, .problem = .not_for_kind, .name = @tagName(option) };
        }
    }
    return null;
}

/// The options `attributes` gives (each a literal's node, or .none), in a tree the parser
/// accepted: the compiler passes them on as keywords.
pub fn optionsOf(tree: *const ast.Tree, attributes: ast.NodeIndex) std.EnumArray(Option, ast.NodeIndex) {
    return switch (readAttributes(tree, attributes)) {
        .given => |given| given.options,
        .invalid => .initFill(.none),
    };
}

/// What `stmt` reads: its `type`, else what its path's extension makes it. Attributes the
/// parser refused count as none (a tree with errors is never compiled).
pub fn ofImport(tree: *const ast.Tree, stmt: ast.ImportStmt) Kind {
    return of(tree, stmt.path, stmt.attributes);
}

fn of(tree: *const ast.Tree, path: ast.StringId, attributes: ast.NodeIndex) Kind {
    return switch (readAttributes(tree, attributes)) {
        .given => |given| given.kind orelse ofPath(tree.getString(path)),
        .invalid => ofPath(tree.getString(path)),
    };
}

/// A file a statement reads: an import's, or a re-export's (`export { a } from "./a.kup"`).
pub const Reference = struct {
    /// As written, before import_path resolves it against the importer.
    path: []const u8,
    kind: Kind,
};

/// What `node` reads, or null for a statement that reads nothing (an export of the file's own
/// names, anything but an import or an export).
pub fn referenceOf(tree: *const ast.Tree, node: *const ast.Node) ?Reference {
    const path: ast.StringId, const attributes: ast.NodeIndex = switch (node.tag) {
        .import_stmt => .{ tree.importStmt(node).path, tree.importStmt(node).attributes },
        .export_stmt => .{ tree.exportStmt(node).path, tree.exportStmt(node).attributes },
        else => return null,
    };
    if (path == .none) return null;
    return .{ .path = tree.getString(path), .kind = of(tree, path, attributes) };
}

/// Whether `index` is the literal `option` takes: `true` or `false` for `repair`; a String,
/// or an Array of Strings with at least one, for `layers`.
pub fn isOptionLiteral(tree: *const ast.Tree, option: Option, index: ast.NodeIndex) bool {
    const node = tree.getNode(index) orelse return false;
    return switch (option) {
        .repair => node.tag == .boolean,
        .layers => switch (node.tag) {
            .string => true,
            .array_literal => blk: {
                const items = tree.getNodes(tree.nodeSpan(node));
                if (items.len == 0) break :blk false;
                for (items) |item| {
                    const element = tree.getNode(item) orelse break :blk false;
                    if (element.tag != .string) break :blk false;
                }
                break :blk true;
            },
            else => false,
        },
    };
}

/// The text of a string or symbol literal (`"json"`, `:json`, the `type:` of `type: x`),
/// or null for any other node.
fn literalName(tree: *const ast.Tree, index: ast.NodeIndex) ?[]const u8 {
    const node = tree.getNode(index) orelse return null;
    return switch (node.tag) {
        .string, .symbol => tree.getString(@fromBackingInt(node.data)),
        else => null,
    };
}
