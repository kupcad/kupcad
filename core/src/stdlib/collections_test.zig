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
        // Data values are containers as Arrays are: compared outside the pairs kept, forty
        // levels of them took as long
        .{ .src = "P = Data.define(:a, :b)\np = P.new(1, 1)\nq = P.new(1, 1)\nw = P.new(1, 2)\n40.times { p = P.new(p, p)\nq = P.new(q, q)\nw = P.new(w, w) }\nh = { p => 1 }\nr = [p == q, p == w, h[q], h[w], [p, q, w].uniq.size].inspect", .expected = .{ .str = "[true, false, 1, nil, 2]" } },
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

test "Map: a walk in place gives each entry once, whatever its block deletes, adds or leaves early" {
    // Enough entries that the deleted ones are dropped (ObjMap.MIN_DELETED_DROPPED): walked
    // in place, that moved the entries still to come
    const m = "h = {}\n(1..40).each { |i| h[i] = i * 10 }\n";
    try expectScripts(&.{
        .{ .src = m ++ "seen = []\nh.each { |k, v| seen.push(k)\nh.delete(k) }\nr = [seen == (1..40).to_a, h.length].inspect", .expected = .{ .str = "[true, 0]" } },
        .{ .src = m ++ "r = h.map { |k, v| (k + 1..40).each { |x| h.delete(x) }\nk }", .expected = .{ .nums = &.{1} } },
        // A walk inside a walk, each deleting: neither loses its place
        .{ .src = m ++ "seen = []\nh.each { |k, v| h.each { |x, y| h.delete(x) if x > k and x % 2 == 0 }\nseen.push(k) }\nr = [seen == [1] + (3..39).step(2).to_a, h.length].inspect", .expected = .{ .str = "[true, 20]" } },
        // Left early, by a break or a raise, the Map is as any other afterwards
        .{ .src = m ++ "a = h.each { |k, v| break k if k == 3 }\nb = begin\n h.find { |k, v| raise \"stop\" }\nrescue => e\n e.message\nend\n(1..39).each { |i| h.delete(i) }\nh[41] = 1\nr = [a, b, h.keys, h.find { |k, v| true }].inspect", .expected = .{ .str = "[3, \"stop\", [40, 41], [40, 400]]" } },
        // The entry given is held while the method still uses it: its key deleted and collected
        .{ .src = "h = {}\n(1..40).each { |i| h[[i, \"k#{i}\"]] = [i] }\nkept = h.filter { |k, v| h.delete(k)\nGC.collect\nk[0] % 20 == 0 }\nr = [kept, h.length].inspect", .expected = .{ .str = "[{[20, \"k20\"] => [20], [40, \"k40\"] => [40]}, 0]" }, .gc_stress = true },
        // A queue: the first entry taken and deleted, over and over, others put meanwhile
        .{ .src = m ++ "out = []\nwhile h.length > 0\n k, v = h.find { |k, v| true }\n h.delete(k)\n h[k + 100] = 0 if k < 4\n out.push(k)\nend\nr = out == (1..40).to_a + [101, 102, 103]", .expected = .{ .boolean = true } },
    });
}

test "String: length and [] count characters, by byte or not" {
    try expectScripts(&.{
        .{ .src = "s = \"bracket\"\nr = [s.length, s[0], s[-1], s[2..4], s[5..20], s[7..9], s[9..10]].inspect", .expected = .{ .str = "[7, \"b\", \"t\", \"ack\", \"et\", \"\", nil]" } },
        .{ .src = "s = \"⌀12 é\"\nr = [s.length, s[0], s[-1], s[1..2], s[3..20], s[5..9], s.index(\"é\"), s.rjust(7, \"·\")].inspect", .expected = .{ .str = "[5, \"⌀\", \"é\", \"12\", \" é\", \"\", 4, \"··⌀12 é\"]" } },
        .{ .src = "s = \"⌀12\"\nr = begin\n s[3]\nrescue IndexError => e\n e.message\nend", .expected = .{ .str = "String index 3 is out of bounds (size 3)" } },
    });
}

