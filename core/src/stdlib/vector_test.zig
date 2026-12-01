//! Vector: making one, its arithmetic and measures, how it compares and prints, and the
//! built-ins that take one where they take `[x, y, z]`.

const std = @import("std");
const support = @import("../test_support.zig");
const rescued = support.rescued;
const Case = support.ScriptCase;

fn says(comptime src: []const u8, comptime expected: []const u8) Case {
    return .{ .src = src, .expected = .{ .str = expected } };
}

test "Vector: made of two or three numbers, an Array of them, or another Vector" {
    try support.expectScripts(&.{
        says("r = Vector.new(1, 2, 3).inspect", "Vector(1, 2, 3)"),
        says("r = Vector.new(3, 4).inspect", "Vector(3, 4)"),
        says("r = Vector.new([1.5, -2, 0]).inspect", "Vector(1.5, -2, 0)"),
        says("r = Vector.new([3, 4]).inspect", "Vector(3, 4)"),
        says("v = Vector.new(1, 2)\nr = (Vector.new(v) == v).inspect", "true"),
        says("r = [Vector::X, Vector::Y, Vector::Z, Vector::ZERO].inspect", "[Vector(1, 0, 0), Vector(0, 1, 0), Vector(0, 0, 1), Vector(0, 0, 0)]"),
        says("v = Vector.new(1, 2, 3)\nr = [v.class == Vector, v.is_a?(Vector), v.is_a?(Array), v.respond_to?(:dot)].inspect", "[true, true, false, true]"),
        says(comptime rescued("Vector.new(1)"), "ArgumentError: Vector.new takes two or three numbers (x, y, z), or an Array of them, got 1 argument"),
        says(comptime rescued("Vector.new(1, 2, 3, 4)"), "ArgumentError: Vector.new takes two or three numbers (x, y, z), or an Array of them, got 4 arguments"),
        says(comptime rescued("Vector.new"), "ArgumentError: Vector.new takes two or three numbers (x, y, z), or an Array of them, got 0 arguments"),
        says(comptime rescued("Vector.new(\"a\", 2)"), "TypeError: Vector.new expects a number for x, got String"),
        says(comptime rescued("Vector.new([1])"), "ValueError: Vector.new expects the vector to have 2 to 3 numbers, got 1"),
        says(comptime rescued("Vector.new([1, 2, 3, 4])"), "ValueError: Vector.new expects the vector to have 2 to 3 numbers, got 4"),
        says(comptime rescued("Vector.new(1, Number::INFINITY)"), "ValueError: Vector.new expects a finite number for y, got Infinity"),
        says(comptime rescued("Vector.new(:x)"), "TypeError: Vector.new expects a Vector or an Array of numbers for the vector, got Symbol"),
    });
}

test "Vector: its numbers by name, by index and as an Array" {
    try support.expectScripts(&.{
        says("v = Vector.new(1, 2, 3)\nr = [v.x, v.y, v.z, v.size, v.to_a].inspect", "[1, 2, 3, 3, [1, 2, 3]]"),
        // One of two numbers lies in the XY plane: its z is 0, and it has no third
        says("v = Vector.new(3, 4)\nr = [v.x, v.y, v.z, v.size, v.to_a].inspect", "[3, 4, 0, 2, [3, 4]]"),
        says("v = Vector.new(1, 2, 3)\nr = [v[0], v[1], v[2], v[3], v[-1], v[-3], v[-4], v[0.5]].inspect", "[1, 2, 3, nil, 3, 1, nil, nil]"),
        says("v = Vector.new(3, 4)\nr = [v[1], v[2], v[-1]].inspect", "[4, nil, 4]"),
        says(comptime rescued("Vector.new(1, 2)[\"x\"]"), "TypeError: a Vector is indexed by a number, got String"),
        // Never changed once made
        says(comptime rescued("v = Vector.new(1, 2)\n  v[0] = 5"), "TypeError: Vector doesn't support index assignment ([]=)"),
    });
}

