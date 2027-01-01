//! The engine of `kupcad repl`: what stays from one input to the next, and what an input
//! that isn't finished, fails or is stopped leaves.

const std = @import("std");
const testing = std.testing;
const support = @import("../test_support.zig");
const ScriptSession = @import("session.zig").ScriptSession;
const MemoryVfs = @import("../vfs/memory.zig").MemoryVfs;
const Repl = @import("repl.zig").Repl;

const SCRIPT = "main.kup";

/// An input, and what `said` tells of it.
const Exchange = struct { []const u8, []const u8 };

/// A session begun with `source`, in place: the Repl points into it.
const Begun = struct {
    disk: MemoryVfs,
    session: ScriptSession,
    repl: Repl,

    fn begin(self: *Begun, source: []const u8) !void {
        self.disk = .init(testing.allocator);
        errdefer self.disk.deinit();
        self.session = try .init(testing.allocator, testing.io, self.disk.vfs());
        errdefer self.session.deinit();
        self.session.vm.mute_errors = true;
        _ = try self.session.workspace.addModule(SCRIPT, source);
        try self.session.workspace.linkDependencies();
        try self.session.buildReverseGraph();
        try self.session.evaluateWorkspace();
        self.repl = try .init(&self.session, SCRIPT, source);
    }

    fn deinit(self: *Begun) void {
        self.repl.deinit();
        self.session.deinit();
        self.disk.deinit();
    }

    /// What `input` came to, in a line; written in `buf`.
    fn said(self: *Begun, buf: []u8, input: []const u8) ![]const u8 {
        var out: std.Io.Writer = .fixed(buf);
        const answer = try self.repl.evaluate(input, &out);
        defer answer.deinit(testing.allocator);
        switch (answer) {
            .shown => {},
            .unfinished => try out.writeAll("unfinished"),
            .refused => |why| try out.print("refused {s}", .{why}),
            .stopped => try out.writeAll("stopped"),
            .failed => {
                const at = self.session.vm.last_error_position orelse return error.NoPosition;
                try out.print("failed {d}:{d} {s}", .{ at.line, at.column, self.session.vm.last_error.? });
            },
        }
        return out.buffered();
    }

    fn expect(self: *Begun, exchanges: []const Exchange) !void {
        for (exchanges) |exchange| {
            errdefer std.debug.print("after: {s}\n", .{exchange[0]});
            var buf: [1024]u8 = undefined;
            try testing.expectEqualStrings(exchange[1], try self.said(&buf, exchange[0]));
        }
    }
};

fn expectSession(source: []const u8, exchanges: []const Exchange) !void {
    var begun: Begun = undefined;
    try begun.begin(source);
    defer begun.deinit();
    try begun.expect(exchanges);
}

test "repl: variables and functions stay from one input to the next" {
    try expectSession("", &.{
        .{ "x = 5", "5" },
        .{ "x + 1", "6" },
        .{ "def f(a) = a + x", "nil" },
        .{ "f(2)", "7" },
        .{ "x = 10", "10" },
        .{ "f 2", "12" },
        // A method's own, as in a script
        .{ "def change\n  x = 1\nend", "nil" },
        .{ "change()", "1" },
        .{ "x", "10" },
        .{ "a, b = 1, \"two\"", "nil" },
        .{ "b", "\"two\"" },
        .{ "add = ->(n) { n + x }", "#<Proc>" },
        .{ "add.call(1)", "11" },
        .{ "# nothing", "nil" },
    });
}

test "repl: a bare name calls the function of an input before, as in a script" {
    var begun: Begun = undefined;
    try begun.begin("def scripted = 7");
    defer begun.deinit();
    try begun.disk.vfs().writeFile("lib.kup", "def one = 1\nexport { one }\n");
    try begun.expect(&.{
        .{ "def f = 8", "nil" },
        .{ "f", "8" },
        .{ "f + scripted", "15" },
        .{ "[1, 2].map { |i| i + f }", "[9, 10]" },
        .{ "def g = f * 2", "nil" },
        .{ "g", "16" },
        .{ "import { one } from \"./lib.kup\"", "nil" },
        .{ "one", "1" },
        .{ "def add(a) = a + 1", "nil" },
        .{ "add", "failed 11:1 ArgumentError: add takes 1 argument, got 0" },
        // A lambda is a value, and so is what takes a function's name over
        .{ "l = -> { 5 }", "#<Proc>" },
        .{ "l", "#<Proc>" },
        .{ "[3].map { |f| f }", "[3]" },
        .{ "f = 2", "2" },
        .{ "f", "2" },
        .{ "def f = 4", "nil" },
        .{ "f", "4" },
    });
}

