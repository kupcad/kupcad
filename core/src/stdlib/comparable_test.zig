//! Comparable: a class that defines `<=>` and includes it compares with `<`, `<=`, `>`,
//! `>=`, `between?` and `clamp`, and Array's sort, min, max and minmax order its instances.

const support = @import("../test_support.zig");
const expectScripts = support.expectScripts;
const rescued = support.rescued;

const SIZE =
    \\class Size
    \\  include Comparable
    \\  attr_reader :mm
    \\  def initialize(mm)
    \\    @mm = mm
    \\  end
    \\  def <=>(other) = self.mm <=> other.mm
    \\end
    \\
;

test "Comparable: the operators, between? and clamp come from <=>" {
    try expectScripts(&.{
        .{ .src = SIZE ++ "a = Size.new(3)\nb = Size.new(5)\nr = [a < b, a <= b, a > b, a >= a, b > a, a <= a].inspect", .expected = .{ .str = "[true, true, false, true, true, true]" } },
        .{ .src = SIZE ++ "a = Size.new(3)\nb = Size.new(5)\nr = [a <=> b, b <=> a, a <=> Size.new(3)].inspect", .expected = .{ .str = "[-1, 1, 0]" } },
        .{ .src = SIZE ++ "r = [Size.new(3).between?(Size.new(1), Size.new(5)), Size.new(9).between?(Size.new(1), Size.new(5))].inspect", .expected = .{ .str = "[true, false]" } },
        .{ .src = SIZE ++ "lo = Size.new(1)\nhi = Size.new(5)\nr = [Size.new(9).clamp(lo, hi).mm, Size.new(0).clamp(lo, hi).mm, Size.new(3).clamp(lo, hi).mm]", .expected = .{ .nums = &.{ 5, 1, 3 } } },
        .{ .src = comptime rescued(SIZE ++ "Size.new(3).clamp(Size.new(5), Size.new(1))"), .expected = .{ .str = "ArgumentError: clamp needs its low bound first" } },
        // == stays as instances have it: Map keys and include? compare so, never calling a script
        .{ .src = SIZE ++ "a = Size.new(3)\nr = [a == Size.new(3), a == a].inspect", .expected = .{ .str = "[false, true]" } },
    });
}

test "Comparable: Array's sort, min, max and minmax order instances by <=>" {
    try expectScripts(&.{
        .{ .src = SIZE ++ "xs = [Size.new(5), Size.new(1), Size.new(3)]\nr = xs.sort.map { |s| s.mm }", .expected = .{ .nums = &.{ 1, 3, 5 } }, .gc_stress = true },
        .{ .src = SIZE ++ "xs = [Size.new(5), Size.new(1), Size.new(3)]\nr = [xs.min.mm, xs.max.mm, xs.minmax.map { |s| s.mm }].inspect", .expected = .{ .str = "[1, 5, [1, 5]]" } },
        .{ .src = comptime rescued(SIZE ++ "[Size.new(1), :a].max"), .expected = .{ .str = "ArgumentError: comparison of Symbol with Size failed" } },
    });
}

test "Comparable: a Data record takes it too, keeping == by its members" {
    try expectScripts(&.{
        .{ .src = "Dim = Data.define(:w)\nclass Dim\n  include Comparable\n  def <=>(other) = self.w <=> other.w\nend\nr = [Dim.new(2) < Dim.new(3), [Dim.new(3), Dim.new(1)].sort.inspect, Dim.new(2) == Dim.new(2)].inspect", .expected = .{ .str = "[true, \"[#<data Dim w=1>, #<data Dim w=3>]\", true]" } },
    });
}

test "Comparable: what is missing or wrong is told" {
    try expectScripts(&.{
        .{ .src = comptime rescued("class P\nend\nP.new < P.new"), .expected = .{ .str = "TypeError: '<' can't combine P and P" } },
        .{ .src = "class P\nend\nr = (P.new <=> P.new).inspect", .expected = .{ .str = "nil" } },
        .{ .src = comptime rescued("class N\n  include Comparable\nend\nN.new < N.new"), .expected = .{ .str = "NoMethodError: N includes Comparable but defines no <=>" } },
        .{ .src = comptime rescued("class N\n  include Comparable\nend\nN.new.between?(1, 2)"), .expected = .{ .str = "NoMethodError: N includes Comparable but defines no <=>" } },
        .{ .src = comptime rescued("class B\n  include Comparable\n  def <=>(other) = \"x\"\nend\nB.new < B.new"), .expected = .{ .str = "TypeError: B#<=> must give a Number (or nil when the two don't compare), got String" } },
        // nil from <=>: the two don't compare
        .{ .src = comptime rescued("class B\n  include Comparable\n  def <=>(other) = nil\nend\nB.new < B.new"), .expected = .{ .str = "ArgumentError: comparison of B with B failed" } },
        // An error raised in <=> is the comparison's, and rescued as any
        .{ .src = comptime rescued("class B\n  include Comparable\n  def <=>(other) = raise(\"no order\")\nend\nB.new < B.new"), .expected = .{ .str = "RuntimeError: no order" } },
    });
}
