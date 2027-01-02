//! What the linter says a variable holds, held against what it holds when the script runs: on
//! scripts made up of assignments, branches, loops, rescues, blocks, lambdas and defs. The ones
//! written by hand (shapes_test.zig) hold the rules; these find the ones not thought of.

const std = @import("std");
const testing = std.testing;
const support = @import("../../test_support.zig");
const lint_testing = @import("testing.zig");

const SCRIPTS = 60;
/// Each script's conditions come out another way in each of its runs.
const RUNS = 3;
/// How deep a statement may hold others.
const MAX_DEPTH = 3;
const VARIABLES = [_][]const u8{ "a", "b", "c" };
const VALUES = [_][]const u8{ "cube(1)", "circle(1)", "5" };
/// What the linter's messages have before the name of the class.
const CLAIM = " isn't a ";

/// A script, its lines both as the linter reads them and as they run: where the one asks a
/// variable for a Solid's measure and a Sketch's, the other notes the variable's class.
const Script = struct {
    arena: std.mem.Allocator,
    random: std.Random,
    linted: std.ArrayList(u8) = .empty,
    run: std.ArrayList(u8) = .empty,
    line: usize = 1,
    /// Numbers the names that are to be new.
    names: usize = 0,

    fn add(self: *Script, comptime fmt: []const u8, args: anytype) !void {
        const text = try std.fmt.allocPrint(self.arena, fmt ++ "\n", args);
        try self.linted.appendSlice(self.arena, text);
        try self.run.appendSlice(self.arena, text);
        self.line += 1;
    }

    fn probe(self: *Script) !void {
        const name = self.variable();
        try self.linted.print(self.arena, "{s}.volume; {s}.area\n", .{ name, name });
        try self.run.print(self.arena, "seen.push([{d}, \"#{{{s}.class}}\"])\n", .{ self.line, name });
        self.line += 1;
    }

    fn oneOf(self: *Script, from: []const []const u8) []const u8 {
        return from[self.random.uintLessThan(usize, from.len)];
    }

    fn variable(self: *Script) []const u8 {
        return self.oneOf(&VARIABLES);
    }

    fn condition(self: *Script) ![]const u8 {
        return std.fmt.allocPrint(self.arena, "($k + {d}) % {d} == 0", .{ self.random.uintLessThan(u8, 6), self.random.intRangeAtMost(u8, 2, 3) });
    }

    fn value(self: *Script) ![]const u8 {
        return switch (self.random.uintLessThan(u8, 6)) {
            0 => self.variable(),
            1 => std.fmt.allocPrint(self.arena, "({s} ? {s} : {s})", .{ try self.condition(), self.oneOf(&VALUES), self.oneOf(&VALUES) }),
            else => self.oneOf(&VALUES),
        };
    }

    fn list(self: *Script) ![]const u8 {
        return switch (self.random.uintLessThan(u8, 3)) {
            0 => "[]",
            1 => std.fmt.allocPrint(self.arena, "[{s}]", .{self.oneOf(&VALUES)}),
            else => std.fmt.allocPrint(self.arena, "[{s}, {s}]", .{ self.oneOf(&VALUES), self.oneOf(&VALUES) }),
        };
    }

    fn body(self: *Script, depth: usize) !void {
        for (0..self.random.intRangeAtMost(usize, 1, 3)) |_| try self.statement(depth + 1);
    }

    fn statement(self: *Script, depth: usize) error{OutOfMemory}!void {
        const simple = 7;
        const nested = 8;
        switch (self.random.uintLessThan(u8, if (depth < MAX_DEPTH) simple + nested else simple)) {
            0, 1 => try self.add("{s} = {s}", .{ self.variable(), try self.value() }),
            2, 3 => try self.probe(),
            4 => try self.add("{s} = {s} {s} {s}", .{ self.variable(), try self.value(), self.oneOf(&.{ "if", "unless" }), try self.condition() }),
            5 => try self.add("{s} {s} {s}", .{ self.variable(), self.oneOf(&.{ "||=", "&&=" }), try self.value() }),
            6 => switch (self.random.uintLessThan(u8, 3)) {
                0 => try self.add("a, b = {s}, {s}", .{ try self.value(), try self.value() }),
                1 => try self.add("{s} && ({s} = {s})", .{ try self.condition(), self.variable(), try self.value() }),
                else => try self.add("{s} ? ({s} = {s}) : ({s} = {s})", .{ try self.condition(), self.variable(), try self.value(), self.variable(), try self.value() }),
            },
            7, 8 => {
                try self.add("if {s}", .{try self.condition()});
                try self.body(depth);
                if (self.random.boolean()) {
                    try self.add("elsif {s}", .{try self.condition()});
                    try self.body(depth);
                }
                if (self.random.boolean()) {
                    try self.add("else", .{});
                    try self.body(depth);
                }
                try self.add("end", .{});
            },
            9 => {
                try self.add("case $k", .{});
                for (0..2) |k| {
                    try self.add("when {d}", .{k});
                    try self.body(depth);
                }
                if (self.random.boolean()) {
                    try self.add("else", .{});
                    try self.body(depth);
                }
                try self.add("end", .{});
            },
            10 => {
                try self.add("for {s} in {s}", .{ self.variable(), try self.list() });
                try self.body(depth);
                try self.add("end", .{});
            },
            11 => {
                try self.add("{s}.each do |{s}|", .{ try self.list(), self.oneOf(&.{ "x", "a" }) });
                try self.body(depth);
                try self.add("end", .{});
            },
            12 => {
                try self.add("begin", .{});
                try self.body(depth);
                try self.add("raise \"stop\" if {s}", .{try self.condition()});
                try self.body(depth);
                try self.add("rescue => {s}", .{self.oneOf(&.{ "e", "b" })});
                try self.body(depth);
                if (self.random.boolean()) {
                    try self.add("ensure", .{});
                    try self.body(depth);
                }
                try self.add("end", .{});
            },
            13 => {
                self.names += 1;
                const name = self.names;
                try self.add("turn{d} = 0", .{name});
                try self.add("while turn{d} < {d}", .{ name, self.random.uintLessThan(u8, 5) });
                try self.add("turn{d} += 1", .{name});
                try self.body(depth);
                try self.add("end", .{});
            },
            else => {
                self.names += 1;
                const name = self.names;
                const is_def = depth == 0 and self.random.boolean();
                if (is_def) {
                    try self.add("def f{d}(a)", .{name});
                    try self.add("b = {s}", .{self.oneOf(&VALUES)});
                    try self.add("c = {s}", .{self.oneOf(&VALUES)});
                } else try self.add("l{d} = ->({s}) do", .{ name, self.oneOf(&.{ "x", "c" }) });
                try self.body(depth);
                try self.add("end", .{});
                if (is_def) try self.add("f{d}({s})", .{ name, self.oneOf(&VALUES) }) else if (self.random.boolean()) try self.add("l{d}.call({s})", .{ name, self.oneOf(&VALUES) });
            },
        }
    }
};

