//! The collection methods taken from Ruby's Enumerable that Arrays, Maps and Strings
//! answer (each_cons, sort_by, group_by, fetch, dig, rjust, ...), with what a script that
//! uses them wrong is told.

const support = @import("../test_support.zig");
const expectScripts = support.expectScripts;
const rescued = support.rescued;

test "Array: each_with_index, each_cons and each_slice give each item with its index, or windows" {
    try expectScripts(&.{
        .{ .src = "s = []\n[5, 6].each_with_index { |x, i| s.push(x * 10 + i) }\nr = s", .expected = .{ .nums = &.{ 50, 61 } } },
        // Without a block, an Array: there is no Enumerator
        .{ .src = "r = [5, 6].each_with_index.inspect", .expected = .{ .str = "[[5, 0], [6, 1]]" }, .gc_stress = true },
        .{ .src = "r = [1, 2, 3].each_cons(2).inspect", .expected = .{ .str = "[[1, 2], [2, 3]]" }, .gc_stress = true },
        // The window is one argument, taken apart with |(a, b)|
        .{ .src = "s = []\n[1, 2, 4, 7].each_cons(2) { |(a, b)| s.push(b - a) }\nr = s", .expected = .{ .nums = &.{ 1, 2, 3 } }, .gc_stress = true },
        .{ .src = "r = [1, 2, 3, 4, 5].each_slice(2).inspect", .expected = .{ .str = "[[1, 2], [3, 4], [5]]" }, .gc_stress = true },
        .{ .src = "r = [1, 2].each_cons(3).inspect", .expected = .{ .str = "[]" } },
        .{ .src = "r = [1, 2].each_slice(1e300).inspect", .expected = .{ .str = "[[1, 2]]" } },
        .{ .src = "r = [1, 2, 3].each_cons(2) { |w| break w }", .expected = .{ .nums = &.{ 1, 2 } } },
        .{ .src = "r = [1, 2].each_slice(1) { |w| w }", .expected = .{ .nums = &.{ 1, 2 } } },
        .{ .src = comptime rescued("[1].each_cons(0)"), .expected = .{ .str = "ArgumentError: each_cons: the size is a whole number of 1 or more, got 0" } },
        .{ .src = comptime rescued("[1].each_slice(1.5)"), .expected = .{ .str = "ArgumentError: each_slice: the size is a whole number of 1 or more, got 1.5" } },
    });
}

test "Array: zip, uniq, reverse, take and drop make new Arrays" {
    try expectScripts(&.{
        .{ .src = "r = [1, 2, 3].zip([4, 5], [\"a\", \"b\", \"c\", \"d\"]).inspect", .expected = .{ .str = "[[1, 4, \"a\"], [2, 5, \"b\"], [3, nil, \"c\"]]" }, .gc_stress = true },
        .{ .src = comptime rescued("[1].zip(2)"), .expected = .{ .str = "TypeError: zip takes Arrays, got Number as argument 1" } },
        // Equal as == says: Arrays by content
        .{ .src = "r = [3, 1, 3, [1], [1], 2, 1].uniq.inspect", .expected = .{ .str = "[3, 1, [1], 2]" } },
        .{ .src = "r = [\"ab\", \"cd\", \"ae\"].uniq { |s| s[0] }.inspect", .expected = .{ .str = "[\"ab\", \"cd\"]" }, .gc_stress = true },
        .{ .src = "r = [[1, 2], [2, 1]].uniq { |(a, b)| [a + b] }.size", .expected = .{ .num = 1 }, .gc_stress = true },
        .{ .src = "a = [1, 2, 3]\nb = a.reverse\nr = a + b", .expected = .{ .nums = &.{ 1, 2, 3, 3, 2, 1 } } },
        .{ .src = "r = [1, 2, 3].take(2) + [1, 2, 3].take(9) + [1, 2, 3].drop(1) + [1, 2].drop(5)", .expected = .{ .nums = &.{ 1, 2, 1, 2, 3, 2, 3 } } },
        .{ .src = comptime rescued("[1].take(-1)"), .expected = .{ .str = "ArgumentError: take: the count is a whole number of 0 or more, got -1" } },
        .{ .src = comptime rescued("[1].drop(0.5)"), .expected = .{ .str = "ArgumentError: drop: the count is a whole number of 0 or more, got 0.5" } },
    });
}