test "repl: a block writes the variable of an input before, as one further up a script" {
    try expectSession("", &.{
        .{ "total = 0", "0" },
        .{ "[1, 2, 3].each { |i| total = total + i }", "[1, 2, 3]" },
        .{ "total", "6" },
        .{ "3.times do |i|\n  total += i\nend", "3" },
        .{ "total", "9" },
        // Its own parameter and its own new name stay its own
        .{ "[7].each { |total| other = total }", "[7]" },
        .{ "total", "9" },
        // A function isn't one: the block's is a new one, as in a script
        .{ "def f = 8", "nil" },
        .{ "[7].each { f = 3 }", "[7]" },
        .{ "f()", "8" },
        .{ "other", "failed 13:1 NameError: Undefined variable 'other'" },
    });
}

test "repl: classes and modules stay, opened again and nested" {
    try expectSession("", &.{
        .{ "class Lid\n  SIDES = 4\n  def initialize(w)\n    @w = w\n  end\n  def width = @w\nend", "nil" },
        .{ "lid = Lid.new(3)", "#<Lid>" },
        .{ "class Lid\n  def area = @w * @w\nend", "nil" },
        .{ "lid.area + lid.width", "12" },
        .{ "class Cap < Lid\n  def width = super() + 1\nend", "nil" },
        .{ "Cap.new(2).width + Cap.new(2).area", "7" },
        .{ "module Parts\n  GAP = 2\n  module Small\n    class Pin\n      def size = GAP + 1\n      class Head\n        def size = GAP * 10\n      end\n    end\n  end\nend", "nil" },
        .{ "Parts::Small::Pin.new.size", "3" },
        .{ "Parts::Small::Pin::Head.new.size", "20" },
        // Each level opened again, with what is in it already
        .{ "module Parts\n  module Small\n    class Pin\n      def twice = self.size * GAP\n    end\n    class Peg < Pin\n    end\n  end\n  def self.gap = GAP\nend", "nil" },
        .{ "Parts::Small::Pin.new.twice", "6" },
        .{ "Parts::Small::Peg.new.twice", "6" },
        .{ "Parts.gap", "2" },
        .{ "Parts::GAP + Lid::SIDES", "6" },
    });
}

test "repl: an input that isn't finished says so until it is" {
    try expectSession("", &.{
        .{ "def f(a)", "unfinished" },
        .{ "def f(a)\n  a * 2", "unfinished" },
        .{ "def f(a)\n  a * 2\nend", "nil" },
        .{ "module A\n  class B\n    def c\n      1\n    end\n  end", "unfinished" },
        .{ "[1,", "unfinished" },
        .{ "f(", "unfinished" },
        .{ "f(1 +", "unfinished" },
        .{ "{ a: 1,", "unfinished" },
        .{ "x =", "unfinished" },
        .{ "3.times do |i|", "unfinished" },
        .{ "->(n) {", "unfinished" },
        .{ "\"to #{f(1)", "unfinished" },
        .{ "\"open", "unfinished" },
        .{ "'open", "unfinished" },
        .{ "<<~TEXT\n  a", "unfinished" },
        // Wrong whatever comes next
        .{ "x = )", "refused 4:5: Invalid expression starting with ')' [invalid-expression]" },
        .{ "x = [1, 2 3]", "refused 4:11: Expected ']', but found '3' [unexpected-token]" },
        .{ "end", "refused 4:1: Invalid expression starting with 'end' [invalid-expression]" },
        .{ "f(3)", "6" },
    });
}

test "repl: an input that fails ends there, and what was before stays" {
    try expectSession("", &.{
        .{ "x = 5", "5" },
        .{ "x = 6; y = x + nil; x = 7", "failed 2:16 TypeError: '+' can't combine Number and nil" },
        .{ "x", "6" },
        .{ "cube = 1", "refused 4:1: 'cube' is a built-in and can't be assigned [builtin-redefined]" },
        .{ "nope", "failed 4:1 NameError: Undefined variable 'nope'" },
        .{ "begin\n  raise \"a\"\nrescue => e\n  e.message\nend", "\"a\"" },
        .{ "raise \"b\"", "failed 10:1 RuntimeError: b" },
        .{ "x", "6" },
    });
}

