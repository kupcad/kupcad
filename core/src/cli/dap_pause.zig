//! A pause of a debugged run, as the adapter's client sees it: its frames, its variables and
//! what is typed there. On the VM's thread, while the run is paused.

const std = @import("std");
const value = @import("../core/value.zig");
const Debugging = @import("../vm/debugging.zig").Debugging;
const SCRIPT = @import("../vm/debugging.zig").SCRIPT;
const VM = @import("../vm/vm.zig").VM;
const Paused = @import("../debug/paused.zig").Paused;
const stack = @import("../debug/stack.zig");
const variables = @import("../debug/variables.zig");
const adapter_mod = @import("dap_adapter.zig");
const Adapter = adapter_mod.Adapter;
const Request = adapter_mod.Request;
const Source = adapter_mod.Source;

const Value = value.Value;

/// How long an expression typed in the console, or a shape's measure asked for, may take.
const CONSOLE_LIMIT_MS = 10_000;
/// The same for a watch, which the editor evaluates again at every pause.
const WATCH_LIMIT_MS = 500;
/// The most frames and variables one answer holds.
const MAX_FRAMES = 200;
pub const MAX_VARIABLES = 1000;
/// The values a pause may hand references to, each asked for by the client.
const MAX_REFERENCES = 100_000;

const Variable = struct {
    name: []const u8,
    value: []const u8,
    type: ?[]const u8 = null,
    evaluateName: ?[]const u8 = null,
    variablesReference: u32 = 0,
    namedVariables: ?usize = null,
    indexedVariables: ?usize = null,
    presentationHint: ?struct { lazy: bool } = null,
};

