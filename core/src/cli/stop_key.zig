//! Ctrl+C while `kupcad repl` runs something: it stops that and not the session. A thread of
//! its own waits for the signal, as what it does, asking the run and the kernel operation it
//! is in to stop (ScriptSession.cancel), takes a lock, which a signal's handler can't.
//!
//! A process started ignoring Ctrl+C, as a shell's background job is, goes on ignoring it.
//! Not on Windows, where Ctrl+C ends the process, as in every other command.

const std = @import("std");
const builtin = @import("builtin");
const ScriptSession = @import("../session/session.zig").ScriptSession;

const line_editor = @import("line_editor.zig");

const log = std.log.scoped(.stop_key);

/// The exit status of a process a signal ended, as a shell gives it: this and its number.
const EXIT_SIGNALED = 128;
/// How long what runs has to stop before a second Ctrl+C ends the process: a few operations
/// don't hear the first.
const STOP_GRACE: std.Io.Duration = .fromSeconds(2);
/// What ends the process while a line is typed, when the terminal is raw.
const ENDING = [_]std.posix.SIG{ .TERM, .HUP };
const AVAILABLE = builtin.target.os.tag != .windows and builtin.target.os.tag != .wasi;

/// The session Ctrl+C stops what runs of; with none, it ends the process as ever. Under
/// `mutex`, which is held while one is stopped: it may be gone as soon as `stops` returns.
var stopped: ?*ScriptSession = null;
var mutex: std.atomic.Mutex = .unlocked;
/// When the input running was asked to stop, if it was. Under `mutex`.
var asked: ?std.Io.Timestamp = null;

/// Takes Ctrl+C for the process, before it starts another thread: each would be ended by it.
pub fn listen(io: std.Io) void {
    if (!AVAILABLE) return;
    var interrupt = std.posix.sigemptyset();
    std.posix.sigaddset(&interrupt, .INT);
    for (ENDING) |signal| std.posix.sigaddset(&interrupt, signal);
    std.posix.sigprocmask(std.posix.SIG.BLOCK, &interrupt, null);
    const waiting = std.Thread.spawn(.{}, wait, .{ io, interrupt }) catch |err| {
        std.posix.sigprocmask(std.posix.SIG.UNBLOCK, &interrupt, null);
        return log.warn("Ctrl+C ends the session: {}", .{err});
    };
    waiting.detach();
}

/// From now on Ctrl+C stops what runs of `session`, until null is given.
pub fn stops(session: ?*ScriptSession) void {
    lock();
    defer mutex.unlock();
    stopped = session;
}

/// What runs next hasn't been asked to stop.
pub fn nothingAsked() void {
    lock();
    defer mutex.unlock();
    asked = null;
}

/// Held for a pointer's change or for a `cancel`: never long enough to wait for.
fn lock() void {
    while (!mutex.tryLock()) std.atomic.spinLoopHint();
}

fn wait(io: std.Io, interrupt: std.posix.sigset_t) void {
    var awaited = interrupt;
    var signal: c_int = undefined;
    while (std.c.sigwait(&awaited, &signal) == 0) {
        lock();
        defer mutex.unlock();
        const interrupted = signal == @backingInt(std.posix.SIG.INT);
        const now = std.Io.Clock.awake.now(io);
        const ignored = if (asked) |at| at.durationTo(now).nanoseconds >= STOP_GRACE.nanoseconds else false;
        if (stopped == null or !interrupted or ignored) {
            line_editor.restoreTerminal();
            std.process.exit(@intCast(EXIT_SIGNALED + signal));
        }
        stopped.?.cancel();
        asked = asked orelse now;
    }
}
