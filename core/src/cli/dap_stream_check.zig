//! A process that takes its stdout as the debug adapter does, writes on it, and prints as the
//! kernels' C++ does, on the C library's: what src/dap_process_test.zig runs to see where each goes.

const std = @import("std");
const protocol_stream = @import("dap_stream.zig");

extern "c" fn puts(text: [*:0]const u8) c_int;
extern "c" fn fflush(stream: ?*anyopaque) c_int;

pub fn main(init: std.process.Init) !void {
    const own = try protocol_stream.takeStdout();
    _ = puts("from C");
    _ = fflush(null);
    try std.Io.File.stdout().writeStreamingAll(init.io, "from Zig\n");
    try own.writeStreamingAll(init.io, "the protocol's\n");
}
