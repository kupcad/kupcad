//! `Interrupt`: how a run's kernel operations are stopped from beside them. A kernel call
//! doesn't return to the VM until it is done, so the VM's own checks (the deadline, the
//! cancel token, read between instructions and between the evaluator's nodes) don't reach
//! one that takes minutes: a watch on another thread asks this to stop it (vm/run_watch.zig).
//! Each engine hears it its own way: Locus reads `stop` between its phases and every few
//! hundred inner steps (locus.Options.cancel); Manifold observes an ExecutionContext, which
//! `request` cancels, per boolean of a tree, per face of a Minkowski sum and between a
//! hull's phases. A sketch's operations (Clipper2's) and a file's parsing hear neither.

const std = @import("std");
const manifold = @import("../bindings/manifold.zig");

pub const Interrupt = struct {
    /// Set to stop the run's kernel operations; cleared by `reset` alone.
    stop: std.atomic.Value(bool) = .init(false),
    /// Held while `context` is read or changed: `request` comes from another thread.
    mutex: std.atomic.Mutex = .unlocked,
    /// Manifold's context for the run's operations, made when its driver first asks.
    context: ?*manifold.ExecutionContext = null,

    pub fn deinit(self: *Interrupt) void {
        self.dropContext();
    }

    /// Stops the operation running, and every one after it until `reset`. From any thread.
    pub fn request(self: *Interrupt) void {
        self.stop.store(true, .release);
        self.lock();
        defer self.mutex.unlock();
        if (self.context) |context| manifold.cancel(context);
    }

    pub fn requested(self: *const Interrupt) bool {
        return self.stop.load(.acquire);
    }

    /// For the next run: nothing asked to stop. A context once canceled stays so, so the
    /// next operation gets a new one.
    pub fn reset(self: *Interrupt) void {
        if (!self.requested()) return;
        self.dropContext();
        self.stop.store(false, .release);
    }

    /// The context Manifold's operations of this run observe, or null when there is no
    /// memory for one (they then run unobserved, as without an interrupt).
    pub fn manifoldContext(self: *Interrupt) ?*manifold.ExecutionContext {
        self.lock();
        defer self.mutex.unlock();
        if (self.context == null) {
            self.context = manifold.executionContext();
            // One made after the request is canceled as the others were
            if (self.context) |context| if (self.requested()) manifold.cancel(context);
        }
        return self.context;
    }

    fn dropContext(self: *Interrupt) void {
        self.lock();
        defer self.mutex.unlock();
        if (self.context) |context| manifold.destructExecutionContext(context);
        self.context = null;
    }

    /// Held for a pointer's read or a call that sets a flag: never long enough to wait for.
    fn lock(self: *Interrupt) void {
        while (!self.mutex.tryLock()) std.atomic.spinLoopHint();
    }
};

/// The interrupt of the run this thread's kernel calls belong to, read by the drivers where
/// an operation can be long; null outside an evaluation (a kernel test, a tool).
pub threadlocal var current: ?*Interrupt = null;

/// Makes `interrupt` this thread's until `leave`, which puts back the one before.
pub const Scope = struct {
    before: ?*Interrupt,

    pub fn enter(interrupt: *Interrupt) Scope {
        defer current = interrupt;
        return .{ .before = current };
    }

    pub fn leave(self: Scope) void {
        current = self.before;
    }
};
