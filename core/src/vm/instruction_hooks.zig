//! `InstructionHooks`: what the dispatch loop does before an instruction besides running
//! it, each off unless a host or a test turns it on: count it against a budget, check the
//! time against a deadline, or collect garbage (to expose unrooted values). `active` says
//! whether any is on, so the loop tests one flag; checking each on every instruction cost a quarter of a tight loop's time. A budget and a
//! deadline don't need the loop back before every instruction: it counts as it goes on and
//! comes back when one is due (`VM.Onward`).

const std = @import("std");

pub const InstructionHooks = struct {
    /// Most instructions a run may take; 0 for no limit.
    limit: usize = 0,
    /// When the run must stop, by the awake clock (VM.setTimeLimit); null for no limit.
    deadline: ?std.Io.Timestamp = null,
    /// The limit the deadline comes from, in milliseconds, for the message that stops a run.
    time_limit_ms: u64 = 0,
    /// Collect before every instruction (tests).
    zealous_gc: bool = false,
    /// Whether any of the above is on: set through the setters, which keep it.
    active: bool = false,

    /// Whether the run's instructions are counted: under a budget, and under a deadline,
    /// which looks at the clock every so many of them.
    pub fn countsInstructions(self: *const InstructionHooks) bool {
        return self.limit > 0 or self.deadline != null;
    }

    pub fn setLimit(self: *InstructionHooks, limit: usize) void {
        self.limit = limit;
        self.refresh();
    }

    pub fn setDeadline(self: *InstructionHooks, deadline: ?std.Io.Timestamp, time_limit_ms: u64) void {
        self.deadline = deadline;
        self.time_limit_ms = time_limit_ms;
        self.refresh();
    }

    pub fn setZealousGc(self: *InstructionHooks, on: bool) void {
        self.zealous_gc = on;
        self.refresh();
    }

    fn refresh(self: *InstructionHooks) void {
        self.active = self.countsInstructions() or self.zealous_gc;
    }
};
