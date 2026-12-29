//! The most memory this process has held, as the operating system counts it: the whole
//! process, the geometry kernel's C++ and every library with it. A measure to report
//! (`kupcad dev bench`), exact but the machine's own; the memory limit counts its own way
//! (vm/memory.zig's `countedBytes`), the same on every platform, as a limit must.

const std = @import("std");
const builtin = @import("builtin");

/// Bytes a WebAssembly memory page holds.
const WASM_PAGE_BYTES = 64 * 1024;
/// Linux reports the peak in kibibytes, macOS in bytes.
const LINUX_MAXRSS_UNIT = 1024;

/// The peak resident memory of the process so far, in bytes; null where the system has no
/// such figure to give. In WebAssembly, the linear memory's size, which only grows.
pub fn peakBytes() ?u64 {
    switch (builtin.os.tag) {
        .macos, .ios => return nonNegative(std.posix.getrusage(std.posix.rusage.SELF).maxrss),
        .linux => return (nonNegative(std.posix.getrusage(std.posix.rusage.SELF).maxrss) orelse return null) * LINUX_MAXRSS_UNIT,
        .windows => {
            var counters: windows.ProcessMemoryCounters = undefined;
            counters.cb = @sizeOf(windows.ProcessMemoryCounters);
            if (windows.K32GetProcessMemoryInfo(windows.GetCurrentProcess(), &counters, counters.cb) == 0) return null;
            return counters.PeakWorkingSetSize;
        },
        .wasi, .freestanding => {
            if (!builtin.cpu.arch.isWasm()) return null;
            return @as(u64, @wasmMemorySize(0)) * WASM_PAGE_BYTES;
        },
        else => return null,
    }
}

fn nonNegative(n: anytype) ?u64 {
    return if (n < 0) null else @intCast(n);
}

const windows = struct {
    /// PROCESS_MEMORY_COUNTERS (psapi.h).
    const ProcessMemoryCounters = extern struct {
        cb: u32,
        PageFaultCount: u32,
        PeakWorkingSetSize: usize,
        WorkingSetSize: usize,
        QuotaPeakPagedPoolUsage: usize,
        QuotaPagedPoolUsage: usize,
        QuotaPeakNonPagedPoolUsage: usize,
        QuotaNonPagedPoolUsage: usize,
        PagefileUsage: usize,
        PeakPagefileUsage: usize,
    };

    extern "kernel32" fn GetCurrentProcess() callconv(.winapi) *anyopaque;
    extern "kernel32" fn K32GetProcessMemoryInfo(process: *anyopaque, counters: *ProcessMemoryCounters, cb: u32) callconv(.winapi) c_int;
};