test "Array: max, min and minmax keep what they hold while a script's <=> changes the Array" {
    // `<=>` took the best so far off the Array and collected: it was read after it was freed
    const boxes = "class Box\n  attr_reader :v\n  def initialize(v, all)\n    @v = v\n    @all = all\n  end\n" ++
        "  def <=>(other)\n    r = self.v <=> other.v\n    @all.shift\n    other = nil\n    GC.collect\n    junk = (0...50).map { |i| \"taking the freed room #{i}\" }\n    r\n  end\nend\n" ++
        "all = []\n[10, 1, 7, 12, 3, 9].each { |v| all.push(Box.new(v, all)) }\n";
    try expectScripts(&.{
        .{ .src = boxes ++ "m = all.max\nr = [m.v, all.length]", .expected = .{ .nums = &.{ 12, 3 } }, .gc_stress = true },
        .{ .src = boxes ++ "m = all.min\nr = [m.v, all.length]", .expected = .{ .nums = &.{ 1, 3 } }, .gc_stress = true },
        .{ .src = boxes ++ "m = all.minmax\nr = [m[0].v, m[1].v, all.length]", .expected = .{ .nums = &.{ 1, 10, 2 } }, .gc_stress = true },
    });
}

test "Map: fetch and dig show a key they don't find by its first characters" {
    // Written whole, outside the memory limit: a key sharing its parts took gigabytes
    const shared = "k = [1]\n40.times { k = [k, k] }\n";
    try expectScripts(&.{
        .{ .src = comptime rescued("{ a: 1 }.fetch([1, \"b\"])"), .expected = .{ .str = "KeyError: fetch: the Map has no key [1, \"b\"] (its keys: :a)" } },
        .{ .src = shared ++ "r = begin\n { a: 1 }.fetch(k)\nrescue KeyError => e\n [e.message.length, e.message.end_with?(\"... (its keys: :a)\")].inspect\nend", .expected = .{ .str = "[244, true]" } },
        .{ .src = shared ++ "r = begin\n { k => 1, b: 2 }.fetch(:c)\nrescue KeyError => e\n [e.message.length, e.message.end_with?(\"..., :b)\")].inspect\nend", .expected = .{ .str = "[248, true]" } },
        .{ .src = shared ++ "r = begin\n { a: 5 }.dig(:a, k)\nrescue TypeError => e\n e.message.length\nend", .expected = .{ .num = 241 } },
        // Cut where a character ends
        .{ .src = "k = (0...150).map { \"é\" }.join(\"\")\nr = begin\n {}.fetch(k)\nrescue KeyError => e\n m = e.message\n [m.length, m.index(\"...\")].inspect\nend", .expected = .{ .str = "[143, 126]" } },
    });
}

test "Range: min and max of a Range of more values than a count holds" {
    try expectScripts(&.{
        .{ .src = "r = [(0..2e19).max, (0..2e19).min, (1..1e300).max, (-1e300..10).min, (0..1e19).step(0.5).max, (5..1).max].inspect", .expected = .{ .str = "[2e19, 0, 1e300, -1e300, 1e19, nil]" } },
    });
}

