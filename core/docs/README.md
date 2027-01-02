# KupCAD Language & Architecture Specification

**Version:** 1.0.0

**Core Runtime:** Custom Zig Bytecode VM (`VM`) + Manifold3D (Mesh/Preview) + Locus Native B-Rep (STEP/Analytical)

**Syntax Paradigm:** Ruby-inspired, Expression-based, Method-chaining OOP

## 1. Syntax & Core Concepts

KupCAD (`.kup`) is a high-level, expression-based parametric CAD language executing on a custom stack-based VM. Every shape is a `Shape`: a `Solid`, a `Sketch` or a `Path`, made by its constructors (`cube`, `square`, `line`, or as class methods, `Solid.cube`). Every operation returns a new shape, enabling fluid method-chaining.

### 3D Primitives & Assemblies

Primitives accept intelligent keyword arguments, including native support for rounded corners and chamfers directly during instantiation. Every built-in shape and geometry method checks its keywords: a misspelt or unsupported one is an `ArgumentError` naming the keywords it accepts, never silently ignored. A keyword overrides the same option given positionally: `cube(5, z: 3)` is 5 × 5 × 3. A `polyhedron`'s faces list each face's corners in order, counter-clockwise seen from outside, three or more (a quad, an n-gon): a face of more than three is cut into triangles on its own plane, along its inside when it is concave, the same for both engines. A mesh wound the other way, every face clockwise (an imported one too), is the same solid: it is turned around before either engine builds it. A box's sizes can be one Array, as OpenSCAD writes them: `cube([40, 30, 3])`, `cube([40, 30, 3], true)` centred, `cube(size: [40, 30, 3])`, and `square([20, 10])`. An outline fills whichever way it runs, clockwise too, by the even-odd rule, so a self-crossing one (a bow tie) fills both its lobes; so does a Path's `close`. `regular_polygon(6, across_flats: 10)` is sized by its flats, a nut's wrench size, instead of its corners (`r:`), for an even number of sides. `polygon(points, round_r: 2)` rounds each corner of its outline, a concave one too, by the arc of radius 2 that touches both sides, and `polygon(points, chamfer: 1)` cuts each off by the line between the points 1 back along each side; the arcs stay arcs in a drawing, as `square(round_r:)`'s do. A corner the outline doubles back at, or a side too short for what the corners at its ends take of it, is a `ValueError` naming the point (`polygon: the side from point 0 is 10 long, too short for the corners at its ends, which take 12 of it (round_r = 6)`), and so is a point repeating the one before it; the outlines of `paths:` aren't rounded yet. Two keywords for one option are an `ArgumentError`, not one silently ignored: `r:`, `d:` and `radius:` (`cylinder takes r or d, not both`), `r1:` and `d1:`, `r2:` and `d2:`, `size:` with `x:`, `y:` or `z:`, and `round_r:` with `chamfer:` (a corner is rounded or cut).

```ruby
# Native 3D primitives with built-in filleting
base_box = cube(x: 50, y: 30, z: 20, round_r: 2.0, center: true)
cyl = cylinder(r: 5, h: 40, chamfer: 1.0)
ring = torus(major_r: 10.0, minor_r: 2.0)
custom = polyhedron(points: [[0,0,0], [10,0,0], [0,10,0], [0,0,10]],
                    faces: [[0,2,1], [0,1,3], [0,3,2], [1,2,3]])

# Method-chained transformations & CSG booleans
housing = base_box
  .translate(z: 10)
  .difference(cyl)

# Grouping parts into structured, named assemblies
final_part = assemble(name: "HousingAssembly", parts: [housing, ring])

```

**`sides:` or `segments:`.** `sides:` is a faceted shape: `cylinder(d: 8, h: 5, sides: 6)` is a hexagonal prism (a nut trap), `circle(r: 5, sides: 6)` a hexagon, and `cylinder(r1:, r2:, sides:)` a frustum; the first corner lies on +x. It is the same on both engines. `segments:` only says how finely a round shape is drawn, overriding the resolution (`CAD.config`) for that call: the mesh engine draws a cylinder with that many facets, while the exact B-Rep engine keeps it round. Use `sides:` whenever the facets are the design; giving both is an `ArgumentError`, and a sphere has no `sides:`.

### Parts list (`named`, `bom`)

An assembly's parts list counts its Solids by part: a copy of a part placed elsewhere (`translate`, `rotate`) is the same part again. `named` gives a part the name the list shows, and `material(density:)` (g/cm³) its mass:

```ruby
bolt = cylinder(r: 1.5, h: 20).material(color: "#888888", density: 7.85).named("M3 bolt")
plate = cube(x: 40, y: 30, z: 3).named("plate")
bolts = [[5, 5], [35, 5], [5, 25], [35, 25]].map { |p| bolt.translate(p[0], p[1], 0) }
mount = assemble(name: "Mount", parts: [plate] + bolts)

mount.bom   # [{name: "plate", count: 1, volume: 3600, size: [40, 30, 3], density: nil, mass: nil},
            #  {name: "M3 bolt", count: 4, volume: 107.0, size: [2.7, 2.9, 20], density: 7.85, mass: 0.84}]
```

* **A part** is the shape under a Solid's placement, with its name and material: two Solids are copies when that shape is the same one (equal content, however it was reached) and so are the name and material. A different color or density is another part. A mirrored or scaled copy is a part of its own, with the name it was made with (a left and a right bracket), so rename it to tell them apart: `left.mirror(1, 0, 0).named("bracket R")`. A union of copies is one fused Solid, so one part: assemble the copies to count them.
* **A row** is a Map: `name` (nil when unnamed), `count`, `volume` (mm³), `size` (the bounding box's extent along x, y and z in mm, as the part is made, before its placement), `density` (g/cm³) and `mass` (g, the volume times the density; nil without one). Rows come in the order their parts first appear. The outermost `named` and `material` of a Solid are its part's, as the viewport shows its outermost material.
* **Where:** `assembly.bom`, `solid.bom` (one part), and `kupcad build part.kup --bom bom.json`, which writes the final model's list as JSON. The same parts are what a `.3mf` export holds once each and `--split` writes a file each of (see `kupcad build`) (`{"parts": [...]}`, with `null` for what a part has none of). A name changes nothing an export or the viewport shows. The B-Rep engine can't measure volume yet, so a list of B-Rep parts is a `NotImplementedError`.

### Batch CSG & Operator Overloading

You can use standard math operators (`+`, `-`, `&`) for binary CSG, or utilize batch operations for arrays of geometry to heavily optimize the evaluation graph:

```ruby
# Union or Hull across entire arrays natively
pins = [cylinder(r: 2, h: 10), cylinder(r: 2, h: 10).translate(x: 20)]
casing = union(pins)
convex_wrap = batch_hull(pins)

# Optional parts: leave the nils out with .compact
boss = with_boss ? cylinder(r: 4, h: 6) : nil
part = cube(20).union([boss, rib].compact)
```

`a.union(b, c)`, `.difference`, `.intersection` and `.hull` take shapes of the receiver's kind, or Arrays of them (a Sketch's hull is a Sketch: `circle(5).hull(circle(5).translate(x: 20))` is a slot, its round ends arcs in a drawing); anything else, `nil` included, is a `TypeError` that says where it is. An empty list follows set theory: `a.union([])` and `a.difference([])` are `a`, `a.intersection([])` is the empty shape, and the global `union([])` is the empty Solid (a valid part, `empty?`, that renders nothing), so a list of optional parts that ends up empty is never an error; only `batch_hull([])` is, a hull of nothing being no shape. `a.difference(b, c)` removes `b` and `c` from `a`, the same as `a - b - c`.

---

## 2. 2D Sketching, Profiles, & Text

The `Sketch` class's primitives (`square`, `circle` and the rest, or `Sketch.square`) are 2D shapes that can be swept into 3D. A Sketch takes `named(name)` and `material(color:, alpha:)` as a Solid does: its name and colour are its drawing's (what a 2D export writes it as), stay through its moves (`translate`, `rotate`, `scale`, `mirror`), and are not the Solid's that is extruded from it, nor an offset's. `sketch.area` is how much it encloses (its holes left out), in mm². `sketch.export_svg(path)` and `sketch.export_dxf(path)` write it as a drawing, as `kupcad build -o part.svg` writes the model (see `kupcad build` below).

```ruby
# Advanced 2D Polygons with Hole support (Even-Odd winding rules)
profile = polygon(
  [[0,0], [10,0], [10,10], [0,10], [2,2], [8,2], [8,8], [2,8]],
  paths: [[0, 1, 2, 3], [4, 5, 6, 7]] # Point indices: the outline, then an inner cutout hole
)

# Text Generation with alignment and typography controls
label = text("KupCAD", size: 12.0, font: "sans", halign: "center", valign: "baseline")
# One line, shaped as the font says: kerned ("AV" and "To" sit closer than their advances put
# them), with its ligatures, Arabic's joining forms and the Indic scripts' reordering; a
# right-to-left script (Arabic, Hebrew) runs right to left, and a line mixing directions is
# ordered as Unicode's bidirectional algorithm says.
# A symbol the font lacks ("⌀", "⌴", "⏚", "✓", "→"...) comes from the embedded symbol font, at
# the same size and on the same baseline; a character neither has is a ValueError naming it
# ("中", an emoji, a line break).
# The fonts: "sans" (Roboto, the default; also "default"), "sans-bold" (Roboto Bold, strokes half
# again as thick, for text printed small; :sans_bold as a Symbol), "mono" (Roboto Mono; also
# "monospace"), "serif" (Roboto Serif) and "stencil" (Allerta Stencil), as a String or a Symbol.
# Any other name is an ArgumentError listing them.

# Sweeping 2D into 3D
label_3d = label.extrude(5.0)
knob = regular_polygon(sides: 6, r: 15).translate(x: 20).revolve(deg: 360)
thread = circle(r: 1).translate(x: 3).helix(h: 20.0, twist: 3600) # 10 turns, pitch 2

```

---

### Paths (`line`, `polyline`, `arc`)

