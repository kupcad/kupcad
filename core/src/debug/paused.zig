//! `Paused`: a run a debugger has stopped, for as long as it is stopped: the one thing every
//! debugger of KupCAD (the terminal's, an editor's) reads it and evaluates in it through. It
//! knows no terminal, protocol or thread.
//!
//! An expression is compiled as a block written where the chosen frame is (Compiler.forPause):
//! it captures the frame's variables as a block does, so what it assigns is the frame's own,
//! also what a lambda of the script shares, and `self`, a private call and `yield` mean what
//! they mean there. What it makes, a new variable's value or its own result, is kept on the
//! VM's stack above the paused frame, where the garbage collector finds it, and goes when the
//! run goes on.

const std = @import("std");
const value = @import("../core/value.zig");
const chunk = @import("../vm/chunk.zig");
const vm_mod = @import("../vm/vm.zig");
const Document = @import("../frontend/document.zig").Document;
const EarlierNames = @import("../core/earlier_names.zig").EarlierNames;
const compiler_mod = @import("../compiler/compiler.zig");
const Evaluation = @import("evaluation.zig").Evaluation;
const stack = @import("stack.zig");
const Lazy = @import("variables.zig").Lazy;

const VM = vm_mod.VM;
const CallFrame = vm_mod.CallFrame;
const Value = value.Value;
const Compiler = compiler_mod.Compiler;
const PausedScope = compiler_mod.PausedScope;

/// The name a shape measured at a pause is read by (`compute`): the one name in reach there.
const SUBJECT = "subject";

/// Why an expression has no value.
pub const Failure = struct {
    kind: Kind,
    /// What the compiler or the run said, owned by the VM's allocator.
    message: []u8,

    /// What stopped it: it doesn't read, doesn't compile, raised an error, took longer than it
    /// might, or was asked to end.
    pub const Kind = enum { syntax, compile, run, limit, ended };
};

pub const Result = union(enum) {
    /// The value's slot among what the pause keeps (`Paused.kept`).
    value: usize,
    failed: Failure,

    pub fn deinit(self: Result, allocator: std.mem.Allocator) void {
        switch (self) {
            .value => {},
            .failed => |failure| allocator.free(failure.message),
        }
    }
};