/// What the linter takes the variable of each line to hold, by line.
fn claimsOf(arena: std.mem.Allocator, source: []const u8) !std.AutoHashMapUnmanaged(usize, []const u8) {
    var engine = try lint_testing.lint(testing.allocator, source, lint_testing.only("shape-mismatch"));
    defer engine.deinit();
    var claims: std.AutoHashMapUnmanaged(usize, []const u8) = .empty;
    for (engine.diagnostics.items) |finding| {
        const at = (std.mem.find(u8, finding.message, CLAIM) orelse return error.UnknownMessage) + CLAIM.len;
        const class = finding.message[at .. at + std.mem.findScalar(u8, finding.message[at..], '\'').?];
        const line = 1 + std.mem.countScalar(u8, source[0..finding.loc.offset], '\n');
        try claims.put(arena, line, try arena.dupe(u8, class));
    }
    return claims;
}

test "Shapes: what the linter says a variable holds is what it holds, on random scripts" {
    var prng: std.Random.DefaultPrng = .init(0x5a9e5);
    var claimed: usize = 0;
    for (0..SCRIPTS) |_| {
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var script: Script = .{ .arena = arena, .random = prng.random() };
        for (VARIABLES) |name| try script.add("{s} = {s}", .{ name, script.oneOf(&VALUES) });
        for (0..8) |_| try script.statement(0);
        try script.probe();

        const claims = try claimsOf(arena, script.linted.items);
        for (0..RUNS) |k| {
            const source = try std.fmt.allocPrint(arena, "seen = []; $k = {d}; {s}", .{ k, script.run.items });
            errdefer std.debug.print("with $k = {d}, in:\n{s}\n", .{ k, script.linted.items });
            var vm = try support.initVm();
            defer vm.deinit();
            errdefer if (vm.last_error) |message| std.debug.print("error: {s}\n", .{message});
            try testing.expectEqual(.ok, try support.runOn(&vm, source));
            for (vm.globals.get("seen").?.asArray().items.items) |seen| {
                const line, const class = .{ seen.asArray().items.items[0], seen.asArray().items.items[1] };
                const claim = claims.get(@trunc(line.asNumber())) orelse continue;
                errdefer std.debug.print("line {d}\n", .{line.asNumber()});
                try testing.expectEqualStrings(class.asString().chars, claim);
                claimed += 1;
            }
        }
    }
    // The linter that says nothing is never wrong
    try testing.expect(claimed > 100);
}
