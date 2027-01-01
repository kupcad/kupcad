//! Ctrl+C while `kupcad repl` runs something: it stops that and not the session. A thread of
//! its own waits for the signal, as what it does, asking the run and the kernel operation it
//! is in to stop (ScriptSession.cancel), takes a lock, which a signal's handler can't.
//!
//! A process started ignoring Ctrl+C, as a shell's background job is, goes on ignoring it.
//! Not on Windows, where Ctrl+C ends the process, as in every other command.

const std = @import("std");
const builtin = @import("builtin");
const ScriptSession = @import("../session/session.zig").ScriptSession;

const log = std.log.scoped(.stop_key);

/// The exit status of a process Ctrl+C ended, as a shell gives it: 128 and the signal's number.
const EXIT_INTERRUPTED = 130;
const AVAILABLE = builtin.target.os.tag != .windows and builtin.target.os.tag != .wasi;

/// The session Ctrl+C stops what runs of; with none, it ends the process as ever. Under
/// `mutex`, which is held while one is stopped: it may be gone as soon as `stops` returns.
var stopped: ?*ScriptSession = null;
var mutex: std.atomic.Mutex = .unlocked;

/// Takes Ctrl+C for the process, before it starts another thread: each would be ended by it.
pub fn listen() void {
    if (!AVAILABLE) return;
    var interrupt = std.posix.sigemptyset();
    std.posix.sigaddset(&interrupt, .INT);
    std.posix.sigprocmask(std.posix.SIG.BLOCK, &interrupt, null);
    const waiting = std.Thread.spawn(.{}, wait, .{interrupt}) catch |err| {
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

/// Held for a pointer's change or for a `cancel`: never long enough to wait for.
fn lock() void {
    while (!mutex.tryLock()) std.atomic.spinLoopHint();
}

fn wait(interrupt: std.posix.sigset_t) void {
    var awaited = interrupt;
    var signal: c_int = undefined;
    while (std.c.sigwait(&awaited, &signal) == 0) {
        lock();
        defer mutex.unlock();
        const session = stopped orelse std.process.exit(EXIT_INTERRUPTED);
        session.cancel();
    }
}