A Path is open 2D geometry: lines and arcs from a start point (and the cubic curves an imported drawing's open lines have, `import_svg(paths: true)`), exact, with no kernel form of its own. `line([x1, y1], [x2, y2])`, `polyline([[x, y], ...])` and `arc` make one; `+` joins two where the first ends and the second starts (an error names the points when they don't meet). A path also goes on from its end: `.line_to([x, y])`, `.arc_to([x, y], r:, ccw: true, large: false)` (the arc `arc(r:, start:, to:)` would draw from there) and `.tangent_arc_to([x, y])`, the arc that leaves the end the way the path does, with no corner, to the point (`line([0, 0], [10, 0]).line_to([10, 5]).tangent_arc_to([5, 10]).line_to([0, 10]).close` is a slot with a round corner). `.fillet(r)` rounds each corner where two sides (lines or arcs) meet by the arc of radius `r` that touches both, and `.chamfer(size)` cuts each off `size` back along each side, round an arc (`polyline([[0, 0], [10, 0], [10, 10]]).fillet(3)` goes 7 along, a quarter turn of radius 3, and 7 up); beside an arc, the arc gives up the part of its sweep the corner takes. The path's ends stay where they are, so do a joint where it goes on smoothly (an arc that leaves along the line before it, as `tangent_arc_to` draws one) and one beside a curve, and a corner it doubles back at, a segment too short for its corners, or an arc that turns the corner's way more tightly than the fillet (which can't touch it) is a `ValueError` naming the point, as for `polygon(round_r:)`. An arc is given by its centre, radius, start angle and sweep in degrees (`arc(center: [0, 0], r: 10, start: 0, sweep: 90)`, counter-clockwise when the sweep is positive), or by its radius and two points (`arc(r: 10, start: [0, 10], to: [10, 0])`, the short way round counter-clockwise unless `large: true` or `ccw: false`); `end` and `from` are keywords of the language, which is why an arc's end is its `sweep` or `to`. A Path moves as a Sketch does (`translate`, `rotate`, `scale` evenly, `mirror`), answers `start`, `end`, `length` and `bbox` (its own bounds, an arc's bend included), and takes `named` and `material(color:)` for a drawing. `close` turns it into a Sketch (its end joined straight back to its start; the arcs and curves stay so in a drawing) and `stroke(width, cap:)` into the Sketch of its band, `cap:` its ends (`:round`, the default, `:butt` or `:square`, the joins round), so either can be extruded. A Path exports as a drawing (`export_svg`, `export_dxf`, or as part of the model), open and unfilled, its arcs and curves exact; a 3D format refuses one (close or stroke it first). A Path has no `extrude`, `revolve`, `hull` or `offset`, nor a boolean with another shape: calling one is a `NoMethodError` that says to close or stroke it, which `kupcad check` reports before the script runs (`shape-mismatch`).

```ruby
hook = line([0, 0], [10, 0]) + arc(center: [10, 5], r: 5, start: -90, sweep: 180) + polyline([[10, 10], [0, 10]])
plate = hook.close.extrude(3)
wire = hook.stroke(1.5).extrude(1)
[hook.named("outline"), plate.translate(y: 20)]   # the drawing has the open outline and the plate's silhouette
```

## 3. Core Standard Library & Block Iteration

KupCAD is a Turing-complete language with a robust standard library and functional iteration patterns.

### Blocks and Closures

KupCAD fully supports Ruby-style block execution using `do |args| ... end` or `{ |args| ... }`. When a call written without parentheses has another call among its arguments, a `do ... end` block is the outer call's and a `{ }` block the nearest call's, as in Ruby: `run job do ... end` gives the block to `run`, and `puts list.map do |v| ... end` to `puts`, which takes none (write `puts(list.map do |v| ... end)`, or braces).

```ruby
# Using the block to generate an array of cylinders
pegs = []
(0...3).each do |row|
  pegs.push(cylinder(r: 2, h: 10).translate(x: row * 10))
end

# Counted loops
4.times { |i| puts(i) }            # 0, 1, 2, 3
1.upto(3) { |i| puts(i) }          # 1, 2, 3
3.downto(1) { |i| puts(i) }        # 3, 2, 1

```

`break value` inside a block ends the iteration and becomes the method's return value; `next` skips to the next element.

### Lambdas

A lambda is a block stored in a variable. It is a value, so it is called with `.call`:

```ruby
double = ->(x) { x * 2 }
plate = ->(w, h = 10, thickness: 2) do
  cube(x: w, y: h, z: thickness)
end

double.call(4)               # 8
plate.call(30, thickness: 3) # defaults and keyword parameters work as in a def

def apply(f, v)
  f.call(v)                  # a lambda passed as an argument is called the same way
end
apply(double, 5)             # 10
```

The rule is the same everywhere:

* **Named functions** (a `def`, or a built-in such as `cube`) are called by name, with or without parentheses: `plate_width`, `twice(4)`, `twice 4`, `cube` (the same as `cube()`). A `def` takes the arguments it declares (a list takes one each of `*rest`, `**opts` and `&block`, as in Ruby): `twice(1, 2)` or `twice` is an `ArgumentError` (`twice takes 1 argument, got 2`), and so are keyword arguments to a `def` without keyword parameters, a keyword it doesn't declare (`plate(thicknes: 3)`: `plate does not take a keyword 'thicknes' (it accepts: thickness)`, unless it takes `**opts`, a Map of the keywords no parameter names: `{}` for none), and a keyword parameter with no default left out (`def plate(width:)`, called `plate`: `plate needs the keyword 'width'`). A keyword given `nil` takes its default when it has one, as a positional does, so a value passed on may be absent. A Map passed as a positional argument stays one; only `key: value` arguments reach the keyword parameters. Blocks and lambdas are lenient about both.
* **Source files are UTF-8.** One that isn't is reported as a syntax error at its first bad byte. A byte order mark at the start is skipped (it used to glue to the first name), and a column on the first line counts from after it; so is one at the start of a JSON, OBJ or DXF file a script imports (each read it as part of the first token).
* **One statement per line**, or several separated by `;`: `x = 1; y = 2`. Two side by side, such as `puts 1 2`, are a syntax error (as in Ruby). A block's closing word ends the statement before it, so `if ok then 1 else 2 end` is one line.
* **Spacing decides what follows a name**, as in Ruby and Crystal. After a method name, `-1`, `+1`, `*xs`, `**opts`, `&blk` or `[...]` written with a space before and none after is the first argument: `puts -1`, `count *xs`, `list.map &blk`, `extrude [0, 0, 10]`. A line break after the operator counts as a space, so an operator ending its line is arithmetic on the next one (`total -` then `1` on the next line is `total - 1`). After a variable (a local bound earlier in this or an enclosing body, a parameter, a constant, `@field` or `$global`) the same tokens are arithmetic or indexing: `x -1` is `x - 1`, `pts [0]` is `pts[0]`. `name(` with no space holds the arguments; `name (` with a space only groups the first one, so `puts (1 + 2) * 3` prints 9, and `f (1, 2)` is a syntax error. A call without parentheses takes everything after it as arguments: `[f -1, 2]` is `[f(-1, 2)]`, so write `[(f -1), 2]` or `[f(-1), 2]`.
* **Callable values** (a lambda, a block captured with `&blk`, a bound method from `obj.method(:name)`) are called with `.call`, which, like any method, needs no parentheses: `f.call`, `f.call(3)`. A bare `f` is always the value itself, so it can be stored or passed along; `f(3)` is a `TypeError`. A block can also be called implicitly with `yield`, which is an expression like any call (`x = yield`, `yield(v).round`, `ok ? yield : 0`), and `block_given?` tells whether the method got one.

Any call (to a method, a lambda's `.call`, `super` or `yield`) can spread its arguments as in Ruby:

```ruby
def box(x, y, z, center: false)
  cube(x: x, y: y, z: z, center: center)
end

size = [10, 20, 5]
opts = { center: true }
box(*size)                  # box(10, 20, 5)
box(*size, **opts)          # box(10, 20, 5, center: true)

double = ->(v) { v * 2 }
[1, 2, 3].map(&double)      # [2, 4, 6]: a lambda passed as the block
```

`*array` spreads an Array into positional arguments, `**map` a Map into keywords, and `&f` passes a lambda (or `nil`, for no block) as the call's block. A lambda passed as an ordinary argument stays an argument, even in last position.

### Loops

```ruby
for i in 0...4                         # an Array, a Range or a Map
  cube(2).translate(i * 5, 0, 0)
end

for x, y in [[0, 0], [10, 5]]          # several variables spread each element
  cylinder(r: 1, h: 3).translate(x, y, 0)
end

for size, *rest in [[3, :m3, :hex]]    # one of them may take the rest
  puts size
end

for name, d in { m3: 3, m4: 4 }        # a Map yields [key, value] pairs
  puts "#{name}: #{d}"
end

n = 0
while n < 3                            # `until` loops while the condition is false
  n += 1
end
```

* `for` walks a Range exactly as `.each` does (steps, exclusive ends, negative and fractional steps), an Array as it is at each step (elements pushed during the loop are visited too), and a Map's pairs in insertion order (the entries there when the loop began, in place: one deleted before its turn isn't given, nor one added, nor one deleted and put again). Anything else is a `TypeError`. One variable takes each element whole; several spread it like a multiple assignment.
* As in Ruby, a loop opens no scope: the loop variables, and whatever the body assigns, are still there after it.
* `next` skips to the next element and `break value` ends the loop with that value; otherwise a `for` loop's value is what it iterated, and a `while` loop's is `nil`. Unlike in a block, `return` inside a loop returns from the enclosing `def`.

### Differences from Ruby

KupCAD borrows Ruby's syntax but deliberately keeps a simpler model; these are design choices, not missing features:

* **`$name` is a global of its own file.** A `def` or block that assigns it changes the file's, where a plain name would make a local, and a file it imports has a `$name` of its own; a `$` that starts no name is a syntax error ("Unexpected character '$'"). Comments are `#` lines, and `/* */` is no comment.
* **Lambdas are the only callable objects.** Write `->(x) { ... }` or `-> do ... end`; there is no `proc`, `Proc.new` or `lambda { }`. Call one with `f.call(3)` (or `f.call` with no arguments); `f.()` and `f[3]` don't exist. A lambda is a `Proc` and a bound method (`obj.method(:name)`) a `Method`: classes with `call` and `to_s` of their own (so `f.respond_to?(:call)` is true, and they print as `#<Proc>` and `#<Method Array#size>`), Object's methods, and no `arity`, `parameters` or `curry`; both are sealed, as every built-in class is.
* **A lambda behaves exactly like a block.**
  * `return value` and `next value` leave just the block or lambda with that value; neither returns from the enclosing `def`. Use `break value` to stop an iteration and hand back a result: `[10, 20].each { |v| break v * 2 }` is `20`. A `break` leaves the call the block was given to: `m { break 5 }` is `5` and `m` stops where it stands, whether it reached the block through `yield` (from its own body or from inside another block), by handing it on with `each(&blk)` or with `blk.call`. `break` is only valid in a block given to an iterating method (not in a lambda, and an `ArgumentError` in a block given to `highlight`, `ghost`, `benchmark` or `assert`). An iteration reaches the elements its block adds to the array or map it iterates, as in Ruby.
  * Both are lenient about arguments: missing ones are `nil` and extra ones are dropped, where a Ruby lambda would raise an `ArgumentError`.
  * Inside a method, both see the method's context: `self`, `yield` and `block_given?` refer to the method's receiver and block, `super` continues the method, and a private call is allowed, exactly as in the method's own body. Only the argument-less `super` must be spelled out there (`super(a, b)`), because a block can't know the method's parameters. `yield`, `block_given?` and `super` outside a `def` are compile errors.
* **Block parameters don't unpack arrays automatically.** `[[1, 2]].map { |a, b| ... }` binds `a = [1, 2]` and `b = nil`; destructure explicitly with `|(a, b)|`, which nests (`|(a, (b, c))|`) and takes one splat for the rest, as `a, *rest = value` does (`|(first, *rest)|`, `rest` an Array), but no default or keyword, as in Ruby. Iterating a Map passes the key and the value separately, so `{ x: 1 }.each { |k, v| ... }` works as in Ruby.
* **No Enumerator.** `each_with_index`, `each_cons(n)` and `each_slice(n)` without a block give an Array (of `[item, index]` pairs, of windows), which `map` and the rest take from there: `pts.each_cons(2).map { |(a, b)| Math.hypot(b[0] - a[0], b[1] - a[1]) }`. With a block they give the receiver, as `each` does.
* **A loop header ends at the line break (or `;`), with no `do`.** Write `for x in xs` or `while n < 3` and start the body on the next line; Ruby's optional `for x in xs do` and `while cond do` are syntax errors that point at the `do`. A block inside the header still works in brackets or braces: `for x in xs.map { |v| v * 2 }`.
* **Visibility is declared per method.** Write `private def helper ... end` (or `public def`); there are no section-style `private` / `protected` lines that change the visibility of the methods after them, and there is no `protected`. A private method can be called from inside its class or a subclass (including on another instance of that class, and from a block inside such a method) but not from outside. `super` always continues above the class whose `def` contains it, so a chain `C < B < A` runs `C#foo`, `B#foo`, `A#foo` once each; a class variable `@@x` belongs to the class whose code first assigns it and is shared with its subclasses, never with an unrelated class.
* **`self` in a class or module body is the class or module being defined**, as in Ruby, so `@@count = 0`, `LIMIT = self.compute`, `self.helper(...)` and `class << self` work there; a block in the body sees the same `self`.
* **Compound assignment** works on variables, instance variables, properties and indexes: `x += 1`, `@n -= 2`, `a[i] *= 3`, `obj.p ||= default` (assigns only when the current value is `nil` or `false`; the right-hand side is evaluated only then) and `x &&= v`. An instance variable that was never assigned reads as `nil`, also where a method has its name (`@v` inside `def v`).
* **`include` takes a Module, inside a class body** (`include M` in a module, or a non-Module, is a `TypeError`), and a superclass must be a Class (`class A < X` with `X = 5` is a `TypeError`), both rescuable like any error. The superclass is any expression giving one, as in Ruby: `class Bearing < Data.define(:d, :outer)`.
* **Methods on the current object are called through `self.`** — a bare `plate` inside a method is resolved as a variable, not as a method call.
* **Built-in classes are sealed.** A built-in class or module can't be reopened (`class Solid` and `module Math` are `builtin-redefined` errors) or subclassed: `class Bracket < Solid` is a `TypeError`, as is a subclass of `Number`, `Array` or any other built-in kind of value, since those values come from literals, constructors and methods and an instance of a subclass would be none of them. (A subclass of `Number` was accepted, and calling one of its methods crashed.) The errors stay open: `class FitError < StandardError` is the way to raise your own. A class of your own builds or holds a shape instead:

  ```ruby
  class Bracket
    def initialize(width:)
      @width = width
    end

    def solid
      cube(x: @width, y: 20, z: 4) - cylinder(d: 4, h: 10).translate(@width / 2, 10, -1)
    end
  end

  Bracket.new(width: 40).solid.translate(z: 5)
  ```
* **Recursion has fixed limits**, where Ruby's depends on its stack: 100,000 calls deep, and 200 calls nested inside built-ins (a method that a block given to `map` or `each` calls again, or a raised class whose `initialize` raises), which run on the native stack. Past either, the run stops with `Call stack overflow`, which `rescue` doesn't catch (Ruby's `SystemStackError` can be caught).
* **No `retry`, `alias` or `__method__`.** A script is deterministic, so a `retry` with nothing changed fails again forever: write the fallback in the `rescue` clause (`rescue GeometryError` then the coarser version of the part). For a second name, define it: `def d = self.diameter`. Errors already name the method they come from, so write the name in a message yourself. All three are read as variables today, so they fail when the line runs ("Undefined variable 'retry'"), not when the script is checked.
* **Methods can read top-level variables** (convenient for parametric scripts: `width = param(:width, ...)` is visible inside every `def`). Assigning inside a `def`, or inside a block within it, always creates a local, so a helper's scratch `x` never overwrites a top-level `x`. Top-level code, and blocks or lambdas written at the top level, do update top-level variables. A class or module body reads the variables around it and keeps what it assigns to itself: its blocks see it, its methods don't (a constant or `@@name` is for them), and after the body's `end` it is gone. `$name` is the file's wherever it is assigned (see above).

```ruby
width = 20
def plate
  margin = 2              # local to plate
  width - margin          # reads the top-level width
end
def scratch
  width = 0               # a new local: the top-level width is still 20
end
```

```ruby
class Bracket
  def build
    self.plate.difference(self.holes)
  end

  private def plate
    cube(x: 40, y: 20, z: 3)
  end

  private def holes
    cylinder(r: 2, h: 10).translate(x: 10, y: 10)
  end
end
```

### Errors

Mistakes found before a script runs (a syntax error, `break` outside a loop, assigning to a built-in such as `cube = 5`) are reported by `kupcad check`, `kupcad build` and the editor with the file, line and column, and a code after the message, as a lint finding names its rule: `part.kup:2:1: E: 'cube' is a built-in and can't be assigned [builtin-redefined]`. A message may be reworded in any release; a code stays, so it is the one to search for or match in a script (the editor gets it as the diagnostic's code, `kupcad check --format json` as `code`, SARIF as the `ruleId`). Everything else is raised at run time, with its class (below) instead.

| Code | Means |
|---|---|
| `invalid-utf8` | The source isn't valid UTF-8. |
| `unexpected-character` | A character that starts no token, outside a string or comment (`x = $`). |
| `unterminated-string` | A string, symbol or `%`-literal never closed before the end of the file. |
| `unterminated-heredoc` | A heredoc whose closing line never comes. |
| `runs-into-heredoc` | A line that runs on into the body of a heredoc it opened (`<<~EOS + "a` and the string's end on the next line). |
| `invalid-escape` | A backslash in a string that starts no escape (`"\q"`), or a `\u` escape that names no character. |
| `invalid-number` | A malformed number, or one beyond the largest (`1e999`). |
| `unexpected-token` | Something other than what the syntax needs here, such as an unclosed parenthesis (`cube(1`). |
| `invalid-expression` | A token that can't start an expression (`x = )`). |
| `invalid-assignment` | An assignment that can't be made: to a call (`f() = 1`, `part.size() += 1`, a value's own call `(f)() = 1`), which gives a value but holds none (assign to a variable, an attribute, `part.size = 2`, or an element, `list[0] = 2`), or to several names with an operator other than `=` (`a, b += 1`; give each its own). |
| `nesting-too-deep` | Code, or interpolation in a string, nested deeper than the limit. |
| `misplaced-import` | An `import` or `export` inside a method, class or block; they belong at the top level. |
| `import-without-from` | An `import` without its `from` path, or an `import` or `export` from an empty one (`import part from ""`). |
| `import-attribute` | An import's `with { }` with a key other than `type`, `repair` or `layers`, a type that names nothing an import reads (`with { type: "yaml" }`), an option that isn't written out as a literal, or one for another kind of file (`repair:` on a DXF, `layers:` on a mesh). |
| `file-import-names` | An import or re-export of a mesh (STL, OBJ, 3MF, STEP) or a font in braces (`import { teeth } from "./gear.stl"`): it has no names in it, so its one value is named bare (`import gear from "./gear.stl"`); or of any file naming more than one variable without braces. |
| `misplaced-do` | A `do` after a `while`, `until` or `for` header, which ends at the line break. |
| `spaced-parentheses` | Several arguments in parentheses with a space before them, which hold one value (`f (1, 2)`; write `f(1, 2)`). |
| `invalid-parameter` | A parameter, block parameter or loop variable that can't be one: an instance, class or global variable (`def f(@x)`), a second `*rest`, `**opts` or `&block` in one list (`def f(*a, *b)`), a default or keyword in a block's `(a, b)`, a block for a block parameter. |
| `unexpected-block` | A call given two blocks (a `&block` argument and a `do` or `{ }` block), or `yield` given one. |
| `misplaced-splat` | A `*` or `**` outside an array, a hash or a call's arguments. |
| `outside-loop` | A `break` or `next` outside a loop or block. |
| `outside-method` | A `yield`, `block_given?` or `super` outside a method. |
| `variable-not-captured` | At a debugger's pause: a variable, or `self`, read in a block that doesn't use it; or a variable outside a class or module body, assigned in the body. |
| `invalid-attribute` | An `attr_reader`, `attr_writer` or `attr_accessor` given something other than a name written as a symbol or a string (`attr_reader(size)`; write `attr_reader(:size)`), or a name that is none: empty, or with anything but letters, digits and `_` in it (`attr_reader(:"a b")`, `attr_reader(:ok?)`). They define their methods while the script compiles, so a name can't be computed. |
| `invalid-test` | A test block (`test("name") do ... end`) somewhere other than the top level of a file (inside a `def`, a class, a block or a branch), without a block, or without a name written as a string literal and a block that takes no parameters, with an empty name (`test("") do`), or with an argument after the name other than `skip:`. See *Tests* under section 10. |
| `builtin-redefined` | A built-in, such as `cube`, assigned or redefined. |
| `import-collision` | An import named like a variable of the file. |
| `export-before-definition` | An `export` of a name the file sets only further down (`export { w }` above `w = 1`): an export reads its names where it stands, so move it below them. |
| `used-before-definition` | A name the top level reads where only a line further down sets it (`puts(w)` above `w = 1`), outside a loop, a method or a block, which may run after it. |
| `too-many-parameters` | A method or block with more than 255 parameters. |
| `too-many-arguments` | A call with more than 255 arguments. |
| `too-many-variables` | A function with more than 65,535 variables, or more than 255 captured from outside. |
| `too-many-constants` | A function with more than 65,535 literals and names, a map literal with more than 32,767 entries, or a call with more than 32,767 keyword arguments. |
| `too-many-calls` | A script with more than 65,536 method calls. |
| `too-many-global-uses` | A script with more than 65,536 uses of top-level variables. |
| `too-many-problems` | A file with more than 1,000 problems: the first 1,000 are listed, and this says how many were left out. Fix the first ones and check again. |
| `out-of-memory` | Memory ran out while compiling. |
| `internal-error` | A bug in KupCAD's compiler; please report it with the script. |

`raise` and `begin … rescue … ensure … end` work as in Ruby: `raise "msg"` raises a `RuntimeError`, `raise Klass, "msg"` raises `Klass.new("msg")` and `raise Klass` an instance whose message is the class name; `ensure` runs however the `begin` is left (normally, after a matching `rescue`, by `return`, `break` or `next`, or by an error nobody rescued, which goes on after it), and an error raised inside `ensure` replaces the one in flight. The one exception is a block's `break` that leaves a method through `yield`: the method is abandoned at once, and `ensure` bodies pending in it don't run. The `rescue` modifier covers its whole statement, as Ruby's does: `parts.push make_part(spec) rescue parts.push(fallback)` pushes one of the two, and `x = f y rescue 0` assigns either; within brackets it covers what is in them. Errors raised by the language and the standard library are instances of specific classes, all subclasses of `StandardError`, so they can be rescued by kind (`rescue ValueError => e`, also by a scoped name such as `rescue Parts::MyError`, or by the bare name inside the module that defines the class); `e.message` holds just the message:

| Class | Raised for |
|---|---|
| `ArgumentError` | Wrong number of arguments, a missing block, a keyword the method doesn't take (`revolve(angle: 90)`; the message lists the accepted ones), more positional arguments than it takes (`extrude(10, 5)`: `extrude takes at most 1 positional argument (h), got 2`) |
| `TypeError` | A value of the wrong type (`polygon([[0, 0], [1, "x"], [0, 1]])`, `5[0]`) |
| `ValueError` | A value of the right type that is out of range or not finite (`cube(-1)`, `segments: 1e9`) |
| `IndexError` | An Array or String index out of bounds (`[1, 2][5]`, `"abc"[9]`; Ruby gives `nil`) |
| `KeyError` | A key a JsonObject's `fetch` or `dig` doesn't find (`machine.fetch(:teeth)`; `machine[:teeth]` gives `nil`) |
| `FrozenError` | A member of a Data record set (`p.x = 3`, or `@x = 3` in its method): a record never changes |
| `RangeError` | A number outside a representable range: arithmetic that overflows (`2 ** 1024`; numbers are 64-bit floats, so beyond ±1.8e308 there is no number), a String's number past it (`"1e400".to_f`), bitwise operands, shift counts. A script that needs a non-finite value writes `Number::INFINITY` or `Number::NAN` |
| `ZeroDivisionError`, `MathError` | Division by zero, an operation producing `NaN` (any arithmetic operator: `Number::NAN + 1`, `Number::INFINITY - Number::INFINITY`) |
| `NameError`, `NoMethodError` | An undefined variable or member, an unknown method |
| `ImportError` | A module that can't be read, parsed or compiled, or a data file (`import_json`), a mesh (`import_stl`, `import_obj`, `import_3mf`), a font (`import_font`) or a drawing (`import_dxf`, `import_svg`) that can't be read |
| `NotImplementedError` | A feature the active engine doesn't support yet |
| `GeometryError` | The geometry kernel failed an operation or produced an invalid solid (e.g. a `polyhedron` that isn't a closed manifold) |
| `AssertionError` | A failed `assert` |
| `RuntimeError` | `raise "message"`, and other runtime failures |

```ruby
begin
  plate = cube(x: width, y: depth, z: thickness)
rescue ValueError => e
  puts("bad dimensions: " + e.message)   # "cube expects ... got -1"
  plate = cube(10)
end
```

A built-in never ignores what it is given: an extra argument, a keyword to a method that takes none, a block to a method that takes none (`xs.length { }`: `Array#length doesn't take a block`), a `nil` or a Sketch in a Solid's `union` is an error, not dropped. `nil` for an optional parameter (`slice(nil)`, `center(nil)`, `segments: nil`) leaves it unset, as if it weren't passed.

An uncaught error stops the script and is printed once with its class, e.g. `ValueError: cube expects x to be a finite number greater than zero, got -1`.

### Native Collections

* **Arrays**: Index with a number (negative from the end) or a Range (`arr[1..2]`, like `.slice`); assign one element at an integer index (`arr[-1] = x`; another index is a `TypeError`). Exposes functional mutators (`.push`, `.pop`, `.shift`, `.unshift`, `.slice`, `.join(separator = "")`), iterators (`.each`, `.map`, `.filter` and its complement `.reject`, `.reduce`), `.compact` (a copy without the `nil`s, for a list of optional parts: `base.union([boss, rib].compact)`), `.flatten` (every nested Array's items in its place, as deep as they go; `.flatten(1)` one level), and native numeric reducers (`.max`, `.min`, `.sum`, `.sort`; `.sum { |x| }` adds the block's values); an Array of Solids or of Sketches sums to their union, as `+` adds them. `.to_h` makes a Map of `[key, value]` pairs, the items or what its block gives for each (`names.to_h { |n| [n, n.length] }`); anything else is an `ArgumentError`. From Ruby's Enumerable: `.each_with_index { |x, i| }`, `.each_cons(n)` (every run of `n` consecutive items: the segments of a polyline are `pts.each_cons(2)`), `.each_slice(n)` (the items `n` at a time, the last slice the rest), `.zip(*others)`, `.uniq` (by `==`, or by the block's result), `.reverse`, `.any?` / `.all?` / `.none?` (of the items, or of the block's results), `.find`, `.include?` (`.contains?` too), `.count` (all, equal to an argument, or for which the block is truthy), `.take(n)` / `.drop(n)`, `.flat_map` (one level), `.sort_by` (stable: items with equal keys keep their order), `.min_by` / `.max_by` (the first of equal ones), `.group_by` (a Map from each key to its items), `.index` (of a value, or of the first item the block is truthy for; Ruby's `find_index`), `.partition` (`[yes, no]` by the block), `.tally` (a Map from each distinct item to its count), `.minmax`, `.take_while` / `.drop_while`, `.rotate(n = 1)`, `.transpose` (rows of equal length), `.combination(n)` (every choice of `n` items, in order: `parts.combination(2)` is every pair, for clearance checks) and `.product(*others)` (every way of taking one item from each); `combination` and `product` build at most 10,000,000 Arrays. `a - b` is the items of `a` equal to none of `b`'s. `sort_by`, `min_by` and `max_by` compare their block's results as `sort` does, Numbers or Strings, and call it once per item. `.sort` gives a sorted copy: Numbers or Strings on their own, anything else with a block returning the sign of the comparison (`sort { |a, b| b <=> a }`). `.max`, `.min` (Numbers or Strings, not mixed) and `.sum` (Numbers) raise a `TypeError` for anything else instead of skipping it, a `MathError` for `NaN`, and `.sum` a `RangeError` when the total overflows; on an empty Array `.max` and `.min` are `nil` and `.sum` is `0`. `==` (and so `!=`, `.contains?` and `case`/`when`) compares Arrays, Maps and Ranges by content, nested ones included; a Map's order doesn't matter.
* **Ranges**: `a..b` (inclusive) and `a...b` (exclusive) iterate with `.each` and `.map`, keep with `.filter` and `.reject` (an Array of the values, as an Array's give), materialize with `.to_a`, and support `.size`, `.count` (with a block, the values it is truthy for), `.include?`, `.first`, `.last`, `.min`, `.max`, `.sum` (worked out without walking the values, so `(1..1_000_000_000).sum` is immediate; with a block, what it gives each), `.exclusive?`, `.each_with_index`, `.each_slice(n)`, `.zip(*others)`, `.flat_map` and `.step(n)` (`(0..1).step(0.25).to_a` → `[0, 0.25, 0.5, 0.75, 1]`; negative steps count down). Iterating with a block (`.each`, `.map`, `.times`, …) has no length limit — like a `while` loop it is bounded only by the instruction budget and cancellation — but building an array (`.to_a`, or the array `.map` returns) is capped at 10,000,000 values (~130 MB). Numbers add `.times`, `.upto(n)` and `.downto(n)`, which require integers.
* **Maps**: `{ width: 10 }` keys by the Symbol `:width` (`{ width: }` is `{ width: width }`); `{ "w" => 10 }`, `{ k => 10 }` and `{ part.name => 10 }` key by the value of what is before `=>`, a name or a call included. A key is found as `==` compares it: an Array, a Map or a Range by what it holds, so `{ [1, 2] => :a }[[1, 2]]` is `:a` and `group_by { |p| [p.x, p.y] }` groups equal pairs (an Array changed after it keys an entry no longer finds it). A `for` loop over a Map, and a block given its entries (`.each`, `.map`, `.filter`, `.reject`, `.transform_values`), is given those there when it began, each with its value when its turn comes: one the block deletes first isn't given, and one it adds isn't either. Exposes key/value manipulation (`.keys`, `.values`, `.key?`, `.delete`, `.get`, `.merge`, `.empty?`, `.size` / `.length`; `.delete` takes the same time however big the Map, the other entries keeping their order, and a key put again after it goes last), `.fetch(key)` (a `KeyError` naming the keys it has when there is none, or `.fetch(key, default)`), `.dig(:a, 0, :b)` through nested Maps and Arrays (`nil` where a step finds nothing, as in Ruby; a JsonObject's `dig` raises there instead, naming the place in its file), and `.filter` / `.reject` / `.transform_values` / `.transform_keys`, which give new Maps, as do `.slice(*keys)` and `.except(*keys)`. From Ruby's Enumerable, with a block given each key and value: `.count`, `.any?` / `.all?` / `.none?` (without a block, of the entries), `.find`, `.sort_by`, `.min_by` / `.max_by` and `.group_by`, each entry as a `[key, value]` pair, and `.sum` (what the block gives each, added up). Keys can be swapped dynamically via `.symbolize_keys` and `.stringify_keys`: the Map's own, or with `deep: true` those of the Maps in it and in its Arrays at every level (a JSON file's data, keyed by Strings throughout: `machine.to_h.symbolize_keys(deep: true)`), past 256 levels a `ValueError`.
* **JsonObjects**: what `import_json` gives for a JSON object: read-only, found by a String or a Symbol key alike (see [Data files](#data-files-import_json)).

### Strings, Symbols & Math

* **Numbers**: All numbers are 64-bit floats; whole numbers print without a decimal point (`3`, `2.5`). Lengths are millimetres, and `.mm`, `.cm`, `.m` and `.inch` write one in another unit: `2.cm` is `20`, `1.inch` is `25.4`, `cube(1.inch)` a one-inch cube. They answer `.odd?` / `.even?` (of whole numbers), `.zero?`, `.positive?`, `.negative?`, `.integer?`, `.finite?`, `.nan?`, `.infinite?`, `.clamp(lo, hi)`, `.between?(lo, hi)`, `.divmod(d)` (`[q, r]`, the quotient rounded down and `%`'s remainder: `-7.divmod(2)` is `[-4, 1]`) and `.truncate(d = 0)` (toward zero, to `d` decimals as `.round` takes them); `Number::EPSILON` is the gap between 1 and the next number, a scale for tolerances. `%` is floored as in Ruby (`7 % -3` is `-2`), `<=` and `>=` are false against `Number::NAN` like `<` and `>`, and `.round(d)` with more decimals than a Number holds leaves it unchanged (`.round(-400)` is `0`). As in Ruby, `-2.abs` is `2`: a minus against a number is part of it (`-2 ** 2` is still `-4`). They print in plain digits while every digit is exact, and in scientific notation from 1e16 (past 2^53, where floats skip integers) and below 1e-6: `2 ** 53` prints `9007199254740992`, `2 ** 60` prints `1.152921504606847e18`, `0.0000001` prints `1e-7`.
* **Strings**: Index by character like Arrays (`"abc"[0]` is `"a"`, `s[-1]` the last, `s[1..2]` a substring). Support `.length`, `.size`, `.upcase`, `.downcase`, `.strip`, `.split` (`split("")` is the characters, as is `.chars`), `.lines` (without their line ends, where Ruby keeps them), `.capitalize`, `.lstrip`, `.rstrip`, `.reverse` (by character), `.index(target, start = 0)` (a character position, or `nil`), `.sub` (the first occurrence), `.replace` (every occurrence, Ruby's `gsub`; an empty target is found before each character and at the end, as in Ruby: `"ab".replace("", "-")` is `"-a-b-"`), and `.rjust(width, pad = " ")` / `.ljust(width, pad = " ")` / `.center(width, pad = " ")` to pad to a width in characters (`"7".rjust(3, "0")` is `"007"`; at most 1,000,000 characters are added). Strings can check for a substring with `.include?` and prefixes/suffixes with `.start_with?` and `.end_with?`, and typecast using `.to_sym`, `.to_f` and `.to_i`: these read a decimal number, `.to_f` with a fraction and an exponent too (`"-2.5e3"`), `.to_i` a whole one (`"42"`), and give `nil` for any other text (`"2.5mm"`, `" 3"`, `"0x10"`, `"1_000"`, `"nan"`, `"inf"`); one past the largest number is a `RangeError`. `%` formats as Ruby's `format` does: `"%05.1f mm" % 3.14159` is `"003.1 mm"`, `"%s x %d" % [name, count]` takes an Array's items in order. The directives are `%d` / `%i` (truncated toward zero), `%f`, `%e`, `%g`, `%x`, `%o`, `%b`, `%s` (as `puts` shows it), `%p` (as `inspect` does) and `%%`, with the flags `-`, `0`, `+`, space and `#`, a width and a precision; `%f` rounds the digits the number prints with, half away from zero (`"%.2f" % 2.675` is `"2.68"`). Unlike Ruby's, more arguments than the format uses is an `ArgumentError`, as fewer is.
* **Symbols**: Lightweight, interned identifiers (`:name`) used heavily for parameter keys and map properties. As in Ruby, a Symbol reads as its name (`"#{:m3}"`, `puts :m3` and `[:a, :b].join` give `m3`, `m3`, `ab`) and inspects with its colon (`:m3.inspect` is `:m3`). A quoted symbol is read as the string in the same quotes: `:"a\tb"` decodes its escapes and interpolates (`:"part_#{i}"` is `:part_2` when `i` is 2), `:'a\'b'` has only `\\` and `\'`. One that `:name` wouldn't read back inspects quoted, as it is written: `:"a b".inspect` is `:"a b"`, and `{ :"a b" => 1 }` inspects with its `=>`.
* **Math Module**: Constants `Math::PI`, `Math::TAU` (2π) and `Math::E`. Trigonometry in radians (`.sin`, `.cos`, `.tan`, `.asin`, `.acos`, `.atan`, `.atan2`) and, since CAD angles are degrees, in degrees (`.sind`, `.cosd`, `.tand`, `.asind`, `.acosd`, `.atand`, `.atan2d`), exact at the angles where the result is 0, ±½ or ±1: `Math.cosd(90)` is `0`, where `Math.cos(Math::PI / 2)` is `6.1e-17`. Roots and logarithms (`.sqrt`, `.cbrt`, `.exp`, `.log(x)` or `.log(x, base)`, `.log2`, `.log10`), rounding (`.round`, `.ceil`, `.floor`, `.abs`, `.sign`), `.deg2rad` / `.rad2deg`, variadic `.min` / `.max` and `.hypot(x, y, ...)` (a 3D distance is `Math.hypot(dx, dy, dz)`), and `.polar(r, deg)`, the point `[x, y]` at `r` from the origin and `deg` degrees from +x, exact where `cosd` and `sind` are (a bolt circle's centres are `(0...n).map { |i| Math.polar(r, i * 360 / n) }`). Modelling helpers (`Math.clamp(5, 0, 3)` is `3`): `.clamp(v, lo, hi)`, `.lerp(a, b, t)`, `.snap(x, step)` to the nearest multiple of `step`, `.remap(x, from_lo, from_hi, to_lo, to_hi)`, `.smoothstep(edge0, edge1, x)`, `.close?(a, b, tolerance = 1e-9)` for comparing measurements, and `.gcd` / `.lcm` of whole numbers (gear tooth counts). Like arithmetic, a function whose result would be NaN or infinite raises a `MathError` or `RangeError`.
* **Vector**: `Vector.new(x, y)` or `Vector.new(x, y, z)` (or of an Array: `Vector.new(solid.bbox.center)`) is a point or a direction, never changed once made. `+` and `-` take a Vector or an Array of numbers on either side (`v + [1, 0, 0]`; two Arrays still join), `*` and `/` scale by a Number, `-v` turns it round; `dot`, `cross` (a Vector in space, a Number for two in the XY plane), `length`, `normalize`, `distance_to`, `angle_to` (degrees), `lerp(other, t)`, `close?(other, tolerance = 1e-9)`, `zero?`; `x`, `y`, `z`, `v[i]`, `size` (2 or 3) and `to_a`; `Vector::X`, `::Y`, `::Z`, `::ZERO`. Two are `==`, and one Map key, when their numbers are the same (one of two numbers is none of three, and none is an Array). A built-in that takes a point or a direction as `[x, y, z]` takes a Vector: `translate(v)`, `mirror(v)`, `rotate(a, axis: v, about: v)`, the points of a `polygon` or a `line`; what a shape measures (`bbox.center`, `center_of_mass`) stays an Array.
* **Data**: records with named members, Ruby's `Data`. `Point = Data.define(:x, :y)` makes a class (it takes the name of the constant it is first set to); `Point.new(1, 2)` or `Point.new(x: 1, y: 2)` makes a record, every member given (a missing or unknown one is an `ArgumentError` naming it); `p.x` reads one. Records are `==`, and one Map key, when they are of one class with equal members, and print as `#<data Point x=1, y=2>`. A record never changes: setting a member is a `FrozenError`, and `p.with(y: 3)` makes a changed copy; `to_h` is a Map of the members, `members` (on the class too) their names. Methods go on the class reopened (`class Point; def dist = Math.hypot(self.x, self.y); end`) or on a subclass: `class Bearing < Data.define(:d, :outer, :width)`. One argument that is a Map of Symbol keys is taken as the keywords, so a record of one member holding such a Map is made by keyword.
* **Comparable**: a class that defines `<=>` (giving a Number whose sign is the order, or `nil` when two don't compare) and does `include Comparable` gets `<`, `<=`, `>`, `>=`, `between?(min, max)` and `clamp(min, max)`, and Array's `sort`, `min`, `max` and `minmax` order its instances; `a <=> b` calls it on any instance whose class defines it. `<=>` is the one operator a class may define (`def ==(other)` and the rest stay syntax errors), and `==` isn't Comparable's: it stays identity, or a Data record's members, as Map keys and `include?` compare. A class without `<=>` gives a `NoMethodError` naming it, a `<=>` that gives `nil` an `ArgumentError` (`comparison of Size with Size failed`).
* **Transform**: a move, a turn, a scale and a mirror as a value, built with the shape methods' own names and arguments: `Transform.new.rotate(z: 30).translate(x: 10)` (or `Transform.rotate(z: 30)` for one step, `Transform.new(matrix)` for the twelve numbers `transform` takes). `shape.transform(t)` moves a shape by it, landing it where the same steps chained on the shape put it; `t.apply(point)` (or `t * point`) moves a point, a Vector; `t.apply_direction(v)` a direction, which isn't moved; `a * b` joins two (it moves as `b` does, then as `a`); `t.inverse` undoes one (a `ValueError` for one that flattens); `determinant`, `translation`, `to_a`, `identity?`, `close?(other, tolerance = 1e-9)`. A point of two numbers stays in the XY plane, so a Transform that moves that plane out of itself refuses it, as it refuses a Sketch.
* **Random**: `g = Random.new(42)` makes numbers from a seed, the same every run (there is no unseeded Random: a model must be the same model each time it is built). `g.rand` is a float in [0, 1), `g.rand(6)` a whole number from 0 to 5 (a float below the limit when it isn't whole), `g.rand(1..6)` one in the Range (`1...6` leaves 6 out; a float for ends that aren't whole); `g.shuffle(array)` gives a copy in a drawn order and `g.sample(array)` one item (`nil` for none). The generator is SplitMix64, written in KupCAD rather than taken from a library, so a seed's numbers don't change with an upgrade.

* **Operators on numbers**: besides arithmetic, `&`, `|`, `^`, `<<`, `>>` and unary `~` work on whole numbers (a fraction truncates toward zero, as in `~2.9` → `-3`; a value outside 64-bit integers is a `RangeError`), and unary `+` gives a number back as it is (`+x` of anything else is a `TypeError`).
* **Heredocs** work as in Ruby, except that they aren't interpolated. The body is the lines after the opener's line, up to a line holding only the name (indented or not, for every form). The rest of the opener's line is code, so `f(<<~EOS)`, `<<~EOS.strip` and `[<<~A, <<~B]` work; heredocs opened on one line have their bodies one after the other, in order. `<<~NAME` strips the indentation of the least indented line from every line (a line of only spaces and tabs doesn't count; a tab is one column, and an escaped `\t` is text, not indentation), so `<<~EOS` over `  a` is `"a\n"`. `<<-NAME` and `<<NAME` keep the body as written. Escapes are read as in a double-quoted string, but `#{...}` stays as text: for interpolation, use a double-quoted string. A string started on the opener's line can't run onto the next one, where the body is: that is a syntax error.
* **Escapes**: `\n`, `\t`, `\r`, `\f`, `\v`, `\b`, `\a`, `\e` and `\0`, and any Unicode character as `\u00e9` (four hex digits) or `\u{1F600}` (one to six), in double-quoted strings and symbols, heredocs and `%Q()`. A backslash before punctuation or a space stands for it (`\"`, `\\`, `\#{`, `%Q(a \) b)`). Single-quoted strings and `%q()` are as in Ruby: nothing is interpolated, and only `\\` and the delimiter (`\'`, `%q(a \) b)`) are escapes; every other backslash stays, so `'C:\data'` is what it says and `'\n'` is a backslash and an `n`. Any other escape (`\q`, `"C:\data"`), a surrogate (`\uD800`) or a code point past U+10FFFF is a syntax error at the escape. Write `\\` for a backslash.
* **`%` against an operand is modulo**: `%w[...]`, `%i(...)`, `%q(...)` and the rest start a literal where a value may start (`puts %w[a b]`, `[%i(x y)]`), but a `%` written right after a name, a number, a closing bracket or a string is the operator, whatever follows it: `(i%w)` is `i` modulo `w`, as in Ruby.
* **Literals end where they start**: a string, quoted symbol or `%w[...]` the file ends inside is a syntax error ("This string is never closed before the end of the file"), and so is a heredoc whose terminator line never comes (`no line 'EOS' before the end of the file`).

### Base Object Introspection

* All objects and geometry nodes support introspection methods like `.is_a?`, `.respond_to?`, and `.nil?`. A class in a `when` matches as `.is_a?` does: `case x when Number` is `x.is_a?(Number)`, a built-in value's class included (`Solid`, `Sketch`, `Path`, `Proc`); it matched only some of them. Every shape is a `Shape`: `cube(1).class` is `Solid`, `square(1).class` is `Sketch` and `line([0, 0], [1, 0]).class` is `Path`, each `is_a?(Shape)`, so a helper that takes any shape checks `is_a?(Shape)` and one that takes a solid `is_a?(Solid)`; an Assembly is a group of Solids, not a Shape. `inspect` shows a shape by its class (`#<Solid>`, a Path by its segments and ends), not by what it measures, which only the kernel can work out and printing mustn't start. `respond_to?` answers for a caller outside the value, so a private method is `false`; `respond_to?(:name, include_private: true)` counts it, for an object asking about itself before a `self.` call. A shape responds to the methods of its kind: `square(1).respond_to?(:genus)` is false and `cube(1).respond_to?(:extrude)` is false, and calling either is a `NoMethodError`. A Sketch is `empty?` when it has no area, as a Solid is with no volume, and an empty shape's `bbox` is `nil`.
* Every value answers `.class` (its class, such as `Number`, `NilClass`, `Proc` for a lambda, `Method` for a bound method, `Class`, or a class you defined) and `.inspect` (how it would be written in a script: `"a".inspect` is `"\"a\""`, with `"`, `\` and control characters escaped as the lexer reads them; `{ x: 1 }.inspect` is `{x: 1}`; a container that holds itself prints as `[...]` or `{...}`, as in Ruby). Define `inspect` in a class to customise it. Built-in values come from literals and methods, not `.new`: `Array.new(3, 0)`, `String.new` and `Map.new` exist as in Ruby, while `Number.new` or `Proc.new` is a `NoMethodError`.
* A constant assigned in a class or module body is read from outside with `::`: `Gear::TEETH`, `Parts::Bolt::LENGTH` (inside the class, plain `TEETH`).
* A class can be declared in a namespace by its path, `class Fasteners::Nut … end`, the same as `class Nut` inside `module Fasteners`; the path is read from the top level, as `Fasteners::Nut` is, and `Fasteners` must exist. A nested class or module is its own: it prints as `Fasteners::Nut`, a top-level `Nut` is another one, and declaring it again adds to it, as `module A` declared twice is one module. A name that is already something else is a `TypeError`, as in Ruby: `module K` after `class K` (`K is not a module`), or `class M` after `module M`.
* `puts`, `print` and `"#{...}"` show an instance by its own `to_s` when its class defines one; it must return a String. `inspect(x)` prints `x` with where it was called: an instance by its class's `inspect` (or an ancestor's), or by its `to_s` when it has only the default one, which must return a String too.
* `.dup` makes a shallow copy of an Array, Map or instance (its own elements, entries or fields, holding the same values; other values are returned as they are), you can extract bound methods with `.method(:name)` (called with `.call`), or yield to blocks contextually via `.tap` and `.into`.

---

## 4. Parametric UI & The "Hybrid Architecture"

KupCAD uses a **Hybrid Architecture** for parametric UI generation. The `param` keyword executes securely inside the VM, validating types, enforcing bounds, and extracting precise line/column locations for stack-trace error reporting if validation fails.

```ruby
# @title Heavy Duty Bracket
# @description A parametric L-bracket optimized for 3D printing.

# Supports min, max, and exact choice arrays
width = param(:width, default: 20.0, validate: { min: 10.0, max: 100.0 })
material = param(:material, default: "PLA", validate: { in: ["PLA", "PETG", "ABS"] })

def build
  # Dynamic retrieval halts execution safely if constraints are violated
  cube(x: width, y: 50, z: 5)
end

```

A parameter's value is a number, a String, `true`/`false`, a Symbol, an Array or a Map. Its kind is its `type:` (`:number`, `:string`, `:boolean`, `:symbol`, `:array` or `:map`), else its `validate:`'s (`items:`/`tuple:` make an Array, `fields:` a Map), else its default's, else that of its choices when they are all of one, else a String. A parameter needs no default: `param(:label, title: "Label")`, `param(:label, default: nil)` and `param(:count, type: :number)` are `nil` until a host gives them a value, and a `nil` isn't checked against its rules.

`validate:` gives its rules, and a part's rules are a Map of the same keys (or, for a part with no rules but its kind, the kind's name: `items: :number`):

* A number: `min:` and `max:`. A scalar: `in:`, the values it may be (`param(:size, default: :m3, validate: { in: [:m3, :m4] })` gives a Symbol, as its choices are).
* A list, of any length: `items:`, each element's rules, and `min_items:`/`max_items:`. `param(:thicknesses, default: [5, 10, 15], validate: { items: { type: :number, min: 0, max: 100 }, min_items: 1, max_items: 10 })`.
* A tuple, of as many elements as it has places: `tuple:`, each place's rules. `param(:position, default: [0, 0, 0], validate: { tuple: [{ type: :number, title: "X" }, { type: :number, title: "Y" }, { type: :number, min: 0, max: 200, title: "Z" }] })`.
* A Map: `fields:`, each field's rules, by its name. `param(:origin, default: { x: 0, y: 0 })`. Its keys are Symbols, in the fields' order, whatever a host's JSON keys them by.
* A part's rules may also have `type:`, and for a host's control `title:`, and (a number's) `unit:` and `step:`. The parameter's own `unit:` and `step:` are every number's in it that has none of its own.

A value nests at most two deep: a list or a tuple of scalars, of tuples or lists of scalars, or of Maps; a Map's fields are scalars. `param(:points, default: [[0, 0], [50, 0], [50, 50]], validate: { min_items: 3, items: { tuple: [{ type: :number, min: -200, max: 200 }, { type: :number, min: -200, max: 200 }] } })` is a list of points, `param(:cutouts, default: [{ type: "slot", depth: 5 }], validate: { items: { fields: { type: { type: :string, in: ["slot", "hole"] }, depth: { type: :number, min: 0.1, max: 50 } } } })` a list of Maps.

What `validate:` leaves out comes from the default: `[5, 10]` is a list of numbers, `[[0, 0], [10, 0]]` a list of tuples of two numbers, `[{ type: "slot", depth: 5 }]` a list of Maps with those fields, `{ x: 0 }` a Map; `[0, 0, 0]` is a list, a tuple only by `tuple:`. A default whose elements aren't alike (`[1, "a"]`, points of two lengths, Maps of other fields) needs its rules written. Where it is declared, a rule a value can't have (deeper nesting, an Array in a Map, `min:` on a list, `items:` and `tuple:` together, a key no rule takes), a `type:` its default isn't, a default made of anything else (a Solid, a Range, nil in a list), and a default its own rules refuse are each an ArgumentError naming what is wrong.

A value a host gives that its rules refuse is a TypeError (of another kind) or a ValueError (against its rules) naming the place in it: `parameter :points[1][0] expects a number at most 200, got 250`, `parameter :cutouts[0][:depth] expects a number at least 0.1, got 0`, `parameter :position expects 3 items, got 2`. The run's report names the parameter and the place, so a host's control can mark it.

`step:` (a number's increment), `unit:` (what a number is in, `"mm"`), `group:` (the heading its control goes under), `title:` (what its control is labelled; the name where there is none) and `description:` (a line shown with it) are for a host's controls: `param(:width, default: 20, step: 0.5, unit: "mm", group: "Size", title: "Width", description: "Across the plate")`. `param` checks them (a step above 0; `step:` and `unit:` only for a parameter that holds numbers) but doesn't apply them: a value off the step from `-p` is that value. Values come from outside the script in three ways, each read by that type:

* `kupcad build part.kup -p width=40 -p material=PETG -p hollow=true -p size=m4 -p 'holes=[[0, 0], [10, 0]]' -p 'origin={"x": 5, "y": 0}'`: the text after `=` is read as the parameter's kind, so it is `40` for a number parameter, `:m4` for a Symbol one, and JSON for an Array or a Map one. Text no value of the kind reads as (`-p width=wide`) is a TypeError naming the parameter and the text.
* `kupcad build part.kup -P bracket.json`: a JSON object of names and numbers, strings, booleans, and arrays and objects of them, `{"width": 40, "material": "PETG", "holes": [[0, 0], [10, 0]]}`; a string in it is read like `-p`'s text, and `null` gives the parameter no value (the script's, though one given before it). Values nested deeper than two are refused, naming the parameter: they come in as data (`import_json`), not as parameters. Of two values for one parameter, the later on the command line wins, so `-P bracket.json -p width=50` makes it 50.
* From the API (`BuildOptions.params`) and from WebAssembly (`build_model_wasm` takes the same JSON object; a refusal's message starts `parameters:`).

### Engine settings (`CAD.config`)

`CAD.config(...)` changes the settings for the rest of the script (a module it imports starts with the settings the script started with, and the settings that module puts in force end with it); `CAD.with_config(...) do ... end` applies them only inside the block; `CAD.current_config` returns them as a Map with the same keys. The shared settings mean the same on both kernels, so a model reads the same whichever engine builds it:

`CAD.preview?` is `true` while the editor's live preview runs the script (and its hovers read that run), `false` under `kupcad build` and `run` and the API: a script can leave out what only an export needs, as OpenSCAD's `$preview` lets one (`threads = CAD.preview? ? nil : thread_detail`). What it builds then differs from the export, so keep the difference to detail.

```ruby
CAD.config(
  engine: :manifold,          # or :brep (exact B-Rep, for STEP)
  tolerance: 1e-5,            # points closer than this are the same point
  resolution: {               # how finely curves are cut into straight edges
    segments: 0,              # edges per full circle; 0 = from the two rules below
    min_angle: 12,            # at most this many degrees of arc per edge ...
    min_length: 2,            # ... and edges no shorter than this, whichever gives fewer
  },
  max_vertices: 5_000_000,    # most vertices one operation may produce
  manifold: { simplify_coplanar: false },                       # mesh engine only
  brep: { max_newton_trials: 50, max_marching_steps: 500 },     # B-Rep only
)

# A finer resolution for one part
CAD.with_config(resolution: { min_angle: 5 }) do
  sphere(r: 10)
end
```

* `resolution` is OpenSCAD's `$fn`, `$fa` and `$fs`. A third rule, `chord: 0.02`, bounds how far a circle's edge may stray from its arc (the sagitta), in millimetres: the length rule alone made a 3.4 mm hole a 10-gon 3.2 mm across the flats, undersized for its screw, where the chord rule gives it 24 edges; the angle rule still caps the count, so a large circle costs no more than before. An automatic count is rounded up to a multiple of 4, so a quarter arc ends on the axes. Curved shapes (`sphere`, `cylinder`, `circle`, `torus`, `offset`, `revolve`, the corners of `round_r:`) take their segment count from it; `segments:` on a call overrides it for that call. A rounded corner gets its circle's share of segments, rounded up, so it is never a single chord. Automatic counts are capped at 2048. A count that isn't whole (`segments:`, `sides:`, `slices:`) is rounded down, as OpenSCAD does with `$fn`, so one computed from a size (`segments: r * 4`) needs no rounding. `text` follows it too: its glyphs are drawn as finely as a circle half the text size (`tolerance:` on the call sets the chord tolerance itself).
* `tolerance` is the one distance tolerance: the B-Rep kernel welds points and sews faces within it, `manifold: { simplify_coplanar: true }` merges coplanar faces within it, and measurements such as `contains?` and `on_face` use it: `contains?` counts a point within it of a shape's outline or surface as inside (the region closed), the same on both kernels, and `on_face` takes the triangles within it of the furthest plane, their normals compared by a fixed angular tolerance (about 0.8°) that doesn't scale with the model.
* A setting CAD.config doesn't have is an `ArgumentError` naming the ones it has, a value of the wrong type a `TypeError`, and a value the kernels can't use (a tolerance of 0, a 2-edge circle) a `ValueError`; nothing is applied then.
* Geometry keeps the settings it was made under. A part made inside `CAD.with_config(engine: :brep) do ... end` is a B-Rep part wherever it is later measured or exported, and `CAD.config` changes the settings for what is made after it, not before. A part is measured under its own tolerance too: `contains?`, `simplify` without a tolerance and a drawing's arcs read the one it was made under, not the one in force where they are called. The same part made under two settings is two parts, each built and cached once.

### The B-Rep engine today

`engine: :brep` (and every STEP export, which needs exact geometry) runs on Locus, KupCAD's own B-Rep kernel, which is still being written (its plan: `core/src/locus/docs/architecture.md`). Today it builds cubes, cylinders, cones and spheres (exact: two half-faces or hemispheres, a degenerate edge at a pole or apex) and polyhedra; the sketches `square`, `circle` (exact), `polygon` and `text` (its glyphs' outlines filled by the even-odd rule, as the mesh engine fills them), `square(round_r:)`, `polygon(round_r:)` and `polygon(chamfer:)` with their corner arcs exact, and a Path's `close` with its lines and arcs exact (a cubic curve is chorded on both engines); booleans on sketches (`+`, `-`, `&`, `union`, `difference`, `intersection` of Sketches, exact: a circle cut by a square keeps its arc), a sketch's `offset` (every join, a negative `delta` too) and `shell`, the convex hull of sketches (`hull`, exact: its arcs on the sketches' circles, joined by their tangent lines; the mesh engine hulls its circles' segments, within their chords), a sketch's outlines (`export_svg` and `export_dxf`, each arc drawn exact), its `contains?` and whether it is convex; their extrusions (`extrude(h)`, so `cube(round_r:)` with its edges truly rounded; a twist or a taper is refused), revolutions (`revolve`, with or without `segments:`; a profile across the axis is cut there and its part at x ≥ 0 turned, as the mesh engine cuts it; a profile whose outline crosses itself turns into solids touching along circles) and sweeps along one line or one arc (`sweep`; a path of several segments joins its pieces with a boolean), the convex hulls of flat-faced solids (`hull`, `batch_hull`), every move, turn, uniform scale and mirror (`translate`, `rotate`, `scale`, `mirror`, `transform`; a non-uniform scale of a curved part is refused, since its surfaces have no exact form), the exact `volume`, `surface_area`, `center_of_mass`, `genus` and `bbox` of all of them (so `align`, `center` and `resize` too, and a sketch's `area` and `bbox`), a solid's `contains?`, `ray_cast` and `min_gap` on its exact geometry (a cylinder's gap is its circle's, not its polygon's: the mesh engine's differs from it by up to a chord's sagitta; a ray grazing an edge or a corner, or tangent to a curved face, is an entry and an exit at the same distance, as the mesh engine reports a grazed corner), meshes of all of them (so STL, glTF, 3MF and OBJ export and the viewer: every circle cut on the grid the resolution gives its radius, as the mesh engine cuts it, a free-form curve where its certified chords say, curved faces gridded between their edges, every mesh closed, built once per part and kept; the live preview of a large part is a bounded mesh at once, coarser than the part's own, which an export builds), booleans on solids with flat faces (`+`, `-`, `&`, `union`, `difference`, `intersection` and chains of them, exact: solids touching along a face merge, touching along an edge or at a corner stay two, a part left inside another is a void; a curved operand is refused until Locus's M5, and so, by design, is a result that would touch itself inside one solid along a line, at a point or over an area, as a pocket meeting a face along an edge of its own makes it), `trim_by_plane` and `split_by_plane` of them, `decompose` (each solid with the voids inside it, as the mesh engine gives them), empty shapes (`union([])`), the `slice` of all of them, and STEP files of them. A STEP file holds only exact geometry, so a part built by the Manifold engine (a mesh, from a `CAD.with_config(engine: :manifold)` block or a script left on the default engine) is a `NotImplementedError` that names the part. Everything else is a `NotImplementedError` that names what is missing and suggests `engine: :manifold`, rather than a stand-in answer:

* shapes and operations: booleans, `trim_by_plane` and `split_by_plane` of solids with curved faces; hulls of curved solids; `extrude(twist:)`, `extrude(scale:)`, `loft`, `helix`; a solid's `offset`, `shell` and `round_edges` and `minkowski` (Minkowski sums), `project`;

A Solid's `empty?` answers on both engines: it reads the mesh's vertex count, as `bbox` and the parts list judge emptiness, not the volume. Each of these turns on as Locus implements it (`supports` in `kernel/engines/brep/driver.zig`). `kupcad dev brep-readiness` runs the examples (or any scripts) on the engine and lists what each still lacks; `kupcad dev brep-trace part.kup` writes the body after each phase of each operation beside the script, and a boolean's report (its quality, contacts, and which input face each result face came from).

## 5. Geometry Modifiers & Sweeps

KupCAD exposes an exhaustive list of native mesh manipulation methods attached to all evaluated solid and 2D nodes:

* **Transforms**: `.translate`, `.rotate` (`rotate(x, y, z)` in degrees, or `rotate(a)` about z; `about: [x, y, z]` turns about that point instead of the origin, and a Solid turns `rotate(a, axis: [x, y, z])` about any axis, right-handed, still a rotate to the parts list: a copy turned so is the same part; a Sketch or a Path turns about z, `about: [x, y]`), `.scale`, `.mirror`, `.align` (`part.align(base, "z", "min", "max")` sets the part's low end on the base's top: the axes to move along, its side, the target's side, by default the same, and an offset; the names as Strings or Symbols, `align(base, :z, :min, :max)`), `place(part, on:, of:, at:, offset:)` and `.anchor(name)` (anchors: a point on a shape's bounding box, named `:top`, `:bottom`, `:left`, `:right`, `:front`, `:back` or `:center`, joined by `_` for an edge or a corner, `:top_front_left`, or written as three of -1, 0 and 1; `place(bolt, on: :top, of: plate)` moves the bolt so its `at:` anchor, the opposite of `on:` unless given (a part placed on a top stands on its bottom), meets the plate's top, `offset: [x, y, z]` further; a Solid, a Sketch or an Assembly, moved as `translate` moves it, nothing turned; `plate.anchor(:top_right)` is the point itself, `[x, y, z]`), `.center` (the axes to center on, `"xyz"` by default, as a String or Symbol: `center(:xy)`; a Sketch only on x and y), `.transform` (Matrix), `.resize`. An empty shape has no box (`bbox` is `nil`), so `align`, `center` and `resize` give it back as it is; an empty `align` target is a `ValueError`. A transform takes its x, y, z as three numbers, one Array (`translate([1, 2, 3])`) or names (`scale(x: 2)`); one bare number has a meaning of its own: `scale(s)` scales every axis by `s` (as every CAD tool reads it), and `rotate(a)` turns about z, for a Solid as for a Sketch (OpenSCAD's default). A Sketch stays in its XY plane: `rotate(a)`, `rotate(z: a)` and `rotate(0, 0, a)` turn it about z, and `mirror(x, y)` reflects it across the line with that normal; a component that would leave the plane (`translate(z: 5)`, `rotate(x: 45)`) is a `ValueError`, so extrude first to lift or tilt it.
* **Arrays**: `.repeat_linear`, `.repeat_polar`, of a Solid or a Sketch (a sketch repeats in x and y: `circle(r: 2).translate(20, 0).repeat_polar(6)` is a bolt circle's holes, to cut or extrude).
* **Sweeps**: `.extrude` (`h` greater than zero, as every size: a `ValueError` otherwise, and what `nonpositive-size` flags; `scale:`, or `scale_x:` and `scale_y:`, the top's scale, zero (a point) or more, a negative one a `ValueError`; `twist:` in degrees, counter-clockwise when positive), `.revolve` (`deg:` or `angle:`, a negative angle turning the other way and zero a `ValueError`, as a turn of nothing swept nothing; `segments:`; without `segments:` the count follows the profile's distance from the axis and the active config), `.helix` (`helix(h, twist)` in degrees, or `pitch:`, the rise per turn, or `turns:`: `helix(20, pitch: 2)` is ten turns), `.loft`. A sweep the other way round (a negative angle or twist) is the mirror image of the same sweep the positive way, as much volume; a twist's side walls are cut into triangles between its slices, so its volume is within the chords' error of the profile's area times its height (more `slices:`, nearer). As in OpenSCAD, a sweep that turns the profile gets its share of a full turn: `segments:` is per full turn, so `revolve(90)` gets a quarter of the count a full revolve would (and a revolve at least 3, the kernel's least), and a twist (`extrude(twist:)`, `helix`) gets its share of the turn's count: `slices:` per full turn when given (`helix(32, pitch: 2, slices: 16)` is 16 turns of 16 slices each; the count used to be the whole extrusion's, so a long thread came out mangled), else the segments the resolution gives a circle at the profile's farthest point from the z axis (a ten-turn helix, ten turns' worth). `profile.loft(target, height)` joins the profile at z = 0 to `target` at `height` (below it for a negative one), and `profile.loft([s1, s2], [h1, h2])` runs on through each section at its height above the base, the heights rising, a loft from each to the next. Two convex profiles' loft is the exact convex hull of their outlines; when either is concave it is the ruled surface between them, points matched by how far along its outline each lies (each outline's corners kept), the top turned to twist least against the base, so an L lofted to a smaller L is its frustum. Profiles of several outlines, or with holes, loft outline to outline and hole to hole, each joined to the one at the nearest place in the other profile's box (so `plate.loft(smaller_plate, 5)` keeps each bolt hole running through, tapering with it); the two need as many outlines, holes and islands in holes as each other, or the loft is a `ValueError` saying how many each has. `.sweep(path, segments:)` sweeps a Sketch along a Path, standing on it: the profile's origin on the path, its x across it (to the path's left) and its y up (z), so `square(2, center: true).translate(y: 1).sweep(polyline([[0, 0], [40, 0], [40, 30]]))` is a 2 by 2 rail along two sides. A line extrudes the profile along it, an arc revolves it about the arc's centre (a profile reaching the centre would cross itself and is refused), a curve is followed along the chords the resolution draws it with, and where the path turns at a corner the profile turns about the corner on the turn's outer side, filling it round, as a stroke's joints are; a closed path has a corner where it starts too. The path can run through space instead: an Array of points, `[x, y, z]` (or `[x, y]` in the plane), a polyline such as a helix's points, for a spring, a hose or a frame's tube (`circle(r: 1).sweep((0..72).map { |i| a = i * 10.0; [10 * Math.cosd(a), 10 * Math.sind(a), a / 72] })` is two turns of a coil of pitch 5). The profile starts with its y as near up (z) as the path's first direction allows (along y for a path that starts straight up or down) and its x to the path's left, and only the corners turn it, each by its own turn, so it doesn't twist about the path; a curve sampled finely enough is swept as smoothly. Carried round a closed loop that isn't flat, the profile would come back turned by the loop's own twist, so it is twisted evenly along the loop by as much the other way, and meets itself where it started. At most 10 000 points. `segments:` is per full turn, as revolve's.
* **Advanced**: `.hull`, `.minkowski`, `.shell`, `.trim_by_plane`, `.split_by_plane` (the plane as `(nx, ny, nz, offset)`, `([nx, ny, nz], offset)` or the keywords `nx:`, `ny:`, `nz:` or `normal:`, and `offset:`; `trim_by_plane` keeps the side the normal points to), `.offset`, `.slice`, `.project`, `.simplify`, `.decompose`. `.offset(delta, join:, miter_limit:, segments:)` grows a shape by `delta`. A Sketch's corners follow `join:` (`:round`, the default, `:square`, `:miter` or `:bevel`; a miter reaches at most `miter_limit` times `delta`, 2 unless given and at least 2, before it is squared off, so a sharp corner's long spike can be kept), and a negative `delta` shrinks it; a round join is as fine as the resolution makes a circle of radius `delta`, or `segments:` says. A Solid's offset is a Minkowski sum with a sphere of radius `delta`, the 3D form of the round join: every edge comes out rounded, and the part grows by `delta` on every side (`cube(2).offset(0.2)` spans -0.2 to 2.2). A negative `delta` shrinks it by as much on every side, an erosion: what is left once the space around it, grown by the sphere, is cut away, so its outer edges stay sharp and its inner ones come out rounded (`cube(10).offset(-1)` is a cube of 8 from 1 to 9; one shrunk past its own thickness is empty). It takes no other join, and a `delta` of zero is refused. `.shell(thickness, segments:)` hollows a shape to walls `thickness` thick and keeps its outside: the shape less its offset by `-thickness`, a Sketch's the band along its outlines (`square(10).shell(1)` is a frame of area 36), a Solid's closed all round, so a difference cuts it open (`cylinder(r: 20, h: 30).shell(2) - cylinder(r: 30, h: 10).translate(z: 29)` is a cup); walls thicker than half the shape leave it whole. `.round_edges(r, segments:)` rounds a Solid's outer edges and corners to radius `r` and keeps its size: `offset(-r).offset(r)`, shrunk then grown again (an offset alone grows the part by `delta`); inner edges stay sharp, a part thinner than `2 * r` is lost, and the rounding is a mesh approximation, not a fillet edge by edge, which is the B-Rep engine's to come (`cube(10).round_edges(1).bbox.size` is `[10, 10, 10]`). All three are Minkowski sums, which the brep engine doesn't take yet. (`on_face` and the `Workplane` it returned are withheld until the sketching-on-a-face API exists.)
* **The model** is the script's last value: a Solid, a Sketch, a Path, an Assembly, or an Array of them (Arrays inside it too), which `kupcad build`, `--bom` and `--split` take. Anything else there is an error that names it (`the model's item 2 (nil) is not a shape`), and so is a model the format can't hold (see `kupcad build` below): nothing is left out of a file silently. A 3D format (STL, glTF, 3MF, OBJ, STEP) takes the Solids and refuses a Sketch (extrude it) or a Path (close or stroke it, then extrude); a 2D format (SVG, DXF) draws the Sketches, the Paths (open, unfilled) and the Solids alike, each Solid as its silhouette on the XY plane (what `project` gives), and says so.
* **Assemblies**: `assemble(name: "Housing", parts: [housing, ring])` groups Solids under a name for export. A part is a Solid or an assembly, kept as one (`assemble(name: "robot", parts: [arm, arm.translate(0, 10, 0), base])`, up to 64 deep and 100 000 Solids, an assembly among its parts counted each time it is placed; a `TypeError` names the first part that is neither); the assembly keeps its own copy of the list. It answers `.name`, `.parts` (what it was given, as a new Array each time), `.bbox` (around all its parts), `.bom` and `.mass` (of every Solid in it, its assemblies' too), moves as a whole with `.translate` and `.center` (a new assembly of the same name, every part moved alike, its assemblies as assemblies), and exports with `.export_stl(path)` (the parts united, as STL holds one mesh), `.export_gltf(path)` (the parts kept apart), `.export_3mf(path)` (each part once, placed once per copy, with its name and colours), `.export_obj(path, mtl: false)` (an object per part; `mtl: true` writes the materials beside it, in `part.mtl`), `.export_step(path)` (every part must be B-Rep), and `.export_svg(path)` and `.export_dxf(path)` (a drawing of the parts' silhouettes on XY); a Solid exports the same way, as a model of one part. An export writes only a file named for its format (`export_stl` a `.stl`, `export_step` a `.step` or `.stp`, `export_gltf` a `.gltf` or `.glb`, in any case), so neither a script nor a package it imports writes over the project's scripts, `kupcad.pkg.json`, `.kupcad.json` or `kupcad.pkg.lock`. A ghost isn't a part: `.ghost` shows a semi-transparent copy, exported beside the model, and returns the shape itself unchanged, so the script can go on using it. A script that ends with a `.ghost` call ends with that shape, which is then its model.

---

## 6. Inspection & Spatial Alignment

Evaluated geometry nodes are first-class objects with natively exposed mass properties and exact spatial bounding boxes.

```ruby
box = Solid.cube(x: 50, y: 30, z: 20)

# Physical inspection
bounds = box.bbox               # Returns a BoundingBox object
vol = box.volume                # mm³
area = box.surface_area         # mm²
gap = box.min_gap(other_part)   # Shortest distance between two solids, however far apart (Infinity to an empty one)
near = box.min_gap(other_part, 5)  # Looked for up to 5 mm only: a wider gap answers 5, and costs less to find
is_inside = box.contains?([x, y, z])        # Point-in-solid check
on_plate = square(10).contains?([x, y])     # Sketches: [x, y] (or [x, y, 0]); holes excluded, outline included
topology = box.genus            # Topological genus (holes)
hits = box.ray_cast([x, y, 100], [x, y, -100])  # Where the segment meets the surface, nearest first

```

A measure beyond the largest number (`cube(1).scale(1e200).volume`, `circle(1).scale(1e160).area`, a `mass`, a Path's `length`, a `bom` row's) is a `RangeError`, as an arithmetic overflow is (a size past the kernel's 1e100 mm is refused before any measure, where the shape is made), and so is a Solid's `offset` by a distance whose ball has no volume a number holds (`offset(1e150)`).

Each of `ray_cast`'s hits is a Map: its `"distance"` from the origin, its `"position"`, the face's outward `"normal"` and its `"crossing"`, +1 where the ray goes into the solid and -1 where it comes out. A ray that only touches an edge or a corner meets it as a +1 and a -1 at the same distance, which cancel, so count the material along a ray by its crossings rather than its hits: from an origin outside, `hits.map { |h| -h["crossing"] * h["distance"] }.sum` is how much of it runs through the solid.


A Solid also answers `center_of_mass`, the centroid of its volume ([x, y, z], where it balances at a uniform density: by its exact faces on the B-Rep engine, as its volume, and by its triangles on the mesh engine), `intersects?(other)`, whether two overlap by more than the tolerance cubed (touching face to face is not overlapping), and `mass`, in grams: its volume times its material's `density:` (g/cm³), as the parts list counts it; an Assembly's `mass` is its parts' together. A Solid or a part with no density is a `ValueError` naming it, and a union has no material of its own, so assemble parts of different materials to weigh them.

---

## 7. System Kernel & Development Modifiers

The `Kernel` class provides global host bindings for I/O, garbage collection, and debugging.

```ruby
# CLI Output & Assertions
puts("Generating parts...")
assert(vol > 0, "Volume must be positive")
benchmark { heavy_csg_operation() }

# Memory introspection
GC.collect
puts(GC.bytes_allocated)

# Stop here and inspect variables (.step, .continue, .locals, .help)
debugger()
```

`assert(condition, message, ErrorClass)` raises an `AssertionError` when the condition is false or nil, or the class it is given, which must be `Exception` or a class under it (anything else, such as `Array`, is a `TypeError`); a block given builds the message, only when it fails. `assert_raises(ErrorClass, message) do ... end` runs its block and raises an `AssertionError` when nothing was raised, when what was raised isn't of the class (`StandardError` and below when none is given), or when its message isn't `message` (when given); its value is the error raised, for more checks on it. The compiler writes it as a `begin ... rescue`, so it works anywhere a block does. `assert_equal(actual, expected, message)` raises one naming both values when they differ, as `==` tells (`expected 4, got 3`; `the count: expected 4, got 3` with a message), and `assert_near(actual, expected, message, tolerance:)` when two numbers differ by more than `tolerance`, the active tolerance (`CAD.config`, 1e-5) without one (`expected 10 within 0.00001, got 10.5`): a measure of a mesh, a volume or a bounding box, is never exact. Two Arrays of numbers compare item by item, a point or a bounding box's size at once: `assert_near(part.bbox.size, [20, 10, 2], tolerance: 0.05)`. Each reads its message only when it fails, so a message that isn't a String is a `TypeError` then. `puts`, `print` and `inspect` write to stderr. A preview's run (the editor's, the desktop app's, the browser's) keeps what it prints instead, for the console beside its model: its frame's `output`, the first 64 KiB of it (`outputCut` when there was more). `debugger()` opens an interactive prompt, also on stderr, when `kupcad build` (with `--watch` or not) runs from a terminal (`.quit` or Ctrl+C there stops the run, which then fails; Ctrl+D goes on); anywhere no one could answer it (piped input, the LSP, the viewport, the browser) it does nothing, so a forgotten breakpoint never stalls a build or an editor. At the prompt, `.step` runs to the next line and stops again (saying the line it stopped at), `.continue` resumes, `.locals`, `.stack` and `.globals` show the state, and an expression is evaluated in place: an assignment to a local changes it for the rest of the run, and one that raises says why while the script stays paused (its own `rescue` doesn't catch what is typed at the prompt; such an error used to crash the run).

KupCAD also provides non-destructive inline modifiers to alter visibility in the viewport and inject metadata:

```ruby
# Debugging Modifiers pushed to the VM display list
env = cube(100).ghost           # Shows a semi-transparent copy; env is the cube itself
bolt = cylinder(r: 3).highlight # Shown in the viewer's highlight colour, seen through what hides it

# Material metadata assigned to the geometry handle (propagates to GLB exports);
# density (g/cm³) is for the parts list's mass, and shows nowhere
part = cube(10).material(color: "#FF0000", roughness: 0.2, metallic: 0.8, density: 1.24)

```

`color` is `"#RRGGBB"` or `"#RGB"`; `alpha`, `roughness`, `metallic` and `transmission` are between 0 and 1. Anything else is a `ValueError`.

---

## 8. Module & Asset Imports

KupCAD uses a Content Addressable File System (CAFS) paired with an SQLite cache for dependency management. Dependencies are declared in `kupcad.pkg.json` and pinned in `kupcad.pkg.lock` (format 1.0.0) to a commit plus a content integrity hash; `kupcad pkg install` verifies every cached or downloaded package against that hash and fails loudly on a mismatch. Package archives are streamed straight into the CAFS with symlink entries, path escapes and oversized archives rejected (see `architecture.md` §9). External solid files are parsed and injected directly into the VM.

### Packages (`kupcad pkg`)

* `kupcad pkg init` writes a fresh `kupcad.pkg.json`; where one exists it changes nothing and fails, so a project's dependencies can't be wiped by a stray `init`.
* The global store (`~/.kupcad`, or `KUPCAD_HOME`) is shared by every project and every `kupcad` process: a write to its index waits up to 5 seconds for another process's lock rather than failing with "database is locked".
* A package is imported by its alias in `kupcad.pkg.json`: `import { Screw } from "hardware"` runs the package's `main.kup`, and `"hardware/screws.kup"` another of its files. A package imports its own dependencies, the ones its `kupcad.pkg.json` names, by their aliases the same way: `kupcad pkg` links them in the package's folder (`.kupcad/pkg/hardware/.kupcad/pkg/<alias>`), and a module of the package reads its imports of packages from there, never from the project's. A package's own `.kupcad/pkg` in its archive (a project folder tarred whole) isn't part of it.
* `kupcad pkg install` makes the project's links match `kupcad.pkg.json` and `kupcad.pkg.lock`: a dependency taken out of `kupcad.pkg.json` is unlinked, and an upgrade's old commit removed from `.kupcad/pkg/.store`, so the store's prune can free its files. Only links named as aliases and folders named as store entries are removed.
* A dependency is `<host>/<user>/<repo>[@ref]` on github.com, gitlab.com, codeberg.org or gitea.com. A self-hosted server is written with the API it speaks, `gitlab:git.example.com/team/parts` or `gitea:git.example.com/team/parts`, since its name doesn't tell; an unknown host without one is an error. `file:<path>` and an `http(s)://` URL of a `.tar.gz` name an archive directly: a `file:` path is read from the project's folder (the one `kupcad.pkg.json` is in) and may not leave it, by `..` or an absolute path (`ArchiveOutsideProject`), so a cloned project can't copy any archive on the disk into itself; a plain `http://` URL is taken only from a local or intranet host (a registry of one's own), a public host must use `https://` (`InsecureArchiveUrl`).
* Downloads follow at most 5 redirects, never to a less trusted place: not from `https` to `http`, and not from a public host to a private one (loopback, an IP address, an intranet name).
* A request that receives nothing for 30 seconds is abandoned (`DownloadStalled`): from its start until its body begins, then between any two parts of its body. A slow download that keeps coming takes as long as it needs, up to 10 minutes in all (`DownloadTimedOut`), so a host that trickles bytes can't hold an install for good.
* `kupcad pkg prune` removes from the store what no project uses: a file stays while a project hard-links it, or while it, or a package an install used, is less than 7 days old (`--force` drops the age rule). It and `kupcad pkg doctor` also remove the half-written files an install that was stopped (Ctrl+C, a kill) left in the store's `tmp` folder, once they are an hour old (a younger one may be a running install's). An install prunes this way on its own at most once a week. Where the store is on another device the project gets copies, so only the index can tell a package is in use.
* `@ref` is a branch, tag or commit (`main` when left out). `@^1.2`, `@~1.4`, `@>=2.0` or `@=1.2.3` is a version range: the package is the highest tag that satisfies it (`v1.4.2` or `1.4.2`; tags that aren't versions, pre-releases included, are skipped; the newest 1000 or so are searched), and `kupcad.pkg.lock` keeps that commit until the range changes. A bare version such as `@v1.2.3` is that tag.
* A package's files are those of its repository: the top folder a git host wraps its archives in (`repo-<sha>/`) is stripped, so the repository's files are the package's. A `file:` or `http(s)` archive is the package as it is, so make it from inside the package's folder (`tar czf part.tar.gz -C part .`); only gzip'd tarballs are installed, a `.zip` URL is refused with that reason. A package's file names are ASCII: one with other characters is refused (`ArchiveEntryNotAscii`), as two spellings of `é` are one file on some disks and two on others, and one of them was silently dropped. A `kupcad.pkg.lock` of format 1.x is read; one of another major is refused, with the advice to upgrade kupcad or delete the lockfile to resolve the packages again.
* A lock entry is keyed by the package at its ref (`github.com-user-repo-<8 hex>`, the hash covering location and ref), so `a-b/c` and `a/b-c` are two packages and one repository at two refs is two entries; entries no install visits are dropped when the lockfile is saved.
* `kupcad pkg add <alias>=<url>` writes the dependency to `kupcad.pkg.json` only once it has installed and linked: a failed `add` leaves the project as it was. The file keeps the rest of what it says (a `description`, a `license`) where it was, the dependencies sorted by alias.

```ruby
# 1. Importing native KupCAD modules via isolated lexical scope
#    (a package, by its alias: `kupcad pkg add hardware=github.com/kupcad-libs/hardware`)
import { Screw } from "hardware"

# 2. Importing external 3D CAD assets directly into the CSG tree
bearing = import_step("assets/608_bearing.step")
logo = import_stl("assets/logo.stl")

```

A relative import (`"./hardware.kup"`, `"../lib/units.kup"`, `"./logo.stl"`) names a file next to the one that imports it, so `kupcad build parts/main.kup` and the files it imports agree on where `./` is. Imports stay inside the project: one that climbs out of it is refused. For a script under the directory `kupcad` runs in, the project is the nearest folder from the script's own up to that directory that holds a `kupcad.pkg.json`, else that directory, so `kupcad run proj/main.kup` reads `proj`'s packages as `kupcad run main.kup` does inside `proj`; for a script outside it, the nearest folder above the script holding a `kupcad.pkg.json` or a `.kupcad.json`, else its own; in the editor, the folder it opened. A sub-project with a `kupcad.pkg.json` of its own is a project of its own, so its `../` imports of files beside it are refused. Any other name is a package, by its alias, installed in the project's `.kupcad/pkg`.

An import whose path ends in `.stl`, `.obj`, `.3mf`, `.step` (or `.stp`), `.json`, `.dxf`, `.svg`, or `.ttf` or `.otf` (a font), in any case, reads that file as a value instead of running a module: `import logo from "./logo.stl"` is `logo = import_stl(...)` with the path resolved as above, so a package's own files are imported by its alias (`import screws from "hardware/screws.json"`). The call reads from the project's directory as written (`import_stl("assets/logo.stl")`). `with { type: ... }` says what a file is when its name doesn't: `"kup"` (a module), `"stl"`, `"step"`, `"json"`, `"font"`, `"dxf"` or `"svg"`, as a string or a symbol, and it wins over the extension:

```ruby
import scan from "./scan.bin" with { type: "stl" }
import machine from "./machine.data" with { type: :json }
import { bolt } from "./bolt.txt" with { type: "kup" }
```

Two more keys pass the reading built-in's keyword on, written out as literals since the file is read before the script runs: `repair:` for a mesh (`import scan from "./scan.stl" with { repair: false }` refuses a mesh that isn't closed, as `import_stl(path, repair: false)` does) and `layers:` for a DXF drawing (`with { layers: ["cut", "holes"] }`). What depends on the run (a drawing's `tolerance:`, taken from the script's settings) or changes what the import binds (`paths: true`) stays the built-in's. An import is the way to read a file whose name the script knows, declared where the tools see it before the script runs; the built-ins read one whose name, or whether it is needed, the script decides as it runs (`import_stl("inserts/m#{size}.stl")`), and `prefer-import` points out a call with a fixed name that could be an import.

`with { }` takes no other key (`with { version: 2 }`, a value that isn't a literal, or `repair:` on a file that isn't a mesh, is the syntax error `import-attribute`), and a file gives one value, named by one variable without braces: `import gears from "./gears.json"`. Braces name what is in a JSON file's object, its keys (see below); a mesh or a font has no names in it, so `import { teeth } from "./gear.stl"` is the syntax error `file-import-names`.

`export { bolt }` takes `bolt` as it is where the export stands, so it goes below what sets it: one above `bolt = ...` or `def bolt` is the compile error `export-before-definition`.

`export { bolt } from "./hardware.kup"` passes another file's export on, so a library's entry file can gather its parts (`as` renames one: `export { bolt as m3_bolt } from ...`). It binds nothing in the file that writes it: that file's own `bolt`, if it has one, is neither exported nor used. A file is re-exported as it is imported: its value under one bare name (`export machine from "./machine.json"`), or a JSON file's keys in braces (`export { gears } from "./machine.json"`).

Every imported file runs in its own top-level scope. Its variables, `def`s and classes are private to it; only the names it lists in `export` reach the importer, and only under the names the importer lists in `import { ... }`. Exported functions and classes keep using their own file's variables wherever they are called from. Module code can use builtins, but not the importer's variables, and two libraries can use the same top-level name without clashing:

```ruby
# hardware.kup
thread_pitch = 1.5                 # private to hardware.kup
def bolt(len)
  cylinder(r: 3, h: len)           # thread_pitch is visible here
end
export bolt

# main.kup
import { bolt } from "./hardware.kup"
thread_pitch = 99                  # a different variable; bolt() is unaffected
```

### Data files (`import_json`)

A model described by data reads it from a JSON file: `import machine from "./machine.json"` (relative to the importing file, like any import; `with { type: "json" }` for a file named otherwise) or `machine = import_json("data/machine.json")` (from the project's directory, like `import_stl`). An object becomes a **JsonObject**, an array an Array, a number a Number, a string a String, `true`/`false` Booleans and `null` `nil`, at any depth: the objects in an array are JsonObjects too. The file's top level may be any of them, so a file that is a list of parts gives an Array (`gears[1][:teeth]`):

```ruby
# machine.json: {"name": "braider", "gears": [{"module": 1.5, "teeth": 12}, {"module": 2, "teeth": 20}]}
import machine from "./machine.json"

gears = machine[:gears].map { |g| cylinder(r: g[:module] * g[:teeth] / 2, h: 5) }
import { name, gears as gear_list } from "./machine.json"   # keys of its object
first = machine.dig(:gears, 0, :teeth)       # 12
plate = machine.fetch(:plate, nil)          # nil: the file has no plate
```

* **Keys in braces:** `import { name, gears } from "./machine.json"` binds those keys of the file's object (`as` renames one), as `import_json("machine.json", [:name, :gears])` gives their values in an Array. A key the object lacks is a `KeyError` that lists the ones it has, and a file that isn't an object (a list of parts, `[...]`) is an `ImportError`: import it bare, as an Array.
* **Keys:** a JsonObject's keys are the file's Strings, and each is found by that String or by the Symbol of the same name, so `machine["gears"]` and `machine[:gears]` are the same entry, in every object of the file. A Map stays as it is: `m["a"]` and `m[:a]` are two keys there.
* **Missing keys:** `[]` gives `nil` for a key the object doesn't have, as a Map's does. `fetch(key)` and `dig(key, ...)` raise instead, naming the place in the file and what is there: `KeyError: machine.json: gears[1] has no key "pitch" (its keys: module, teeth)`. `dig` steps into objects by key and into Arrays by integer (negative from the end); past an Array's end is an `IndexError`, a step into a number or a string a `TypeError`. (Ruby's `dig` gives `nil`, which a model only notices later, as an error about `nil` far from the file.) `fetch(key, default)` gives the default instead of raising, `nil` included.
* **Read-only:** `machine[:name] = "x"` is a `TypeError`. `to_h` gives a Map that can change, its objects Maps and its Arrays copies all the way down, with the file's String keys (a Map's `.symbolize_keys` turns its own keys into Symbols, not those of the Maps in it). The Arrays a JsonObject holds are ordinary Arrays.
* **Methods:** `[]`, `fetch`, `dig`, `key?`, `keys`, `values`, `size`/`length`, `empty?`, `each { |key, value| }`, `to_h`, and `for key, value in machine`. `==` compares two JsonObjects by content; it prints as a Map does. There is no dot access (`machine.gears`): a key named `size` or `keys` would be hidden by the method.
* **Limits:** a file of at most 64 MiB, nested at most 256 levels; a number past the largest (`1e400`) is refused, as is a key written twice. Each is an `ImportError` naming the file and the line and column or the place in the data.
* **Rebuilds:** `--watch` (of `kupcad build` and `run`) watches the files a build read (`import_json`, `import_stl`, `import_obj`, `import_3mf`, `import_font`, `import_dxf`, `import_svg`) along with the modules: a change to one runs the modules that read it again, and a file missing at the last build is watched too, so creating it rebuilds. So is a module an import couldn't read (a file not written yet, a package not installed): creating it, or `kupcad pkg install`, rebuilds. The editor's preview does the same when such a file is saved (see `kupcad lsp`).

### Fonts (`import_font`)

`text()` draws in the embedded fonts by name (`font: "sans"`), or in a font a script imports: a TrueType or OpenType file (`.ttf`, `.otf`; `with { type: "font" }` for one named otherwise), as `import label from "./fonts/Inter-Bold.ttf"` or `label = import_font("fonts/Inter-Bold.ttf")`. It gives a **Font**, passed as `font:`:

```ruby
import label from "./fonts/Inter-Bold.ttf"

puts label                              # Inter Bold: the name the font gives itself
plate = cube(x: 60, y: 20, z: 2)
plate - text("KupCAD", size: 8, font: label, halign: "center", valign: "center").extrude(1).translate(x: 30, y: 10, z: 1)
```

* **Name:** `label.name`, `puts label` and `"#{label}"` give the font's full name from its own name table (`Inter Bold`), or the file's name for a font that gives none; `inspect` gives `#<Font Inter Bold>`. A Font can be a module's export, so a project can keep its label font in one place.
* **Drawing:** its glyphs are shaped as the font says (HarfBuzz): kerned by its GPOS table or, for a font without GPOS kerning, its `kern` table, with its ligatures, joining forms and marks. A variable font draws its default style. A symbol the font lacks comes from the embedded symbol font, as with the embedded fonts; a character neither has is a `ValueError` naming it.
* **Refused:** a file that isn't a font, one with no outlines text draws (TrueType's or CFF's; a CFF2 variable font's and a bitmap font's aren't read), one that maps no characters, and one past 32 MiB are each an `ImportError` naming the file. The font file is fuzzed nightly (`-Dfuzz-target=fonts`), as it comes from whoever wrote the script.
* **Scripts:** right-to-left scripts and those whose letters change shape with their neighbours (Arabic, Hebrew, the Indic scripts) draw in a font that has them, which a script imports: none of the embedded fonts does. CJK fonts draw too.

### Drawings (`import_dxf`, `import_svg`)

A 2D drawing from another CAD tool, a laser cutter's or a CNC's, or a logo from an illustration program, reads as a Sketch: `import plate from "./plate.dxf"` or `plate = import_dxf("plate.dxf", layers: "cut", tolerance: 0.01)`, an ASCII DXF file, and `import logo from "./logo.svg"` or `import_svg("logo.svg", tolerance: 0.01)`, an SVG file (`with { type: "dxf" }` or `"svg"` for one named otherwise).

```ruby
import outline from "./bracket.dxf"
bracket = outline.extrude(4)
gasket = import_dxf("bracket.dxf", layers: ["cut", "holes"]).offset(-0.5)
```

* **Outlines:** a `LINE`, an `ARC` and a `CIRCLE` are read exact, an `LWPOLYLINE` and an old-style `POLYLINE` with their bulges as arcs, a `SPLINE` (by its control points) as its curve, a polynomial one of degree 3 at most exactly (its Bézier pieces) and a rational or higher-degree one as cubics within `tolerance:` of it, one given by fit points alone as the cubic through them (its end tangents when the file gives them, a closed one meeting itself smoothly; between the points it can differ a little from the curve the CAD program draws, and it passes through them whatever fit tolerance the file gives), and an `ELLIPSE` as cubics of an eighth of a turn at most (within 4.2e-6 of its size); a cubic whose controls lie on its chord is the line it draws, as a DXF writer stores a line among curves. Pieces drawn apart are joined where their ends meet, within `tolerance:` (the active tolerance without it), either way round; an outline that still doesn't close is an `ImportError` saying where its ends are and how far apart (or, with `paths: true`, an open line: see below). The arcs stay arcs and the curves curves: exported again, a hole is a `CIRCLE`, a rounded corner a bulge and a spline the same `SPLINE` (an SVG's `C`); the kernel draws a curve with the chords the resolution gives a circle of its size.
* **SVG:** a `path` (every command, `A` included), a `rect` (its `rx`, `ry`), a `circle`, an `ellipse`, a `polygon` and a `polyline`, through their own and their groups' `transform`s. A circle's arcs (a `circle`, a round `rect`'s corners, an `A` of equal radii) stay arcs while the transforms keep circles circles; Béziers stay curves (a quadratic raised to the cubic it is, one whose controls lie on its chord the line it draws), and so do an ellipse's arcs and a circle's under an uneven scale, as cubics of an eighth of a turn at most; exported again they are the same `C` curves. A subpath is an outline when it closes (`Z`, or its ends meet within `tolerance:`) or when its shape is filled, as SVG closes one for its fill; an open one that isn't filled (`fill="none"`) is a stroke alone, with no area, an open line (see below), and so is a `line`. Whether a shape is filled, and whether it is drawn at all (`display: none`), is read as CSS ranks it: its `style`, then the file's `<style>` rules (Illustrator's `.st0{fill:none}` classes; selectors of a type, classes, an id or `*`, and lists of them, the most specific winning; rules of other selectors and `@media` are left out, and `!important` weighs nothing more), then its `fill` attribute, a group's reaching what is in it. Its units become millimetres by the root's `width` and `viewBox` (a user unit is a CSS pixel, 1/96 inch, without them), and its y, which runs down the page, is turned over about its origin, so an `export_svg` read back lands where it was. Left out: text (convert it to paths), images, and what isn't drawn (`defs`, `clipPath`, `mask`, `display: none`, other vocabularies' elements such as Inkscape's).
* **Open lines:** `paths: true` reads what the Sketch can't hold, a drawing's open lines (a laser's score and engrave lines), as an Array of Paths in the file's order instead: an SVG's unfilled open subpaths and its `line`s, a DXF's pieces that join into no outline. Their arcs stay arcs and their curves cubics, as in the Sketch. Together the two are the whole drawing: `[import_svg("box.svg"), *import_svg("box.svg", paths: true)]` exports back as it was. A file with none is an `ImportError`. `kupcad check` and the editor know which it is: a Sketch, or with `paths: true` written out an Array (with a value only the run knows, either); `import logo from "./logo.svg"` binds a Sketch, and an STL's import a Solid.
* **Holes:** the outlines fill by nesting, as a laser cutter reads them: an outline inside another is a hole, one inside the hole an island, whichever way each is drawn round (an SVG's fill rule and colours aside). An outline drawn more than once in one place (a repeated entity, an SVG's `use`s of one shape) is one outline.
* **Units:** the file's own (`$INSUNITS`: inches, centimetres, metres and the rest), read as millimetres; a file without them is read in millimetres.
* **Layers:** `layers:` (a name or an Array of them) reads only those; one the file has no outline on is an `ImportError` listing the layers it has.
* **Blocks and clones:** a DXF block reference (`INSERT`) draws its block's entities at its insertion point, scaled, turned and copied along its columns and rows (MINSERT's array), blocks within blocks too, an entity on layer 0 taking the INSERT's layer as AutoCAD draws it; an uneven scale draws the block's arcs as cubics, an ellipse's. An SVG `use` draws the element it names (`href="#id"`, in `defs` or anywhere; a `symbol` as a group, sized by the use's `width` and `height` or its own) where it is, through its `transform`, `x` and `y`, with the style it gives. A `symbol` or a nested `svg` with a `viewBox` fits it into its box as SVG does (`preserveAspectRatio`: in the middle by default, `xMinYMin` and the rest, `slice` to cover the box, `none` to stretch), a size not given, or given as a percentage, the viewport's it is in (an icon `<use href="#icon">` with no size fills the drawing's), and what reaches outside the box isn't clipped. A block that inserts itself, a `use` within what it names and a reference to another file are refused, and so is a drawing whose blocks would place more than eight million points (vertices, centres, ends), whose clones would draw more than a million elements or read more of the file again than a drawing may hold (64 MiB), or whose uses nest deeper than elements may (256). A block that draws nothing (text alone, say) is skipped wherever it is inserted, however many copies. What overflows where it is drawn, a number that is no longer finite once scaled, bulged or placed (`scale(1e308) scale(1e308)`, a bulge of 1e308, blocks within blocks scaled 1e200 each), is an `ImportError` naming its line.
* **Left out:** what isn't an outline (text, dimensions, hatches, points, 3D faces and meshes) and what a layout draws (paper space: a title block, a viewport's frame). An entity off the XY plane and a binary DXF file are refused. A file past 64 MiB is refused before it is read.

### Meshes (`import_stl`, `import_obj`, `import_3mf`)

A mesh from a scanner, a mesh modeller, a slicer or a model site reads as a Solid, to cut, combine or measure like any other: `import scan from "./scan.stl"` or `import_stl("scan.stl")`, binary or ASCII STL; `import bracket from "./bracket.obj"` or `import_obj("bracket.obj")`, Wavefront OBJ; and `import plate from "./plate.3mf"` or `import_3mf("plate.3mf")`, a 3D Manufacturing Format package (`with { type: "obj" }` or `"3mf"` for a file named otherwise). An STL's and an OBJ's numbers are millimetres: neither format says its unit, and KupCAD writes millimetres; a 3MF says its own.

* **STL:** a file is binary when its header's triangle count fits it (bytes after the triangles are left, and so is a header that starts with `solid`, as some writers put there); an ASCII one is read facet by facet, each `facet` to its `endfacet` a triangle of the three `vertex` lines in its loop, its coordinates the 32-bit floats a binary STL holds. A corner written `-0` is the same point as one written `0`.
* **OBJ:** each object (`o`) is a mesh of its own and the Solid is their union, so overlapping parts (an `export_obj` of an assembly) merge cleanly; the faces before any `o` are one. A face names its corners by vertex number, from 1 or back from the last vertex for a negative one, its texture and normal numbers after slashes left out; a face of more than three corners is cut into triangles along its inside, and one with no area is left out. Normals, texture coordinates, groups, smoothing, materials, points, lines, curves and surfaces are left out. A line ending in `\` goes on on the next.
* **3MF:** the Solid is what the package's build places, each item's object where its transform puts it, so a plate of four copies of a part is the four of them, united; an object of components holds other objects, each placed by its own transform, nested. Objects in another part of the package (the production extension's `p:path`, which Bambu Studio and PrusaSlicer projects use) are read from there. The model's `unit` (micron to metre, inches and feet) becomes millimetres. Only objects of the type `model` are read: supports and `other` objects are left out, and so are colours, materials, textures, beam lattices and slices. The package's files may be stored or deflated; one that unpacks past 512 MiB, or a build placing more than 20 million triangles or 100 000 meshes (components within components multiply), is refused.
* **Errors:** a face naming a vertex the file hasn't, a vertex that isn't three finite numbers, a face of fewer than three corners (or more than 4096), and a file with no faces are an `ImportError` naming the line; an ASCII STL's too (a vertex that isn't three numbers, a facet of other than three vertices, a word STL hasn't: `line 12: the vertex coordinate "1O" isn't a number`), and a file that is neither binary nor ASCII STL; a 3MF's too (with the part of the package it is in), and a package that isn't a zip, has no 3D model, places an object it hasn't, or holds an object within itself.
* **Mending:** the kernel takes only a closed mesh (each edge on two triangles that run it opposite ways), and many files from model sites aren't, so an import mends one that isn't, as a slicer does, and warns saying what it changed (`import_stl: mended the mesh of 'part.stl' to close it: 3 holes filled, 12 points welded`). It drops triangles with a corner twice and duplicates (both of a pair facing opposite ways: a wall of no thickness inside), welds the points of open edges closer than the tolerance (or than the file's floats can tell apart), turns triangles around to agree with their neighbours (as most of their piece already do, so a cavity's shell stays inward), and fills each hole, a loop of open edges, with triangles (a crack a T-junction leaves fanned shut). A mesh that is closed is left as it is. `repair: false` refuses one that isn't instead, and a mesh mending can't close (an edge on more than two triangles, a run of open edges that isn't a loop) is an `ImportError` either way, naming what is wrong and the first such edge's ends: `its mesh isn't closed, even mended: 1 edge is on more than two triangles; the first from [0, 0, 0] to [5, -10, 0]`.

---

## 9. Architecture & Execution Pipeline

The KupCAD engine is implemented entirely in **Zig**, relying on a dual-engine architecture governed by a robust VM.

* **The Session Manager**: Coordinates multi-file dependency trees using Kahn's Topological Sort and enforces strict RAM budgeting via LRU eviction.
* **$O(1)$ DAG Caching**: The `dag_evaluator` intercepts geometric evaluations, mapping cryptographic hashes of AST operations to pre-solved pointers, completely bypassing C++ FFI crossings on cached nodes.

```mermaid
flowchart TD
    Source[".kup File"] --> Lexer --> Parser --> Compiler --> Chunk[Bytecode Chunk]
    Chunk --> VM["KupCAD VM (Stack Machine)"]

    VM --> EngineA["Engine A: Fast Mesh / WASM<br/>Manifold3D (C++)"]
    VM --> EngineB["Engine B: Precise B-Rep<br/>Locus Native Zig B-Rep"]

    EngineA --> WebGL[WebGL 60 FPS Preview]
    EngineA --> STL[Binary STL / GLB]

    EngineB --> STEP[Manufacturing STEP]
    EngineB --> Queries[Spatial Queries]

```

---

## 10. IDE & Toolchain Ecosystem (`src/cli/`)

KupCAD ships as a monolithic executable containing a complete developer toolchain:

* **Crash reports (opt-in):** with `KUPCAD_CRASH_DIR` set to a directory, a crash of any command (a panic, or a fatal signal such as an abort in the geometry kernel) writes `kupcad-crash-<seconds>-<pid>.txt` there and says so on stderr: the version, the platform and build mode, the subcommand, what happened and, for a panic, the stack. Nothing of the script goes in (not its text, its path or its other arguments); without the variable nothing is written. Linux and macOS. `kupcad dev crash panic` (or `abort`) checks the setup.
* `kupcad lsp`: Language Server Protocol daemon for VS Code, enabling real-time preview gateways. It talks on stdin and stdout, and takes the `--stdio` a language client gives it for that (VS Code's does). Scripts run in a worker process of the server's own (`kupcad lsp --preview-worker`), the preview's run and the one hovers read alike, so a run that crashes (an abort in the geometry kernel) ends the worker, not the language server: the editor is told (a warning, and the details in the output panel), and the next edit starts a new worker with the open documents. Documents are evaluated on a read-only virtual filesystem, so a script cannot write to disk just by being opened. Diagnostics follow every keystroke, but the preview is evaluated only once typing pauses (for 200 ms), and an edit or a request cancels a preview evaluation still running (the edit makes it stale, and a request, such as a hover, doesn't wait for it); it runs again once the editor is quiet, keeping the files it finished (a run deep in one geometry operation, which can't stop until it returns, has its worker replaced after a second instead, so the editor waits no longer); a request the editor cancels with `$/cancelRequest` before the server reaches it is dropped and answered `RequestCancelled`. A script run for the preview stops after 100 million instructions, as in the browser, so one that loops forever can't hang the editor's language features, and holds at most 4 GiB of memory (the script's heap and the shapes it has built), or what `--memory-limit` or `KUPCAD_MEMORY_LIMIT` says (see `vm_memory_limit` below), which the worker gets too; a `KUPCAD_MEMORY_LIMIT` that is no size keeps the 1 GiB cap and the editor is told why, as a server that ended before it started looked dead to it. A request whose params the server can't read is answered `InvalidParams` with its own id. Go to definition takes a name to where it is defined: a variable to its first assignment (or the `def`, lambda or block it is a parameter of), a method call to its `def` (in the class the call is in first), a class to its `class`, a name an `import` binds to the import, and an import's path to its file. Inlay hints name each positional argument of a built-in from its `Signature`, the list the runtime parses (`cube(5)` shows `size:`, `circle(2).revolve(90)` shows `r:` and `deg:`); a variable assigned a built-in's result gets that result's class (`s = part.slice(1)` shows `: Sketch`). A method's hints are shown where the script shows its receiver is a solid or a sketch. Imports between open documents follow their unsaved text: each document is known by its path in the workspace folder the editor opened, an import of it reads what the editor has, and a document that imports it runs with the edit once it is previewed again. The preview is of the document last edited, until a front end chooses one with the `kupcad.preview` command (`{"uri": ...}`): that document is shown from then on, until it is closed, and runs again when a module it imports is edited, so editing a library shows the model that uses it. It runs with the modules it imports, so another open document that doesn't parse doesn't stop it. What a run warned of (a material the B-Rep engine can't keep, a mended mesh, a script's own `warn()`) is a warning in the document's diagnostics, from the call to the end of its line, beside the lint findings; an edit of the document takes it away until its next run says it again. A warning of an imported module's code (a library's function) is in that module's diagnostics, at its own line, whichever document's run called it, and the frame names the module (`file`, its path in the project), which a viewer's problem opens; a warning of no line (an empty model, Sketches the preview leaves out, one given while the model was meshed) is on the line that makes the model, the document's last statement. A module an open document imports but that isn't open itself is read from disk, and read again when it changes there (a `git pull`, another editor): the preview kept the version it read first. The files a preview run read as data (`import_json`, `import_stl`) are watched too: the server asks the editor to watch exactly those (`client/registerCapability` of `workspace/didChangeWatchedFiles`, by their paths in the workspace folder, renewed when a run reads others), and saving, creating or deleting one runs the documents that read it again. An editor that can't register watchers by relative path isn't asked, and its preview updates on the next edit. A hover over a variable shows what running the document gives it (a shape's bounds, volume and area), and over a call what the run kept of it (the variable it is assigned to whole, or the model of the last statement; a call is never made again for a hover): hovers read the preview's run of the document, or run it once as the preview does, and every hover reads that run until something is edited. An edit, or a `$/cancelRequest` of the hover, stops a hover's run as it stops the preview's. A string's value is shown in a code span no backtick in it can end. Every request (diagnostics, hovers, hints, symbols, code actions) reads the document the server parsed when the text arrived, and a hover finds its token by binary search, so a long file costs no more than a short one; a solid's vertex and face counts are read from the kernel, not from a mesh built for the hover. Closing a document clears its diagnostics and drops it from the session, so a long editing session doesn't keep every file it ever opened. The viewport is sent the previewed document's preview frame: a JSON header (`document`, the URI the editor opened it by, which `kupcad.setParams` takes; `kind`: `3d`, `2d` or `none`; the parts, each with where its name was first given (`source`: the line and column of its `named` call, in its file when a library's code named it), which a viewer's parts list offers to show, and whether its mesh in the frame is a bounded preview (`provisional`: a large B-Rep part is drawn within the engine's preview budget at once, coarser than its own mesh, which an export builds); the run's warnings with their lines; what it printed; the parameters' schema and the values the run took; why it failed, where, and the parameter whose value it refused; timings) followed by the model as GLB or, for Sketches and Paths, SVG. A document that doesn't parse, compile or run, or imports one that fails, gets a frame saying why (an import's failure names the module and the place in it); one that didn't change isn't run again to be shown. The browser's `preview_wasm` gives the same frame, its `document` null. A frame the viewport was sent last isn't sent again (an edit of a document the shown one doesn't read changes nothing it shows), but `kupcad.preview` sends it anyway, which is how a viewer just opened gets one, and so does the first evaluation after none was connected. A front end gives a document's parameters values with the `kupcad.setParams` command (`workspace/executeCommand`, its one argument `{"uri": "file:///.../part.kup", "values": {"width": 40}}`, the values as `-P` reads them): the document runs with them from then on, its preview and the run its hovers read, until another call replaces them or the document is closed, and a document the preview shows runs again at once, its frame giving the values it took or naming the one it refused. Arguments of another shape, and another command, are refused (`InvalidParams`). The viewport WebSocket listens on `127.0.0.1` at `KUPCAD_VIEWPORT_PORT` (default 9001; a value that is no port is warned of in the log, and the default taken) and admits VS Code's webviews and, with `--viewport-origin <origin>`, that one origin exactly (the desktop app passes its webview's, `tauri://localhost`), so no other web page can read the models. It falls back to a free port when that one is taken (on Windows always, where a port can't be held as the server's own: a second server could bind it too), and reports the real port to the editor via the `kupcad/viewportReady` notification, with the protocol version of what it sends (`{"port": 9001, "protocolVersion": 1}`). It takes up to 8 connections, and closes one that hasn't sent its upgrade request within 5 seconds, so idle sockets can't keep the viewer out. The server logs to stderr (the editor's output panel): each message it handles at debug level, which only debug builds print, a viewport or announcement that failed as a warning, and only its own faults as errors; a script that doesn't parse or run is not a server fault and is not logged as one.
* `kupcad dap`: the debug adapter, for an editor's debugger, over the Debug Adapter Protocol on stdin and stdout: breakpoints, steps, the variables, expressions in any frame and stops at errors. It runs the script `launch` names (`program`, an absolute path; `params`, an object of values; `noDebug`) as `kupcad run` does, and ends with the editor. `-p`, `-P` and `--memory-limit` are as `build`'s, a value of `launch`'s over one of theirs; `--trace requests` logs each request and its time on stderr, `--trace values` what the messages hold too.
* `kupcad fmt`: AST-based Code Formatter. `kupcad fmt file.kup` prints the file formatted; `--write` rewrites the files that change, in place and atomically; `--check` lists the files that aren't formatted and exits non-zero if there are any, for CI; `--stdin` formats the source piped in and prints it (an editor's format-on-save), or with `--check` names it `<stdin>` and fails if it isn't formatted. Number, string and symbol literals are printed as written (`20.0` stays `20.0`, `1_000` stays `1_000`, `"x\ty"` keeps its `\t` and its double quotes, `'raw'` its single ones, `%q(say "hi")` its `%q`, `:"with space"` its quotes); only a heredoc, which can't be reprinted in place, becomes a double-quoted literal. `%w[...]` and `%i[...]` become arrays (`["a", "b"]`, `[:a, :b]`), a word `:word` wouldn't read back as quoted (`%i[a-b]` is `[:"a-b"]`); a symbol map key is written `name:` only when its name is an identifier or constant, so `{ :"a b" => 1 }` and `{ :if => 1 }` keep their `=>`. A run of imports is sorted by path unless a comment sits on or between them, which stays with its import. It prints calls with their parentheses (`puts -1` becomes `puts(-1)`), keeps every parenthesis the author wrote (`d + (w * 2)` stays) and adds the ones the meaning needs, taking operator precedence from the parser; only a call's argument loses its own outer pair (`f((x))` is `f(x)`). A call's arguments, an array, a map and a chain of calls stay on one line when they fit in `line_width` (100 by default, set under `"fmt"` in `.kupcad.json`); one that doesn't is laid out over lines, an item per line with a trailing comma, or a call per line for a chain, a single call on a receiver breaking its arguments instead (`cube(10).translate(...)` stays together). When a call's last argument is a list, a map or a lambda, it opens up in place (`inspect("Bounds:", [` ... `])`) rather than moving to a line of its own. What the author broke over lines stays broken, in the author's rows: a matrix written row by row keeps its rows, and calls of a chain written on one line stay together. An operator expression keeps the line breaks the author put after its operators, its continuation lines indented once. A block keeps its delimiter: `{ |x| x * 2 }` stays on one line when it fits, and `do ... end` stays `do ... end`. Spacing within a line is its own, one space around `=` and operators, so columns lined up by hand (`width   = 10`) are not kept, as gofmt does. It keeps one blank line wherever the source had any (so a script keeps its sections), keeps each comment with the statement, list row, chain call or block it belongs to, and is stable: formatting its own output changes nothing. Before returning anything it re-parses its output and checks that it is the same program with the same comments (`tools/fmt/equivalence.zig`, as black and rustfmt do), so a formatter bug is reported instead of rewriting your model.
* `kupcad doc`: prints the script's parameters as JSON, for a UI to build its controls from: each `param(:name, default:, validate:)` with its name, its type (from the default), its default and its `validate` rules as `param` takes them, `min`, `max` and the `in` choices (null when the list holds something only a run can compute), and its `step`, `unit`, `group`, `title` and `description` when written as literals. The script's `# @title`, `# @description` and `# @author` comments above its first statement fill `meta`, the first of each; a line indented two spaces or more past its `#` continues the one above, joined by a newline (`"Mounting plate\nfor M3 bolts"`). To everything else a `# @...` line is a comment like any other. The browser build gives the same JSON (`extract_params_wasm`). `functions` lists the script's top-level `def`s that have a doc block (see *Doc comments* below): each its name, its line, its signature (`bolt(len, thread: …)`), its `doc`, its `params` (name and description), its `returns` and its `example`.
* `kupcad check`: syntax errors, compile errors and lint findings, before anything runs (see *Linting* below). Given a directory, `check` and `fmt` take every `.kup` file under it except in hidden directories (`.git`, `.kupcad` with the installed packages); a hidden path named outright is still taken.
* `kupcad pkg`: Lockfile-driven dependency resolver (`add`, `install`, `doctor`) fetching GitHub packages into CAFS under `~/.kupcad` (override with `KUPCAD_HOME`), with lockfile integrity enforcement.
* `kupcad build`: Multi-Target Exporter (`STEP`, `STL`, `GLB`/`GLTF`, `3MF`, `OBJ`, `SVG`, `--draco`; a `.svg` file is a drawing in millimetres (`width`, `height` and a `viewBox` of the drawing's bounds and half the outline's stroke round them, so the strokes at the edges are whole and a drawing of no height, a line, still shows, Y turned over as SVG's runs down the page): each Sketch, and each Solid's silhouette on XY, is one `<path>` of its outlines, filled by the even-odd rule in its `material` colour (grey without one) with a thin black outline (0.1 mm, or `--stroke-width mm`, a laser cutter's hairline, say), its `named` name as the path's `id` (`lid`, `lid_2`, `part_3`; each id different, a name used twice or spelt alike as an id, `a:b` and `a/b`, numbered: `a_b_2`); a `.dxf` file is the same drawing as ASCII DXF (AutoCAD 2004), in millimetres and Y up: a closed `LWPOLYLINE` per outline, on a layer named after its shape (`0` for one without a name; the characters DXF forbids in a name become `_`, and two names spelt alike that way get layers of their own, `a_b` and `a_b_2`) in the shape's colour, as true colour and the nearest basic colour. Both write the curves the script defines as true curves, not the chords the kernel draws them with: a `circle` (through moves, turns, uniform scales and mirrors, and the booleans it survives), the corners of `square(round_r:)`, a Path's arcs, and in a Solid's projection or slice its cylinders' caps and its straight extrusions' sketches (through the Solid's moves that keep the XY plane: a move, a turn about z, an even scale, a mirror across a vertical plane), as SVG `A` arcs and DXF bulges, an outline that is one circle a DXF `CIRCLE`, exact in centre and radius, so a laser or a mill cuts a round hole round whatever the resolution; and a `text`'s glyphs as the font's curves and an imported drawing's curves as they were read (through any move, scale or boolean they survive whole), as SVG `C` cubics and, since a polyline can't bend that way, a cubic DXF `SPLINE` per outline that has one (its lines straight pieces, an arc beside a curve in one outline as few cubic pieces, a quarter turn at most each, as keep within the shape's tolerance of the circle). What a boolean cut through a chord or a curve, an ellipse (`scale(2, 1)`), an offset and a tilted or tapered Solid stay polylines. An arc lies on the ideal circle, so a drawing is outside the mesh of the same model by up to the chord's sagitta; a `.obj` file is Wavefront OBJ text, one object per Solid named after its part (`o lid`, `o lid_2` for its second copy, `o part_3` for one without a name), in millimetres and Z up as the script made it (OBJ has no unit or up axis), a normal per face, and no material unless `--mtl` asks for the library beside it (`part.mtl`, or `materials.mtl` shared by the parts of a `--split`): then each run of faces names its material (`usemtl`, `default` or its colour and alpha: `material_ff0000ff`) and the library gives each the script's colour as its diffuse and ambient colour and its alpha as its dissolve; a file (an OBJ's library, a 3MF's, a glTF's) holds the materials its parts use alone, numbered in the order they first appear, whatever else the script or an editing session has made, so the same model gives the same file; a `.3mf` file holds each part of the parts list once as a mesh, in millimetres with its colours, and places it once per copy, so a slicer gets the bolts as one part printed four times where an STL merges them; `--split dir/` writes each part to its own file in `dir`, as made and not placed, named after it (`M3 bolt.stl`; `part_2.stl` for a part without a name, `path_1.dxf` for a Path without one, a number after a name used twice: `M3 bolt_2.stl`), in STL unless `-f` names another format, and says how many copies each is for; glTF output is in metres and Y-up as glTF defines, with the meshes kept in millimetres under the root node's 0.001 scale, and each part a node of its own under it, named as an OBJ's objects are (`lid`, `lid_2`, `part_3`), its mesh with its own positions and their bounds; a `.gltf` file is glTF JSON with its buffer embedded as a base64 data URI, a `.glb` file is binary glTF, and so is `export_gltf("part.glb")` while `export_gltf("part.gltf")` writes JSON; with `--draco` each part's primitive carries its own compressed vertices, their positions quantized to 14 bits (an error of the part's size / 16384) or to `--draco-bits n` (1 to 30; finer files are larger); a model the format can't hold is an error naming it, never a file with part of it: a Sketch in a 3D format (`extrude` it), a model with no Solid (an empty Array; ghosts alone, which only glb and gltf show), a last value that is no model (a Number), an item of the model's Array that is no shape (nil, say), a model reaching past 3.4e38 mm from the origin in STL, 3MF, OBJ or glTF, whose 32-bit floats can't hold it (a `GeometryError`, where the file said `inf`; and whatever the format, a shape whose sizes or points reach past 1e100 mm is a `GeometryError` when it is built, on either engine: the geometry kernel multiplies coordinates, up to three at a time, in doubles, which overflow past that, and an arc of radius 1e300 crashed it); every glTF file, Draco or not, passes the Khronos glTF Validator, which CI runs as `pnpm check:gltf`, and every 3MF file the strict reader of lib3mf, the 3MF Consortium's library, as `pnpm check:3mf`) with CLI parameter injection (`--param key=value`, or `-p`, repeatable, and `-P file.json`: the value is read as the parameter's type and goes through `param`'s validation, see §4; the name can't be empty), `--bom bom.json` for the model's parts list beside the export (see Parts list), `--memory-limit 8GB`, or `KUPCAD_MEMORY_LIMIT=8GB` in the environment, for the most script heap the run may hold (see `vm_memory_limit` below), `--timeout 30s`, or `KUPCAD_TIMEOUT=30s`, for the most time it may take (a whole number with `ms`, `s`, `m` or `h`, a number alone seconds; the flag wins over the variable, empty counts as unset, and without either a run has no time limit): a run past it, a loop that never ends or a model too heavy for the host, stops with `Time limit: the run took longer than N ms`, which the script can't rescue, the export included (the time at `debugger()`'s prompt doesn't count). The limit holds inside one long operation too: a boolean, a hull or a Minkowski sum of either engine is stopped where it is, and an operation that can't be (a sketch's offset or boolean) ends the command a second past the limit with the same error, nothing written; under `--watch` such an operation is waited for, and `--errors json` for a host that runs it: a failure is then told as one line of JSON last on stderr, `{"error": {"kind", "message", "file", "line", "column"}}` (the kind one of `settings`, `read`, `syntax`, `compile`, `runtime`, `export`, `write`; its strings text, a byte that isn't UTF-8, such as a DXF layer named in its codepage, U+FFFD, as in the preview frame and the C API's results), after the words a person reads, which the desktop app and the VS Code extension used to parse. Exits non-zero on any failure, so it is safe to use as a CI step. The folders an output, `--mtl`'s library, `--bom` and `--split` go in are made when they aren't there (`-o build/part.stl`). `-o` can be given several times: the script runs once and is written to each, in its extension's format (`-o part.stl -o part.glb`), `--draco`, `--mtl` and `--stroke-width` applying to the outputs they fit (each must fit one); `--format` goes with a single `-o`, and a `.step`, built on the exact B-Rep engine, is a build of its own.
* `kupcad test`: runs the test blocks of `.kup` files (see *Tests* below): the files named, and under each directory named (the current one without any) every file holding one, except in hidden directories (`.kupcad`'s installed packages). `--filter <text>` runs only the tests whose name contains `<text>`, the rest counted as skipped; `--fail-fast` stops at the first test that fails or file that doesn't run (the tests after it in its file counted as skipped, the files after it not run); `--watch` runs the tests again whenever a `.kup` file under the paths, a module one imports, a file one reads as data or a test file's folder changes, until `Ctrl+C`; `--format json` writes one document to stdout instead of the report (the counts, and each file's tests with their status and a failure's message, line and column); `--memory-limit` and `--timeout` as `kupcad run` takes them. Exit 1 when a test fails, when a file doesn't run, or when no file holds a test.
* `kupcad run`: runs a script with `-p`, `-P`, `--memory-limit`, `--timeout` and `--errors` as `kupcad build` does and writes no model: what it prints and the errors it raises are the result (exit 1 on one), for a script that computes or checks rather than models. What it prints (`puts`, `print`, `inspect`) goes to stdout, to redirect or pipe; warnings, `benchmark` times and errors go to stderr, where every other command sends a script's prints too. A model that is one Solid is evaluated by the kernel, as the editor's preview evaluates it, so a kernel error shows here too; an Array or an Assembly of Solids is built but not evaluated, so a kernel error in one waits for `kupcad build`. The script can still write files itself (`export_stl`).
* `kupcad repl`: runs what is typed line by line and prints each value as `inspect` shows it, with the variables, functions, classes and modules of a script named (run first, as `kupcad run` does) and of the lines before. A line that isn't finished is continued at the `..` prompt. An error, the time limit or `Ctrl+C` ends the line and not the session (on Windows `Ctrl+C` ends the session); `.exit` or `Ctrl+D` ends it, `.vars` shows what has a name, and `.reset` starts again, the script read and run anew. `-p`, `-P`, `--memory-limit` and `--timeout` are as `run`'s, each line with the whole of `--timeout`. Lines piped in are run to their end without prompts, exit 0 even when one failed. Nothing typed is kept in a file, nothing is drawn, and no file is written unless a line exports one.
* `--watch`, on `kupcad build` and `kupcad run`: runs the script, then again whenever it, a module it imports or a file it reads as data changes (every imported `.kup` file is watched, and a file restored to an older version counts as a change), until `Ctrl+C`. Under `build` each run that succeeds writes the model as the export options say (`-o`, several of them too, `-f`, `--draco`, `--split`, `--bom`, ...), for a slicer or viewer that reloads the file; under `run` nothing is written, and what the script prints is shown each time. The script itself runs every time, even when only an import changed. The command's other options (`-p`, `-P`, `--memory-limit`, `--timeout`, `--errors`) hold for every run (`kupcad build part.kup -P bracket.json --watch`); each run gets the whole of `--timeout`, however long it waited for the edit. A run that fails is reported like a single one, syntax and compile errors with their file, line and column, with `--errors json` the line a host reads after each failure, and watching goes on until the fix. `kupcad test --watch` does the same for tests.
* `kupcad version`: the version, as `--version` prints it; `kupcad version --json` prints `{"version": "0.1.0", "protocolVersion": 1, "os": "macos", "arch": "aarch64", "formats": ["stl", "glb", "gltf", "step", "3mf", "obj", "svg", "dxf"]}`, what an editor extension checks before it runs the binary (the protocol version numbers what passes between the core and a front end: the preview frame, `kupcad/viewportReady` and its commands) and the formats `build -f` takes. The WebAssembly module's `version_wasm` returns the same JSON (`"os": "wasi", "arch": "wasm32"`), for a page that loads it from a URL, and libkupcad's `kupcad_version` too, for the Ruby gem and the Python package.
* `kupcad dev`: VM development toolkit offering `ast-dump`, `disasm`, `lex-dump`, `bench`, `brep-readiness`, `brep-trace` and `brep-corpus`. `ast-dump` writes the syntax tree beside the script (`part.kup.dump`), a node per line indented by its depth, every subtree included, with each name's kind as the resolver sees it (local, upvalue, global, instance variable) and the parameters a def, lambda or block binds. `kupcad dev bench part.kup` times the script's phases, parse, compile, VM run and the evaluation of the geometry it leaves (a Solid, a Sketch, an Assembly's parts or an Array of them; an assembly was "no geometry"), each a cold run, and prints the median of `--repeat N` runs (5 by default) so one slow run doesn't set the figure; one more run with the tracing profiler attached gives the per-function table (`--no-profile` skips it, `--no-eval` the geometry, `--json` prints the medians as JSON for scripts that track them). Under the times it gives the memory of a run, two figures that answer different questions: `Memory counted`, what the memory limit counts when the run ends (`GC.bytes_allocated`: heap, graph and the kernel's bytes for the shapes evaluated, with the kernel's share beside it), the same on every machine, so the one to compare between versions; and `Process peak`, the most the whole process held over the timed runs as the operating system counts it, which includes the kernel's working memory during an operation and so is the larger (in JSON, `memory.counted_bytes`, `geometry_bytes` and `process_peak_bytes`, null where the system gives none). The script's own output (`puts`, `inspect`, `benchmark`) is not shown, so the report is all there is on stdout. `kupcad dev brep-readiness [path...]` builds each script given (a folder: its `.kup` files; `examples/` by default) on the B-Rep engine, as a STEP export does, and prints a line per script, `builds` or the error that names what the engine still lacks, then how many build; the report succeeds whatever they lack. `kupcad dev brep-trace part.kup` runs the script on the B-Rep engine with Locus's trace on and writes the body after each phase of each operation into `part.kup.trace/` (`001-transform-mapped.json`, `002-transform-checked.json`, …), each a body JSON file, so a failing operation is read as a sequence of bodies; the script's own failure, if any, is reported after the phases it left. `kupcad dev brep-corpus [path...] [--baseline FILE]` builds the realistic-parts corpus (`core/bench/brep-corpus/` and `examples/` by default, run from the repository's root) on the B-Rep engine and prints a line per part, made or the bucket it falls in with its Locus refusal code or missing feature: refused in scope, `pinched` (a policy, counted apart), out of scope (a feature the engine lacks, and every part marked `# @corpus swept` until sweeps join) or other; then each bucket's count. With `--baseline` it fails on any line that differs from the file (`core/bench/brep-corpus/BASELINE.txt`, the counts at M5's entry).

Every command explains itself with `--help` (or `-h`), wherever it appears: `kupcad build --help`, `kupcad check part.kup -h`. An option a command doesn't take is an error that prints its usage.

Output is coloured only on a terminal: piped or redirected output is plain text. `NO_COLOR=1` turns colours off everywhere and `CLICOLOR_FORCE=1` keeps them when redirected ([no-color.org](https://no-color.org)).

While `build` and `run` (each run under `--watch` too), `check`, `fmt` and `pkg add`/`install` work, a progress line on stderr says how far they are: a spinner with the stage and the time so far when how long is unknown (`⠹ Building part.kup · evaluating geometry 1.8s`: compiling, running the script, evaluating geometry, writing each file), a bar when the work is counted (`[=========>          ] 46% Checking 23/49 files`, `[====>               ] 21% Downloading screws 1.2/5.6 MB`, a download whose size the server gives). It shows after 0.2 s, so a fast command prints nothing; it comes off before anything else is printed (what a script prints stays whole) and when the command ends, and stays off while the debugger prompts. It shows only on an interactive terminal: never when stderr is piped or redirected, in CI (`CI` set), with `TERM=dumb` or with `--errors json`; `KUPCAD_NO_PROGRESS=1` turns it off. A Windows console without the UTF-8 code page gets an ASCII spinner (`|/-\`). The language server shows a preview's build that runs past 0.4 s as work-done progress ("Building part.kup"), which VS Code shows in its status bar, for an editor that takes it.

### Tests (`kupcad test`)

A file's tests are `test` blocks at its top level, as Zig writes them: a name and a body that asserts. They compile to nothing under `kupcad build` and `run`, in the editor's preview and when the file is imported, so a library's tests cost its users nothing; `kupcad test` compiles and runs them, after the file's own code.

```ruby
def bolt(len)
  cylinder(r: 3, h: len)
end

test("a bolt is as long as asked") do
  assert_near(bolt(10).bbox.size[2], 10)
end

test("a bolt is round") do
  assert_equal(bolt(10).genus, 0)
end
```

```sh
kupcad test                       # every file under the current directory holding a test
kupcad test tests/ bolt.kup       # under tests/, and bolt.kup whether or not it holds one
kupcad test --filter round        # only the tests whose name contains "round"
kupcad test --fail-fast           # stop at the first failure
kupcad test --watch               # run again whenever a file the tests depend on changes
```

* **A body is a block**, run after the file's whole top level, wherever the test stands in it (a test above the code it tests sees it, and the tests keep their order): it reads the file's variables and `def`s, private ones included, and sets the file's variables, so a test that changes one changes it for the tests after it. A variable it first sets is its own, gone when the test ends, so a test doesn't depend on the one before it, under `--filter` either. `next` and `return` leave the test, which passes or fails on what ran; `break` straight in a test block is a compile error (`invalid-test`), as the block is given to no iterating method. The tests run in order, after the top level, and the file's model is left where it is (nothing is built).
* **Each test is on its own:** a failed `assert`, `assert_equal` or `assert_near`, any other error raised in the body, and a kernel error (a measure of an impossible shape) fail that test and the next one runs. An error that stops the run (a stack overflow, the memory limit, `--timeout`) ends the file, which is then reported as not run. A test prints what it prints.
* **The report** names each test as `ok` or `FAIL`, a failure with the error as an uncaught one is told (`AssertionError: expected 4, got 3`, then the backtrace's lines), and ends with the count: `3 passed, 1 failed in 2 files` (`, 2 skipped` when a filter or a `skip:` left some out). The exit status is 1 when a test failed, a file didn't run, or no file held a test (a mistyped path can't pass a CI job).
* **A test is skipped by its own `skip:`:** `test("name", skip: true) do ... end` leaves its body out of the run, and `skip: "waiting on the new hinge"` says why; anything but `false` or `nil` skips. The report lists it (`skip name: reason`) and counts it as skipped, and `--format json` gives the reason as `skip_reason`. The value is the file's own code, so it may be a condition (`skip: CAD.config.engine == :manifold`).
* **Only the files run hold tests that run:** a file a test file imports has its own `test` blocks compiled to nothing, so a library's tests run from its own folder and never from a project's. From a directory, a file without a test block is left alone (it may be a model that writes files or raises); named outright, a file runs whatever it holds.
* **The form** is `test("name") do ... end`: a bare call of `test` with a block, its first argument a string literal (not an empty one), `skip:` at most after it, and the block without parameters, at the top level of the file (not inside a `def`, a class, a block or an `if`); another shape, a `test(...)` without a block among them, is the compile error `invalid-test`, which `kupcad check` reports too. `test` is a built-in name: assigning it or writing a `def test` is `builtin-redefined`, as for `cube`.

### Doc comments (`# @doc`)

A `def` at a file's top level, or in a class or module (listed as `Nut#solid`, a class method as `Nut.sizes`), is documented by the comment lines right above it (nothing but blank space between them and the `def`), tagged as the file's header is: `# @doc` says what it does (a line indented two spaces or more past its `#` continues it), `# @param name text` describes a parameter, `# @return text` (or `@returns`) what it gives back, and `# @example` holds the lines under it. A plain comment documents nothing. The editor's hover shows the block on the `def` and on each call of it, with the signature read from the `def` (`bolt(len, thread: …)`: a keyword parameter with its colon, one with a default followed by `…`), and `kupcad doc` lists it under `functions`.

```ruby
# @doc A bolt along -z, its head on z = 0.
#   The thread is cosmetic unless asked for.
# @param len The length under the head
# @param thread Whether to cut a real thread
# @return A Solid
# @example
#   bolt(10, thread: true)
def bolt(len, thread: false)
  cylinder(r: 3, h: len)
end
```

### Linting (`kupcad check`)

Every finding names the rule that made it: `part.kup:3:1: W: Unused variable 'x'. Prefix with '_' if intentional. [unused-variable]`. `kupcad check --help` lists the rules:

| Rule | Finds |
|---|---|
| `nonpositive-size` | A size written as zero or a negative number: a primitive's (`cube(-5)`, `cylinder(h: 0)`), or a method's on a solid or sketch the script is known to hold (`cube(1).shell(0)`, `part.min_gap(other, 0)`). Which arguments are sizes comes from each built-in's `Signature`, the declaration it parses its keywords from, so a coordinate such as `translate(-5)` is never flagged, nor an `offset(-1)`, which shrinks a shape (a Solid's is an erosion). A method of an object the lint can't place (a class of the script's own) is left alone. |
| `unused-variable` | A variable assigned and never read in its scope. Scopes are the language's (a `def`, lambda, call block, class or module; an `if`, `while` or `for` body belongs to the enclosing one); `x += 1` reads `x`, `export x` uses it, and the last statement of a script, method or block hands its value back, so `part = box - drill` at the end of a model is not reported. A method or constant of a class or module is not reported: it is reached through the class (`Gear.new.teeth`, `Gear::TEETH`). A method may be called from one defined above it, and `@field`, `@@class_var` and `$global` are not variables of a scope, so one set in `initialize` and read in another method is not reported, nor is a parameter that a bare `super` passes on. A name starting with `_` is never reported. |
| `unreachable-code` | Statements after one that always leaves: a `return`, `break`, `next` or `raise`, an `if` whose branches all do, a `case` with an `else` whose branches all do, or a `begin` whose body and rescues all do. A `return` inside a block leaves only the block, so it never ends the method around it. Reported once, at the first dead statement. |
| `self-subtraction` | A shape taken away from itself, `part - part` or `part.difference(part)`, which leaves nothing (a number, `n - n`, is left alone). |
| `param-order` | A `param` read before it is defined, or defined inside a body, where the UI can't find it. |
| `unused-param` | A `param(:x, default: ...)` on a line of its own, its value dropped, and never read with `param(:x)` or `params[:x]`: a slider that changes nothing. One assigned to a variable is `unused-variable`'s. |
| `unknown-keyword` | A keyword a built-in doesn't take, with the nearest one it does when that is clear (`cube(sise: 3)`, `part.translate(X: 5)`). An **error** by default: it fails when the script runs. The keywords come from each primitive's and method's `Signature`. A method is checked where the script shows its receiver is a solid or a sketch (a primitive, a variable assigned one, a chain of methods on one), since a class of the script may have a `translate` of its own. |
| `segments-as-sides` | `segments: 3` to `8` on a `cylinder` or `circle`, which is a polygon only on the mesh engine (B-Rep keeps the shape round): `sides:` makes it on both. |
| `brep-unsupported` | After `CAD.config(engine: :brep)`, or inside `CAD.with_config(engine: :brep) do ... end`, something the B-Rep engine can't do yet, which fails when the script runs: a call (`loft`, `project`, a solid's `offset`, ...), or a call to a method of the script whose body needs one (`plate() uses translate`). A method's body runs under the engine of its call, so it is reported where it is called. |
| `prefer-import` | A file whose name is written out, read by an `import_*` call among the script's own statements with only the keywords an import's `with { }` takes (`scan = import_stl("scan.stl")`): `import scan from "./scan.stl"` declares it where the tools see it before the script runs. An **info**, with no fix: the call's path is from the project's directory, an import's from the importing file. |
| `string-append-in-loop` | A String that grows by `+=` (or `text = text + ...`) from turn to turn of a loop (`while`, `for`, a block of `each`, `times`, `map`, ...), what is added being written as a String (a literal, one with `#{}`, a `to_s`, `inspect` or `join`): a String never changes, so each step copies the whole text (160,000 lines took half a minute, and a fraction of a second collected in an Array and joined once). A variable the loop sets anew is left alone. An **info**, with no fix. |
| `array-append-in-loop` | An Array that grows by `+=` (or `list = list + ...`) from turn to turn of a loop, as `string-append-in-loop` finds a String, what is added being written as an Array (a literal, a `to_a`, `split`, `keys` or `values`, or a `+` of one): `+` makes a new Array of both, so each step copies the whole of it (100,000 items took 7 s, and a hundredth of a second added in place with `push`). A variable the loop sets anew is left alone. An **info**, with no fix. |
| `shape-mismatch` | A method, or `+`, `-` or `&`, used on a kind of shape that doesn't have it, which fails when the script runs: `hook.extrude(3)` on a Path (a Path is open; close or stroke it first), `plate - hook`, `square(2).volume`, `cube(2).close`. The kinds are the manifest's, as the VM binds them; a method of the script's own on an object of its own is never flagged. An **error**. |

`.kupcad.json` also takes `"vm_memory_limit"` (bytes): the most script heap a run may hold (strings, arrays, maps, instances, the text a built-in writes out as it grows, a String it makes or what `puts` prints, and the geometry graph's tables it grows: a loop of transforms adds a node each), together with the kernel's memory for the shapes evaluated so far (a mesh by its vertices and triangles, as Manifold's own types size them; a B-Rep body by its tables; a shape moved as a mesh of its own; one only described, none), each value counted at what it takes (its own bytes rounded as the allocator rounds them, and a fixed share for what the VM keeps for it: its list slot, its intern-table entry; a script of millions of short strings stays within about 1.5 times the limit, larger values closer; the kernel's working memory while one operation runs comes on top, bounded by `max_vertices`) before it stops with an `OutOfMemoryError` naming the limit and, where it knows, what couldn't grow (`the script exceeded its memory limit of N bytes (Array#push)`, or `(union: the model's geometry holds M bytes)` for a result that took the geometry over, which isn't kept), which the script can rescue. `GC.bytes_allocated` is that count. The error itself is built in a 64 KB reserve past the limit, so it is raised however full the heap is; a script that keeps the errors it rescues uses the reserve up, and then stops. Garbage is collected before a new object would cross the limit, so what the script no longer holds doesn't count against it. `kupcad build` and `kupcad run` apply it when set, and have no limit otherwise; a `--watch` run and the language server, which go on running scripts, cap at 4 GiB unless the project sets its own. `--memory-limit <size>` on `build`, `run` and `lsp` (a whole number with `GB`, `MB`, `KB` or `B`: `--memory-limit 8GB`), else `KUPCAD_MEMORY_LIMIT` in the environment (the same sizes; empty counts as unset), sets the limit in place of the project's `vm_memory_limit`, as `-p` wins over a parameter's default: the flag wins over the variable, and either over the project's file, so a host that runs projects it didn't write keeps its limit (a cloned project can't lift it), and raising the host's setting always takes. The desktop app and the VS Code extension pass their Memory limit setting (8 GB by default) as this flag, for the preview and for an export alike; a shell or a CI job sets the variable once for every command it runs. `"compiler_memory_limit"` caps what `kupcad check` may use to parse one file. Each rule's level is set in `.kupcad.json` (or the file given with `--config`), by its id: `off`, `info`, `warning` (the default) or `error`. Errors fail `kupcad check`, so a rule set to `error` can gate CI. The `.kupcad.json` used for a file is the one in its folder or the nearest folder above it, as git finds a repository, so a project's settings hold in all of its folders and a subfolder's own hold for its files, whichever directory `kupcad check` and `kupcad fmt` run in (a file that `--config` names holds for every file; `fmt --stdin` reads the current folder's); the editor looks the same way from each document's folder, so it lints and formats as they do whatever directory it starts the server in. Settings that can't be read fail the files they hold for.

```json
{ "lint": { "unused-variable": "off", "self-subtraction": "error" } }
```

A setting `.kupcad.json` doesn't have is an error that gives its line and column, so a mistyped rule is never ignored.

In the editor, each finding with a fix offers it as a quick fix (Ctrl+. / Cmd+.), the safe ones marked preferred, and every lint finding also offers "Disable <rule> for this line", which adds the `kupcad:disable-next-line` comment above it, indented like the line.

For CI, `--max-warnings <n>` fails the run when there are more than `n` warnings (`0` fails on any), and `--format json` or `--format sarif` writes one document to stdout instead of the report: JSON lists each finding with its path, line, column, end (`endLine`, `endColumn`), byte `offset` and `length`, severity, rule (null for a syntax or compile error), code (the rule, or the error's code), message and fix (the same finding the browser's `check_code_wasm` gives, without the path); SARIF 2.1.0 is what code-scanning services read (GitHub shows the findings on a pull request with `github/codeql-action/upload-sarif`).

A comment can hide findings where they are deliberate. It names the rules it hides, and may say why after ` -- `:

```ruby
# kupcad:disable-next-line unused-variable -- read by the next revision
spare = cube(5)
holes = cube(1) # kupcad:disable-line unused-variable
# kupcad:disable param-order          (the whole file)
```

`kupcad check --fix` applies the fixes that keep the model the same and rewrites the files, then reports what is left. Today that renames an unused variable `x` to `_x`, everywhere it is assigned; it doesn't when a rename would change more than the variable (a method's parameter, a `for` target, a multiple assignment) or when `_x` is already used. Other fixes are only suggestions, which the editor offers but `--fix` never applies: deleting unreachable code (often half-finished work), the nearest keyword for a misspelt one, or `sides:` for `segments:` (it changes the B-Rep model). A pass is refused when it would add a syntax or compile error, or build a different model: before writing anything, `--fix` runs the script and the fixed text (writes discarded, under the editor's limits) and compares what they build, every shape's operations, numbers and settings, the ghosts and the materials. When the original script itself can't run, only the error check applies. Passes repeat until nothing more applies.

Only lint findings can be hidden; a syntax or compile error can't. A directive that hides nothing, or names a rule or directive that doesn't exist, is reported itself (`[suppression]`), so stale ones don't pile up.