test "Vector: sums, differences and scaling, with an Array on either side" {
    try support.expectScripts(&.{
        says("a = Vector.new(1, 2, 3)\nb = Vector.new(4, 5, 6)\nr = [a + b, a - b, a * 2, 2 * a, a / 2, -a, +a].inspect", "[Vector(5, 7, 9), Vector(-3, -3, -3), Vector(2, 4, 6), Vector(2, 4, 6), Vector(0.5, 1, 1.5), Vector(-1, -2, -3), Vector(1, 2, 3)]"),
        // An Array of numbers is a point too: it used to be the only one, and `+` joined two
        says("a = Vector.new(1, 2, 3)\nr = [a + [1, 1, 1], [1, 1, 1] + a, [1, 1, 1] - a, a - [1, 1, 1]].inspect", "[Vector(2, 3, 4), Vector(2, 3, 4), Vector(0, -1, -2), Vector(0, 1, 2)]"),
        says("r = ([1, 2] + [3, 4]).inspect", "[1, 2, 3, 4]"),
        // Two and three numbers: the one of two has z 0, and the result has three
        says("r = [Vector.new(3, 4) + Vector.new(1, 2, 3), Vector.new(1, 2, 3) - [1, 1], Vector.new(3, 4) + [1, 1]].inspect", "[Vector(4, 6, 3), Vector(0, 1, 3), Vector(4, 5)]"),
        // No component is -0
        says("r = (-Vector.new(0, 1)).inspect", "Vector(0, -1)"),
        says("a = Vector.new(1, 2)\nb = a\na += [1, 1]\nr = [a, b].inspect", "[Vector(2, 3), Vector(1, 2)]"),
        says(comptime rescued("Vector.new(1, 2) * Vector.new(1, 2)"), "TypeError: '*' can't combine Vector and Vector"),
        says(comptime rescued("Vector.new(1, 2) + 1"), "TypeError: '+' can't combine Vector and Number"),
        says(comptime rescued("1 - Vector.new(1, 2)"), "TypeError: '-' can't combine Number and Vector"),
        says(comptime rescued("2 / Vector.new(1, 2)"), "TypeError: '/' can't combine Number and Vector"),
        says(comptime rescued("Vector.new(1, 2) < Vector.new(1, 3)"), "TypeError: '<' can't combine Vector and Vector"),
        says(comptime rescued("Vector.new(1, 2) + [1, \"a\"]"), "TypeError: Vector#+ expects a number for a coordinate (component 1), got String"),
        says(comptime rescued("Vector.new(1, 2) + [1]"), "ValueError: Vector#+ expects the right side to have 2 to 3 numbers, got 1"),
        says(comptime rescued("Vector.new(1, 2) / 0"), "ZeroDivisionError: Division by zero."),
        says(comptime rescued("Vector.new(1e308, 0) * 10"), "RangeError: Vector#* overflows: the result is beyond the largest number (1.8e308)"),
        says(comptime rescued("Vector.new(1e308, 0) + [1e308, 0]"), "RangeError: Vector#+ overflows: the result is beyond the largest number (1.8e308)"),
        says(comptime rescued("~Vector.new(1, 2)"), "TypeError: unary '~' expects a number, got Vector"),
    });
}

