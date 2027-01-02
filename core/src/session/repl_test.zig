//! The engine of `kupcad repl`: what stays from one input to the next, and what an input
//! that isn't finished, fails or is stopped leaves.

const std = @import("std");
const testing = std.testing;
const support = @import("../test_support.zig");
const ScriptSession = @import("session.zig").ScriptSession;
const MemoryVfs = @import("../vfs/memory.zig").MemoryVfs;
const repl_mod = @import("repl.zig");
const Repl = repl_mod.Repl;
const EarlierNames = @import("../core/earlier_names.zig").EarlierNames;
const VM = @import("../vm/vm.zig").VM;
const examples = @import("examples");
const program = @import("../frontend/fuzz_program.zig");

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
        try self.disk.vfs().writeFile("lib.kup", LIB);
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
        // ... for good: a script's bare `f` after both is the variable, a def in it or not
        .{ "def f = 4", "nil" },
        .{ "f", "#<Proc>" },
        .{ "f()", "4" },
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

fn noteStarted(_: *VM, _: []const u8) void {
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

/// The module CUT_SCRIPTS import.
const LIB = "add = ->(a) { a + 1 }\nsize = 10\ndef six(n = 0) = 6 + n\nclass Foo\nend\nkind = Foo\nexport { add, size, six, kind }\n";

/// What mustn't depend on where a script is cut into inputs, besides the examples.
const CUT_SCRIPTS = [_][]const u8{
    // A name further up is a variable or a function, whatever follows it
    "x = 5\npts = [1, 2]\na = x -1\nb = pts [0]\nc = x *2\nd = (x) + 1\ne = x [0] rescue 7\n",
    "def show(*a) = a.inspect\na = show -1\nb = show [1]\nc = show\nd = show (1 + 2) * 3\n",
    "def f = 8\na = f\nb = f + 1\nc = [f, -f]\nd = \"#{f}\"\ne = f if f > 3\nf = 2\ng = f -1\n",
    "def f = 1\na = f\ndef f = 2\nb = f\n",
    "a = 1\nb = 2\nt = a; a = b; b = t\na, b = b, a\nc = a; a = 9\n",
    "n = 0\n[1, 2].each { |i| n += i }\n3.times do |i|\n  n = n * 2\n  m = n\nend\nn ||= 7\nn &&= n + 1\n",
    "i = 0\nwhile i < 3\n  i += 1\n  next if i == 2\n  last = i\nend\nfor j in 1..3\n  i += j\nend\n",
    "r = begin\n  raise \"no\"\nrescue => e\n  e.message\nensure\n  done = true\nend\ns = e.message\n",
    "add = ->(a) { a + by }\nby = 2\nx = add.call(1)\nby = 5\ny = add.call(1)\n",
    "def outer(v)\n  by = 100\n  v + by\nend\nby = 1\nx = outer(by)\n",
    "A = 2\nclass P\n  B = A * 2\n  @@made = 0\n  def initialize\n    @@made += 1\n  end\n  def self.made = @@made\nend\nP.new\nclass P\n  def b = B\nend\nx = P.made\ny = P.new.b\nz = P::B\n",
    "module M\n  module N\n    K = 3\n    def self.k = K\n  end\n  def self.n = N.k\nend\nx = M.n + M::N::K\n",
    "$g = 1\ndef bump = $g += 1\nbump\nx = $g\n",
    "t = <<~TEXT\n  one\n\n    two\nTEXT\nu = [\n  1,\n\n  2\n]\nv = { a: 1,\n  \"b\" => 2 }\n",
    "x = [3, 1, 2]\n  .sort\n  # the largest first\n  .reverse\n  &.first\ny = case x\nwhen 3 then \"three\"\nelse \"other\"\nend\n",
    "def make\n  def inc(n = 0) = n + 1\n  inc\nend\nstep = make\na = step.call(1)\nb = step\n",
    "x = 5\ndef x(a) = a\ny = x\nz = x -1 rescue \"a variable\"\n",
    "def f = 8\nf, g = 1, 2\nh = f\n",
    "def f = 8\nf ||= 1\ng = f\n",
    // A class body's variables are none of the script's
    "v = 9\nclass C\n  v = 7\n  A = v -1\n  def size = v\nend\na = v -1\nmodule M\n  w = 3\nend\ndef w(n) = n\nb = w -1\nc = C.new.size\n",
    // What is imported is read, or called, by its bare name as by any other
    "import { add, size, six, kind } from \"./lib.kup\"\na = add.call(2)\nb = add\nc = size\nd = size - 1\ne = six\nf = six -1\ng = kind\nh = size -1 rescue 3\n",
    "import { size, add as plus } from \"./lib.kup\"\n[1].each { size = 9 }\na = size\nsize = 4\n[1].each { size = 9 }\nb = size -1\ndef f = plus\nc = f.call(1)\n",
    // Assigned where the run didn't go, a name is a variable from there on all the same
    "if false\n  x = 1\n  def f = 3\nend\n[1, 2].each { |i| x = i }\na = x\ndef g = 1\ng = 2 if false\nb = g\n",
    "x = if false\n  1\nelsif true\n  2\nelse\n  3\nend\ny = x unless x == 2\na, *c = 1, 3, 4\n",
};

fn ignorePrint(_: *VM, _: []const u8) void {}

/// The top-level names of `vm`, each as `inspect` shows it, in the order of their names.
fn variablesOf(vm: *VM) ![]u8 {
    var names: EarlierNames = .{};
    defer names.deinit(testing.allocator);
    try vm.nameTopLevel(null, null, testing.allocator, &names);
    var sorted: std.ArrayList([]const u8) = .empty;
    defer sorted.deinit(testing.allocator);
    var all = names.kinds.iterator();
    while (all.next()) |entry| {
        // Assigned in code that didn't run, it has no value
        if (vm.globals.contains(entry.key_ptr.*)) try sorted.append(testing.allocator, entry.key_ptr.*);
    }
    std.mem.sort([]const u8, sorted.items, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.before);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer out.deinit();
    for (sorted.items) |name| {
        try out.writer.print("{s} = ", .{name});
        try vm.writeInspect(vm.globals.get(name).?, &out.writer);
        try out.writer.writeByte('\n');
    }
    return out.toOwnedSlice();
}

/// Types `source` into `repl` a line at a time, as it would be pasted, up to an input that
/// fails as it runs. Whether none did.
fn paste(repl: *Repl, source: []const u8) !bool {
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        try input.appendSlice(testing.allocator, line);
        if (lines.peek()) |following| if (repl_mod.goesOn(following)) {
            try input.append(testing.allocator, '\n');
            continue;
        };
        var shown: std.Io.Writer.Discarding = .init(&.{});
        const answer = try repl.evaluate(input.items, &shown.writer);
        defer answer.deinit(testing.allocator);
        switch (answer) {
            .shown => input.clearRetainingCapacity(),
            .unfinished => try input.append(testing.allocator, '\n'),
            .refused => |why| {
                std.debug.print("{s}\n{s}\n", .{ input.items, why });
                return error.TestUnexpectedResult;
            },
            .failed => return false,
            .stopped => return error.TestUnexpectedResult,
        }
    }
    try testing.expectEqual(@as(usize, 0), input.items.len);
    return true;
}

