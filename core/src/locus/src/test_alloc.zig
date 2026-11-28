//! The allocator of Locus's large test families: the testing allocator's checks (leaks,
//! double frees, frees through the wrong allocator, writes after free) without its stack
//! traces. In Debug the testing allocator captures a stack trace at every allocation and
//! free, and on Apple arm64 Zig unwinds each one through the DWARF tables. That took about
//! 95% of the Locus suite's time, 93 minutes on the macOS runner against 36 s run in
//! ReleaseSafe (2026-11-28).
//!
//! A test that runs a family of cases starts with `talloc.begin(); defer talloc.end();`.
//! Every Locus test file allocates through `talloc.allocator()`, which is the family's
//! allocator between the two and `std.testing.allocator` elsewhere, so the oracles and
//! helpers follow without an allocator of their own. A family that leaks fails at its
//! `end` with the leaks' addresses. To see where they were allocated, set
//! `FAMILY_TRACE_FRAMES` to 7 (the testing allocator's count) and run that test alone.

const std = @import("std");

/// Stack frames a family's allocator keeps for each allocation: none, which is the point.
const FAMILY_TRACE_FRAMES = 0;
/// The family allocator's canary, unlike the testing allocator's, so a block freed through
/// the other one is caught.
const FAMILY_CANARY: u32 = 0x10c05fa1;

var family: std.heap.SafeAllocator = undefined;
var active = false;

/// Starts a family: until `end`, `allocator()` is one without stack traces.
pub fn begin() void {
    std.debug.assert(!active); // one family at a time; tests run one by one
    family = .init(std.heap.page_allocator, .{
        .stack_trace_frames = FAMILY_TRACE_FRAMES,
        .canary = FAMILY_CANARY,
        .check_write_after_free = true,
    });
    active = true;
}

/// Ends the family begun last, failing the test run if it left anything allocated.
pub fn end() void {
    std.debug.assert(active);
    active = false;
    const leaks = family.deinit();
    if (leaks != 0) std.debug.panic("a test family leaked {d} allocations (logged above); set FAMILY_TRACE_FRAMES in test_alloc.zig to see where", .{leaks});
}

/// The allocator a Locus test allocates with: the family's within one, else the testing
/// allocator.
pub fn allocator() std.mem.Allocator {
    return if (active) family.allocator() else std.testing.allocator;
}
