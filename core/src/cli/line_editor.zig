//! `LineEditor`: a line typed on a terminal, edited and recalled from the lines before, for
//! the terminal debugger and `kupcad repl`. `read` has the terminal give each key as it is
//! typed; `edit`, what the keys do, takes them from its caller, so its tests give it both
//! the keys and where the line is drawn.

const std = @import("std");
const builtin = @import("builtin");
const progress = @import("progress.zig");
const terminal_mode = @import("terminal_mode.zig");

const log = std.log.scoped(.line_editor);

const MAX_HISTORY = 100;
/// How long after an Esc the rest of an arrow key's sequence may come: an Esc alone (no more
/// within it) waited for two more bytes.
const ESCAPE_FOLLOW_MS = 50;
/// How long after a line the next one of a paste may come: no one types one so soon.
const PASTE_FOLLOW_MS = 10;

const CTRL_A = 1;
const CTRL_C = 3;
const CTRL_D = 4;
const CTRL_E = 5;
const BACKSPACE = 8;
const TAB = 9;
const CTRL_U = 21;
const CTRL_W = 23;
const ESCAPE = 27;
const DELETE = 127;
/// The first byte that is no control character.
const FIRST_PRINTED = ' ';
/// What is between words.
const WORD_GAPS = " \t";
/// The most read of a line ahead: enough to see how it starts.
const MAX_AHEAD_BYTES = 256;
/// The bytes an escape sequence (`ESC [ ...`) may end with; those before are its parameters.
const FIRST_FINAL_BYTE = 0x40;
const LAST_FINAL_BYTE = 0x7e;

/// The lines typed before, the newest last, at most MAX_HISTORY, none twice in a row.
pub const History = struct {
    chars: std.ArrayList(u8) = .empty,
    line_starts: std.ArrayList(usize) = .empty,

    pub fn push(self: *History, alloc: std.mem.Allocator, line: []const u8) !void {
        if (line.len == 0) return;

        if (self.line_starts.items.len > 0) {
            const last_start = self.line_starts.items[self.line_starts.items.len - 1];
            const last_line = self.chars.items[last_start..];
            if (std.mem.eql(u8, last_line, line)) return;
        }

        // Cap History Array to prevent Memory Leaks
        if (self.line_starts.items.len >= MAX_HISTORY) {
            const first_start = self.line_starts.items[0];
            const second_start = self.line_starts.items[1];
            const diff = second_start - first_start;

            // Shift characters and remove oldest entry
            try self.chars.replaceRange(alloc, 0, diff, &[_]u8{});
            _ = self.line_starts.orderedRemove(0);

            for (self.line_starts.items) |*s| s.* -= diff;
        }

        try self.line_starts.append(alloc, self.chars.items.len);
        try self.chars.appendSlice(alloc, line);
    }

    pub fn get(self: *const History, index: usize) []const u8 {
        const start = self.line_starts.items[index];
        const end = if (index + 1 < self.line_starts.items.len)
            self.line_starts.items[index + 1]
        else
            self.chars.items.len;
        return self.chars.items[start..end];
    }

    pub fn count(self: *const History) usize {
        return self.line_starts.items.len;
    }

    pub fn deinit(self: *History, alloc: std.mem.Allocator) void {
        self.chars.deinit(alloc);
        self.line_starts.deinit(alloc);
    }
};

/// The process's, as stdin is: a debugger that opens takes the lines from where they are.
var ahead: Ahead = .{};

/// The lines typed on the terminal, one after the other.
pub const LineEditor = struct {
    history: History = .{},

    pub fn deinit(self: *LineEditor, allocator: std.mem.Allocator) void {
        self.history.deinit(allocator);
    }

    /// A line typed at `prompt` on the terminal, owned and kept in the history; null at the end
    /// of input (Ctrl+D), error.Interrupted on Ctrl+C, which the terminal gives as a key while
    /// a line is read.
    pub fn read(self: *LineEditor, allocator: std.mem.Allocator, io: std.Io, prompt: []const u8) !?[]u8 {
        const stderr = std.Io.File.stderr();
        // Streaming, as log.printStderr writes: stderr may be a file it appends to
        var writer = stderr.writerStreaming(io, &.{});
        const line = if (builtin.target.os.tag == .windows or builtin.target.os.tag == .wasi)
            try consoleLine(allocator, io, prompt, &writer.interface)
        else line: {
            const raw: RawTerminal = .begin();
            defer raw.end();
            break :line try edit(allocator, Keyboard{ .io = io }, &writer.interface, prompt, progress.columnsOf(io, stderr), &self.history);
        };
        if (line) |typed| self.history.push(allocator, std.mem.trim(u8, typed, " \r\n\t")) catch |err| log.warn("History push failed: {}", .{err});
        return line;
    }

    /// The start of the line after the one read, where it is there already: the next of
    /// several pasted. Null for one not typed yet. Borrowed until the next `read`.
    pub fn peek(_: *LineEditor, io: std.Io) ?[]const u8 {
        if (builtin.target.os.tag == .windows or builtin.target.os.tag == .wasi) return null;
        const raw: RawTerminal = .begin();
        defer raw.end();
        const keyboard: Keyboard = .{ .io = io };
        while (ahead.line() == null and ahead.room() and keyboard.typedWithin(PASTE_FOLLOW_MS)) {
            ahead.put(keyboard.typed() orelse break);
        }
        const pending = ahead.pending();
        return ahead.line() orelse if (pending.len > 0) pending else null;
    }

    /// Drops what was read ahead: the rest of a paste whose start was stopped. The terminal
    /// drops what it holds itself, on a Ctrl+C.
    pub fn forget(_: *LineEditor) void {
        ahead = .{};
    }
};