test "String: split, replace, sub, index and include? find a long text as a short one" {
    // Past the length a short needle is searched at (core/substring.zig)
    const s = "n = \"ab\" + (0...20).map { \"abc\" }.join(\"\")\ns = (0...4).map { |i| \"<#{i}>\" + n }.join(\"\") + \"<end>\"\n";
    try expectScripts(&.{
        .{ .src = s ++ "r = [n.length, s.split(n) == [\"<0>\", \"<1>\", \"<2>\", \"<3>\", \"<end>\"], s.replace(n, \"-\"), s.sub(n, \"\").length, s.index(n), s.index(n, 4), s.index(n, 200), s.include?(n), s.include?(n + \"c\")].inspect", .expected = .{ .str = "[62, true, \"<0>-<1>-<2>-<3>-<end>\", 203, 3, 68, nil, true, false]" } },
        .{ .src = s ++ "r = [(n + n).split(n), (n + n).replace(n, \"x\"), n.split(n + \"!\").length, n.replace(n + \"!\", \"x\") == n].inspect", .expected = .{ .str = "[[\"\", \"\", \"\"], \"xx\", 1, true]" } },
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

test "String: strip takes the spaces off the ends, empty? is of nothing, blank? of nothing but spaces" {
    try expectScripts(&.{
        .{ .src = "r = [\" \\t a b \\r\\n\".strip, \"\".strip, \"  \".strip, \"a\".strip].inspect", .expected = .{ .str = "[\"a b\", \"\", \"\", \"a\"]" } },
        // strip takes the ends alone, and neither a non-breaking space nor other Unicode spaces
        .{ .src = "r = [\" a  b \".strip, \"\u{a0}a\u{a0}\".strip.length].inspect", .expected = .{ .str = "[\"a  b\", 3]" } },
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
        // One name each, Ruby's: strip, start_with? and end_with? (no trim, starts_with?, ends_with?)
        .{ .src = "r = [\"  a \".strip, \"abc\".start_with?(\"ab\"), \"abc\".end_with?(\"bc\"), \"abc\".end_with?(\"b\")].inspect", .expected = .{ .str = "[\"a\", true, true, false]" } },
        .{ .src = comptime rescued("\"abc\".starts_with?(\"a\")"), .expected = .{ .str = "NoMethodError: undefined method 'starts_with?' for String" } },
        .{ .src = comptime rescued("\"abc\".trim"), .expected = .{ .str = "NoMethodError: undefined method 'trim' for String" } },
        .{ .src = comptime rescued("(1..2).cover?(1)"), .expected = .{ .str = "NoMethodError: undefined method 'cover?' for Range" } },
        .{ .src = comptime rescued("[1].clone"), .expected = .{ .str = "NoMethodError: undefined method 'clone' for Array" } },
    });
}

test "String: center pads both sides, sub replaces the first, index finds by character" {
    try expectScripts(&.{
        .{ .src = "r = [\"abc\".center(6, \"*\"), \"abc\".center(10, \"12\"), \"abc\".center(2), \"héé\".center(7, \"é\")].inspect", .expected = .{ .str = "[\"*abc**\", \"121abc1212\", \"abc\", \"ééhéééé\"]" } },
        .{ .src = comptime rescued("\"a\".center(5, \"\")"), .expected = .{ .str = "ArgumentError: center: the padding is empty" } },
        .{ .src = comptime rescued("\"a\".center(2_000_001)"), .expected = .{ .str = "RangeError: center: a width of 2000001 would add more than 1000000 characters" } },
        // `replace` replaces every one: it is Ruby's gsub
        .{ .src = "r = [\"a-b-c\".sub(\"-\", \"+\"), \"a-b-c\".replace(\"-\", \"+\"), \"abc\".sub(\"x\", \"y\"), \"abc\".sub(\"\", \"-\")].inspect", .expected = .{ .str = "[\"a+b-c\", \"a+b+c\", \"abc\", \"-abc\"]" } },
        .{ .src = "r = [\"héllo wörld\".index(\"wö\"), \"abcabc\".index(\"b\", 2), \"abcabc\".index(\"b\", -2), \"abc\".index(\"z\"), \"abc\".index(\"\", 3), \"abc\".index(\"a\", 9)].inspect", .expected = .{ .str = "[6, 4, 4, nil, 3, nil]" } },
        .{ .src = comptime rescued("\"abc\".index(\"a\", 1.5)"), .expected = .{ .str = "ArgumentError: index: the start is a whole number, got 1.5" } },
    });
}

test "String: lines drops the line ends, capitalize, lstrip and rstrip" {
    try expectScripts(&.{
        // Without their ends, where Ruby keeps them; a last line end starts no line
        .{ .src = "r = \"a\\nb\\r\\nc\\n\".lines.inspect", .expected = .{ .str = "[\"a\", \"b\", \"c\"]" }, .gc_stress = true },
        .{ .src = "r = [\"\".lines, \"a\\n\\nb\".lines, \"x\".lines].inspect", .expected = .{ .str = "[[], [\"a\", \"\", \"b\"], [\"x\"]]" } },
        .{ .src = "r = [\"hELLO world\".capitalize, \"\".capitalize, \"1st\".capitalize].inspect", .expected = .{ .str = "[\"Hello world\", \"\", \"1st\"]" } },
        .{ .src = "r = [\" \\tx  \".lstrip, \"  x \\n\".rstrip, \"  x  \".strip].inspect", .expected = .{ .str = "[\"x  \", \"  x\", \"x\"]" } },
    });
}

test "Array: index finds a value or what a block wants, partition splits by the block" {
    try expectScripts(&.{
        .{ .src = "a = [3, 1, 4, 1]\nr = [a.index(1), a.index { |x| x > 3 }, a.index(9), [1, nil].index(nil), [[1]].index([1])].inspect", .expected = .{ .str = "[1, 2, nil, 1, 0]" } },
        .{ .src = "r = [1, 2, 3].index { |x| break 7 }", .expected = .{ .num = 7 } },
        .{ .src = comptime rescued("[1].index"), .expected = .{ .str = "ArgumentError: Array#index takes a value to find or a block" } },
        .{ .src = comptime rescued("[1].index(1) { |x| x }"), .expected = .{ .str = "ArgumentError: Array#index takes a value or a block, not both" } },
        .{ .src = comptime rescued("[1].index(1, 2)"), .expected = .{ .str = "ArgumentError: Array#index expects 0 to 1 arguments, got 2" } },
        .{ .src = "r = [3, 1, 4, 1, 5].partition { |x| x.odd? }.inspect", .expected = .{ .str = "[[3, 1, 1, 5], [4]]" }, .gc_stress = true },
        .{ .src = "r = [].partition { |x| x }.inspect", .expected = .{ .str = "[[], []]" } },
    });
}

test "Array: tally counts equal items, minmax gives both ends, take_while and drop_while split at the block" {
    try expectScripts(&.{
        .{ .src = "r = [:a, :b, :a, [1], [1]].tally.inspect", .expected = .{ .str = "{a: 2, b: 1, [1] => 2}" }, .gc_stress = true },
        .{ .src = "r = [[3, 1, 4].minmax, [].minmax, [\"b\", \"a\"].minmax].inspect", .expected = .{ .str = "[[1, 4], [nil, nil], [\"a\", \"b\"]]" } },
        .{ .src = comptime rescued("[1, \"a\"].minmax"), .expected = .{ .str = "TypeError: minmax can't compare Number with String" } },
        .{ .src = "a = [3, 1, 4, 1, 5]\nr = [a.take_while { |x| x < 4 }, a.drop_while { |x| x < 4 }, a.take_while { |x| true }, a.drop_while { |x| true }].inspect", .expected = .{ .str = "[[3, 1], [4, 1, 5], [3, 1, 4, 1, 5], []]" } },
        .{ .src = "r = [1, 2].take_while { |x| break \"stop\" }", .expected = .{ .str = "stop" } },
    });
}

test "Array: rotate, transpose, combination and product make new Arrays" {
    try expectScripts(&.{
        .{ .src = "a = [1, 2, 3, 4, 5]\nr = [a.rotate, a.rotate(-1), a.rotate(12), [].rotate(3), a].inspect", .expected = .{ .str = "[[2, 3, 4, 5, 1], [5, 1, 2, 3, 4], [3, 4, 5, 1, 2], [], [1, 2, 3, 4, 5]]" } },
        .{ .src = comptime rescued("[1].rotate(0.5)"), .expected = .{ .str = "ArgumentError: rotate: the count is a whole number, got 0.5" } },
        .{ .src = "r = [[[1, 2], [3, 4], [5, 6]].transpose, [].transpose].inspect", .expected = .{ .str = "[[[1, 3, 5], [2, 4, 6]], []]" }, .gc_stress = true },
        .{ .src = comptime rescued("[[1, 2], [3]].transpose"), .expected = .{ .str = "IndexError: transpose: row 1 has 1 items, row 0 has 2" } },
        .{ .src = comptime rescued("[[1], 2].transpose"), .expected = .{ .str = "TypeError: transpose needs an Array of Arrays, got Number at index 1" } },
        .{ .src = "r = [1, 2, 3, 4].combination(2).inspect", .expected = .{ .str = "[[1, 2], [1, 3], [1, 4], [2, 3], [2, 4], [3, 4]]" }, .gc_stress = true },
        .{ .src = "r = [[1, 2, 3].combination(0), [1, 2, 3].combination(3), [1, 2, 3].combination(4)].inspect", .expected = .{ .str = "[[[]], [[1, 2, 3]], []]" } },
        .{ .src = comptime rescued("[1].combination(-1)"), .expected = .{ .str = "ArgumentError: combination: the size is a whole number of 0 or more, got -1" } },
        .{ .src = comptime rescued("(1..1000).map { |i| i }.combination(4)"), .expected = .{ .str = "ValueError: combination would build 41417124750 Arrays (limit 10000000)" } },
        .{ .src = "r = [[1, 2].product([3, 4]), [1, 2].product([3], [5, 6]), [1, 2].product, [1].product([])].inspect", .expected = .{ .str = "[[[1, 3], [1, 4], [2, 3], [2, 4]], [[1, 3, 5], [1, 3, 6], [2, 3, 5], [2, 3, 6]], [[1], [2]], []]" }, .gc_stress = true },
        .{ .src = comptime rescued("[1].product(2)"), .expected = .{ .str = "TypeError: Array#product expects Arrays, got Number for argument 1" } },
    });
}

test "Array: `-` keeps the items equal to none of the other's" {
    try expectScripts(&.{
        .{ .src = "r = ([3, 1, 4, 1, 5] - [1, 5]).inspect", .expected = .{ .str = "[3, 4]" } },
        .{ .src = "r = [[[1], [2], :a] - [[1]], [1] - [], [] - [1]].inspect", .expected = .{ .str = "[[[2], :a], [1], []]" }, .gc_stress = true },
        .{ .src = comptime rescued("[1] - 1"), .expected = .{ .str = "TypeError: '-' can't combine Array and Number" } },
    });
}

test "Map: count, any?, all?, none? and find ask about the entries, a block given each key and value" {
    try expectScripts(&.{
        .{ .src = "m = { bolt: 4, nut: 8, washer: 2 }\nr = [m.count, m.count { |k, v| v > 3 }, {}.count].inspect", .expected = .{ .str = "[3, 2, 0]" } },
        .{ .src = "m = { a: 1, b: 2 }\nr = [m.any?, m.any? { |k, v| v > 1 }, m.all? { |k, v| v > 1 }, m.none? { |k, v| v > 5 }, {}.any?, {}.all?, {}.none?].inspect", .expected = .{ .str = "[true, true, false, true, false, true, true]" } },
        .{ .src = "m = { a: 1, b: 2 }\nr = [m.find { |k, v| v > 1 }, m.find { |k, v| v > 5 }].inspect", .expected = .{ .str = "[[:b, 2], nil]" }, .gc_stress = true },
        .{ .src = "r = { a: 1 }.count { |k, v| break 99 }", .expected = .{ .num = 99 } },
    });
}

test "Map: sort_by, min_by, max_by and group_by give entries as [key, value], sum adds what the block gives" {
    try expectScripts(&.{
        .{ .src = "m = { bolt: 4, nut: 8, washer: 2 }\nr = [m.sort_by { |k, v| v }, m.min_by { |k, v| v }, m.max_by { |k, v| k.to_s }].inspect", .expected = .{ .str = "[[[:washer, 2], [:bolt, 4], [:nut, 8]], [:washer, 2], [:washer, 2]]" }, .gc_stress = true },
        .{ .src = "e = {}\nr = [e.sort_by { |k, v| v }, e.min_by { |k, v| v }].inspect", .expected = .{ .str = "[[], nil]" } },
        .{ .src = comptime rescued("{ a: 1, b: \"x\" }.sort_by { |k, v| v }"), .expected = .{ .str = "TypeError: sort_by: the block gave Number and String, which can't be compared" } },
        .{ .src = "m = { bolt: 4, nut: 8 }\nr = [m.sum { |k, v| v * 2 }, {}.sum { |k, v| v }].inspect", .expected = .{ .str = "[24, 0]" } },
        .{ .src = "r = { a: 1, b: 2, c: 3 }.group_by { |k, v| v.odd? }.inspect", .expected = .{ .str = "{true => [[:a, 1], [:c, 3]], false => [[:b, 2]]}" }, .gc_stress = true },
    });
}

test "Map: slice and except pick entries by key, transform_keys renames them" {
    try expectScripts(&.{
        .{ .src = "m = { bolt: 4, nut: 8, washer: 2 }\nr = [m.slice(:nut, :screw, :bolt), m.except(:nut, :screw), m.slice, m].inspect", .expected = .{ .str = "[{nut: 8, bolt: 4}, {bolt: 4, washer: 2}, {}, {bolt: 4, nut: 8, washer: 2}]" } },
        .{ .src = "r = { a: 1, b: 2 }.transform_keys { |k| k.to_s }.inspect", .expected = .{ .str = "{\"a\" => 1, \"b\" => 2}" }, .gc_stress = true },
        // Two keys made one: the later entry's value
        .{ .src = "r = { a: 1, b: 2 }.transform_keys { |k| :x }.inspect", .expected = .{ .str = "{x: 2}" } },
    });
}

test "Range: sum and min/max are worked out, the other new methods are Array's over its values" {
    try expectScripts(&.{
        .{ .src = "r = [(1..100).sum, (1...1).sum, (1..4).sum { |i| i * i }, (0..10).step(2.5).sum].inspect", .expected = .{ .str = "[5050, 0, 30, 25]" } },
        // Not walked: a billion values sum at once
        .{ .src = "r = (1..1_000_000_000).sum", .expected = .{ .num = 500000000500000000 } },
        .{ .src = comptime rescued("(1..1e300).sum"), .expected = .{ .str = "RangeError: Range#sum: the total is beyond the largest number (1.8e308)" } },
        .{ .src = "r = [(1..5).min, (1..5).max, (5..1).min, (1...1).max, (0..10).step(3).max, (10..0).step(-3).min].inspect", .expected = .{ .str = "[1, 5, nil, nil, 9, 1]" } },
        .{ .src = "s = []\nx = (1..3).each_with_index { |v, i| s.push(v * 10 + i) }\nr = [s, x].inspect", .expected = .{ .str = "[[10, 21, 32], 1..3]" } },
        .{ .src = "r = [(1..5).each_slice(2), (1..3).zip([4, 5, 6]), (1..3).flat_map { |i| [i, -i] }].inspect", .expected = .{ .str = "[[[1, 2], [3, 4], [5]], [[1, 4], [2, 5], [3, 6]], [1, -1, 2, -2, 3, -3]]" }, .gc_stress = true },
        .{ .src = comptime rescued("(1..20_000_000).flat_map { |i| [i] }"), .expected = .{ .str = "ValueError: Range#flat_map would build an array of 20000000 values (limit 10000000); iterate with each instead" } },
    });
}

test "Map: symbolize_keys and stringify_keys change the Map's own keys, or with deep: true every level's" {
    try expectScripts(&.{
        .{ .src = "m = { \"a\" => { \"b\" => 1 } }\nr = [m.symbolize_keys, m.symbolize_keys(deep: false)].inspect", .expected = .{ .str = "[{a: {\"b\" => 1}}, {a: {\"b\" => 1}}]" } },
        // Into Maps in Maps and in Arrays, at every level; anything else as it is
        .{ .src = "m = { \"a\" => [{ \"b\" => 1 }, 2, \"s\"], \"c\" => { \"d\" => { \"e\" => 3 } } }\nr = m.symbolize_keys(deep: true).inspect", .expected = .{ .str = "{a: [{b: 1}, 2, \"s\"], c: {d: {e: 3}}}" }, .gc_stress = true },
        .{ .src = "s = { a: [{ b: 1 }], c: { d: 2 } }\nr = [s.stringify_keys(deep: true), s].inspect", .expected = .{ .str = "[{\"a\" => [{\"b\" => 1}], \"c\" => {\"d\" => 2}}, {a: [{b: 1}], c: {d: 2}}]" }, .gc_stress = true },
        // Two keys made one: the later entry's value
        .{ .src = "r = { \"a\" => 1, a: 2 }.symbolize_keys(deep: true).inspect", .expected = .{ .str = "{a: 2}" } },
        .{ .src = comptime rescued("m = {}\nm[:self] = m\nm.symbolize_keys(deep: true)"), .expected = .{ .str = "ValueError: symbolize_keys(deep: true): the Maps and Arrays nest deeper than 256 levels (does one hold itself?)" } },
        .{ .src = comptime rescued("{}.symbolize_keys(deeper: true)"), .expected = .{ .str = "ArgumentError: Map#symbolize_keys does not take a keyword 'deeper' (it accepts: deep)" } },
        .{ .src = comptime rescued("{}.stringify_keys(1)"), .expected = .{ .str = "ArgumentError: Map#stringify_keys takes no positional arguments, only deep:" } },
        .{ .src = comptime rescued("{}.symbolize_keys(deep: 1)"), .expected = .{ .str = "TypeError: Map#symbolize_keys expects true or false for deep, got Number" } },
    });
}
