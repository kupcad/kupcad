//! `Repl`: a session typed piece by piece (`kupcad repl`). Each input is a script of its own,
//! compiled and run on the session's VM, which keeps its top-level names from one to the
//! next (a session forgets them before each run, VM.forgetScriptGlobals): variables,
//! functions, classes and modules, those of the script the session began with too.
//!
//! The script and the inputs that ran are one text, and each input is compiled where it
//! stands in it: a place in the code is an offset, so a function typed earlier, or the
//! script's, is still placed at its own line when it fails later.

const std = @import("std");
const api = @import("../api.zig");
const chunk = @import("../vm/chunk.zig");
const Compiler = @import("../compiler/compiler.zig").Compiler;
const ScriptSession = @import("session.zig").ScriptSession;
const Document = api.Document;
const LineIndex = api.LineIndex;
const Diagnostic = api.Diagnostic;
const VM = @import("../vm/vm.zig").VM;

const TOO_LONG = "The session has grown too long: start another";

/// What an input came to.
pub const Answer = union(enum) {
    /// It ran, and its value is shown.
    shown,
    /// It ends before what it starts does (a `def` without its `end`, an open bracket); as
    /// `refused`, for where no more comes.
    unfinished: []u8,
    /// It doesn't parse or compile: why, as `line:col: message [code]`, the caller's to free.
    refused: []u8,
    /// It failed as it ran, which the VM reported (`VM.last_error`).
    failed,
    /// It was stopped (`ScriptSession.cancel`).
    stopped,

    pub fn deinit(self: Answer, allocator: std.mem.Allocator) void {
        switch (self) {
            .unfinished, .refused => |why| allocator.free(why),
            .shown, .failed, .stopped => {},
        }
    }
};

pub const Repl = struct {
    session: *ScriptSession,
    /// The path the inputs' imports are relative to, as a module's is; borrowed.
    path: []const u8,
    /// The script the session began with and the inputs that ran, each ending its line.
    text: std.ArrayList(u8) = .empty,

    /// A session going on from the script at `path`, of `source`, which `session` has run.
    pub fn init(session: *ScriptSession, path: []const u8, source: []const u8) !Repl {
        var self: Repl = .{ .session = session, .path = path };
        errdefer self.deinit();
        try self.text.ensureTotalCapacity(session.allocator, source.len + 1);
        self.text.appendSliceAssumeCapacity(source);
        if (source.len > 0 and source[source.len - 1] != '\n') self.text.appendAssumeCapacity('\n');
        return self;
    }

    pub fn deinit(self: *Repl) void {
        self.text.deinit(self.session.allocator);
    }

    /// Runs `input`, under the limits of a run of its own, and writes its value on `out` as
    /// `inspect` shows it. What it did before it failed or was stopped stays done.
    pub fn evaluate(self: *Repl, input: []const u8, out: *std.Io.Writer) !Answer {
        const allocator = self.session.allocator;
        const vm = &self.session.vm;
        const start = self.text.items.len;
        var ran = false;
        try self.text.ensureUnusedCapacity(allocator, input.len + 1);
        self.text.appendSliceAssumeCapacity(input);
        defer if (ran) self.text.appendAssumeCapacity('\n') else self.text.shrinkRetainingCapacity(start);

        // Blank before the input: what ran isn't compiled again
        const source = try allocator.dupe(u8, self.text.items);
        defer allocator.free(source);
        @memset(source[0..start], ' ');
        const lines = try LineIndex.init(allocator, self.text.items);
        defer lines.deinit(allocator);

        var doc = Document.parse(allocator, source) catch |err| switch (err) {
            error.SourceTooLarge => return .{ .refused = try allocator.dupe(u8, TOO_LONG) },
            else => return err,
        };
        defer doc.deinit();
        if (doc.diagnostics.len > 0) {
            const first = doc.diagnostics[0];
            const why = try first.formatLine(allocator, &lines);
            return if (endsTooSoon(first, source.len)) .{ .unfinished = why } else .{ .refused = why };
        }

        var code = chunk.Chunk.init();
        defer code.free(allocator);
        vm.line_index = &lines;
        defer vm.line_index = null;
        var compiler = Compiler.forDocument(allocator, &doc, &code, vm);
        defer compiler.deinit();
        compiler.module_path = self.path;
        try nameEarlierVariables(&compiler, &doc);
        compiler.compile(doc.tree.root) catch |err| {
            if (err == error.OutOfMemory) return err;
            return .{ .refused = compiler.errorLine(allocator, &lines) orelse return err };
        };

        ran = true;
        vm.beginRun();
        const finished = vm.interpret(&code) == .ok and try shows(vm, out);
        if (finished) return .shown;
        return if (vm.attention.endsRun()) .stopped else .failed;
    }

    /// Writes the value the run left; false where its `inspect` failed, which the VM reported.
    fn shows(vm: *VM, out: *std.Io.Writer) !bool {
        if (vm.stack_top == 0) return true;
        vm.writeInspect(vm.stack[0], out) catch |err| switch (err) {
            error.OutOfMemory, error.WriteFailed => |failure| return failure,
            else => return false,
        };
        return true;
    }
};

/// Tells `compiler` the variables of the inputs before, as it knows those assigned further up
/// a script: a block of this one assigning `total` writes that `total`, not one of its own.
/// Neither a function, which a script's bare name calls, nor what this input imports, which
/// may be imported again.
fn nameEarlierVariables(compiler: *Compiler, doc: *const Document) !void {
    const vm = compiler.vm;
    var names = vm.script_defined_globals.keyIterator();
    while (names.next()) |name| {
        const held = vm.globals.get(name.*) orelse continue;
        if (held.isClosure() and held.asClosure().function.is_method) continue;
        if (!imports(doc, name.*)) try compiler.script_globals.put(compiler.allocator, name.*, {});
    }
}

/// Whether `doc` imports something under `name`.
fn imports(doc: *const Document, name: []const u8) bool {
    for (doc.tree.nodes.items) |*node| {
        if (node.tag != .import_stmt) continue;
        for (doc.tree.getAliasPairs(doc.tree.importStmt(node).symbols)) |pair| {
            if (std.mem.eql(u8, doc.tree.getString(pair.alias), name)) return true;
        }
    }
    return false;
}

/// Whether `first`, the first thing wrong with a source of `len` bytes, is that it ends there.
fn endsTooSoon(first: Diagnostic, len: usize) bool {
    return first.loc.offset >= len or first.code == .@"unterminated-string" or first.code == .@"unterminated-heredoc";
}