/// What `peek` read of the lines to come, which the next keys are taken from.
const Ahead = struct {
    bytes: [MAX_AHEAD_BYTES]u8 = undefined,
    len: usize = 0,
    taken: usize = 0,

    fn pending(self: *const Ahead) []const u8 {
        return self.bytes[self.taken..self.len];
    }

    fn room(self: *const Ahead) bool {
        return self.pending().len < self.bytes.len;
    }

    /// There is `room`.
    fn put(self: *Ahead, byte: u8) void {
        if (self.len == self.bytes.len) {
            const kept = self.pending().len;
            @memmove(self.bytes[0..kept], self.pending());
            self.* = .{ .bytes = self.bytes, .len = kept };
        }
        self.bytes[self.len] = byte;
        self.len += 1;
    }

    /// The first line of it, once its end is there.
    fn line(self: *const Ahead) ?[]const u8 {
        const end = std.mem.findAny(u8, self.pending(), "\r\n") orelse return null;
        return self.pending()[0..end];
    }

    fn take(self: *Ahead) ?u8 {
        if (self.taken == self.len) return null;
        defer self.taken += 1;
        return self.bytes[self.taken];
    }
};

/// A line as the console gives it, edited by the console itself.
fn consoleLine(allocator: std.mem.Allocator, io: std.Io, prompt: []const u8, out: *std.Io.Writer) !?[]u8 {
    out.writeAll(prompt) catch return null;
    var line: std.ArrayList(u8) = .empty;
    defer line.deinit(allocator);
    while (true) {
        var buf: [1024]u8 = undefined;
        const count = std.Io.File.stdin().readStreaming(io, &.{&buf}) catch return null;
        if (count == 0 and line.items.len == 0) return null;
        try line.appendSlice(allocator, buf[0..count]);
        // One longer than the buffer comes in several reads
        if (count == 0 or buf[count - 1] == '\n') break;
    }
    return try allocator.dupe(u8, std.mem.trimEnd(u8, line.items, "\r\n"));
}

/// The terminal's mode to go back to, while it is a raw one, for a process ended there by a
/// signal (`restoreTerminal`).
var cooked: terminal_mode.Mode = undefined;
var is_raw: std.atomic.Value(bool) = .init(false);

/// Gives the terminal its mode back, from any thread, when the process is about to end.
pub fn restoreTerminal() void {
    if (is_raw.swap(false, .acquire)) RawTerminal.set(cooked);
}

/// The terminal giving each key as it is typed, unechoed, until `end`.
const RawTerminal = struct {
    before: ?terminal_mode.Mode,

    fn begin() RawTerminal {
        var before: terminal_mode.Mode = undefined;
        terminal_mode.read(std.posix.STDIN_FILENO, &before) catch return .{ .before = null };
        var raw = before;
        raw.lflag.ICANON = false;
        raw.lflag.ECHO = false;
        // Ctrl+C a key, not a signal: it killed the process with the terminal left raw
        raw.lflag.ISIG = false;
        cooked = before;
        is_raw.store(true, .release);
        set(raw);
        return .{ .before = before };
    }

    fn end(self: RawTerminal) void {
        if (self.before != null) restoreTerminal();
    }

    /// At once: waiting for what is drawn hung where no one read it, and dropping what is
    /// typed and not read yet lost the lines after the first of several pasted.
    fn set(mode: terminal_mode.Mode) void {
        terminal_mode.set(std.posix.STDIN_FILENO, &mode) catch |err| log.warn("Terminal config error: {}", .{err});
    }
};

