//! Data: record classes Data.define makes, their records made, read, compared, hashed,
//! printed and copied with changes, and never changed in place.

const support = @import("../test_support.zig");
const expectScripts = support.expectScripts;
const rescued = support.rescued;

const POINT = "Point = Data.define(:x, :y)\n";

test "Data: a record is made by position or by keyword and read by member" {
    try expectScripts(&.{
        .{ .src = POINT ++ "a = Point.new(1, 2)\nb = Point.new(x: 3, y: 4)\nr = [a.x, a.y, b.x, b.y]", .expected = .{ .nums = &.{ 1, 2, 3, 4 } }, .gc_stress = true },
        .{ .src = POINT ++ "r = [Point.members, Point.new(1, 2).members, Point.new(1, 2).to_h].inspect", .expected = .{ .str = "[[:x, :y], [:x, :y], {x: 1, y: 2}]" }, .gc_stress = true },
        .{ .src = "Empty = Data.define\nr = Empty.new.inspect", .expected = .{ .str = "#<data Empty>" } },
        // One member holding a Map of Symbol keys is given by keyword
        .{ .src = "Cfg = Data.define(:opts)\nr = Cfg.new(opts: { a: 1 }).opts[:a]", .expected = .{ .num = 1 } },
    });
}

test "Data: records of one class are equal by their members, as Map keys too" {
    try expectScripts(&.{
        .{ .src = POINT ++ "r = [Point.new(1, 2) == Point.new(x: 1, y: 2), Point.new(1, 2) == Point.new(2, 1), Point.new([1], { a: 1 }) == Point.new([1], { a: 1 })].inspect", .expected = .{ .str = "[true, false, true]" } },
        // Another class with the same members is another kind of value
        .{ .src = POINT ++ "Pair = Data.define(:x, :y)\nr = Point.new(1, 2) == Pair.new(1, 2)", .expected = .{ .boolean = false } },
        .{ .src = POINT ++ "m = { Point.new(1, 2) => :here }\nr = [m[Point.new(1, 2)], [Point.new(1, 2), Point.new(1, 2), Point.new(0, 0)].uniq.size].inspect", .expected = .{ .str = "[:here, 2]" }, .gc_stress = true },
    });
}

test "Data: a record prints its class and members, and with makes a changed copy" {
    try expectScripts(&.{
        .{ .src = POINT ++ "r = \"#{Point.new(1, [2])} #{Point.new(\"a\", nil).inspect}\"", .expected = .{ .str = "#<data Point x=1, y=[2]> #<data Point x=\"a\", y=nil>" } },
        // Nameless until a constant holds it
        .{ .src = "r = Data.define(:k).new(1).inspect", .expected = .{ .str = "#<data k=1>" } },
        .{ .src = POINT ++ "a = Point.new(1, 2)\nb = a.with(y: 5)\nr = [a, b, a.with].inspect", .expected = .{ .str = "[#<data Point x=1, y=2>, #<data Point x=1, y=5>, #<data Point x=1, y=2>]" }, .gc_stress = true },
    });
}

test "Data: a record never changes: setting a member is a FrozenError" {
    try expectScripts(&.{
        .{ .src = comptime rescued(POINT ++ "a = Point.new(1, 2)\na.x = 3"), .expected = .{ .str = "FrozenError: can't set x of a Point: a Data value never changes; with(x: ...) makes a changed copy" } },
        // From its own method too
        .{ .src = comptime rescued(POINT ++ "class Point\n  def move\n    @x = 9\n  end\nend\nPoint.new(1, 2).move"), .expected = .{ .str = "FrozenError: can't set x of a Point: a Data value never changes; with(x: ...) makes a changed copy" } },
        .{ .src = POINT ++ "a = Point.new(1, 2)\nbegin\n  a.x = 3\nrescue FrozenError\nend\nr = a.x", .expected = .{ .num = 1 } },
    });
}

test "Data: a record class takes methods, reopened or as a subclass's superclass" {
    try expectScripts(&.{
        .{ .src = POINT ++ "class Point\n  def dist = Math.hypot(self.x, self.y)\nend\nr = Point.new(3, 4).dist", .expected = .{ .num = 5 } },
        // `class X < Data.define(...)`: the subclass has the members and is a record class
        .{ .src = "class Bearing < Data.define(:d, :outer, :width)\n  def area = (self.outer - self.d) * self.width\nend\nb = Bearing.new(8, 22, 7)\nr = [b.area, Bearing.members, b.inspect, b == Bearing.new(8, 22, 7)].inspect", .expected = .{ .str = "[98, [:d, :outer, :width], \"#<data Bearing d=8, outer=22, width=7>\", true]" }, .gc_stress = true },
        .{ .src = comptime rescued("class B < Data.define(:a)\nend\nb = B.new(1)\nb.a = 2"), .expected = .{ .str = "FrozenError: can't set a of a B: a Data value never changes; with(a: ...) makes a changed copy" } },
    });
}

test "Data: what a script gets wrong is told by name" {
    try expectScripts(&.{
        .{ .src = comptime rescued(POINT ++ "Point.new(1)"), .expected = .{ .str = "ArgumentError: Point.new is missing :y (it takes x, y)" } },
        .{ .src = comptime rescued(POINT ++ "Point.new(1, 2, 3)"), .expected = .{ .str = "ArgumentError: Point.new takes 2 members (x, y), got 3" } },
        .{ .src = comptime rescued(POINT ++ "Point.new(x: 1)"), .expected = .{ .str = "ArgumentError: Point.new is missing :y" } },
        .{ .src = comptime rescued(POINT ++ "Point.new(x: 1, y: 2, z: 3)"), .expected = .{ .str = "ArgumentError: Point has no member :z (its members: x, y)" } },
        .{ .src = comptime rescued(POINT ++ "Point.new(1, 2).with(z: 1)"), .expected = .{ .str = "ArgumentError: Point has no member :z (its members: x, y)" } },
        .{ .src = comptime rescued(POINT ++ "Point.new(1, 2).with(1)"), .expected = .{ .str = "ArgumentError: with takes the members to change as keywords: with(x: 1)" } },
        .{ .src = comptime rescued("Data.define(:X)"), .expected = .{ .str = "ArgumentError: Data.define: 'X' is no member name (a lower-case name, as a method's)" } },
        .{ .src = comptime rescued("Data.define(:a, \"a\")"), .expected = .{ .str = "ArgumentError: Data.define: :a is named twice" } },
        .{ .src = comptime rescued("Data.define(1)"), .expected = .{ .str = "TypeError: Data.define takes Symbols, got Number for member 1" } },
        .{ .src = comptime rescued("Data.new"), .expected = .{ .str = "NoMethodError: Data has no new of its own: Data.define(:a, :b) makes a record class, whose new makes records" } },
        .{ .src = comptime rescued(POINT ++ "Point.define(:q)"), .expected = .{ .str = "NoMethodError: define is Data's: Data.define(:a, :b) makes a record class" } },
    });
}
