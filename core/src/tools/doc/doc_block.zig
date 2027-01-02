//! The doc block above a `def`: its comment lines as tags (`tagsAbove`), and what a `@param`'s
//! and a `@return`'s text says (`Param`, `Return`): the types in brackets, as YARD writes them
//! (`# @param wall [Number] The walls`), and the rest. `kupcad doc` and the editor's hover show
//! it (extractor.zig), and the `doc-comment` lint rule checks it against the `def`. The types are
//! for tools: a run checks none.

const std = @import("std");
const docstring = @import("docstring.zig");

const BLANK = " \t\r\n";
const LIST_START = "Array<";
const LIST_END = ">";
/// How a type names the value nil, whose class is NilClass.
pub const NIL = "nil";

/// One `# @name text` of a block, with the lines that continue it.
pub const Tag = struct {
    name: []const u8,
    text: []const u8,
    /// Where its `@` is in the source, and how long its first line is from there.
    offset: usize,
    length: usize,

    pub fn is(self: Tag, name: []const u8) bool {
        return std.mem.eql(u8, self.name, name);
    }

    pub fn isReturn(self: Tag) bool {
        return self.is("return") or self.is("returns");
    }
};

/// What a `# @param name [Type] text` line says: its types (`Number`, `Array<Solid>`), any of
/// which the argument may be; none when it gives none.
pub const Param = struct {
    name: []const u8,
    types: []const []const u8,
    description: []const u8,

    pub fn of(arena: std.mem.Allocator, text: []const u8) !Param {
        const name_end = std.mem.findAny(u8, text, BLANK) orelse text.len;
        const rest: Return = try .of(arena, text[name_end..]);
        return .{ .name = text[0..name_end], .types = rest.types, .description = rest.description };
    }
};

/// What a `# @return [Type] text` line says, as Param.
pub const Return = struct {
    types: []const []const u8,
    description: []const u8,

    pub fn of(arena: std.mem.Allocator, text: []const u8) !Return {
        const all = std.mem.trimStart(u8, text, BLANK);
        const untyped: Return = .{ .types = &.{}, .description = all };
        const inside = bracketed(all) orelse return untyped;
        var types: std.ArrayList([]const u8) = .empty;
        var each = std.mem.splitScalar(u8, inside, ',');
        while (each.next()) |one| {
            const name = std.mem.trim(u8, one, BLANK);
            if (!isType(name)) return untyped;
            try types.append(arena, name);
        }
        return .{ .types = types.items, .description = std.mem.trimStart(u8, all[inside.len + 2 ..], BLANK) };
    }
};

/// What is between the brackets `text` starts with, if it starts with any.
pub fn bracketed(text: []const u8) ?[]const u8 {
    if (text.len == 0 or text[0] != '[') return null;
    const end = std.mem.findScalar(u8, text, ']') orelse return null;
    return text[1..end];
}

/// The class a type's value has: `Array` for `Array<Solid>`.
pub fn classOf(type_name: []const u8) []const u8 {
    if (std.mem.startsWith(u8, type_name, LIST_START)) return LIST_START[0 .. LIST_START.len - 1];
    return if (std.mem.eql(u8, type_name, NIL)) "NilClass" else type_name;
}

/// What a type is a list of, all the lists around it taken off: `Solid` for
/// `Array<Array<Solid>>`, and for `Solid`.
pub fn elementOf(type_name: []const u8) []const u8 {
    var element = type_name;
    while (std.mem.startsWith(u8, element, LIST_START) and std.mem.endsWith(u8, element, LIST_END)) {
        element = element[LIST_START.len .. element.len - LIST_END.len];
    }
    return element;
}

/// Whether `text` is written as a type: a class (`Solid`, `Fasteners::Bolt`), `nil`, or a list
/// of one (`Array<Solid>`).
fn isType(text: []const u8) bool {
    const element = elementOf(text);
    if (std.mem.eql(u8, element, NIL)) return true;
    var parts = std.mem.splitSequence(u8, element, "::");
    while (parts.next()) |part| {
        if (part.len == 0 or !std.ascii.isUpper(part[0])) return false;
        for (part) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    }
    return true;
}

/// The tags of the comment lines right above the statement at `start`, in order.
pub fn tagsAbove(arena: std.mem.Allocator, source: []const u8, start: usize) ![]const Tag {
    const block = linesAbove(source, start);
    var tags: std.ArrayList(Tag) = .empty;
    var lines = std.mem.splitScalar(u8, source[block.start..block.end], '\n');
    var at: usize = block.start;
    while (lines.next()) |line| : (at += line.len + 1) {
        // A continuation line starts no tag, so each tag is read once, from its own line
        const tag = try docstring.parse(arena, source[at..block.end]) orelse continue;
        const sign = std.mem.findScalar(u8, line, '@').?;
        try tags.append(arena, .{
            .name = tag.tag,
            // A tag whose text is all on the lines under it (`# @example`) began with a break
            .text = std.mem.trimStart(u8, tag.content, "\n"),
            .offset = at + sign,
            .length = std.mem.trimEnd(u8, line, BLANK).len - sign,
        });
    }
    return tags.items;
}

/// Where the comment lines right above the statement at `start` are, with nothing but blank
/// space between them and it; empty when there are none.
fn linesAbove(source: []const u8, start: usize) struct { start: usize, end: usize } {
    // Back to the start of the statement's line, then up while each line is a comment
    const end = std.mem.findScalarLast(u8, source[0..start], '\n') orelse return .{ .start = 0, .end = 0 };
    var block_start = end;
    var line_end = end;
    while (true) {
        const line_start = if (std.mem.findScalarLast(u8, source[0..line_end], '\n')) |at| at + 1 else 0;
        const line = std.mem.trim(u8, source[line_start..line_end], BLANK);
        if (line.len == 0 or line[0] != '#') break;
        block_start = line_start;
        if (line_start == 0) break;
        line_end = line_start - 1;
    }
    return .{ .start = block_start, .end = end };
}