test "Array: any?, all?, none?, find, include? and count ask about the items" {
    try expectScripts(&.{
        .{ .src = "r = [[nil, false].any?, [nil, 1].any?, [].all?, [1, nil].all?, [nil].none?, [].any?].inspect", .expected = .{ .str = "[false, true, true, false, true, false]" } },
        .{ .src = "r = [[1, 2].any? { |x| x > 1 }, [1, 2].all? { |x| x > 1 }, [1, 2].none? { |x| x > 2 }].inspect", .expected = .{ .str = "[true, false, true]" } },
        // They stop at the item that settles it
        .{ .src = "n = 0\n[1, 2, 3].any? { |x| n += 1\nx == 2 }\nr = n", .expected = .{ .num = 2 } },
        .{ .src = "r = [1, 2, 3, 4].find { |x| x.even? }", .expected = .{ .num = 2 } },
        .{ .src = "r = [1, 2].find { |x| x > 5 }", .expected = .nil },
        .{ .src = comptime rescued("[1].find"), .expected = .{ .str = "ArgumentError: Array#find requires a block" } },
        .{ .src = "r = [[1, 2].include?(2), [[1]].include?([1]), [1].include?(\"1\")].inspect", .expected = .{ .str = "[true, true, false]" } },
        .{ .src = "r = [[1, 2, 2].count, [1, 2, 2].count(2), [1, 2, 3].count { |x| x.odd? }, [[1]].count([1])]", .expected = .{ .nums = &.{ 3, 2, 2, 1 } } },
    });
}

test "Array: flatten takes out every level, or as many as it is given" {
    // It took out one level alone: [1, 2, [3, [4]]]
    try expectScripts(&.{
        .{ .src = "r = [1, [2, [3, [4]]], []].flatten", .expected = .{ .nums = &.{ 1, 2, 3, 4 } }, .gc_stress = true },
        .{ .src = "r = [1, [2, [3, [4]]]].flatten(1).inspect", .expected = .{ .str = "[1, 2, [3, [4]]]" } },
        .{ .src = "r = [1, [2]].flatten(0).inspect", .expected = .{ .str = "[1, [2]]" } },
        // Nested deeper than the native stack would take, walked without it
        .{ .src = "a = [1]\n100000.times { a = [a] }\nr = a.flatten", .expected = .{ .nums = &.{1} } },
        .{ .src = comptime rescued("a = [1]\na.push([a])\na.flatten"), .expected = .{ .str = "ArgumentError: flatten: the Array holds itself, so it would flatten forever" } },
        .{ .src = comptime rescued("[[1]].flatten(-1)"), .expected = .{ .str = "ArgumentError: flatten takes how many levels to take out, a whole number from 0, got -1" } },
    });
}