/// Instructions a script compared may take; one that takes more is left out, as each input
/// has a budget of its own.
const PARITY_INSTRUCTIONS = 200_000;

/// `source` typed a line at a time leaves the variables, and ends in the error, that it does
/// run whole. Whether it was compared: one that doesn't compile, or goes on too long, isn't.
pub fn expectSameTyped(source: []const u8) !bool {
    var whole = try support.initVm();
    defer whole.deinit();
    whole.host.print_handler = ignorePrint;
    whole.mute_errors = true;
    whole.evaluates_geometry = false;
    var files: MemoryVfs = .init(testing.allocator);
    defer files.deinit();
    try files.vfs().writeFile("lib.kup", LIB);
    whole.vfs = files.vfs();
    whole.hooks.setLimit(PARITY_INSTRUCTIONS);
    const result = support.runOn(&whole, source) catch |err| return if (err == error.OutOfMemory) err else false;
    if (result != .ok and result != .runtime_error) return false;
    const expected = try variablesOf(&whole);
    defer testing.allocator.free(expected);

    var begun: Begun = undefined;
    try begun.begin("");
    defer begun.deinit();
    begun.session.vm.host.print_handler = ignorePrint;
    begun.session.vm.evaluates_geometry = false;
    begun.session.vm.hooks.setLimit(PARITY_INSTRUCTIONS);
    try testing.expectEqual(result == .ok, try paste(&begun.repl, source));
    if (result != .ok) try testing.expectEqualStrings(whole.last_error orelse "", begun.session.vm.last_error orelse "");
    const typed = try variablesOf(&begun.session.vm);
    defer testing.allocator.free(typed);
    try testing.expectEqualStrings(expected, typed);
    return true;
}

