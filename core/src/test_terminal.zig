//! A terminal for tests: what is written on `keys` is typed on `screen`, a child's stdin.

const std = @import("std");
const testing = std.testing;
const terminal_mode = @import("cli/terminal_mode.zig");

pub const TestTerminal = struct {
    keys: std.Io.File,
    screen: std.Io.File,

    extern "c" fn posix_openpt(flags: c_int) c_int;
    extern "c" fn grantpt(fd: c_int) c_int;
    extern "c" fn unlockpt(fd: c_int) c_int;
    extern "c" fn ptsname(fd: c_int) ?[*:0]const u8;

    pub fn open() !TestTerminal {
        const flags: std.posix.O = .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true };
        const keys: std.Io.File = .{ .handle = posix_openpt(@bitCast(flags)), .flags = .{ .nonblocking = false } };
        if (keys.handle < 0) return error.NoTerminal;
        errdefer keys.close(testing.io);
        if (grantpt(keys.handle) != 0 or unlockpt(keys.handle) != 0) return error.NoTerminal;
        const name = ptsname(keys.handle) orelse return error.NoTerminal;
        return .{ .keys = keys, .screen = try std.Io.Dir.cwd().openFile(testing.io, std.mem.span(name), .{ .mode = .read_write }) };
    }

    /// Whether the terminal gives whole lines, as it does when no one has made it raw.
    pub fn isCooked(self: TestTerminal) !bool {
        return (try self.localFlags()).ICANON;
    }

    /// Whether the terminal writes what is typed itself, beside what the program draws.
    pub fn echoes(self: TestTerminal) !bool {
        return (try self.localFlags()).ECHO;
    }

    /// Until a program reads it key by key.
    pub fn waitUntilRaw(self: TestTerminal) !void {
        while (try self.isCooked()) try testing.io.sleep(.fromMilliseconds(5), .awake);
    }

    fn localFlags(self: TestTerminal) !@FieldType(terminal_mode.Mode, "lflag") {
        var mode: terminal_mode.Mode = undefined;
        try terminal_mode.read(self.keys.handle, &mode);
        return mode.lflag;
    }

    pub fn deinit(self: TestTerminal) void {
        self.screen.close(testing.io);
        self.keys.close(testing.io);
    }
};
