//! `PauseClock`: a run's time limit, taken off the clock while a debugger has the run. What is
//! left of it is kept from the pause's start and put back at its end, so neither the VM, the
//! evaluator nor the run's watch sees a deadline pass meanwhile, and what is evaluated at the
//! pause runs under a limit of its own (debug/evaluation.zig). The deadline used to be moved
//! on only once the pause was over: after a long one, everything typed was past it.

const std = @import("std");
const VM = @import("vm.zig").VM;

pub const PauseClock = struct {
    /// What is left of the run's time, less than nothing for a run already past it; null for
    /// a run without a limit.
    remaining: ?std.Io.Duration,
    /// The limit it is left of, which a message about it names.
    time_limit_ms: u64,

    /// Takes the limit off: the run has none until `start`.
    pub fn stop(vm: *VM) PauseClock {
        const limit = vm.hooks.time_limit_ms;
        const deadline = vm.hooks.deadline orelse return .{ .remaining = null, .time_limit_ms = limit };
        const remaining = std.Io.Clock.now(.awake, vm.io).durationTo(deadline);
        // The limit's own length stays, for what runs under the same one at the pause
        vm.hooks.setDeadline(null, limit);
        return .{ .remaining = remaining, .time_limit_ms = limit };
    }

    /// Puts back what was left, from now.
    pub fn start(self: PauseClock, vm: *VM) void {
        const remaining = self.remaining orelse return;
        vm.hooks.setDeadline(std.Io.Clock.now(.awake, vm.io).addDuration(remaining), self.time_limit_ms);
    }
};
