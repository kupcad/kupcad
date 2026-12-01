//! Transform: making one, building it step by step as a shape is moved, joining and undoing
//! them, moving points and shapes by one, and that a shape moved by a Transform lands where
//! the same steps chained on the shape put it, on both kernels.

const std = @import("std");
const support = @import("../test_support.zig");
const rescued = support.rescued;
const Case = support.ScriptCase;

fn says(comptime src: []const u8, comptime expected: []const u8) Case {
    return .{ .src = src, .expected = .{ .str = expected } };
}

/// The same steps, chained on a shape and on a Transform.
const STEPS = ".rotate(10, 20, 30).translate(1, 2, 3).scale(2, 3, 4).mirror(1, 1, 0).rotate(40, axis: [1, 2, 3], about: [5, 6, 7])";

test "Transform: the one that moves nothing, one of twelve numbers, or another" {
    try support.expectScripts(&.{
        says("t = Transform.new\nr = [t.inspect, t.identity?, t.to_a, t.class == Transform, t.is_a?(Transform)].inspect", "[\"Transform(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0)\", true, [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0], true, true]"),
        // Column-major, as solid.transform takes it: the images of x, y and z, then the move
        says("t = Transform.new([0, 1, 0, -1, 0, 0, 0, 0, 1, 10, 20, 30])\nr = [t.apply([1, 0, 0]), t.apply([0, 1, 0]), t.apply([0, 0, 0]), t.identity?].inspect", "[Vector(10, 21, 30), Vector(9, 20, 30), Vector(10, 20, 30), false]"),
        says("t = Transform.rotate(z: 30).translate(x: 5)\nr = [Transform.new(t) == t, Transform.new(t.to_a) == t].inspect", "[true, true]"),
        says(comptime rescued("Transform.new([1, 2, 3])"), "ValueError: Transform.new expects the matrix to have 12 numbers, got 3"),
        says(comptime rescued("Transform.new(5)"), "TypeError: Transform.new expects an Array for the matrix, got Number"),
        says(comptime rescued("Transform.new([1, 0, 0, 0, 1, 0, 0, 0, \"z\", 0, 0, 0])"), "TypeError: Transform.new expects a number for a matrix entry (index 8), got String"),
        says(comptime rescued("Transform.new(1, 2)"), "ArgumentError: Transform.new expects 0 to 1 arguments, got 2"),
    });
}

test "Transform: each step takes what the shape's method of its name takes" {
    try support.expectScripts(&.{
        says("r = [Transform.translate(1, 2, 3).apply([0, 0, 0]), Transform.translate([1, 2]).apply([0, 0, 0]), Transform.translate(z: 5).apply([1, 1, 1]), Transform.translate(Vector.new(1, 2, 3)).translation].inspect", "[Vector(1, 2, 3), Vector(1, 2, 0), Vector(1, 1, 6), Vector(1, 2, 3)]"),
        // A quarter turn is exact; one angle turns about z, as a shape's does
        says("p = [1, 0, 0]\nr = [Transform.rotate(z: 90).apply(p), Transform.rotate(90).apply(p), Transform.rotate(0, 90, 0).apply(p), Transform.rotate(angle: 180).apply(p)].inspect", "[Vector(0, 1, 0), Vector(0, 1, 0), Vector(0, 0, -1), Vector(-1, 0, 0)]"),
        says("r = [Transform.rotate(90, axis: [1, 0, 0]).apply([0, 1, 0]), Transform.rotate(90, axis: Vector::Z, about: [1, 0, 0]).apply([2, 0, 0])].inspect", "[Vector(0, 0, 1), Vector(1, 1, 0)]"),
        says("r = [Transform.scale(2).apply([1, 2, 3]), Transform.scale(1, 2, 3).apply([1, 1, 1]), Transform.scale(z: -1).apply([1, 2, 3])].inspect", "[Vector(2, 4, 6), Vector(1, 2, 3), Vector(1, 2, -3)]"),
        says("r = [Transform.mirror(x: 1).apply([1, 2, 3]), Transform.mirror(0, 5, 0).apply([1, 2, 3]), Transform.mirror([0, 0, 1]).apply([1, 2, 3])].inspect", "[Vector(-1, 2, 3), Vector(1, -2, 3), Vector(1, 2, -3)]"),
        says(comptime rescued("Transform.scale(0)"), "ValueError: scale factors must be non-zero, got [0, 0, 0]"),
        says(comptime rescued("Transform.new.scale(1, 0, 1)"), "ValueError: scale factors must be non-zero, got [1, 0, 1]"),
        says(comptime rescued("Transform.mirror(0, 0, 0)"), "ValueError: mirror expects a non-zero plane normal, got [0, 0, 0]"),
        says(comptime rescued("Transform.rotate(z: 90, bogus: 1)"), "ArgumentError: rotate does not take a keyword 'bogus' (it accepts: x, y, z, angle, axis, about)"),
        says(comptime rescued("Transform.rotate(90, axis: [0, 0, 0])"), "ValueError: rotate expects a non-zero axis, got [0, 0, 0]"),
        says(comptime rescued("Transform.translate(1, 2, 3, 4)"), "ArgumentError: translate expects at most 3 numbers (x, y, z), got 4"),
        says(comptime rescued("Transform.translate(\"a\")"), "TypeError: translate expects a number for x, got String"),
        says(comptime rescued("Transform.shear(1)"), "NoMethodError: undefined method 'shear' for Class"),
    });
}