test "Array: flat_map, sort_by, min_by, max_by and group_by call the block once per item" {
    try expectScripts(&.{
        .{ .src = "r = [1, 2].flat_map { |x| [x, x * 10] }", .expected = .{ .nums = &.{ 1, 10, 2, 20 } }, .gc_stress = true },
        // One level, as Ruby's
        .{ .src = "r = [1, 2].flat_map { |x| x == 1 ? [[x]] : x }.inspect", .expected = .{ .str = "[[1], 2]" }, .gc_stress = true },
        .{ .src = "r = [\"ccc\", \"a\", \"bb\"].sort_by { |s| s.size }.join(\",\")", .expected = .{ .str = "a,bb,ccc" } },
        // Items with equal keys keep their order
        .{ .src = "r = [[\"b\", 1], [\"a\", 1], [\"c\", 0]].sort_by { |(n, k)| k }.map { |(n, k)| n }.join(\"\")", .expected = .{ .str = "cba" } },
        .{ .src = "r = [\"b\", \"c\", \"a\"].sort_by { |s| s + \"!\" }.join(\"\")", .expected = .{ .str = "abc" }, .gc_stress = true },
        .{ .src = "n = 0\n[3, 1, 2].sort_by { |x| n += 1\nx }\nr = n", .expected = .{ .num = 3 } },
        .{ .src = "r = [[\"x\", 2], [\"y\", 1], [\"z\", 1]].min_by { |(n, k)| k }[0]", .expected = .{ .str = "y" } },
        .{ .src = "r = [\"a\", \"ccc\", \"bb\"].max_by { |s| s.size }", .expected = .{ .str = "ccc" } },
        // The first of the items with the greatest key, as min_by gives the first of the least
        .{ .src = "r = [[\"x\", 2], [\"y\", 3], [\"z\", 3]].max_by { |(n, k)| k }[0]", .expected = .{ .str = "y" } },
        .{ .src = "r = [\"b\", \"c\", \"a\"].max_by { |s| s }", .expected = .{ .str = "c" } },
        .{ .src = "r = [3, -7, 5].max_by { |x| x.abs }", .expected = .{ .num = -7 } },
        .{ .src = "n = 0\n[3, 1, 2].max_by { |x| n += 1\nx }\nr = n", .expected = .{ .num = 3 } },
        .{ .src = "r = [].min_by { |x| x }", .expected = .nil },
        .{ .src = "r = [].max_by { |x| x }", .expected = .nil },
        .{ .src = "r = [1, 2].max_by { |x| break 9 }", .expected = .{ .num = 9 } },
        .{ .src = "r = [1, 2, 3, 4].group_by { |x| x.odd? ? :odd : :even }.inspect", .expected = .{ .str = "{odd: [1, 3], even: [2, 4]}" }, .gc_stress = true },
        .{ .src = "g = [\"ab\", \"ac\", \"b\"].group_by { |s| s[0] }\nr = g[\"a\"].size", .expected = .{ .num = 2 }, .gc_stress = true },
        .{ .src = "r = [1, 2].group_by { |x| break 7 }", .expected = .{ .num = 7 } },
        .{ .src = "r = [1, 2].sort_by { |x| break 8 }", .expected = .{ .num = 8 } },
        .{ .src = comptime rescued("[1, \"a\"].sort_by { |x| x }"), .expected = .{ .str = "TypeError: sort_by: the block gave Number and String, which can't be compared" } },
        .{ .src = comptime rescued("[1, 2].max_by { |x| nil }"), .expected = .{ .str = "TypeError: max_by: the block gives Numbers or Strings to compare, got nil for the item at index 0" } },
        .{ .src = comptime rescued("[1, 2].min_by { |x| x == 2 ? Number::NAN : x }"), .expected = .{ .str = "MathError: min_by: the block gave NaN for the item at index 1" } },
        .{ .src = comptime rescued("[1, 2].max_by { |x| x == 2 ? Number::NAN : x }"), .expected = .{ .str = "MathError: max_by: the block gave NaN for the item at index 1" } },
        .{ .src = comptime rescued("[1, \"a\"].max_by { |x| x }"), .expected = .{ .str = "TypeError: max_by: the block gave Number and String, which can't be compared" } },
    });
}

test "Map: a key is found by what it holds, an Array's, a Map's or a Range's, as == compares" {
    // An Array key was found only by being the same Array: group_by gave a group per item
    try expectScripts(&.{
        .{ .src = "r = [1, 2, 3, 4].group_by { |x| [x % 2] }.inspect", .expected = .{ .str = "{[1] => [1, 3], [0] => [2, 4]}" }, .gc_stress = true },
        .{ .src = "h = {}\nh[[1, [2]]] = 1\nh[[1, [2]]] = 2\nr = [h.length, h[[1, [2]]]]", .expected = .{ .nums = &.{ 1, 2 } } },
        .{ .src = "r = { { a: 1, b: 2 } => 7 }[{ b: 2, a: 1 }]", .expected = .{ .num = 7 } },
        .{ .src = "r = { (1..3) => 8 }[1..3]", .expected = .{ .num = 8 } },
        .{ .src = "r = { [1] => 9 }.key?([1.0])", .expected = .{ .boolean = true } },
        // uniq finds its equals by hashing them too: once per item, not against each kept
        .{ .src = "r = (1..20000).map { |i| [i % 100, i % 7] }.uniq.length", .expected = .{ .num = 700 } },
    });
}

