//! A terminal's mode (whether it gives whole lines, echoes, makes Ctrl+C a signal), read and
//! set. Not `std.posix.tcgetattr`: on Linux its `termios` is the kernel's, and the C library's,
//! which it has filled, is 16 bytes longer, so each read wrote past the end of ours. A debug
//! build lived with that; an optimized one crashed as `kupcad repl` or a `debugger` read its
//! first line.

const std = @import("std");
const builtin = @import("builtin");

pub const Mode = std.posix.termios;

/// The calls that take a `Mode` as std declares it: on Linux the kernel's own.
const system = if (builtin.target.os.tag == .linux) std.os.linux else std.c;
/// What a call of `system` answered: the kernel gives the error back, where the C library sets
/// `errno`, the only place `std.posix.errno` looks.
const errno = if (builtin.target.os.tag == .linux) std.os.linux.errno else std.posix.errno;

/// Reads the mode of the terminal open as `handle` into `mode`.
pub fn read(handle: std.posix.fd_t, mode: *Mode) error{NotATerminal}!void {
    while (true) switch (errno(system.tcgetattr(handle, mode))) {
        .SUCCESS => return,
        .INTR => {},
        else => return error.NotATerminal,
    };
}

/// Gives the terminal open as `handle` the mode `mode`, at once.
pub fn set(handle: std.posix.fd_t, mode: *const Mode) error{NotATerminal}!void {
    while (true) switch (errno(system.tcsetattr(handle, .NOW, mode))) {
        .SUCCESS => return,
        .INTR => {},
        else => return error.NotATerminal,
    };
}