test "Transform: steps chain in the order a shape's do, and * joins two the other way round" {
    try support.expectScripts(&.{
        // Turned, then moved: as shape.rotate(z: 90).translate(x: 10) moves the shape
        says("t = Transform.new.rotate(z: 90).translate(x: 10)\nr = [t.apply([1, 0, 0]), Transform.rotate(z: 90).translate(x: 10) == t, t.to_a].inspect", "[Vector(10, 1, 0), true, [0, 1, 0, -1, 0, 0, 0, 0, 1, 10, 0, 0]]"),
        says("t = Transform.new.translate(x: 10).rotate(z: 90)\nr = t.apply([1, 0, 0]).inspect", "Vector(0, 11, 0)"),
        // (a * b) moves as b does, then as a
        says("move = Transform.translate(x: 10)\nturn = Transform.rotate(z: 90)\nr = [(move * turn).apply([1, 0, 0]), (turn * move).apply([1, 0, 0]), move * turn == turn.translate(x: 10), (move * turn).apply([1, 2, 3]) == move.apply(turn.apply([1, 2, 3]))].inspect", "[Vector(10, 1, 0), Vector(0, 11, 0), true, true]"),
        says("t = Transform.rotate(z: 90)\nr = [t * Vector.new(1, 0, 0), t * [1, 0, 0], t * [1, 0], Transform.new * Transform.new == Transform.new].inspect", "[Vector(0, 1, 0), Vector(0, 1, 0), Vector(0, 1), true]"),
        // Never changed once made
        says("t = Transform.new\nu = t.translate(x: 1)\nr = [t.identity?, u.identity?].inspect", "[true, false]"),
        says(comptime rescued("Transform.new * 5"), "TypeError: '*' can't combine Transform and Number"),
        says(comptime rescued("5 * Transform.new"), "TypeError: '*' can't combine Number and Transform"),
        says(comptime rescued("Transform.new + Transform.new"), "TypeError: '+' can't combine Transform and Transform"),
        says(comptime rescued("[1, 2, 3] * Transform.new"), "TypeError: '*' can't combine Array and Transform"),
        says(comptime rescued("Transform.new * \"p\""), "TypeError: '*' can't combine Transform and String"),
    });
}

test "Transform: a point and a direction moved, a point of two numbers kept in its plane" {
    try support.expectScripts(&.{
        says("t = Transform.new.rotate(z: 90).scale(2).translate(1, 2, 3)\nr = [t.apply([1, 0, 0]), t.apply(Vector.new(1, 0, 0)), t.apply_direction([1, 0, 0]), t.apply_direction(Vector::Z), t.translation].inspect", "[Vector(1, 4, 3), Vector(1, 4, 3), Vector(0, 2, 0), Vector(0, 0, 2), Vector(1, 2, 3)]"),
        // In the XY plane a point of two numbers stays one of two
        says("t = Transform.new.rotate(z: 90).translate(x: 10).scale(z: 5)\nr = [t.apply([1, 0]), t.apply(Vector.new(0, 1)), t.apply_direction([1, 0])].inspect", "[Vector(10, 1), Vector(9, 0), Vector(0, 1)]"),
        says(comptime rescued("Transform.rotate(x: 90).apply([1, 2])"), "ValueError: Transform#apply: a point of two numbers lies in the XY plane, and this Transform moves it out of it; give the point as [x, y, 0]"),
        says(comptime rescued("Transform.translate(z: 1).apply(Vector.new(1, 2))"), "ValueError: Transform#apply: a point of two numbers lies in the XY plane, and this Transform moves it out of it; give the point as [x, y, 0]"),
        says(comptime rescued("Transform.rotate(y: 90).apply_direction([1, 0])"), "ValueError: Transform#apply_direction: a direction of two numbers lies in the XY plane, and this Transform turns it out of it; give it as [x, y, 0]"),
        says("r = Transform.rotate(x: 90).apply([1, 2, 0]).inspect", "Vector(1, 0, 2)"),
        says(comptime rescued("Transform.new.apply(5)"), "TypeError: Transform#apply expects a Vector or an Array of numbers for the point, got Number"),
        says(comptime rescued("Transform.new.apply([1])"), "ValueError: Transform#apply expects the point to have 2 to 3 numbers, got 1"),
        says(comptime rescued("Transform.scale(1e200).scale(1e200).apply([1, 1, 1])"), "RangeError: Transform#scale overflows: the result is beyond the largest number (1.8e308)"),
    });
}