test "Array and Map: an iterator keeps what it uses after the block, which the block may drop" {
    // filter, reject, find, uniq and group_by use the item after its block, and Map's
    // iterators the entry's value. A block that took it out (`a.pop`, `h.delete`) and let go
    // of its own copy left it to the next collection, which freed it under the iterator:
    // "switch on corrupt value". Every step collects (gc_stress) as well as the block.
    const a = "a = [\"hello\" + \" world\"]\n";
    const drop = "a.pop\ns = nil\nGC.collect\n";
    const h = "h = { k: \"hello\" + \" world\" }\n";
    const delete = "h.delete(k)\nv = nil\nGC.collect\n";
    try expectScripts(&.{
        .{ .src = a ++ "r = a.filter { |s| " ++ drop ++ "true }.inspect", .expected = .{ .str = "[\"hello world\"]" }, .gc_stress = true },
        .{ .src = a ++ "r = a.reject { |s| " ++ drop ++ "false }.inspect", .expected = .{ .str = "[\"hello world\"]" }, .gc_stress = true },
        .{ .src = a ++ "r = a.find { |s| " ++ drop ++ "true }", .expected = .{ .str = "hello world" }, .gc_stress = true },
        .{ .src = a ++ "r = a.uniq { |s| " ++ drop ++ "1 }.inspect", .expected = .{ .str = "[\"hello world\"]" }, .gc_stress = true },
        .{ .src = a ++ "r = a.group_by { |s| " ++ drop ++ "1 }.inspect", .expected = .{ .str = "{1 => [\"hello world\"]}" }, .gc_stress = true },
        .{ .src = h ++ "r = h.filter { |k, v| " ++ delete ++ "true }.inspect", .expected = .{ .str = "{k: \"hello world\"}" }, .gc_stress = true },
        .{ .src = h ++ "r = h.map { |k, v| " ++ delete ++ "1 }.inspect", .expected = .{ .str = "[1]" }, .gc_stress = true },
        .{ .src = h ++ "r = h.transform_values { |v| h.delete(:k)\nv }.inspect", .expected = .{ .str = "{k: \"hello world\"}" }, .gc_stress = true },
    });
}

test "Array and Map: comparing and hashing structures that share their parts takes a time their parts take" {
    // Forty times `x = [x, x]` is 41 Arrays but 2^40 paths through them, and `==`, a Map
    // key's hash, uniq, include? and case/when walked every path, past what `--timeout` stops.
    const shared = "x = [1]\ny = [1]\nz = [2]\n40.times { x = [x, x]\ny = [y, y]\nz = [z, z] }\n";
    try expectScripts(&.{
        .{ .src = shared ++ "r = [x == y, x == z, x != y].inspect", .expected = .{ .str = "[true, false, false]" } },
        .{ .src = shared ++ "h = {}\n20.times { |i| h[i] = i }\nh[x] = 1\nr = [h[y], h[z]].inspect", .expected = .{ .str = "[1, nil]" } },
        .{ .src = shared ++ "r = [x, y, z].uniq.size", .expected = .{ .num = 2 } },
        .{ .src = shared ++ "r = [[x].include?(y), [x].include?(z)].inspect", .expected = .{ .str = "[true, false]" } },
        .{ .src = shared ++ "r = case y\nwhen z then \"z\"\nwhen x then \"x\"\nend", .expected = .{ .str = "x" } },
        .{ .src = shared ++ "r = [x, y, z].group_by { |v| v }.size", .expected = .{ .num = 2 } },
        // One that holds itself is still equal only to itself
        .{ .src = "a = [1]\na.push(a)\nb = [1]\nb.push(b)\nr = [a == a, a == b].inspect", .expected = .{ .str = "[true, false]" } },
    });
}

