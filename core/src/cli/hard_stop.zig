//! `HardStop`: how a command that runs one script and ends (`build`, `run`, `test` without
//! `--watch`) keeps its time limit when an operation doesn't hear the run's interrupt (a
//! sketch's offset, a batch of hulls inside Manifold). The run's watch calls it once an
//! evaluation is still going GRACE after it was asked to stop (vm/run_watch.zig), and it
//! reports the time limit as the VM would have and ends the process. Nothing is left half
//! written: a file is written after its model is evaluated, never during.
//!
//! `--watch` and the hosts that keep a session (the language server, a library's caller)
//! don't arm one: their process is not theirs to end over one run.

const std = @import("std");
const progress = @import("progress.zig");
const outcome = @import("outcome.zig");
const Reporter = @import("reporter.zig").Reporter;
/// The scope the VM reports its own errors in: the same line on stderr.
const log = std.log.scoped(.vm);
const TIME_LIMIT_MESSAGE = @import("../vm/vm.zig").TIME_LIMIT_MESSAGE;

/// How long an evaluation asked to stop may still take before the process ends.
const GRACE: std.Io.Duration = .fromMilliseconds(1000);

pub const HardStop = struct {
    reporter: Reporter,
    /// The script's path as the command was given it, for a host's JSON.
    input: []const u8,
    limit_ms: u64 = 0,

    /// Arms the stop for `vm`'s runs when the command has a time limit; `self` must outlive
    /// them.
    pub fn arm(self: *HardStop, vm: *@import("../vm/vm.zig").VM, timeout_ms: ?u64) void {
        self.limit_ms = timeout_ms orelse return;
        vm.run_watch.overrun = .{ .grace = GRACE, .context = self, .call = expired };
    }

    /// On the watch's task, the script's thread still in the operation: reads nothing of
    /// the VM's.
    fn expired(context: ?*anyopaque) void {
        const self: *const HardStop = @ptrCast(@alignCast(context.?));
        progress.stop();
        var buffer: [256]u8 = undefined;
        const message = std.fmt.bufPrint(&buffer, TIME_LIMIT_MESSAGE, .{self.limit_ms}) catch unreachable;
        log.err("{s}", .{message});
        self.reporter.err("Build failed: {}\n", .{error.RuntimeError});
        self.reporter.fail(.{ .kind = "runtime", .message = message, .file = self.input });
        std.process.exit(outcome.EXIT_FAILURE);
    }
};
