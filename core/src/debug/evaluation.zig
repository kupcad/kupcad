//! `Evaluation`: what the VM sets aside of the paused run while something else runs in it, an
//! expression typed at the pause, and puts back after: the run's `rescue` handlers, which an
//! error in the expression would unwind into; the error and the throw the run was in; its
//! count of instructions; its limits. However the expression ends, the run goes on as if
//! nothing had been typed, but for what the expression itself changed.

const std = @import("std");
const vm_mod = @import("../vm/vm.zig");
const VM = vm_mod.VM;
const RunWatch = @import("../vm/run_watch.zig").RunWatch;

pub const Evaluation = struct {
    vm: *VM,
    frame_count: usize,
    rescue_frames: std.ArrayList(vm_mod.RescueFrame),
    unwind: ?vm_mod.UnwindFrame,
    pending_break: ?vm_mod.PendingBreak,
    throw_seq: u64,
    last_throw_target: ?usize,
    last_throw_place: ?VM.LinePosition,
    last_error: ?[]u8,
    last_error_position: ?VM.LinePosition,
    instruction_count: usize,
    deadline: ?std.Io.Timestamp,
    time_limit_ms: u64,
    stop_within: usize,
    evaluating: bool,
    overrun: ?RunWatch.Overrun,
    mute_errors: bool,

    /// Sets the run aside. What runs until `end` may take `limit_ms` milliseconds, or any
    /// time without one.
    pub fn begin(vm: *VM, limit_ms: ?u64) Evaluation {
        const self: Evaluation = .{
            .vm = vm,
            .frame_count = vm.frames.items.len,
            .rescue_frames = vm.rescue_frames,
            .unwind = vm.unwind_stack.last(),
            .pending_break = vm.pending_break,
            .throw_seq = vm.throw_seq,
            .last_throw_target = vm.last_throw_target,
            .last_throw_place = vm.last_throw_place,
            .last_error = vm.last_error,
            .last_error_position = vm.last_error_position,
            .instruction_count = vm.instruction_count,
            .deadline = vm.hooks.deadline,
            .time_limit_ms = vm.hooks.time_limit_ms,
            .stop_within = vm.stop_within,
            .evaluating = vm.evaluating,
            .overrun = vm.run_watch.overrun,
            .mute_errors = vm.mute_errors,
        };
        vm.rescue_frames = .empty;
        vm.pending_break = null;
        vm.last_error = null;
        vm.last_error_position = null;
        vm.instruction_count = 0;
        // It stops nowhere: the pause is a stop already
        vm.stop_within = 0;
        vm.evaluating = true;
        // Its errors are the debugger's to tell
        vm.mute_errors = true;
        // The host ends its process over a run that doesn't stop, not over what is typed at
        // its pause. No kernel call is in flight, so the watch isn't reading it.
        vm.run_watch.overrun = null;
        if (limit_ms) |ms| vm.hooks.setDeadline(std.Io.Clock.now(.awake, vm.io).addDuration(.fromMilliseconds(@intCast(@min(ms, std.math.maxInt(i64))))), ms) else vm.hooks.setDeadline(null, 0);
        return self;
    }

    /// What was asked of an evaluation to end is asked no more. A kernel call was asked too,
    /// and the run's next one is not to be: also where the evaluation ended between the two
    /// (Paused.end), so whether or not the bit was there yet.
    pub fn forgetEnd(vm: *VM) void {
        _ = vm.attention.clearEvaluation();
        if (!vm.attention.ending()) vm.interrupt.reset();
    }

    /// Puts the run back, its stack as the caller left it. A frame a failed expression left
    /// is dropped; the upvalues of its slots are the caller's to close first.
    pub fn end(self: *Evaluation) void {
        const vm = self.vm;
        vm.frames.shrinkRetainingCapacity(self.frame_count);
        vm.rescue_frames.deinit(vm.allocator);
        vm.rescue_frames = self.rescue_frames;
        vm.clearUnwindState();
        // There was room for it: the list held it before
        if (self.unwind) |unwind| vm.unwind_stack.appendAssumeCapacity(unwind);
        vm.pending_break = self.pending_break;
        vm.throw_seq = self.throw_seq;
        vm.last_throw_target = self.last_throw_target;
        vm.last_throw_place = self.last_throw_place;
        if (vm.last_error) |own| vm.allocator.free(own);
        vm.last_error = self.last_error;
        vm.last_error_position = self.last_error_position;
        vm.instruction_count = self.instruction_count;
        vm.hooks.setDeadline(self.deadline, self.time_limit_ms);
        vm.stop_within = self.stop_within;
        vm.evaluating = self.evaluating;
        forgetEnd(vm);
        vm.run_watch.overrun = self.overrun;
        vm.mute_errors = self.mute_errors;
        self.* = undefined;
    }
};