test "Map: a block that deletes entries is given the others, each once" {
    // Deleting the entry given moved the next into its place, which the walk then passed
    const m = "h = { 1 => :a, 2 => :b, 3 => :c, 4 => :d }\n";
    try expectScripts(&.{
        .{ .src = m ++ "seen = []\nh.each { |k, v| seen.push(k)\nh.delete(k) }\nr = seen", .expected = .{ .nums = &.{ 1, 2, 3, 4 } } },
        .{ .src = m ++ "r = h.map { |k, v| h.delete(k + 1)\nk }", .expected = .{ .nums = &.{ 1, 3 } } },
        .{ .src = m ++ "r = h.filter { |k, v| h.delete(k)\ntrue }.keys", .expected = .{ .nums = &.{ 1, 2, 3, 4 } }, .gc_stress = true },
        .{ .src = m ++ "r = h.transform_values { |v| h.delete(h.keys[0])\nv }.length", .expected = .{ .num = 4 } },
        // One it adds isn't given: a block adding entries walked on until memory ran out
        .{ .src = m ++ "n = 0\nh.each { |k, v| n += 1\nh[k + 10] = v }\nr = [n, h.length]", .expected = .{ .nums = &.{ 4, 8 } } },
    });
}

test "Map: a deleted entry is gone from all that reads the Map, the rest in their order" {
    const m = "m = { a: 1, b: 2, c: 3, d: 4 }\nm.delete(:b)\n";
    try expectScripts(&.{
        .{ .src = m ++ "r = \"#{m.keys} #{m.values} #{m.size} #{m.to_a} #{m.inspect} #{m.empty?}\"", .expected = .{ .str = "[:a, :c, :d] [1, 3, 4] 3 [[:a, 1], [:c, 3], [:d, 4]] {a: 1, c: 3, d: 4} false" } },
        // Put again, it goes last, as a new key does
        .{ .src = m ++ "m.delete(:a)\nm[:a] = 9\nm[:b] = 8\nr = m.inspect", .expected = .{ .str = "{c: 3, d: 4, a: 9, b: 8}" } },
        .{ .src = m ++ "r = \"#{[m.key?(:b), m[:b], m.get(:b, 7), m.fetch(:b, 6), m.dig(:b)]}\"", .expected = .{ .str = "[false, nil, 7, 6, nil]" } },
        .{ .src = comptime m ++ rescued("m.fetch(:zz)"), .expected = .{ .str = "KeyError: fetch: the Map has no key :zz (its keys: :a, :c, :d)" } },
        .{ .src = m ++ "r = []\nm.each { |k, v| r.push(v) }\nfor k, v in m\n  r.push(v)\nend", .expected = .{ .nums = &.{ 1, 3, 4, 1, 3, 4 } } },
        .{ .src = m ++ "r = m.map { |k, v| v } + m.filter { |k, v| true }.values + m.reject { |k, v| false }.values", .expected = .{ .nums = &.{ 1, 3, 4, 1, 3, 4, 1, 3, 4 } } },
        .{ .src = m ++ "r = m.transform_values { |v| v * 2 }.merge({ e: 5 }).values + { **m, z: 0 }.values + m.dup.values", .expected = .{ .nums = &.{ 2, 6, 8, 5, 1, 3, 4, 0, 1, 3, 4 } } },
        .{ .src = m ++ "r = m.symbolize_keys.stringify_keys.keys.join(\",\")", .expected = .{ .str = "a,c,d" } },
        // Equal to a Map that never held it, and found as a key by one
        .{ .src = m ++ "r = \"#{[m == { a: 1, c: 3, d: 4 }, { { a: 1, c: 3, d: 4 } => 7 }[m]]}\"", .expected = .{ .str = "[true, 7]" } },
        .{ .src = m ++ "def f(a: 0, c: 0, d: 0) = a + c + d\nr = f(**m)", .expected = .{ .num = 8 } },
        // Many deleted, the Map made again without them
        .{ .src = "m = {}\n100.times { |i| m[i] = i }\n90.times { |i| m.delete(i) }\nm[5] = 1\nr = m.keys", .expected = .{ .nums = &.{ 90, 91, 92, 93, 94, 95, 96, 97, 98, 99, 5 } }, .gc_stress = true },
    });
}