test "Vector: dot, cross, length, normalize, distance, angle and lerp" {
    try support.expectScripts(&.{
        says("a = Vector.new(1, 2, 3)\nb = Vector.new(4, 5, 6)\nr = [a.dot(b), a.dot([1, 0, 0]), a.cross(b), b.cross(a)].inspect", "[32, 1, Vector(-3, 6, -3), Vector(3, -6, 3)]"),
        says("r = [Vector::X.cross(Vector::Y), Vector::Y.cross(Vector::Z), Vector::Z.cross(Vector::X), Vector::X.cross(Vector::X)].inspect", "[Vector(0, 0, 1), Vector(1, 0, 0), Vector(0, 1, 0), Vector(0, 0, 0)]"),
        // In the plane the cross product is a number: positive counter-clockwise
        says("x = Vector.new(1, 0)\nr = [x.cross([0, 1]), x.cross([0, -2]), x.cross([3, 0]), x.cross([0, 1, 0])].inspect", "[1, -2, 0, Vector(0, 0, 1)]"),
        says("r = [Vector.new(3, 4).length, Vector.new(1, 2, 2).length, Vector::ZERO.length, Vector.new(3e200, 4e200).length].inspect", "[5, 3, 0, 5e200]"),
        says("r = [Vector.new(3, 4).normalize, Vector.new(0, 0, 5).normalize, Vector.new(3, 4).normalize.length].inspect", "[Vector(0.6, 0.8), Vector(0, 0, 1), 1]"),
        says("r = [Vector.new(1, 1).distance_to([4, 5]), Vector.new(1, 2, 3).distance_to(Vector.new(1, 2, 3)), Vector.new(0, 0).distance_to([0, 0, 2])].inspect", "[5, 0, 2]"),
        says("x = Vector::X\nr = [x.angle_to(Vector::Y), x.angle_to(x), x.angle_to(-x), x.angle_to([1, 1, 0]), x.angle_to([5, 0, 0])].inspect", "[90, 0, 180, 45, 0]"),
        // A sliver of an angle, which the arc cosine of a rounded dot product loses
        says("r = (Vector.new(1, 0).angle_to([1, 1e-9]) > 0).inspect", "true"),
        says("a = Vector.new(0, 0)\nr = [a.lerp([10, 20], 0), a.lerp([10, 20], 0.5), a.lerp([10, 20], 1), a.lerp([10, 20], 2), a.lerp([0, 0, 4], 0.5)].inspect", "[Vector(0, 0), Vector(5, 10), Vector(10, 20), Vector(20, 40), Vector(0, 0, 2)]"),
        says(comptime rescued("Vector.new(0, 0).normalize"), "ValueError: Vector#normalize: a vector of no length has no direction"),
        says(comptime rescued("Vector.new(1, 0).angle_to([0, 0])"), "ValueError: Vector#angle_to: a vector of no length has no direction"),
        says(comptime rescued("Vector.new(1, 2).dot(\"a\")"), "TypeError: Vector#dot expects a Vector or an Array of numbers for the other vector, got String"),
        says(comptime rescued("Vector.new(1, 2).dot([1, 2, 3, 4])"), "ValueError: Vector#dot expects the other vector to have 2 to 3 numbers, got 4"),
        says(comptime rescued("Vector.new(1, 2).lerp([1, 1], Number::NAN)"), "ValueError: Vector#lerp expects a finite number for t, got NaN"),
        says(comptime rescued("Vector.new(1e200, 1e200).dot([1e200, 1e200])"), "RangeError: Vector#dot overflows: the result is beyond the largest number (1.8e308)"),
    });
}

test "Vector: equal by its numbers, a key by them, close within a tolerance" {
    try support.expectScripts(&.{
        says("a = Vector.new(1, 2, 3)\nr = [a == Vector.new(1, 2, 3), a == Vector.new([1, 2, 3]), a != Vector.new(1, 2, 4), a == [1, 2, 3], [1, 2, 3] == a, a == nil].inspect", "[true, true, true, false, false, false]"),
        // One of two numbers is none of three, though its z is 0; 0 is -0
        says("r = [Vector.new(3, 4) == Vector.new(3, 4, 0), Vector.new(0, 1) == Vector.new(0, 1) * -1 * -1, Vector.new(0, 0) == Vector.new(0, 0) * -1].inspect", "[false, true, true]"),
        says("m = { Vector.new(1, 2) => :a, Vector.new(1, 2, 0) => :b }\nm[Vector.new(1, 2)] = :c\nr = [m.size, m[Vector.new([1, 2])], m[Vector.new(1, 2, 0)], m[[1, 2]]].inspect", "[2, :c, :b, nil]"),
        says("r = [Vector.new(1, 2), Vector.new(1, 2), Vector.new(2, 1)].uniq.inspect", "[Vector(1, 2), Vector(2, 1)]"),
        says("r = ([[Vector.new(1, 2)], { k: Vector::X }] == [[Vector.new(1, 2)], { k: Vector.new(1, 0, 0) }]).inspect", "true"),
        says("a = Vector.new(1, 2, 3)\nr = [a.close?([1, 2, 3.0000000001]), a.close?([1, 2, 3.001]), a.close?([1, 2, 3.001], 0.01), a.close?(a, 0), Vector.new(1, 2).close?([1, 2, 0])].inspect", "[true, false, true, true, true]"),
        says("r = [Vector::ZERO.zero?, Vector.new(0, 0).zero?, Vector.new(0, 1e-300).zero?].inspect", "[true, true, false]"),
        says(comptime rescued("Vector.new(1, 2).close?([1, 2], -1)"), "ValueError: Vector#close? tolerance must be zero or more, got -1"),
    });
}

