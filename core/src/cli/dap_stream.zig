//! The adapter's own stdout. The protocol's messages are all that may be on it, and the
//! kernels' C++ prints where it likes: the adapter keeps the stream to itself, and what any
//! other code writes on the process's stdout goes to stderr.

const std = @import("std");
const builtin = @import("builtin");

/// Takes the process's stdout: the file given is the one it was, and from here on the
/// process's own is its stderr.
pub fn takeStdout() !std.Io.File {
    return if (builtin.os.tag == .windows) windows.take() else posix.take();
}

const posix = struct {
    fn take() !std.Io.File {
        const own = std.c.dup(std.posix.STDOUT_FILENO);
        if (own < 0) return error.StdoutUnavailable;
        // No program the process starts has it
        _ = std.c.fcntl(own, std.posix.F.SETFD, @as(c_int, std.posix.FD_CLOEXEC));
        if (std.c.dup2(std.posix.STDERR_FILENO, std.posix.STDOUT_FILENO) < 0) return error.StdoutUnavailable;
        return .{ .handle = own, .flags = .{ .nonblocking = false } };
    }
};

const windows = struct {
    const HANDLE = std.os.windows.HANDLE;
    const DUPLICATE_SAME_ACCESS = 2;
    const STD_OUTPUT: u32 = @bitCast(@as(i32, -11));

    extern "kernel32" fn GetCurrentProcess() callconv(.winapi) HANDLE;
    extern "kernel32" fn DuplicateHandle(from: HANDLE, handle: HANDLE, to: HANDLE, copy: *HANDLE, access: u32, inherit: c_int, options: u32) callconv(.winapi) c_int;
    extern "kernel32" fn SetStdHandle(which: u32, handle: HANDLE) callconv(.winapi) c_int;
    extern "c" fn _dup2(from: c_int, to: c_int) c_int;

    fn take() !std.Io.File {
        const process = GetCurrentProcess();
        var own: HANDLE = undefined;
        if (DuplicateHandle(process, std.Io.File.stdout().handle, process, &own, 0, 0, DUPLICATE_SAME_ACCESS) == 0) return error.StdoutUnavailable;
        // The C library's stdout is a descriptor of its own, which it closes here
        if (_dup2(2, 1) != 0) return error.StdoutUnavailable;
        if (SetStdHandle(STD_OUTPUT, std.Io.File.stderr().handle) == 0) return error.StdoutUnavailable;
        return .{ .handle = own, .flags = .{ .nonblocking = false } };
    }
};