test "Transform: the inverse undoes it, the determinant tells what it does to a volume" {
    try support.expectScripts(&.{
        says("t = Transform.new" ++ STEPS ++ "\np = Vector.new(1, 2, 3)\nr = [t.inverse.apply(t.apply(p)).close?(p), (t * t.inverse).close?(Transform.new), (t.inverse * t).close?(Transform.new), t.inverse.inverse.close?(t)].inspect", "[true, true, true, true]"),
        says("r = [Transform.new.inverse.identity?, Transform.translate(1, 2, 3).inverse == Transform.translate(-1, -2, -3), Transform.scale(2).inverse == Transform.scale(0.5)].inspect", "[true, true, true]"),
        says("r = [Transform.new.determinant, Transform.scale(2).determinant, Transform.scale(1, 2, 3).determinant, Transform.mirror(x: 1).determinant, Transform.rotate(10, 20, 30).determinant.round(12), Transform.translate(9, 9, 9).determinant].inspect", "[1, 8, 6, -1, 1, 1]"),
        says(comptime rescued("Transform.new([1, 0, 0, 2, 0, 0, 0, 0, 1, 0, 0, 0]).inverse"), "ValueError: Transform#inverse: this Transform flattens what it moves (determinant 0), which nothing undoes"),
    });
}

test "Transform: equal by its numbers, a key by them, close within a tolerance" {
    try support.expectScripts(&.{
        says("a = Transform.rotate(z: 90)\nr = [a == Transform.rotate(z: 90), a == Transform.rotate(z: 91), a != Transform.new, a == a.to_a, a == nil, Transform.new == Transform.rotate(z: 360)].inspect", "[true, false, true, false, false, true]"),
        says("m = { Transform.new => :same, Transform.translate(x: 1) => :moved }\nr = [m[Transform.new], m[Transform.new.translate(1, 0, 0)], m[Transform.scale(2)]].inspect", "[:same, :moved, nil]"),
        says("a = Transform.rotate(z: 30)\nb = Transform.rotate(z: 10).rotate(z: 20)\nr = [a.close?(b), a.close?(Transform.rotate(z: 31)), a.close?(Transform.rotate(z: 31), 0.1), a.close?(a, 0)].inspect", "[true, false, true, true]"),
        says(comptime rescued("Transform.new.close?(Transform.new, -1)"), "ValueError: Transform#close? tolerance must be zero or more, got -1"),
        says(comptime rescued("Transform.new.close?([1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0])"), "TypeError: Transform#close? expects a Transform for argument 1, got Array"),
        says("t = Transform.translate(1.5, 0, 0)\nr = [t.to_s, \"#{t}\", [t].inspect].inspect", "[\"Transform(1, 0, 0, 0, 1, 0, 0, 0, 1, 1.5, 0, 0)\", \"Transform(1, 0, 0, 0, 1, 0, 0, 0, 1, 1.5, 0, 0)\", \"[Transform(1, 0, 0, 0, 1, 0, 0, 0, 1, 1.5, 0, 0)]\"]"),
    });
}

/// A script that moves a block with a square hole through it by `steps`, chained on it and
/// as a Transform, and tells whether the two land in the same place: their bounds, volume
/// and centre of mass, and a point of the hole and one of the block moved as points.
fn sameShape(comptime steps: []const u8) []const u8 {
    return "c = cube(2, 4, 6) - cube(1, 1, 6).translate(0.5, 1.5, 0)\n" ++
        "a = c" ++ steps ++ "\n" ++
        "t = Transform.new" ++ steps ++ "\n" ++
        "b = c.transform(t)\n" ++
        "near = ->(p, q) { Vector.new(p).close?(q, 1e-9) }\n" ++
        // A centre of mass is measured to seven digits or so, whichever way the shape was moved
        "r = [near.call(a.bbox.min, b.bbox.min), near.call(a.bbox.max, b.bbox.max), Math.close?(a.volume, b.volume, 1e-9), Vector.new(a.center_of_mass).close?(b.center_of_mass, 1e-5), b.contains?(t.apply([1, 2, 3]).to_a), b.contains?(t.apply([0.1, 0.1, 0.1]).to_a)].inspect";
}