test "Map: emptying one, oldest first, takes a time its size alone" {
    // Each delete moved the entries after it up and re-hashed them: emptying 10,000 took 4 s,
    // 40,000 a minute
    try expectScripts(&.{
        .{ .src = "m = {}\n20000.times { |i| m[i] = i }\n20000.times { |i| m.delete(i) }\nr = [m.size, m.keys.length]", .expected = .{ .nums = &.{ 0, 0 } } },
    });
}

test "Map: size, fetch and dig read entries, nested ones included" {
    const m = "m = { a: 1, b: [10, { c: \"deep\" }], \"s\" => 2 }\n";
    try expectScripts(&.{
        .{ .src = m ++ "r = [m.size, m.length, {}.size]", .expected = .{ .nums = &.{ 3, 3, 0 } } },
        .{ .src = m ++ "r = [m.fetch(:a), m.fetch(:zz, 5), m.fetch(\"s\")]", .expected = .{ .nums = &.{ 1, 5, 2 } } },
        // A default of nil is a default
        .{ .src = m ++ "r = m.fetch(:zz, nil)", .expected = .nil },
        .{ .src = comptime m ++ rescued("m.fetch(:zz)"), .expected = .{ .str = "KeyError: fetch: the Map has no key :zz (its keys: :a, :b, \"s\")" } },
        .{ .src = comptime rescued("{}.fetch(1)"), .expected = .{ .str = "KeyError: fetch: the Map has no key 1 (it has none)" } },
        .{ .src = comptime m ++ rescued("m.fetch(:a, 1, 2)"), .expected = .{ .str = "ArgumentError: fetch takes a key and at most one default, got 3 arguments" } },
        .{ .src = m ++ "r = m.dig(:b, 1, :c)", .expected = .{ .str = "deep" } },
        .{ .src = m ++ "r = m.dig(:b, -2)", .expected = .{ .num = 10 } },
        // nil where a step finds nothing, as Ruby's; then the rest aren't looked for
        .{ .src = m ++ "r = [m.dig(:x, :y), m.dig(:b, 5), m.dig(:b, 1, :zz)].inspect", .expected = .{ .str = "[nil, nil, nil]" } },
        .{ .src = comptime m ++ rescued("m.dig(:a, :b)"), .expected = .{ .str = "TypeError: dig: Number has no entries to find :b in" } },
        .{ .src = comptime m ++ rescued("m.dig(:b, :c)"), .expected = .{ .str = "TypeError: dig: an Array is indexed by an integer, got :c" } },
        .{ .src = comptime m ++ rescued("m.dig(:b, 0.5)"), .expected = .{ .str = "TypeError: dig: an Array is indexed by an integer, got 0.5" } },
    });
}

test "Map: filter, reject and transform_values make new Maps, the receiver as it was" {
    try expectScripts(&.{
        .{ .src = "m = { a: 1, b: \"x\", c: 3 }\nr = m.filter { |k, v| v.is_a?(Number) }.inspect + m.size.to_s", .expected = .{ .str = "{a: 1, c: 3}3" }, .gc_stress = true },
        .{ .src = "r = { a: 1, b: 2 }.reject { |k, v| k == :a }.inspect", .expected = .{ .str = "{b: 2}" }, .gc_stress = true },
        .{ .src = "r = { a: 1, b: 2 }.transform_values { |v| \"#{v * 10}\" }.inspect", .expected = .{ .str = "{a: \"10\", b: \"20\"}" }, .gc_stress = true },
        .{ .src = "r = { a: 1 }.transform_values { |v| break 3 }", .expected = .{ .num = 3 } },
        .{ .src = comptime rescued("{ a: 1 }.filter"), .expected = .{ .str = "ArgumentError: Map#filter requires a block" } },
    });
}