/// The keys typed on the terminal.
const Keyboard = struct {
    io: std.Io,

    /// The next byte typed, or null at the end of input.
    pub fn next(self: Keyboard) ?u8 {
        return ahead.take() orelse self.typed();
    }

    /// Whether another byte comes soon, as the rest of a key's sequence does.
    pub fn follows(self: Keyboard) bool {
        return ahead.pending().len > 0 or self.typedWithin(ESCAPE_FOLLOW_MS);
    }

    /// Whether another byte is there already, as in a paste.
    pub fn waiting(self: Keyboard) bool {
        return ahead.pending().len > 0 or self.typedWithin(0);
    }

    fn typed(self: Keyboard) ?u8 {
        var byte: [1]u8 = undefined;
        const count = std.Io.File.stdin().readStreaming(self.io, &.{&byte}) catch return null;
        return if (count == 1) byte[0] else null;
    }

    fn typedWithin(_: Keyboard, ms: i32) bool {
        var polled = [_]std.posix.pollfd{.{ .fd = std.posix.STDIN_FILENO, .events = std.posix.POLL.IN, .revents = 0 }};
        return (std.posix.poll(&polled, ms) catch 0) > 0;
    }
};

/// The line the bytes of `keys` (`next() ?u8`, `follows() bool`, `waiting() bool`) type at `prompt`, drawn on
/// `out`, a terminal `columns` wide, as it changes; what `LineEditor.read` answers.
pub fn edit(allocator: std.mem.Allocator, keys: anytype, out: *std.Io.Writer, prompt: []const u8, columns: usize, history: *const History) !?[]u8 {
    var line: Line = .{};
    defer line.text.deinit(allocator);
    // The one of the history shown; past them all, the line being typed
    var recalled = history.count();
    // One that broke another's sequence off, still to be taken
    var broke_in: ?u8 = null;
    while (true) {
        // A paste is drawn once, with its line's end
        const ends = broke_in == null and !keys.waiting();
        if (ends) line.draw(out, prompt, columns);
        const key = broke_in orelse keys.next() orelse return null;
        broke_in = null;
        if (!ends and (key == '\n' or key == '\r')) line.draw(out, prompt, columns);
        switch (key) {
            '\n', '\r' => {
                out.writeAll("\n") catch {};
                return try line.text.toOwnedSlice(allocator);
            },
            CTRL_C => {
                out.writeAll("\n") catch {};
                return error.Interrupted;
            },
            CTRL_D => if (line.text.items.len > 0) line.deleteAt() else {
                out.writeAll("\n") catch {};
                return null;
            },
            BACKSPACE, DELETE => line.deleteBefore(),
            TAB => try line.insert(allocator, "\t"),
            CTRL_A => line.cursor = 0,
            CTRL_E => line.cursor = line.text.items.len,
            CTRL_U => line.deleteFrom(0),
            CTRL_W => line.deleteFrom(line.wordBefore()),
            ESCAPE => switch (keyOf(keys, &broke_in)) {
                .up => if (recalled > 0) {
                    recalled -= 1;
                    try line.replace(allocator, history.get(recalled));
                },
                .down => if (recalled < history.count()) {
                    recalled += 1;
                    try line.replace(allocator, if (recalled < history.count()) history.get(recalled) else "");
                },
                .right => line.cursor = line.after(),
                .left => line.cursor = line.before(),
                .home => line.cursor = 0,
                .end => line.cursor = line.text.items.len,
                .delete => line.deleteAt(),
                .other => {},
            },
            else => {
                var character: [4]u8 = .{ key, 0, 0, 0 };
                if (key < FIRST_PRINTED) continue;
                const len = std.unicode.utf8ByteSequenceLength(key) catch continue;
                for (character[1..len]) |*byte| {
                    byte.* = keys.next() orelse return null;
                    if (!Line.isContinuation(byte.*)) {
                        broke_in = byte.*;
                        break;
                    }
                }
                if (broke_in == null and std.unicode.utf8ValidateSlice(character[0..len]) and !isControl(character[0..len])) try line.insert(allocator, character[0..len]);
            },
        }
    }
}

/// Whether `character` is one of U+0080 to U+009F, which a terminal may obey as it does an
/// escape sequence: what is pasted isn't drawn so.
fn isControl(character: []const u8) bool {
    return character.len == 2 and character[0] == 0xc2 and character[1] < 0xa0;
}

/// A key a terminal gives as a sequence; `other` for one the line has no use for, an Esc
/// alone among them.
const Key = enum {
    up,
    down,
    right,
    left,
    home,
    end,
    delete,
    other,

    /// The key whose sequence ends with `final`, after the first parameter `number`.
    fn of(final: u8, number: u32) Key {
        return switch (final) {
            'A' => .up,
            'B' => .down,
            'C' => .right,
            'D' => .left,
            'H' => .home,
            'F' => .end,
            // The same keys by number, as the Linux console, tmux and rxvt give them
            '~' => switch (number) {
                1, 7 => .home,
                4, 8 => .end,
                3 => .delete,
                else => .other,
            },
            else => .other,
        };
    }
};

