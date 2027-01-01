//! `RunWatch`: the task beside a run with a time limit that stops its kernel operations. The
//! VM reads its deadline and its attention word between instructions and between the
//! evaluator's nodes, never inside a kernel call, so one call that takes minutes ran to its
//! end whatever the limit. The watch looks at both every POLL_INTERVAL while the evaluator
//! is at work and asks the run's Interrupt to stop (kernel/interrupt.zig), which Locus and
//! Manifold's long operations hear. What hears nothing (a sketch's operations, a file being
//! parsed) is the host's to end: `overrun`, when it sets one, is called once an evaluation
//! is still going `grace` after it was asked to stop.
//!
//! It runs only for a VM with a deadline (a host that sets none starts no task), starts at
//! the first evaluation, and ends itself after IDLE_POLLS polls without one, so a session
//! left idle costs nothing. An Io that can't run a task beside the work (WebAssembly without
//! threads) has no watch: there the page ends the worker.

const std = @import("std");
const Attention = @import("attention.zig").Attention;
const Interrupt = @import("../kernel/interrupt.zig").Interrupt;

/// How often the watch looks while the evaluator is at work: how late a stop may be asked.
const POLL_INTERVAL: std.Io.Duration = .fromMilliseconds(20);
/// The polls without an evaluation after which the watch ends itself (a second).
const IDLE_POLLS = 50;

pub const RunWatch = struct {
    mutex: std.Io.Mutex = .init,
    // Under the mutex, all of it:
    /// The run's, as its evaluation last entered gave them.
    watched: ?Watched = null,
    /// The evaluations in flight (one inside another counts twice), and how many began.
    evaluating: usize = 0,
    entered: u64 = 0,
    task: ?std.Io.Future(std.Io.Cancelable!void) = null,
    /// Whether `task` is still looking; false once it has ended itself.
    alive: bool = false,
    /// What to do about an evaluation that doesn't stop, if anything.
    overrun: ?Overrun = null,

    const Watched = struct {
        io: std.Io,
        interrupt: *Interrupt,
        attention: *const Attention,
        deadline: std.Io.Timestamp,
    };

    /// Called on the watch's task, the evaluation still running: it doesn't come back to a
    /// run that can go on (a command line ends its process).
    pub const Overrun = struct {
        grace: std.Io.Duration,
        context: ?*anyopaque = null,
        call: *const fn (context: ?*anyopaque) void,
    };

    pub fn deinit(self: *RunWatch, io: std.Io) void {
        // Not under the mutex: the task takes it to look
        if (self.task) |*task| _ = task.cancel(io) catch {};
        self.task = null;
    }

    /// An evaluation of a run with `deadline` begins: watched until `leave`.
    pub fn enter(self: *RunWatch, io: std.Io, interrupt: *Interrupt, attention: *const Attention, deadline: std.Io.Timestamp) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.watched = .{ .io = io, .interrupt = interrupt, .attention = attention, .deadline = deadline };
        self.evaluating += 1;
        self.entered += 1;
        if (self.alive) return;
        // One that ended itself has nothing left to do but return
        if (self.task) |*ended| _ = ended.cancel(io) catch {};
        self.task = io.concurrent(look, .{self}) catch null;
        self.alive = self.task != null;
    }

    pub fn leave(self: *RunWatch, io: std.Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.evaluating -= 1;
    }

    fn look(self: *RunWatch) std.Io.Cancelable!void {
        const io = self.watched.?.io;
        var idle: usize = 0;
        // The evaluation asked to stop, and when
        var asked: ?struct { entered: u64, at: std.Io.Timestamp } = null;
        while (true) {
            try io.sleep(POLL_INTERVAL, .awake);
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            if (self.evaluating == 0) {
                asked = null;
                idle += 1;
                if (idle < IDLE_POLLS) continue;
                self.alive = false;
                return;
            }
            idle = 0;
            const run = self.watched.?;
            const now = std.Io.Clock.now(.awake, io);
            if (asked) |stop| {
                const overrun = self.overrun orelse continue;
                if (stop.entered == self.entered and stop.at.durationTo(now).nanoseconds >= overrun.grace.nanoseconds) overrun.call(overrun.context);
                continue;
            }
            if (now.compare(.gt, run.deadline) or run.attention.ending()) {
                run.interrupt.request();
                asked = .{ .entered = self.entered, .at = now };
            }
        }
    }
};