test "String: trim takes the spaces off the ends, empty? is of nothing, blank? of nothing but spaces" {
    try expectScripts(&.{
        .{ .src = "r = [\" \\t a b \\r\\n\".trim, \"\".trim, \"  \".trim, \"a\".trim].inspect", .expected = .{ .str = "[\"a b\", \"\", \"\", \"a\"]" } },
        // trim takes the ends alone, and neither a non-breaking space nor other Unicode spaces
        .{ .src = "r = [\" a  b \".trim, \"\u{a0}a\u{a0}\".trim.length].inspect", .expected = .{ .str = "[\"a  b\", 3]" } },
        .{ .src = "r = [\"\".empty?, \" \".empty?, \"a\".empty?, \"\\n\".empty?].inspect", .expected = .{ .str = "[true, false, false, false]" } },
        .{ .src = "r = [\"\".blank?, \" \".blank?, \" \\t\\r\\n \".blank?, \"a\".blank?, \" a \".blank?, \"\u{a0}\".blank?].inspect", .expected = .{ .str = "[true, true, true, false, false, false]" } },
        // An Array's or a Map's empty? is of its items, whatever they are; blank? says the same
        .{ .src = "r = [[].empty?, [nil].empty?, [\"\"].empty?, {}.empty?, { a: nil }.empty?].inspect", .expected = .{ .str = "[true, false, false, true, false]" } },
        .{ .src = "r = [[].blank?, [\" \"].blank?, [1].blank?, {}.blank?, { a: 1 }.blank?].inspect", .expected = .{ .str = "[true, false, false, true, false]" } },
        // On anything else too, blank? is empty?
        .{ .src = "r = [nil.blank?, 0.blank?, false.blank?, :a.blank?].inspect", .expected = .{ .str = "[true, false, false, false]" } },
        .{ .src = "r = [(cube(1) - cube(2)).blank?, cube(1).blank?].inspect", .expected = .{ .str = "[true, false]" } },
        // A label a parameter left out, however the editor gives it
        .{ .src = "label = \"   \"\nr = label.blank? ? \"none\" : label", .expected = .{ .str = "none" } },
    });
}

test "String: chars, reverse and include? by character, rjust and ljust pad to a width" {
    try expectScripts(&.{
        .{ .src = "r = \"héllo\".chars.inspect", .expected = .{ .str = "[\"h\", \"é\", \"l\", \"l\", \"o\"]" }, .gc_stress = true },
        .{ .src = "r = \"héllo\".reverse + \"|\" + \"\".reverse", .expected = .{ .str = "olléh|" } },
        .{ .src = "r = [\"abc\".include?(\"bc\"), \"abc\".include?(\"x\"), \"abc\".include?(\"\")].inspect", .expected = .{ .str = "[true, false, true]" } },
        .{ .src = "r = [\"7\".rjust(3, \"0\"), \"ab\".ljust(5, \"xy\"), \"abc\".rjust(2), \"é\".rjust(3), \"a\".ljust(2.9), \"x\".rjust(4, \"ab\")].join(\"|\")", .expected = .{ .str = "007|abxyx|abc|  é|a |abax" } },
        .{ .src = comptime rescued("\"a\".rjust(3, \"\")"), .expected = .{ .str = "ArgumentError: rjust: the padding is empty" } },
        .{ .src = comptime rescued("\"a\".ljust(Number::INFINITY)"), .expected = .{ .str = "ArgumentError: ljust: the width is a finite number, got Infinity" } },
        // Ruby's names for trim, starts_with? and ends_with?
        .{ .src = "r = [\"  a \".strip, \"abc\".start_with?(\"ab\"), \"abc\".end_with?(\"bc\"), \"abc\".end_with?(\"b\")].inspect", .expected = .{ .str = "[\"a\", true, true, false]" } },
    });
}