pub const Paused = struct {
    vm: *VM,
    /// Where what the pause keeps starts on the VM's stack: one above the run's own top.
    base: usize,
    /// What each slot kept is: a variable made at the pause, by its name (owned), or an
    /// expression's result (null).
    names: std.ArrayList(?[]u8) = .empty,
    /// The names of top-level variables listed so far, each where it was listed first; the
    /// run's own, which it forgets none of while it is paused.
    listed: std.StringArrayHashMapUnmanaged(void) = .empty,

    pub fn init(vm: *VM) Paused {
        return .{ .vm = vm, .base = vm.stack_top };
    }

    /// The run is about to go on: what the pause kept goes. A lambda made here that outlives
    /// it (given to a variable of the script) takes what it captured with it.
    pub fn deinit(self: *Paused) void {
        self.forgetFrom(0);
        self.names.deinit(self.vm.allocator);
        self.listed.deinit(self.vm.allocator);
    }

    /// A number for the top-level variable `name` that stays its own while the run is paused,
    /// whatever variables are made meanwhile.
    pub fn stepOf(self: *Paused, name: []const u8) error{OutOfMemory}!usize {
        return (try self.listed.getOrPut(self.vm.allocator, name)).index;
    }

    /// The value kept in `slot`, or null where there is none.
    pub fn kept(self: *const Paused, slot: usize) ?Value {
        return if (slot < self.names.items.len) self.vm.stack[self.base + slot] else null;
    }

    /// Drops what is kept from `slot` on: a result its host has shown and no one asks for.
    pub fn forgetFrom(self: *Paused, slot: usize) void {
        if (slot >= self.names.items.len) return;
        self.vm.closeUpvalues(&self.vm.stack[self.base + slot]);
        self.vm.shrinkStack(self.base + slot);
        for (self.names.items[slot..]) |name| if (name) |own| self.vm.allocator.free(own);
        self.names.shrinkRetainingCapacity(slot);
    }

    /// Evaluates `source` in the frame `frame_index` of `vm.frames`, for `limit_ms`
    /// milliseconds at most when given. Its value is kept until the run goes on, or until
    /// forgotten; a failure leaves nothing kept. Fails only for want of memory.
    pub fn evaluate(self: *Paused, frame_index: usize, source: []const u8, limit_ms: ?u64) error{OutOfMemory}!Result {
        return self.evaluateAbout(null, frame_index, source, limit_ms);
    }

    /// Works out a measure of the shape `shape`, as `evaluate` does an expression.
    pub fn compute(self: *Paused, shape: Value, measure: Lazy, limit_ms: ?u64) error{OutOfMemory}!Result {
        return self.evaluateAbout(shape, self.vm.frames.items.len - 1, switch (measure) {
            inline else => |which| SUBJECT ++ "." ++ @tagName(which),
        }, limit_ms);
    }

    /// Ends the evaluation going on, a kernel operation it is in too where that one hears.
    /// From any thread. Asked as one is about to begin it ends that one, and as one is over
    /// it is left behind: a host that asks forgets it after (`forgetEnd`).
    pub fn end(vm: *VM) void {
        vm.attention.endEvaluation();
        vm.interrupt.request();
    }

    /// The evaluation is over, and an end asked of it with it. Once no thread can ask any more.
    pub fn forgetEnd(vm: *VM) void {
        Evaluation.forgetEnd(vm);
    }

    /// `evaluate`, `subject` read under the name SUBJECT.
    fn evaluateAbout(self: *Paused, subject: ?Value, frame_index: usize, source: []const u8, limit_ms: ?u64) error{OutOfMemory}!Result {
        const vm = self.vm;
        var scope: PausedScope = .{ .allocator = vm.allocator, .vm = vm, .frame = frame_index };
        defer scope.deinit();
        try self.nameVariables(&scope, frame_index);
        var earlier: EarlierNames = .{};
        defer earlier.deinit(vm.allocator);
        const frame = &vm.frames.items[frame_index];
        try vm.nameTopLevel(frame.closure.function.namespace, frame.sourceOffset(), vm.allocator, &earlier);
        for (scope.names.items) |name| try earlier.put(vm.allocator, name, .variable);
        if (scope.info) |info| {
            // Variables too, those out of reach: what names one says so
            var outer = info.outerVariables();
            while (outer.next()) |name| try earlier.put(vm.allocator, name, .variable);
        }

        var doc = Document.parseAfter(vm.allocator, source, &earlier) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // Too long, or not text at all
            else => return failed(.syntax, try vm.allocator.dupe(u8, @errorName(err))),
        };
        defer doc.deinit();
        if (doc.diagnostics.len > 0) return failed(.syntax, try doc.diagnostics[0].formatLine(vm.allocator, &doc.line_index));

        var evaluation: Evaluation = .begin(vm, limit_ms);
        defer evaluation.end();
        const kept_before = self.names.items.len;
        errdefer self.forgetAll(kept_before);

        if (subject) |held| {
            try self.keep(held);
            // The variables keep their places but not their names: one may be called `subject`
            @memset(scope.names.items, chunk.NO_NAME);
            try scope.names.append(scope.allocator, SUBJECT);
            scope.given();
        }

        const closure = switch (try self.compileIn(&doc, &scope, frame_index)) {
            .closure => |made| made,
            .failed => |failure| {
                self.forgetAll(kept_before);
                return .{ .failed = failure };
            },
        };
        // Lost, nothing that compiled reads it
        const receiver = stack.receiverOf(vm, frame_index).value() orelse Value.initNil();
        const result = vm.callMethodSync(receiver, closure, &.{}) catch |err| {
            const kind = kindOf(vm, err);
            const message = vm.last_error orelse @errorName(err);
            const owned = try vm.allocator.dupe(u8, message);
            self.forgetAll(kept_before);
            return failed(kind, owned);
        };
        // In the closure's own place, which is done with
        vm.stack[vm.stack_top - 1] = result;
        return .{ .value = self.names.items.len - 1 };
    }

    /// Keeps `held` in a slot of its own, no variable's.
    fn keep(self: *Paused, held: Value) error{OutOfMemory}!void {
        try self.names.ensureUnusedCapacity(self.vm.allocator, 1);
        try self.vm.ensureStackCapacity(self.vm.stack_top + 1);
        self.names.appendAssumeCapacity(null);
        self.vm.push(held);
    }

    /// Where a name of a PausedScope is: the scope has every name in reach, in the order they
    /// are looked for, as `nameVariables` lists them.
    const Place = union(enum) { local: usize, captured: usize, kept: usize };

    fn nameVariables(self: *Paused, scope: *PausedScope, frame_index: usize) error{OutOfMemory}!void {
        const frame = &self.vm.frames.items[frame_index];
        for (stack.localNames(frame), 0..) |name, slot| {
            try scope.names.append(scope.allocator, if (stack.declares(frame, slot)) name else chunk.NO_NAME);
        }
        try scope.names.appendSlice(scope.allocator, stack.capturedNames(frame));
        scope.info = stack.infoOf(frame);
        if (scope.info) |info| scope.namespace = info.namespaceAt(frame.ip);
        scope.receiver = switch (stack.receiverOf(self.vm, frame_index)) {
            .frames => .frames,
            .body => .body,
            .lost => .lost,
        };
        // One made in another frame of the pause is not the variable around this block
        for (self.names.items) |kept_name| {
            const name = kept_name orelse chunk.NO_NAME;
            try scope.names.append(scope.allocator, if (scope.isLost(name)) chunk.NO_NAME else name);
        }
        scope.given();
    }

    fn placeOf(self: *const Paused, scope: *const PausedScope, name: usize) Place {
        const frame = &self.vm.frames.items[scope.frame];
        const locals = stack.localNames(frame).len;
        if (name < locals) return .{ .local = name };
        const captured = stack.capturedNames(frame).len;
        if (name < locals + captured) return .{ .captured = name - locals };
        return .{ .kept = name - locals - captured };
    }

    const Compiled = union(enum) { closure: *value.ObjClosure, failed: Failure };

    /// `doc` as a closure of the frame, on top of the stack in a slot kept for its result,
    /// above a slot for each variable it makes.
    fn compileIn(self: *Paused, doc: *const Document, scope: *PausedScope, frame_index: usize) error{OutOfMemory}!Compiled {
        const vm = self.vm;
        const func = try vm.gc.allocateFunction(vm);
        try vm.ensureStackCapacity(vm.stack_top + 1);
        try self.names.append(vm.allocator, null);
        vm.push(Value.initObj(&func.obj));
        const code = try vm.allocator.create(chunk.Chunk);
        code.* = .init();
        func.chunk = code; // the function's from here: a lambda typed here may outlive the pause
        const frame = &vm.frames.items[frame_index];
        func.namespace = frame.closure.function.namespace;
        func.is_lambda = true;

        const home = VM.homeMethod(frame);
        var compiler = Compiler.forPause(vm.allocator, doc, func, scope, home != null, vm) catch |err| return notCompiled(err, null);
        defer compiler.deinit();
        compiler.compile(doc.tree.root) catch |err| return notCompiled(err, compiler.errorLine(vm.allocator, &doc.line_index));
        func.local_count = code.local_count;

        const closure = try vm.gc.allocateClosure(vm, func);
        // The new variables' slots, under the closure's: nothing is allocated on the GC's
        // heap until the closure is back on the stack
        const made = scope.names.items[scope.made_from..];
        try vm.ensureStackCapacity(vm.stack_top + made.len);
        try self.names.ensureUnusedCapacity(vm.allocator, made.len);
        const first = self.names.items.len - 1;
        for (made) |name| self.names.insertAssumeCapacity(self.names.items.len - 1, try vm.allocator.dupe(u8, name));
        _ = vm.pop();
        for (made) |_| vm.push(Value.initNil());
        vm.push(Value.initObj(&closure.obj));
        std.debug.assert(vm.stack_top == self.base + self.names.items.len and first + made.len + 1 == self.names.items.len);

        closure.home = home;
        closure.home_self = vm.frameSelf(frame);
        closure.home_block = vm.frameBlock(frame);
        for (compiler.upvalues.items, 0..) |upvalue, i| {
            closure.upvalues[i] = try self.capture(scope, frame_index, upvalue.index);
        }
        return .{ .closure = closure };
    }

    fn capture(self: *Paused, scope: *const PausedScope, frame_index: usize, name: usize) error{OutOfMemory}!*value.ObjUpvalue {
        const vm = self.vm;
        const frame = &vm.frames.items[frame_index];
        return switch (self.placeOf(scope, name)) {
            .local => |slot| vm.captureUpvalue(&vm.stack[frame.base_slot + slot]),
            .captured => |index| frame.closure.upvalues[index].?,
            .kept => |slot| vm.captureUpvalue(&vm.stack[self.base + slot]),
        };
    }

    /// Drops what an expression that failed left, kept slots and what lay above them.
    fn forgetAll(self: *Paused, kept_count: usize) void {
        const vm = self.vm;
        // A failed run's values are above the slots kept
        if (vm.stack_top > self.base + self.names.items.len) {
            vm.closeUpvalues(&vm.stack[self.base + self.names.items.len]);
            vm.shrinkStack(self.base + self.names.items.len);
        }
        self.forgetFrom(kept_count);
    }
};

/// Why what ran at the pause failed with `err`. Asked to end, it has said nothing; out of time
/// or memory, it has.
fn kindOf(vm: *const VM, err: anyerror) Failure.Kind {
    if (err == error.ExecutionLimitExceeded) return .limit;
    if (!vm.attention.ending()) return .run;
    if (vm.pastDeadline()) return .limit;
    return if (vm.last_error == null) .ended else .run;
}

fn failed(kind: Failure.Kind, message: []u8) Result {
    return .{ .failed = .{ .kind = kind, .message = message } };
}

fn notCompiled(err: compiler_mod.CompileError, line: ?[]u8) error{OutOfMemory}!Paused.Compiled {
    if (err == error.OutOfMemory and line == null) return error.OutOfMemory;
    return .{ .failed = .{ .kind = .compile, .message = line orelse return error.OutOfMemory } };
}