pub const Pause = struct {
    adapter: *Adapter,
    paused: Paused,
    /// What the references name, by their number less one, its steps in `places`: gone with
    /// the pause, as the protocol has it.
    references: std.ArrayList(variables.Place) = .empty,
    places: std.heap.ArenaAllocator,

    pub fn init(adapter: *Adapter, vm: *VM) Pause {
        return .{ .adapter = adapter, .paused = .init(vm), .places = .init(adapter.allocator) };
    }

    pub fn deinit(self: *Pause) void {
        self.references.deinit(self.adapter.allocator);
        self.places.deinit();
        self.paused.deinit();
    }

    pub fn tellStopped(self: *Pause) void {
        const vm = self.paused.vm;
        const debugging = vm.debugging.?;
        var text_buf: [2 * variables.MAX_SHOWN_BYTES]u8 = undefined;
        var text: ?[]const u8 = null;
        if (debugging.reason == .raised) {
            const raised = raisedError(debugging);
            var shown: std.Io.Writer = .fixed(&text_buf);
            shown.print("{s}: {s}", .{ vm.typeName(raised.value), raised.shownMessage() }) catch {};
            text = shown.buffered();
        }
        self.adapter.event("stopped", .{
            .reason = switch (debugging.reason) {
                .breakpoint, .debugger_call => "breakpoint",
                .step => "step",
                .pause => "pause",
                .raised => "exception",
            },
            .description = switch (debugging.reason) {
                .debugger_call => @as(?[]const u8, "Paused at a debugger call"),
                .raised => "Paused on an error",
                else => null,
            },
            .text = text,
            .threadId = adapter_mod.THREAD_ID,
            .allThreadsStopped = true,
            .hitBreakpointIds = if (debugging.hit) |*id| @as(?[]const u32, id[0..1]) else null,
        });
    }

    const Raised = struct {
        value: Value,

        fn shownMessage(self: Raised) []const u8 {
            const message = variables.fieldOf(self.value, "message") orelse return "";
            if (!message.isString()) return "";
            const chars = message.asString().chars;
            return if (chars.len <= variables.MAX_SHOWN_BYTES) chars else chars[0..variables.wholeCharacters(chars, variables.MAX_SHOWN_BYTES)];
        }
    };

    /// The error the run is paused at.
    fn raisedError(debugging: *const Debugging) Raised {
        return .{ .value = @bitCast(debugging.stopped_error.?) };
    }

    const Unanswered = error{ OutOfMemory, BadArguments, NotAvailable };

    pub fn answer(self: *Pause, request: Request) Unanswered!void {
        switch (request.command) {
            .stackTrace => try self.stackTrace(request),
            .scopes => try self.scopes(request),
            .variables => try self.listVariables(request),
            .evaluate => try self.evaluate(request),
            .exceptionInfo => {
                const vm = self.paused.vm;
                const debugging = vm.debugging.?;
                if (debugging.reason != .raised) return error.NotAvailable;
                const raised = raisedError(debugging);
                self.adapter.respond(request, .{
                    .exceptionId = vm.typeName(raised.value),
                    .description = raised.shownMessage(),
                    .breakMode = if (debugging.stop_on_raised.load(.acquire)) "always" else "unhandled",
                });
            },
            else => return error.NotAvailable, // `launch` and `configurationDone` come before the run
        }
    }

    fn stackTrace(self: *Pause, request: Request) Unanswered!void {
        const vm = self.paused.vm;
        const given = try adapter_mod.argumentsOf(struct { startFrame: usize = 0, levels: usize = 0 }, request);
        const arena = request.arena.allocator();
        const levels = if (given.levels == 0) MAX_FRAMES else @min(given.levels, MAX_FRAMES);
        const Frame = struct {
            id: usize,
            name: []const u8,
            source: ?Source = null,
            line: u32 = 0,
            column: u32 = 0,
            presentationHint: ?[]const u8 = null,
        };
        var frames: std.ArrayList(Frame) = .empty;
        const depth = stack.depth(vm);
        var total: usize = 0;
        for (0..depth) |from_top| {
            const frame = stack.frameAt(vm, from_top).?;
            if (total >= given.startFrame and frames.items.len < levels) {
                const at = stack.placeOf(&vm.frames.items[frame.index]);
                try frames.append(arena, .{
                    .id = frame.index + 1,
                    .name = frame.name,
                    .source = if (at != null) try self.adapter.sourceOf(arena, frame.module orelse SCRIPT) else null,
                    .line = if (at) |place| self.adapter.lineOut(place.line) else 0,
                    .column = if (at) |place| self.adapter.columnOut(place.column) else 0,
                });
            }
            total += 1;
            // The built-in that called it: a line with no code to show
            const builtin = frame.called_by orelse continue;
            if (total >= given.startFrame and frames.items.len < levels) try frames.append(arena, .{ .id = depth + frame.index + 1, .name = builtin, .presentationHint = "label" });
            total += 1;
        }
        self.adapter.respond(request, .{ .stackFrames = frames.items, .totalFrames = total });
    }

    /// The index in `vm.frames` of the frame the client knows as `id`.
    fn frameOf(vm: *const VM, id: usize) ?usize {
        return if (id == 0 or id > vm.frames.items.len) null else id - 1;
    }

    fn scopes(self: *Pause, request: Request) Unanswered!void {
        const given = try adapter_mod.argumentsOf(struct { frameId: usize }, request);
        const arena = request.arena.allocator();
        const Scope = struct { name: []const u8, presentationHint: ?[]const u8 = null, variablesReference: u32, namedVariables: usize, expensive: bool = false };
        var found: std.ArrayList(Scope) = .empty;
        if (frameOf(self.paused.vm, given.frameId)) |frame| {
            for (std.enums.values(variables.Scope)) |scope| {
                const place: variables.Place = .{ .scope = scope, .frame = frame };
                const page = try variables.page(&self.paused, arena, place, 0, 0) orelse continue;
                // The script's own variables are there to see, also before it has any
                if (page.total == 0 and scope != .globals) continue;
                try found.append(arena, .{
                    .name = switch (scope) {
                        .locals => "Locals",
                        .captured => "Captured",
                        .self => "self",
                        .kept => "This Pause",
                        .globals => "Globals",
                    },
                    .presentationHint = switch (scope) {
                        .locals => "locals",
                        .globals => "globals",
                        else => null,
                    },
                    .variablesReference = try self.referenceTo(place) orelse continue,
                    .namedVariables = page.total,
                });
            }
        } else if (given.frameId == 0 or given.frameId > 2 * self.paused.vm.frames.items.len) return error.NotAvailable; // past the built-ins' too
        self.adapter.respond(request, .{ .scopes = found.items });
    }

    /// A number the client asks for `place` by, until the run goes on; null past the most a
    /// pause gives.
    fn referenceTo(self: *Pause, place: variables.Place) error{OutOfMemory}!?u32 {
        if (self.references.items.len == MAX_REFERENCES) return null;
        var own = place;
        own.steps = try self.places.allocator().dupe(u32, place.steps);
        try self.references.append(self.adapter.allocator, own);
        return @intCast(self.references.items.len);
    }

    fn listVariables(self: *Pause, request: Request) Unanswered!void {
        const given = try adapter_mod.argumentsOf(struct { variablesReference: usize, start: usize = 0, count: usize = 0 }, request);
        if (given.variablesReference == 0 or given.variablesReference > self.references.items.len) return error.NotAvailable;
        const place = self.references.items[given.variablesReference - 1];
        const arena = request.arena.allocator();

        // A measure: worked out now, as its one variable
        if (place.steps.len > 0) {
            const child = try variables.childAt(&self.paused, arena, place) orelse return error.NotAvailable;
            if (child.content == .lazy) {
                const shape = (try variables.valueAt(&self.paused, arena, .{ .scope = place.scope, .frame = place.frame, .steps = place.steps[0 .. place.steps.len - 1] })).?;
                const slot = try self.evaluated(request, .{ .measure = .{ shape, child.content.lazy } }, CONSOLE_LIMIT_MS) orelse return;
                const kept: variables.Place = .{ .scope = .kept, .frame = place.frame, .steps = &.{@intCast(slot)} };
                const worked_out = try self.variableOf(arena, kept, .{ .at = @intCast(slot), .name = .{ .text = "" }, .content = .{ .value = self.paused.kept(slot).? } });
                return self.adapter.respond(request, .{ .variables = &[_]Variable{worked_out} });
            }
        }

        const count = if (given.count == 0) MAX_VARIABLES else @min(given.count, MAX_VARIABLES);
        const page = try variables.page(&self.paused, arena, place, given.start, count) orelse return error.NotAvailable;
        var shown: std.ArrayList(Variable) = .empty;
        const steps = try arena.alloc(u32, place.steps.len + 1);
        @memcpy(steps[0..place.steps.len], place.steps);
        for (page.children) |child| {
            steps[place.steps.len] = child.at;
            try shown.append(arena, try self.variableOf(arena, .{ .scope = place.scope, .frame = place.frame, .steps = steps }, child));
        }
        const end = given.start +| page.children.len;
        // Asked for a part, the client knows there is more
        if (given.count == 0 and end < page.total) try shown.append(arena, .{ .name = "…", .value = try arena.print("{d} more", .{page.total - end}) });
        self.adapter.respond(request, .{ .variables = shown.items });
    }

    /// `child`, at `place`, as the client shows it.
    fn variableOf(self: *Pause, arena: std.mem.Allocator, place: variables.Place, child: variables.Child) error{OutOfMemory}!Variable {
        const name = try textOf(arena, child.name);
        switch (child.content) {
            .lazy => return .{ .name = name, .value = "", .variablesReference = try self.referenceTo(place) orelse 0, .presentationHint = .{ .lazy = true } },
            .value => |held| {
                const shown = try self.shownOf(arena, held, place);
                return .{
                    .name = name,
                    .value = shown.text,
                    .type = shown.type,
                    // A name of the frame's is an expression there; what is inside a value has none
                    .evaluateName = if (place.steps.len == 1 and name.len > 0) name else null,
                    .variablesReference = shown.reference,
                    .namedVariables = shown.named,
                    .indexedVariables = shown.indexed,
                };
            },
        }
    }

    const Shown = struct {
        text: []const u8,
        type: []const u8,
        /// What its children are asked for by; 0 for a value that has none.
        reference: u32,
        named: ?usize,
        indexed: ?usize,
    };

    /// `held`, at `place`, null for a place the client can't look into.
    fn shownOf(self: *Pause, arena: std.mem.Allocator, held: Value, place: ?variables.Place) error{OutOfMemory}!Shown {
        const counts = variables.countOf(held);
        const opens = place != null and counts.named + counts.indexed > 0;
        return .{
            .text = try shownText(arena, held),
            .type = self.paused.vm.typeName(held),
            .reference = if (opens) try self.referenceTo(place.?) orelse 0 else 0,
            .named = if (counts.named > 0) counts.named else null,
            .indexed = if (counts.indexed > 0) counts.indexed else null,
        };
    }

    fn textOf(arena: std.mem.Allocator, name: variables.Child.Name) error{OutOfMemory}![]const u8 {
        var out: std.Io.Writer.Allocating = .init(arena);
        name.write(&out.writer) catch return error.OutOfMemory;
        return out.toOwnedSlice();
    }

    fn shownText(arena: std.mem.Allocator, held: Value) error{OutOfMemory}![]const u8 {
        var out: std.Io.Writer.Allocating = .init(arena);
        variables.writeShown(held, &out.writer) catch return error.OutOfMemory;
        return out.toOwnedSlice();
    }

    fn evaluate(self: *Pause, request: Request) Unanswered!void {
        const given = try adapter_mod.argumentsOf(struct { expression: []const u8, frameId: ?usize = null, context: []const u8 = "" }, request);
        const arena = request.arena.allocator();
        const frame = frameOf(self.paused.vm, given.frameId orelse self.paused.vm.frames.items.len) orelse return error.NotAvailable;
        // What the pointer passes over is looked up, never run
        if (std.mem.eql(u8, given.context, "hover")) {
            const found = try variables.named(&self.paused, arena, frame, given.expression) orelse return error.NotAvailable;
            const steps: []const u32 = if (found.at) |at| &.{at} else &.{};
            const listed = found.at != null or found.scope == .self;
            return self.respondValue(request, found.value, if (listed) .{ .scope = found.scope, .frame = frame, .steps = steps } else null);
        }
        const typed = std.mem.eql(u8, given.context, "repl");
        const before = self.paused.names.items.len;
        const slot = try self.evaluated(request, .{ .expression = .{ frame, given.expression } }, if (typed) CONSOLE_LIMIT_MS else WATCH_LIMIT_MS) orelse return;
        const held = self.paused.kept(slot).?;
        try self.respondValue(request, held, .{ .scope = .kept, .frame = frame, .steps = &.{@intCast(slot)} });
        // Said, and nothing to look into: its slot is free, unless it made a name under it
        const counts = variables.countOf(held);
        if (slot == before and counts.named + counts.indexed == 0) self.paused.forgetFrom(slot);
        // It may have changed anything the client shows
        if (typed and self.adapter.hears_invalidated) self.adapter.event("invalidated", .{ .areas = &[_][]const u8{"all"} });
    }

    fn respondValue(self: *Pause, request: Request, held: Value, place: ?variables.Place) error{OutOfMemory}!void {
        const shown = try self.shownOf(request.arena.allocator(), held, place);
        self.adapter.respond(request, .{
            .result = shown.text,
            .type = shown.type,
            .variablesReference = shown.reference,
            .namedVariables = shown.named,
            .indexedVariables = shown.indexed,
        });
    }

    const Work = union(enum) {
        expression: struct { usize, []const u8 },
        measure: struct { Value, variables.Lazy },
    };

    /// The slot of what `work` gives; null, `request` answered, when it gives nothing.
    fn evaluated(self: *Pause, request: Request, work: Work, limit_ms: u64) error{OutOfMemory}!?usize {
        const outcome = switch (work) {
            .expression => |expression| self.paused.evaluate(expression[0], expression[1], limit_ms),
            .measure => |measure| self.paused.compute(measure[0], measure[1], limit_ms),
        };
        self.adapter.output.flush(); // what it printed comes before its answer
        const result = try outcome;
        defer result.deinit(self.paused.vm.allocator);
        switch (result) {
            .value => |slot| return slot,
            .failed => |failure| {
                self.adapter.refuse(request, switch (failure.kind) {
                    .ended => "cancelled",
                    .limit => try request.arena.allocator().print("took too long: over {d} ms", .{limit_ms}),
                    .syntax, .compile, .run => failure.message,
                });
                return null;
            },
        }
    }
};