test "Vector: printed as it is made, wherever it is printed" {
    try support.expectScripts(&.{
        says("v = Vector.new(1.5, -2, 0)\nr = [v.to_s, v.inspect, \"#{v}\", [v].inspect, { k: v }.inspect].inspect", "[\"Vector(1.5, -2, 0)\", \"Vector(1.5, -2, 0)\", \"Vector(1.5, -2, 0)\", \"[Vector(1.5, -2, 0)]\", \"{k: Vector(1.5, -2, 0)}\"]"),
        says(comptime rescued("Vector.new(1, 2).length(1)"), "ArgumentError: Vector#length expects 0 arguments, got 1"),
        says(comptime rescued("Vector.new(1, 2).norm"), "NoMethodError: undefined method 'norm' for Vector"),
    });
}

test "Vector: a built-in that takes a point or a direction as an Array takes a Vector" {
    try support.expectScripts(&.{
        // A move, a mirror's normal, a turn's axis and the point it turns about
        says("c = cube(2, 4, 6)\nr = (c.translate(Vector.new(1, 2, 3)).bbox.min == c.translate(1, 2, 3).bbox.min).inspect", "true"),
        says("c = cube(2, 4, 6)\nr = (c.translate(Vector.new(1, 2)).bbox.min).inspect", "[1, 2, 0]"),
        says("c = cube(2, 4, 6)\nr = (c.mirror(Vector::X).bbox.min).inspect", "[-2, 0, 0]"),
        says("c = cube(2, 4, 6)\nr = (c.rotate(90, axis: Vector::X, about: Vector::ZERO).bbox.min).inspect", "[0, -6, 0]"),
        says("c = cube(2, 4, 6)\nr = (c.scale(Vector.new(2, 2, 2)).bbox.max).inspect", "[4, 8, 12]"),
        // The points of a sketch and of a path
        says("r = polygon([Vector.new(0, 0), Vector.new(4, 0), [0, 3]]).area.inspect", "6"),
        says("r = line(Vector.new(0, 0), Vector.new(3, 4)).length.inspect", "5"),
        says("r = square(2).translate(Vector.new(5, 6)).bbox.min.inspect", "[5, 6, 0]"),
        // One of three numbers where a sketch takes two is told as an Array of three is
        says(comptime rescued("polygon([Vector.new(0, 0, 1), [4, 0], [0, 3]])"), "ValueError: polygon expects point 0 to have 2 numbers, got 3"),
        says(comptime rescued("square(2).translate(Vector.new(1, 2, 3))"), "ValueError: a Sketch can only translate in x and y (it lies in the XY plane), got z 3; extrude it to lift it"),
        // What a shape gives stays an Array, which a Vector is made of
        says("c = cube(2, 4, 6)\nr = (Vector.new(c.bbox.center) + [1, 0, 0]).inspect", "Vector(2, 2, 3)"),
    });
}

test "Vector: every method holds under a collection before each instruction" {
    try support.expectScripts(&.{
        .{ .src = "a = Vector.new(1, 2, 3)\nb = Vector.new([4, 5, 6])\nc = (a + b - [1, 1, 1]) * 2 / 2\nd = a.cross(b).normalize.lerp(-c, 0.5)\nm = { a => d.to_a, b => [c, d] }\nr = [m[Vector.new(1, 2, 3)].size, c, a.distance_to(b) > 0, Vector::X.angle_to(d) >= 0, \"#{a}\"].inspect", .expected = .{ .str = "[3, Vector(4, 6, 8), true, true, \"Vector(1, 2, 3)\"]" }, .gc_stress = true },
    });
}