test "repl: a script typed a line at a time leaves what it does run whole" {
    for (CUT_SCRIPTS) |source| {
        errdefer std.debug.print("script:\n{s}\n", .{source});
        try testing.expect(try expectSameTyped(source));
    }
}

test "repl: every example typed a line at a time leaves what it does run whole" {
    inline for (examples.names) |name| {
        errdefer std.debug.print("example: {s}\n", .{name});
        try testing.expect(try expectSameTyped(@embedFile("example/" ++ name)));
    }
}

/// Generated programs a plain test run compares.
const PLAIN_PROGRAMS = 60;

test "repl: generated programs typed a line at a time leave what they do run whole" {
    var compared: usize = 0;
    for (0..PLAIN_PROGRAMS) |seed| {
        var prng = std.Random.DefaultPrng.init(seed);
        const source = try program.generate(testing.allocator, .{ .random = prng.random() });
        defer testing.allocator.free(source);
        errdefer std.debug.print("seed {d}:\n{s}\n", .{ seed, source });
        if (try expectSameTyped(source)) compared += 1;
    }
    try testing.expect(compared > PLAIN_PROGRAMS / 4);
}

test "repl: a step out of one input's end doesn't stop in the next" {
    var begun: Begun = undefined;
    try begun.begin("");
    defer begun.deinit();
    const vm = &begun.session.vm;
    const Pauses = struct {
        var count: usize = 0;
        fn step(paused: *VM) void {
            count += 1;
            paused.debugging.?.goOn(paused, .step_in, .line);
        }
    };
    Pauses.count = 0;
    vm.debugger_handler = Pauses.step;
    // Stepped from its call on, as a script's is
    try begun.expect(&.{.{ "def f\n  debugger\n  1\n  2\nend", "nil" }});
    try begun.expect(&.{.{ "f", "2" }});
    const stepped = Pauses.count;
    try testing.expect(stepped >= 3);
    try begun.expect(&.{.{ "1 + 1", "2" }});
    try testing.expectEqual(stepped, Pauses.count);
}

test "repl: an input past the memory limit fails, and the next one runs" {
    var begun: Begun = undefined;
    try begun.begin("kept = [1, 2]");
    defer begun.deinit();
    begun.session.vm.setMemoryLimit(4 * 1024 * 1024);
    var buf: [1024]u8 = undefined;
    for (0..3) |_| {
        const said = try begun.said(&buf, "xs = []\nwhile true\n  xs.push(\"item #{xs.length}\")\nend");
        try testing.expect(std.mem.find(u8, said, "memory") != null);
        try begun.expect(&.{ .{ "xs = nil", "nil" }, .{ "kept.length", "2" } });
    }
}

test "repl: the lines that go on with the input before them" {
    for ([_][]const u8{ ".translate(1, 0, 0)", "  .fillet(1)", "&.area", "# a note", "\t.volume\r" }) |line| try testing.expect(repl_mod.goesOn(line));
    // A command alone is a dot; a range is a value of its own
    for ([_][]const u8{ "", ".", "..5", "...5", "a.b", "1", "& 1" }) |line| try testing.expect(!repl_mod.goesOn(line));
}