test "Transform: a shape moved by one lands where the same steps chained on it put it, on both kernels" {
    const same = "[true, true, true, true, false, true]";
    // The steps skewed, mirrored, and both at once (`STEPS`), on each kernel
    const skewed = ".rotate(10, 20, 30).translate(1, 2, 3).scale(2, 3, 4).rotate(40, axis: [1, 2, 3], about: [5, 6, 7])";
    const mirrored = ".rotate(10, 20, 30).translate(1, 2, 3).scale(2).mirror(1, 1, 0).rotate(40, axis: [1, 2, 3], about: [5, 6, 7])";
    // A mirror before a stretch, chained, as well as after it
    const mirrored_first = ".mirror(x: 1).rotate(z: 30).scale(2, 1, 1)";
    try support.expectScripts(&.{
        says(comptime sameShape(STEPS), same),
        says(comptime sameShape(skewed), same),
        says(comptime sameShape(mirrored), same),
        says("CAD.config(engine: :brep)\n" ++ comptime sameShape(STEPS), same),
        says("CAD.config(engine: :brep)\n" ++ comptime sameShape(skewed), same),
        says("CAD.config(engine: :brep)\n" ++ comptime sameShape(mirrored), same),
        says("CAD.config(engine: :brep)\n" ++ comptime sameShape(mirrored_first), same),
        // The two kernels put it in the same place
        says("t = Transform.new" ++ skewed ++ "\nm = cube(2, 4, 6).transform(t).bbox\nCAD.config(engine: :brep)\nb = cube(2, 4, 6).transform(t).bbox\nr = [Vector.new(m.min).close?(b.min, 1e-9), Vector.new(m.max).close?(b.max, 1e-9)].inspect", "[true, true]"),
        says("t = Transform.new" ++ STEPS ++ "\nm = cube(2, 4, 6).transform(t).bbox\nCAD.config(engine: :brep)\nb = cube(2, 4, 6).transform(t).bbox\nr = [Vector.new(m.min).close?(b.min, 1e-9), Vector.new(m.max).close?(b.max, 1e-9)].inspect", "[true, true]"),
    });
}

test "Transform: a Sketch is moved by one that keeps it in the XY plane, and by no other" {
    try support.expectScripts(&.{
        says("s = square(2, 4)\nt = Transform.new.rotate(z: 90).translate(5, 6).scale(2).mirror(y: 1)\na = s.rotate(z: 90).translate(5, 6).scale(2).mirror(y: 1)\nb = s.transform(t)\nr = [a.bbox.min, b.bbox.min, a.bbox.max, b.bbox.max, Math.close?(a.area, b.area)].inspect", "[[2, -16, 0], [2, -16, 0], [10, -12, 0], [10, -12, 0], true]"),
        // A scale along z does nothing to what lies in the plane
        says("r = square(2).transform(Transform.scale(1, 1, 9)).area.inspect", "4"),
        says(comptime rescued("square(1).transform(Transform.rotate(x: 90))"), "ValueError: a Sketch lies in the XY plane, and this Transform moves it out of it (it tilts it, or moves it along z); extrude it first"),
        says(comptime rescued("square(1).transform(Transform.translate(z: 1))"), "ValueError: a Sketch lies in the XY plane, and this Transform moves it out of it (it tilts it, or moves it along z); extrude it first"),
        says(comptime rescued("cube(1).transform(Transform.new([1, 0, 0, 2, 0, 0, 0, 0, 1, 0, 0, 0]))"), "ValueError: transform matrix is singular (determinant 0), which flattens the shape"),
        says(comptime rescued("square(1).transform(Transform.new([1, 0, 0, 2, 0, 0, 0, 0, 1, 0, 0, 0]))"), "ValueError: transform matrix is singular (determinant 0), which flattens the shape"),
        // The twelve numbers still do what they did
        says("r = cube(1).transform([1, 0, 0, 0, 1, 0, 0, 0, 1, 5, 0, 0]).bbox.min.inspect", "[5, 0, 0]"),
        says("r = cube(1).transform(Transform.new).bbox.max.inspect", "[1, 1, 1]"),
        says(comptime rescued("cube(1).transform(\"m\")"), "TypeError: transform expects an Array for the matrix, got String"),
        says(comptime rescued("cube(1).transform"), "ArgumentError: transform expects a Transform or a flat matrix Array"),
    });
}

test "Transform: every method holds under a collection before each instruction" {
    try support.expectScripts(&.{
        .{ .src = "t = Transform.new" ++ STEPS ++ "\nu = (t * t.inverse).translate(Vector.new(1, 2, 3))\nm = { t => u.to_a, u => [t.translation, u.apply([0, 0, 0])] }\nr = [m[u][1].close?([1, 2, 3]), u.apply_direction(Vector::X).close?([1, 0, 0]), \"#{Transform.new}\".size > 0, cube(1).transform(u).bbox.min.size].inspect", .expected = .{ .str = "[true, true, true, 3]" }, .gc_stress = true },
    });
}
