//! A debug run computes what any other does: the same scripts compiled with stops and
//! without, and stepped through at every one.

const std = @import("std");
const testing = std.testing;
const chunk = @import("../vm/chunk.zig");
const verifier = @import("../vm/verifier.zig");
const Document = @import("../frontend/document.zig").Document;
const Compiler = @import("../compiler/compiler.zig").Compiler;
const fuzz_corpus = @import("../frontend/fuzz_corpus.zig");
const support = @import("../test_support.zig");
const debug_pair = @import("debug_pair.zig");

/// Statements where a statement list is not simple.
const PAIRS = [_][]const u8{
    "begin\n  a = 1\n  raise 'x'\nrescue ArgumentError, TypeError => e\n  a = 2\nrescue => e\n  a = 3\nend\nputs a",
    "def f(n)\n  return n if n > 1\n  n + 1\nensure\n  puts 'out'\nend\nputs f(1), f(2)",
    "def f\n  begin\n    yield\n  ensure\n    puts 'in'\n  end\nend\nf { puts 1 }\nbegin\n  f { raise 'y' }\nrescue => e\n  puts e.message\nend",
    "r = [1, 2, 3].each { |x| break x * 2 if x == 2 }\nputs r\nputs [1, 2, 3].map { |x| next 0 if x == 2; x }",
    "i = 0\nr = while true\n  i += 1\n  next if i < 3\n  break i\nend\nputs r\ni -= 1 while i > 0\nputs i\ni += 1 until i == 4\nputs i",
    "m = { a: 1, b: 2 }\nfor k, v in m\n  puts k, v\nend\nfor x in 1..3\n  next if x == 2\n  puts x\nend",
    "class P\n  attr_accessor :x\n  SIZE = 3\n  def initialize(x) = @x = x\n  def self.make = P.new(SIZE)\n  class << self\n    def two = 2\n  end\nend\nputs P.make.x, P.two, P::SIZE",
    "module M\n  def hi = \"hi #{name}\"\nend\nclass N\n  include M\n  def name = 'n'\nend\nputs N.new.hi",
    "x = 5\ny = case x\nwhen 1, 2 then 'low'\nwhen 3..6 then 'mid'\nelse 'high'\nend\nputs y\nputs(if x > 3 then 'a' else 'b' end)",
    "f = ->(a, b = 2, *c, k: 1, **o) { a + b + c.length + k + o.length }\nputs f.call(1), f.call(1, 2, 3, k: 4, z: 5)\ndef g((a, b), c) = a + b + c\nputs [[[1, 2], 3]].map { |(p, q), s| p + q + s }",
    "def deep(n) = n == 0 ? 0 : 1 + deep(n - 1)\nputs deep(50)\nputs [3, 1, 2].sort { |a, b| b <=> a }.join(',')",
    "a, (b, *c) = 1, [2, 3, 4]\nputs a, b, c.length\na ||= 5\nh = {}\nh[:k] ||= 7\nputs h[:k]\nputs a&.to_s",
    "assert_raises(ArgumentError) do\n  x = 1\n  raise ArgumentError, 'no'\nend\nputs 'done'",
    "def f = raise('boom')\nbegin\n  [1].each { |x| f() }\nensure\n  puts 'last'\nend",
};

test "debug compile: places where a statement list is not simple run the same, stepped through or not" {
    for (PAIRS) |source| try debug_pair.expectSame(source, .{});
}

test "debug compile: test blocks run the same" {
    try debug_pair.expectSame("a = 1\ntest(\"one\") do\n  assert(a == 1)\n  next\nend\ntest(\"two\") do\n  raise 'no'\nend\nputs a", .{ .compile_tests = true });
}

test "debug compile: the corpus's programs run the same, stepped through or not" {
    for (fuzz_corpus.CORPUS) |source| try debug_pair.expectSame(source, .{ .instructions = 20_000, .evaluates_geometry = false });
}

test "debug compile: a budget ends both runs at the same statement" {
    const source = "i = 0\nwhile true\n  i += 1\n  [1, 2].each { |x| i += x }\nend";
    for (200..260) |limit| try debug_pair.expectSame(source, .{ .instructions = limit });
}

test "debug compile: a normal run's code has no stop, and a debug run's is that code with them" {
    for (PAIRS) |source| {
        var doc = try Document.parse(testing.allocator, source);
        defer doc.deinit();
        var vm = try support.initVm();
        defer vm.deinit();
        var normal: chunk.Chunk = .init();
        defer normal.free(testing.allocator);
        try debug_pair.compile(&vm, &doc, &normal, null);
        var debugging: @import("../vm/debugging.zig").Debugging = .init(testing.allocator, testing.io);
        defer debugging.deinit();
        var stopped: chunk.Chunk = .init();
        defer stopped.free(testing.allocator);
        try debug_pair.compile(&vm, &doc, &stopped, &debugging);
        errdefer std.debug.print("{s}\n", .{source});
        try expectSameCode(&normal, &stopped);
        try verifier.verifyChunk(testing.allocator, &stopped);
    }
}

/// `stopped` is `normal` and its stops, in each function's chunk.
fn expectSameCode(normal: *const chunk.Chunk, stopped: *const chunk.Chunk) !void {
    try testing.expect(normal.debug == null);
    var at: usize = 0;
    var stops: usize = 0;
    var with: usize = 0;
    while (with < stopped.code.items.len) {
        const op: chunk.OpCode = @fromBackingInt(stopped.code.items[with]);
        const size = stopped.instructionSize(with);
        defer with += size;
        if (op == .op_stop) {
            stops += 1;
            continue;
        }
        try testing.expectEqual(normal.code.items[at], stopped.code.items[with]);
        try testing.expectEqual(normal.instructionSize(at), size);
        try testing.expect(op != .op_stop);
        try testing.expectEqual(normal.getOffset(at), stopped.getOffset(with)); // an error is placed the same
        at += size;
    }
    try testing.expectEqual(normal.code.items.len, at);
    // An `attr_reader`'s method has no statement
    try testing.expect(stops > 0 or normal.code.items.len < 16);
    try testing.expectEqual(normal.constants.items.len, stopped.constants.items.len);
    for (normal.constants.items, stopped.constants.items) |a, b| {
        if (!a.isFunction()) continue;
        try expectSameCode(@ptrCast(@alignCast(a.asFunction().chunk.?)), @ptrCast(@alignCast(b.asFunction().chunk.?)));
    }
}