/// The key whose sequence comes after an Esc. Read to its end, whatever the key: a Delete's
/// `~` was typed into the line. A control character ends it too, and is given in `broke_in`:
/// Enter and Ctrl+C are always heard.
fn keyOf(keys: anytype, broke_in: *?u8) Key {
    if (!keys.follows()) return .other;
    var number: u32 = 0;
    var in_number = true;
    var first = true;
    var in_sequence = false;
    while (keys.next()) |byte| {
        if (byte < FIRST_PRINTED) {
            broke_in.* = byte;
            return .other;
        }
        if (first) {
            first = false;
            in_sequence = byte == '[';
            // `ESC O A`: the arrows in a terminal's application mode
            if (in_sequence or byte == 'O') continue;
            return .other;
        }
        if (!in_sequence or (byte >= FIRST_FINAL_BYTE and byte <= LAST_FINAL_BYTE)) return .of(byte, number);
        in_number = in_number and std.ascii.isDigit(byte);
        if (in_number) number = number *| 10 +| (byte - '0');
    }
    return .other;
}

/// The line being typed, in UTF-8.
const Line = struct {
    text: std.ArrayList(u8) = .empty,
    /// The byte the next character goes before: a character's first, or the end.
    cursor: usize = 0,

    fn insert(self: *Line, allocator: std.mem.Allocator, character: []const u8) !void {
        try self.text.insertSlice(allocator, self.cursor, character);
        self.cursor += character.len;
    }

    fn replace(self: *Line, allocator: std.mem.Allocator, text: []const u8) !void {
        self.text.clearRetainingCapacity();
        try self.text.appendSlice(allocator, text);
        self.cursor = text.len;
    }

    fn deleteBefore(self: *Line) void {
        self.deleteFrom(self.before());
    }

    /// Deletes from `start` up to the cursor.
    fn deleteFrom(self: *Line, start: usize) void {
        self.text.replaceRangeAssumeCapacity(start, self.cursor - start, "");
        self.cursor = start;
    }

    fn deleteAt(self: *Line) void {
        self.text.replaceRangeAssumeCapacity(self.cursor, self.after() - self.cursor, "");
    }

    /// Where the character before the cursor starts.
    fn before(self: *const Line) usize {
        var at = self.cursor;
        while (at > 0) {
            at -= 1;
            if (!isContinuation(self.text.items[at])) break;
        }
        return at;
    }

    /// Where the word before the cursor starts, the space after it passed over.
    fn wordBefore(self: *const Line) usize {
        const text = self.text.items[0..self.cursor];
        const word = std.mem.trimEnd(u8, text, WORD_GAPS);
        return if (std.mem.findLastAny(u8, word, WORD_GAPS)) |gap| gap + 1 else 0;
    }

    /// Where the character at the cursor ends.
    fn after(self: *const Line) usize {
        var at = self.cursor;
        while (at < self.text.items.len) {
            at += 1;
            if (at == self.text.items.len or !isContinuation(self.text.items[at])) break;
        }
        return at;
    }

    fn isContinuation(byte: u8) bool {
        return byte & 0xc0 == 0x80;
    }

    /// Draws the line over what was there, a column for each character, the part around the
    /// cursor where it is wider than the terminal. The terminal gone, the next read says so.
    fn draw(self: *const Line, out: *std.Io.Writer, prompt: []const u8, columns: usize) void {
        // The last column is the cursor's: a line filling it wraps on some terminals
        const width = @max(columns -| (prompt.len + 1), 1);
        const text = self.text.items;
        const at = widthOf(text[0..self.cursor]);
        const hidden = progress.fitColumns(text, at -| width);
        const shown = progress.fitColumns(text[hidden.len..], width);
        out.print("{s}{s}", .{ progress.CLEAR, prompt }) catch return;
        // A tab as a space: a column for each character
        var parts = std.mem.splitScalar(u8, shown, '\t');
        out.writeAll(parts.first()) catch return;
        while (parts.next()) |part| out.print(" {s}", .{part}) catch return;
        const back = widthOf(shown) - widthOf(text[hidden.len..self.cursor]);
        if (back > 0) out.print("\x1b[{d}D", .{back}) catch return;
    }

    fn widthOf(text: []const u8) usize {
        return std.unicode.utf8CountCodepoints(text) catch text.len;
    }
};