test "repl: a value whose inspect fails fails its input alone" {
    var begun: Begun = undefined;
    try begun.begin("class P\n  def inspect = 5\nend\nclass Q\n  def inspect = \"Q!\"\nend");
    defer begun.deinit();
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try testing.expectEqual(.failed, std.meta.activeTag(try begun.repl.evaluate("P.new", &out.writer)));
    try testing.expectEqualStrings("TypeError: P#inspect must return a String, got Number", begun.session.vm.last_error.?);
    try begun.expect(&.{.{ "Q.new", "Q!" }});
}

test "repl: the script begun with is there, and its code placed at its own lines" {
    try expectSession("width = 40\ndef area(h)\n  raise \"no height\" if h <= 0\n  width * h\nend\npart = cube(width, 2, 2)\n", &.{
        .{ "width", "40" },
        .{ "area(2)", "80" },
        .{ "part.volume", "160" },
        .{ "area(0)", "failed 3:3 RuntimeError: no height" },
        .{ "width = 1", "1" },
        .{ "area(2)", "2" },
        .{ "nope", "failed 13:1 NameError: Undefined variable 'nope'" },
    });
}

test "repl: an input imports the script's neighbours, again too" {
    var begun: Begun = undefined;
    try begun.begin("");
    defer begun.deinit();
    try begun.disk.vfs().writeFile("lib.kup", "def twice(n) = n * 2\nSIZE = 3\nexport { twice, SIZE }\n");
    try begun.expect(&.{
        .{ "import { twice, SIZE } from \"./lib.kup\"", "nil" },
        .{ "twice(SIZE)", "6" },
        .{ "import { twice, SIZE } from \"./lib.kup\"", "nil" },
        .{ "n = 1", "1" },
        .{ "import { SIZE as n } from \"./lib.kup\"", "nil" },
        .{ "n", "3" },
    });
}

test "repl: a shape is shown without being built" {
    var begun: Begun = undefined;
    try begun.begin("");
    defer begun.deinit();
    try begun.expect(&.{
        .{ "part = cube(4) - sphere(1)", "#<Solid>" },
        .{ "part", "#<Solid>" },
    });
    try testing.expectEqual(@as(usize, 0), begun.session.vm.dag_cache.count());
    try begun.expect(&.{.{ "part.volume > 50", "true" }});
    try testing.expect(begun.session.vm.dag_cache.count() > 0);
}

test "repl: each input has the time limit to itself, and the next one runs" {
    var begun: Begun = undefined;
    try begun.begin("");
    defer begun.deinit();
    begun.session.vm.setTimeLimit(200);
    var buf: [1024]u8 = undefined;
    for (0..2) |_| {
        const said = try begun.said(&buf, "while true\nend");
        try testing.expect(std.mem.find(u8, said, "Time limit: ") != null);
        try begun.expect(&.{.{ "1 + 1", "2" }});
    }
}

/// Stops what runs of `session` once `started`.
fn stopOnce(session: *ScriptSession, started: *const std.atomic.Value(bool)) void {
    while (!started.load(.acquire)) std.atomic.spinLoopHint();
    session.cancel();
}

var loop_started: std.atomic.Value(bool) = .init(false);

fn noteStarted(_: *@import("../vm/vm.zig").VM, _: []const u8) void {
    loop_started.store(true, .release);
}

test "repl: an input stopped from another thread ends, and the session goes on" {
    var begun: Begun = undefined;
    try begun.begin("x = 5");
    defer begun.deinit();
    begun.session.vm.host.print_handler = noteStarted;
    loop_started.store(false, .release);
    const stopping = try std.Thread.spawn(.{}, stopOnce, .{ &begun.session, &loop_started });
    defer stopping.join();
    try begun.expect(&.{
        .{ "begin\n  puts 1\n  while true\n  end\nrescue => e\n  1\nend", "stopped" },
        .{ "x", "5" },
        .{ "cube(2).volume", "8" },
    });
}
