//! The fuzzers' corpus: grammar snippets, the programs in fuzz_corpus/ (`canonical/` already
//! in the formatter's style, `raw/` in layouts and literals it rewrites; `pnpm
//! check:examples` keeps both lint-clean and the first formatted), the lint snapshot cases
//! and the examples. The front end's fuzz test (fuzz_test.zig) and the runtime's
//! (vm/fuzz_test.zig) start from it.

const examples = @import("examples");

/// The longest input the fuzzer makes: room for every corpus entry.
pub const MAX_INPUT_BYTES = 16 * 1024;

pub const CORPUS_DIR = "src/frontend/fuzz_corpus";
/// fuzz_corpus/canonical/<name>.kup: programs already in the formatter's style.
pub const CANONICAL = [_][]const u8{
    "cad_model",    "classes_modules", "collections", "control_flow", "methods_blocks",  "mixins_visibility",
    "numbers_math", "operators",       "parts_lib",   "shapes",       "strings_objects", "uses_lib",
};
/// fuzz_corpus/raw/<name>.kup: programs in layouts and literals the formatter rewrites.
pub const RAW = [_][]const u8{ "layout", "literals" };

/// Snippets that reach each part of the grammar, then the corpus files, the lint snapshot
/// cases and the examples.
pub const CORPUS = [_][]const u8{
    "",
    // The nightly fuzzer's finds of 2026-10-23: a value's call assigned to, which parsed as
    // an attribute of no name and formatted as a call; and a line ending in an operator that
    // goes on past comments and a blank line, its comments formatted the same twice
    "()() +=-W",
    "I_;we --\n# k kupcad:disable-line unused-variable -- kept\n\n# Hides the next line only.\n# kupcad:disable-next-line unused-variable\nhie that hpcad:disable param-order -- this file\nearly = par",
    // The nightly fuzzer's find of 2026-10-24: a symbol after `!` and a `;`, which the
    // formatter wrote against the `!`, where the lexer read a colon as after a name's `!`
    "!;:\"tab\\t#{1 + 1}\" == :'a\\'b'\nt = { :\"k #{s}\" => :\"#{:\"x\"}\" }.i",
    "x = 1 + 2 * (3 - 4) / 5 % 6 ** 2\ny = -x\nz = !true && false || nil",
    "s = \"a #{1 + 2} b\\n\\t\"\nt = 'raw #{x}'\nu = :sym\nv = :\"with space\"",
    "h = <<~EOS\n  line #{1}\n  two\nEOS\nputs(h)",
    "puts(<<~A.upcase, <<-B) # two bodies\n    a\\t\n      b\n  A\n  c\n  B\nx = <<C + \"!\"\nC\n",
    "a = [1, *[2, 3], 4]\nm = { k: 1, \"s\" => 2, **{ j: 3 } }\nr = (1..5).to_a + (1...5).to_a",
    "def f(a, b = 2, *rest, k: 3, **opts, &blk)\n  yield(a) if block_given?\n  return a + b\nend\nf(1) { |x| x * 2 }",
    "class P < Object\n  attr_accessor :x\n  @@count = 0\n  def initialize(x)\n    @x = x\n  end\n  def self.make = P.new(1)\nend\nmodule M\n  X = 1\nend\nM::X",
    "g = ->(x, y = 1) { x + y }\nh = ->(n) do\n  n * 2\nend\ng.call(1).then { |v| h.call(v) }",
    "case x\nwhen 1, 2 then :a\nwhen String then :b\nelse :c\nend\nwhile i < 3\n  i += 1\n  next if i == 2\n  break if i > 5\nend\nfor v in [1, 2]\n  puts(v)\nend",
    "r = begin\n  raise ArgumentError, \"no\"\nrescue ArgumentError => e\n  e.message\nensure\n  puts(1)\nend\nunless false\n  a ||= 1\n  b &&= 2\nend",
    "import { thing as other } from \"./lib.kup\"\nexport { part }\n# @param width The width\nwidth = param(:width, 10, min: 1)\npart = cube(width).translate(x: 1)&.rotate(z: 45)",
    "CAD.with_config(engine: :brep) do\n  cube(1)\nend\nx = cond ? 1 : 2\nobj&.call\n[1, 2].each_with_index { |v, i| v }",
    // Quoted symbols named with colons (the nightly fuzzer: `:":"` lost its name and formatted
    // to a lone `:`)
    ":\":\"\na = :\"::x\"\nb = { k: :\":\" }",
    // Comments inside a call's arguments, which formatted one way and then another (the
    // nightly fuzzer: the second pass moved those before `)` out to the bracket's indent)
    "iable --\n# k kupcad:disable-line unused-variable -- kept\n\n# Hides the next line only.\n# kupcad:disable-next-line unused-variable\nhie that hpcad:disable param-order -- this file\nearly = param(:width)",
    "f(\n  x, # trailing\n  # own line\n)",
    // A comment after two statements sharing a line, which went to the first one and split
    // the line on the second run (the nightly fuzzer)
    "D0r;z>e --\n# k kupcad:disable-line unused-variable -- kept\n\n# Hides the next line only.\n# kupcad:disable-next-line unused-variable\nhie that hpcad:disable param-order -- this file\nearly = par\n",
    // A map key that is a call, written with `:`, which formats to `=>`: a name before `=>` was
    // read as a call without parentheses, so the output didn't parse (the nightly fuzzer)
    "[1, *[2, 3], 4]\nm = { (1...5).k: 1, \"s\" => 2, **{ j: 3 } }\nr = (1..5).to_a + (1...5).to_",
    "k = 2\nm = { k => 1, a.k => 2, a.k: 3 }",
    // Assignments to calls, which reached the compiler as an attribute of nothing and failed an
    // assertion there (the nightly fuzzer)
    "G()+=G",
    "f() = 1\np.size() += 1\np.size = 2",
    // A lone splat, whose comma the formatter dropped so its output didn't parse, and several
    // names with a compound operator, which was parsed and never applied (the nightly fuzzer)
    " *m , **=[1, *[2, 3], 4]\nm , **= { \nm , **=[1, *[2, 3], 4]\n",
    "*m, = [1, 2]\na, = [3]\n",
    // `%i[]` words that aren't bare symbols, and symbol keys that aren't names, which formatted
    // to `[:a:]` and `{ a b: 1 }` (the nightly fuzzer)
    "%i\x7f\r\rM:%i\x7f",
    "x = %i(a: b) + %i[c d]\nm = { :\"a b\" => 1, :a= => 2, :if => 3 }",
    // The nightly fuzzer's find of 2026-11-04: a comment ending in two carriage returns, which
    // formatted to a CRLF line and read back without one of them
    "A\xcd\xb6#`\r\r",
    // The nightly fuzzer's find of 2026-11-09: a call with no name on a call with none of its
    // own arguments, which lost its `()` (`A.ٳ` then `()` read back as one call)
    "A.\xd9\xb3()()",
    // The nightly fuzzer's find of 2026-11-13: an import of no names in braces, which
    // formatted as an import of the whole file
    "import {} from \"./lib.kup\"\nexport { part }\n# @param width The  thing as other } from \"./lib.kup\"\nexport { part }\n# @param width The width\nwidth = param(:width, 10, min: 1)",
    // The nightly fuzzer's find of 2026-11-20: a string whose text ends in a line break and
    // a comment after its closing quote, which went below the statement, and a blank line
    // above it on the second run
    "\"\n\"#1\x02z",
    // The nightly fuzzer's find of 2026-11-21: an `attr_reader` given a bare name, the
    // colon of its symbol lost, which was "internal compiler error"
    "class Part\n  attr_reader(size)\n  attr_writer(:size)\nend\nA",
    // Paths: open 2D geometry, joined, closed and stroked
    "p = line([0, 0], [10, 0]) + arc(center: [10, 5], r: 5, start: -90, sweep: 180) + polyline([[10, 10], [0, 10]])\n[p.named(\"edge\"), p.close, p.stroke(2, cap: :square).extrude(1), arc(r: 5, start: [0, 0], to: [8, 0], large: true).rotate(45)]",
    // Quoted symbols, read as the string in the same quotes: escapes, interpolation
    "s = :\"tab\\t#{1 + 1}\" == :'a\\'b'\nt = { :\"k #{s}\" => :\"#{:\"x\"}\" }.inspect",
    // Recursions through built-ins, which stop at the VM's nested-run limit (they crashed it)
    "def f(n) = n == 0 ? 0 : [1].map { |x| f(n - 1) + x }[0]\nf(5000)",
    "class Loop < RuntimeError\n  def initialize\n    raise Loop\n  end\nend\nraise Loop",
    // The nightly fuzzer's find of 2026-11-30: an import from an empty path, which the tree
    // kept as an import of no path and the compiler unwrapped
    "import {} from \"\"\nexport { part }\n# @param width The  thing as other } from \"./lib.kup\"\nexport { part }",
    "a = 1\nexport { a } from \"\"\nimport b from ''",
    // A do block after a paren-less call's arguments: the outer call's, braces the nearest's
    "def run(a)\n  yield(a)\nend\nwip = 2\nrun wip do |v|\n  v\nend\nrun [1].map { |v| v } do |w|\n  w\nend\ntest \"a\", skip: !wip do\n  run id 4 do |v| v end\nend",
    // A record class and a superclass that is an expression: Data.define, `class X < Data.define(...)`
    "Point = Data.define(:x, :y)\np = Point.new(x: 1, y: 2).with(y: 3)\nclass Bearing < Data.define(:d, :w)\n  def area = self.d * self.w\nend\nr = [p.to_h, Bearing.members, p == Point.new(1, 3)]",
    // Comparable: a class that defines <=>, the one operator a def names
    "class Size\n  include Comparable\n  def <=>(other) = 0\nend\nr = [Size.new < Size.new, [Size.new].sort.size]",
    // The nightly fuzzer's finds of 2026-12-30, by both generated-program targets: a `next`
    // (or a `return`, or a block's `break`) in an ensure body inside another begin, which
    // runs the outer ensure body on the way out and left the compiler's stack depth at that
    // begin's, failing its assertion
    "\ninspect('raw \\\\ #{x}')\nputs(:xy) unless (false ? (true ? (true ? true : false) : (false ? true : false)) : false)\n[1e-3, -0.5].reject do |x0|\n  (2...3).reject do |x1|\n    v2 = !(true)\n    for v3 in [42]\n      inspect((0..3))\n    end\n  end\n  begin\n    x0 = { \"k\" => [1], n: nil }\n    begin\n      v1, v2 = ((true ? true : !(false)) ? 0 : v2), (!(false) ? (true ? \"x#{{ \"k\" => [1], n: nil }}y\" : (true ? \"%d\" : 'raw \\\\ #{x}')) : (\"\").rjust(\"tab\\tquote\\\" \\u00e9\"))\n    rescue ArgumentError, TypeError => e\n      v3 = 42\n    ensure\n      for v4 in (2...4)\n        nil\n      end\n      puts(((cube(size: -0.5)).transform(((true ? false : false) ? (false ? 2.5 : 1_000) : 1)) - cube(1)))\n      next\n    end\n    v3 ||= Math.abs()\n    v2 = (false ? (square(1, 1)).volume() : square(1, 1))\n    puts({ \"k\" => [1], n: nil }) unless ([[1, 2], [3]]).contains?(42)\n  rescue ArgumentError, TypeError => e\n    benchmark(\"step\") do\n      v3 ||= 1_000\n    end\n  ensure\n    inspect((([]).contains?(v3) ? (true ? -0.5 : 2.5) : v1))\n  end\nend",
    "\n(2...3).each do |x0|\n  inspect(sphere(r: 2.5))\n  begin\n    unless ((([1, nil, \"a\"]).contains?(42) ? 1e-3 : x0.m) > ((true ? true : false) ? x0 : (true ? -3 : 1e-3)))\n      case -0.5\n      when 0, 9\n        nil\n      when 3\n        nil\n      when 0..7\n        nil\n      else\n        nil\n      end\n      for v1 in [1_000, 0, -0.5]\n        nil\n      end\n    end\n    v2, v3 = x0, (((false ? \"#{1 + 1}\" : \"%d\") + (\"a\" + \"#{1 + 1}\"))).rjust\n    v4 = 7\n    inspect((([:inch]).contains?(2.5) ? :inch : :a))\n  rescue ArgumentError, TypeError => e\n    v5 = 0.1\n    v6 = (((([]).contains?(1) ? (true || false) : (false ? true : true)) ? (false ? true : !(true)) : ((false && false) ? (42 <= 2.5) : !(false))) ? (!((1 != 0)) ? polygon([[0, 0], [2, 0], [0, 2]]) : text(v3)) : square(1, 1))\n    v7 = ((((false ? %w[a b] : [])).contains?(0.1) ? (((1...4)).to_a).include?(x0, 1) { |x| x } : [1, 2, 3])).push(0.1, v1) { |x| x }\n  ensure\n    v8 = 0\n    while v8 < 2\n      v8 += 1\n      v9 = (2..4)\n      [1, 1, 0, 42].reject do |x3|\n        nil\n      end\n      unless (v7.contains?(-(42)) ? (false ? (true || true) : (false ? true : true)) : (!(false) ? (false ? false : true) : (false ? false : false)))\n        nil\n      elsif (0 <= 1e-3)\n        nil\n      else\n        nil\n      end\n      v10 = true\n    end\n  end\n  case (v10 ? 1e-3 : 1e-3)\n  when 4, 7\n    inspect(v6)\n  when 0, 8\n    puts((1..1))\n  when 2..7\n    v7 = (v7.contains?(v4) ? v9 : (2...4))\n    if true\n      v11 = {}\n    elsif v10\n      case -3\n      when 4..7\n        nil\n      when 0..9\n        nil\n      else\n        nil\n      end\n      for v12 in (1...4)\n        nil\n      end\n    else\n      v1 += v1\n    end\n  else\n    v13 = v6.extrude(7)\n  end\n  for v14 in (0..4)\n    for v15 in (0...1)\n      v16 = true\n    end\n    case ((false ? 42 : 7) | 7)\n    when 2, 5\n      begin\n        nil\n      rescue ArgumentError, TypeError => e\n        nil\n      ensure\n        nil\n      end\n      [-0.5, 7].map do |x3|\n        nil\n      end\n      inspect(2.5)\n    when 3..5\n      v17 = 0\n      while v17 < 4\n        v17 += 1\n        nil\n      end\n      puts((true ? v13 : cube(1))) if true\n    when 3, 8\n      v18 = 0\n      while v18 < 2\n        v18 += 1\n        nil\n      end\n    else\n      next if (v16 ? (v7.to_a).contains?(-0.5) : true)\n    end\n  end\n  begin\n    next\n    raise(TypeError)\n  rescue RuntimeError\n    begin\n      [-0.5, 42, -0.5].each do |x3|\n        nil\n      end\n    rescue ArgumentError, TypeError => e\n      v19, v20 = 2.5, (\"a\" + (true ? \"%d\" : 'raw \\\\ #{x}'))\n    ensure\n      next\n    end\n  ensure\n    v21 = 0\n    while v21 < 3\n      v21 += 1\n      v1 = torus(minor_r: 0.1)\n    end\n  end\nend",
    @embedFile("../tools/lint/snapshots/brep_unsupported.kup"),
    @embedFile("../tools/lint/snapshots/clean_model.kup"),
    @embedFile("../tools/lint/snapshots/compile_error.kup"),
    @embedFile("../tools/lint/snapshots/fixes.kup"),
    @embedFile("../tools/lint/snapshots/nonpositive_size.kup"),
    @embedFile("../tools/lint/snapshots/param_order.kup"),
    @embedFile("../tools/lint/snapshots/segments_as_sides.kup"),
    @embedFile("../tools/lint/snapshots/self_subtraction.kup"),
    @embedFile("../tools/lint/snapshots/shape_mismatch.kup"),
    @embedFile("../tools/lint/snapshots/suppressed_error.kup"),
    @embedFile("../tools/lint/snapshots/suppressions.kup"),
    @embedFile("../tools/lint/snapshots/syntax_error.kup"),
    @embedFile("../tools/lint/snapshots/unknown_keyword.kup"),
    @embedFile("../tools/lint/snapshots/string_append_in_loop.kup"),
    @embedFile("../tools/lint/snapshots/array_append_in_loop.kup"),
    @embedFile("../tools/lint/snapshots/unreachable_code.kup"),
    @embedFile("../tools/lint/snapshots/unused_param_dynamic.kup"),
    @embedFile("../tools/lint/snapshots/unused_param.kup"),
    @embedFile("../tools/lint/snapshots/unused_variable.kup"),
} ++ corpusFiles("canonical", &CANONICAL) ++ corpusFiles("raw", &RAW) ++ blk: {
    var sources: [examples.names.len][]const u8 = undefined;
    for (examples.names, &sources) |name, *source| source.* = @embedFile("example/" ++ name);
    break :blk sources;
};

fn corpusFiles(comptime sub_dir: []const u8, comptime names: []const []const u8) [names.len][]const u8 {
    var sources: [names.len][]const u8 = undefined;
    for (names, &sources) |name, *source| source.* = @embedFile("fuzz_corpus/" ++ sub_dir ++ "/" ++ name ++ ".kup");
    return sources;
}

comptime {
    for (CORPUS) |entry| {
        if (entry.len > MAX_INPUT_BYTES) @compileError("a corpus entry is longer than MAX_INPUT_BYTES");
    }
}
